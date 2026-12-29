#include "my_application.h"

#include "desktop_session.h"
#include "maprisma_window.h"

#include <flutter_linux/flutter_linux.h>
#include <glib/gstdio.h>
#include <string.h>
#include <unistd.h>

#include "flutter/generated_plugin_registrant.h"

// Maprisma Theme's window: one instance (com.maprisma.Theme), shown or hidden
// with --toggle (the panel applet), plus GTK drag and drop of files and of
// pictures dragged from a browser, handed to Dart on "maprisma-theme/window".

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  FlMethodChannel* window_channel;
  gboolean hidden_start;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Largest drop handed to Dart (the core checks again).
static const gint kMaxDropBytes = 50 * 1024 * 1024;

static void invoke(MyApplication* self, const char* method, FlValue* args) {
  if (self->window_channel != nullptr) {
    fl_method_channel_invoke_method(self->window_channel, method, args, nullptr,
                                    nullptr, nullptr);
  }
  if (args != nullptr) fl_value_unref(args);
}

static void notify_shown(MyApplication* self) { invoke(self, "shown", nullptr); }

// XDG_RUNTIME_DIR/maprisma-theme/window-shown holds this pid while the window is mapped:
// the tray daemon draws its bar icon in the accent then (every Maprisma bar icon is in the accent when on).
static gchar* shown_marker() {
  return g_build_filename(g_get_user_runtime_dir(), "maprisma-theme", "window-shown", nullptr);
}

static void set_shown_marker(gboolean shown) {
  g_autofree gchar* path = shown_marker();
  if (!shown) {
    g_unlink(path);
    return;
  }
  g_autofree gchar* dir = g_path_get_dirname(path);
  g_mkdir_with_parents(dir, 0700);
  g_autofree gchar* pid = g_strdup_printf("%d\n", (int)getpid());
  g_file_set_contents(path, pid, -1, nullptr);
}

static void window_map_cb(GtkWidget* widget, gpointer user_data) { set_shown_marker(TRUE); }
static void window_unmap_cb(GtkWidget* widget, gpointer user_data) { set_shown_marker(FALSE); }

static gboolean focus_changed_cb(GtkWidget* widget, GdkEventFocus* event,
                                 gpointer user_data) {
  invoke(MY_APPLICATION(user_data), event->in ? "focus" : "blur", nullptr);
  return FALSE;
}

// --- drag and drop ------------------------------------------------------------

static const GtkTargetEntry kDropTargets[] = {
    {const_cast<gchar*>("text/uri-list"), 0, 0},
    {const_cast<gchar*>("image/png"), 0, 1},
    {const_cast<gchar*>("image/jpeg"), 0, 1},
    {const_cast<gchar*>("image/webp"), 0, 1},
};

// The picture bytes a drag offers (a JPEG, PNG or WebP from a browser), else the uri list
// (files: HEIC photos are converted on add, other types refused with the reason).
static GdkAtom pick_target(GdkDragContext* context) {
  GdkAtom uri = GDK_NONE;
  for (GList* l = gdk_drag_context_list_targets(context); l != nullptr; l = l->next) {
    GdkAtom atom = GDK_POINTER_TO_ATOM(l->data);
    g_autofree gchar* name = gdk_atom_name(atom);
    if (g_strcmp0(name, "image/png") == 0 || g_strcmp0(name, "image/jpeg") == 0 ||
        g_strcmp0(name, "image/webp") == 0) {
      return atom;
    }
    if (g_strcmp0(name, "text/uri-list") == 0) uri = atom;
  }
  return uri;
}

static gboolean drag_motion_cb(GtkWidget* widget, GdkDragContext* context, gint x,
                               gint y, guint time, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (pick_target(context) == GDK_NONE) {
    gdk_drag_status(context, (GdkDragAction)0, time);
    return TRUE;
  }
  gdk_drag_status(context, GDK_ACTION_COPY, time);
  FlValue* args = fl_value_new_list();
  fl_value_append_take(args, fl_value_new_int(x));
  fl_value_append_take(args, fl_value_new_int(y));
  invoke(self, "dragMotion", args);
  return TRUE;
}

static void drag_leave_cb(GtkWidget* widget, GdkDragContext* context, guint time,
                          gpointer user_data) {
  invoke(MY_APPLICATION(user_data), "dragLeave", nullptr);
}

static gboolean drag_drop_cb(GtkWidget* widget, GdkDragContext* context, gint x,
                             gint y, guint time, gpointer user_data) {
  GdkAtom target = pick_target(context);
  if (target == GDK_NONE) return FALSE;
  gtk_drag_get_data(widget, context, target, time);
  return TRUE;
}

static void drag_data_cb(GtkWidget* widget, GdkDragContext* context, gint x, gint y,
                         GtkSelectionData* data, guint info, guint time,
                         gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  gint length = gtk_selection_data_get_length(data);
  const guchar* bytes = gtk_selection_data_get_data(data);
  gboolean ok = FALSE;
  if (length > 0 && bytes != nullptr && length <= kMaxDropBytes) {
    g_autofree gchar* type = gdk_atom_name(gtk_selection_data_get_target(data));
    FlValue* args = fl_value_new_map();
    fl_value_set_string_take(args, "type", fl_value_new_string(type));
    fl_value_set_string_take(args, "data", fl_value_new_uint8_list(bytes, length));
    invoke(self, "drop", args);
    ok = TRUE;
  }
  invoke(self, "dragLeave", nullptr);
  gtk_drag_finish(context, ok, FALSE, time);
}

// The window's size (Maprisma layout rule 5a) and the header bar's colours: maprisma_window.h
// (the kit's copy, kept byte-identical; tools/check-runner.py checks).

// --- the header bar's colours (as Maprisma Settings' runner) -----------------------

// --- the window channel ---------------------------------------------------------

// Shows and presents an existing main window, re-mapping its FlView child when it was
// hidden so Wayland re-attaches the Flutter surface and restores keyboard focus.
static void show_main_window(GtkWindow* window) {
  const gboolean was_visible = gtk_widget_get_visible(GTK_WIDGET(window));
  gtk_widget_show(GTK_WIDGET(window));
  gtk_window_present(window);
  if (GtkWidget* child = gtk_bin_get_child(GTK_BIN(window))) {
    if (!was_visible) {
      gtk_widget_hide(child);
      gtk_widget_show(child);
    }
    gtk_widget_grab_focus(child);
  }
}

static void window_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                           gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_autoptr(FlMethodResponse) response = nullptr;
  const gchar* name = fl_method_call_get_name(call);
  GtkWindow* window = gtk_application_get_active_window(GTK_APPLICATION(self));
  FlValue* args = fl_method_call_get_args(call);
  if (g_strcmp0(name, "titlebar") == 0) {
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) {
      g_object_set(gtk_settings_get_default(), "gtk-application-prefer-dark-theme",
                   fl_value_get_bool(args), nullptr);
    } else if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      // {dark, background, foreground, border}: light/dark and the header's own colours.
      FlValue* dark = fl_value_lookup_string(args, "dark");
      if (dark != nullptr && fl_value_get_type(dark) == FL_VALUE_TYPE_BOOL) {
        g_object_set(gtk_settings_get_default(), "gtk-application-prefer-dark-theme",
                     fl_value_get_bool(dark), nullptr);
      }
      const gchar* bg = maprisma_hex_arg(args, "background");
      const gchar* fg = maprisma_hex_arg(args, "foreground");
      const gchar* border = maprisma_hex_arg(args, "border");
      if (bg != nullptr && fg != nullptr) maprisma_set_header_colors(bg, fg, border != nullptr ? border : bg);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "hide") == 0) {
    if (window != nullptr) gtk_widget_hide(GTK_WIDGET(window));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "size") == 0) {
    // [width, height]: the remembered size, or the default; kept on the screen.
    if (window != nullptr && args != nullptr &&
        fl_value_get_type(args) == FL_VALUE_TYPE_LIST && fl_value_get_length(args) == 2 &&
        fl_value_get_type(fl_value_get_list_value(args, 0)) == FL_VALUE_TYPE_INT &&
        fl_value_get_type(fl_value_get_list_value(args, 1)) == FL_VALUE_TYPE_INT) {
      gint w = (gint)fl_value_get_int(fl_value_get_list_value(args, 0));
      gint h = (gint)fl_value_get_int(fl_value_get_list_value(args, 1));
      if (w > 0 && h > 0 && w <= 20000 && h <= 20000) maprisma_resize_clamped(window, w, h, 420, 320);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "geometry") == 0) {
    g_autoptr(FlValue) geometry = window != nullptr ? maprisma_window_geometry(window) : fl_value_new_null();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(geometry));
  } else if (g_strcmp0(name, "maximize") == 0) {
    if (window != nullptr && args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) {
      if (fl_value_get_bool(args)) {
        gtk_window_maximize(window);
      } else {
        gtk_window_unmaximize(window);
      }
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "maximized") == 0) {
    gboolean m = window != nullptr && gtk_window_is_maximized(window);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(fl_value_new_bool(m)));
  } else if (g_strcmp0(name, "present") == 0) {
    if (window != nullptr) {
      show_main_window(window);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

static void first_frame_cb(MyApplication* self, FlView* view) {
  if (self->hidden_start) return;
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
  notify_shown(self);
}

static void show_window(MyApplication* self, GtkWindow* window) {
  self->hidden_start = FALSE;
  show_main_window(window);
  notify_shown(self);
}

// --toggle (the tray's left click, the COSMIC applet, Maprisma Shell, a shortcut): a shown
// window hides, focused or not (a click on the bar may take the focus first); a hidden one is
// shown and focused.
static void toggle_activated(GSimpleAction* action, GVariant* parameter,
                             gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  GtkWindow* window = gtk_application_get_active_window(GTK_APPLICATION(self));
  if (window == nullptr) {
    g_application_activate(G_APPLICATION(self));
    return;
  }
  if (gtk_widget_get_visible(GTK_WIDGET(window))) {
    gtk_widget_hide(GTK_WIDGET(window));
    invoke(self, "hidden", nullptr);
    return;
  }
  show_window(self, window);
}

static gboolean delete_cb(GtkWidget* widget, GdkEvent* event, gpointer user_data) {
  // Closing hides: the process stays so the next toggle is instant.
  gtk_widget_hide(widget);
  invoke(MY_APPLICATION(user_data), "hidden", nullptr);
  return TRUE;
}

static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* existing = gtk_application_get_active_window(GTK_APPLICATION(application));
  if (existing != nullptr) {
    show_window(self, existing);
    return;
  }
  GtkWindow* window = GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  // Settings › App windows (window_style.dart): an RGBA window, so a see-through
  // background shows the desktop (Flutter paints the background itself).
  GdkVisual* rgba_visual = gdk_screen_get_rgba_visual(gtk_widget_get_screen(GTK_WIDGET(window)));
  if (rgba_visual != nullptr) {
    gtk_widget_set_visual(GTK_WIDGET(window), rgba_visual);
    gtk_widget_set_app_paintable(GTK_WIDGET(window), TRUE);
  }
  GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  gtk_widget_show(GTK_WIDGET(header_bar));
  gtk_header_bar_set_title(header_bar, "Maprisma Theme");
  gtk_header_bar_set_show_close_button(header_bar, TRUE);
  gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  gtk_window_set_default_size(window, 980, 700);
  gtk_window_set_icon_name(window, APPLICATION_ID);
  g_signal_connect(window, "map", G_CALLBACK(window_map_cb), self);
  g_signal_connect(window, "unmap", G_CALLBACK(window_unmap_cb), self);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(project, self->dart_entrypoint_arguments);
  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  gdk_rgba_parse(&background_color, "#000000");
  if (rgba_visual != nullptr) background_color.alpha = 0;
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb), self);
  gtk_widget_realize(GTK_WIDGET(view));
  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "maprisma-theme/window",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->window_channel, window_call_cb, self,
                                            nullptr);

  gtk_drag_dest_set(GTK_WIDGET(view), (GtkDestDefaults)0, kDropTargets,
                    G_N_ELEMENTS(kDropTargets), GDK_ACTION_COPY);
  g_signal_connect(view, "drag-motion", G_CALLBACK(drag_motion_cb), self);
  g_signal_connect(view, "drag-leave", G_CALLBACK(drag_leave_cb), self);
  g_signal_connect(view, "drag-drop", G_CALLBACK(drag_drop_cb), self);
  g_signal_connect(view, "drag-data-received", G_CALLBACK(drag_data_cb), self);

  g_signal_connect(window, "focus-in-event", G_CALLBACK(focus_changed_cb), self);
  g_signal_connect(window, "focus-out-event", G_CALLBACK(focus_changed_cb), self);
  g_signal_connect(window, "delete-event", G_CALLBACK(delete_cb), self);
  gtk_widget_grab_focus(GTK_WIDGET(view));
}

static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments, int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  gboolean toggle = FALSE;
  GPtrArray* kept = g_ptr_array_new();
  for (gchar** arg = *arguments + 1; *arg != nullptr; arg++) {
    if (g_strcmp0(*arg, "--toggle") == 0) {
      toggle = TRUE;
    } else {
      if (g_strcmp0(*arg, "--hidden") == 0) self->hidden_start = TRUE;
      g_ptr_array_add(kept, g_strdup(*arg));
    }
  }
  g_ptr_array_add(kept, nullptr);
  self->dart_entrypoint_arguments = reinterpret_cast<char**>(g_ptr_array_free(kept, FALSE));

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }
  if (g_application_get_is_remote(application)) {
    g_action_group_activate_action(G_ACTION_GROUP(application), toggle ? "toggle" : "show",
                                   nullptr);
    GDBusConnection* bus = g_application_get_dbus_connection(application);
    if (bus != nullptr) g_dbus_connection_flush_sync(bus, nullptr, nullptr);
    *exit_status = 0;
    return TRUE;
  }
  g_application_activate(application);
  *exit_status = 0;
  return TRUE;
}

static void show_activated(GSimpleAction* action, GVariant* parameter, gpointer user_data) {
  g_application_activate(G_APPLICATION(user_data));
}

static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
  g_autoptr(GSimpleAction) toggle = g_simple_action_new("toggle", nullptr);
  g_signal_connect(toggle, "activate", G_CALLBACK(toggle_activated), application);
  g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(toggle));
  g_autoptr(GSimpleAction) show = g_simple_action_new("show", nullptr);
  g_signal_connect(show, "activate", G_CALLBACK(show_activated), application);
  g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(show));
}

static void my_application_shutdown(GApplication* application) {
  set_shown_marker(FALSE);
  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->window_channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line = my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  g_set_prgname(APPLICATION_ID);
  return MY_APPLICATION(g_object_new(my_application_get_type(), "application-id",
                                     APPLICATION_ID, "flags", G_APPLICATION_DEFAULT_FLAGS,
                                     nullptr));
}
