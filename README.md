# Maprisma Theme

A theme manager for the **COSMIC**, **KDE Plasma** and **Hyprland** (with Maprisma Shell) desktops on Linux: every theme in one place, your own
themes made in a few clicks, wallpapers, fonts and blur per theme, workspace presets, and an optional AI
helper that suggests themes. It is the desktop app version of the
[Theme Manager](https://plugins.omarchy.org/plugin.html?id=ubruckhaus.theme-manager) plugin for Omarchy,
and uses the same theme format (Omarchy's `colors.toml`), so themes move freely between them.

## Features

- **All themes in one list**: apply, favorite, hide or delete (with Undo), type to filter, keyboard first.
  The desktop, its terminal and the usual apps (editors, btop, …) follow the theme's colors.
- **Your own themes**: start from any theme or from a picture, pick colors (with a sample desktop that shows
  the result as you go), a font and blur, rename and edit them later.
- **Font & effects per theme**: a monospace font, an interface font and blur for any theme, also the ones you
  did not make. Applying the theme uses them; a theme without them gives you your own back.
- **Wallpapers**: per theme, added by drag and drop, paste or a Wallhaven search; one wallpaper per workspace,
  a slideshow, day and night themes. Large previews show navigation arrows immediately. Browsing to a different
  wallpaper on the current theme enables **Apply**, which changes just the wallpaper. Other themes keep
  **Apply theme**.
- **Imports**: themes from [omarchy.org](https://omarchy.org/themes), cosmic-themes.org and the KDE Store.
- **Presets**: workspace layouts and window limits, App Presets (apps that start on their workspace),
  and saved combinations of theme, wallpaper and workspaces.
- **Keyboard shortcuts** for themes and actions, a panel applet (COSMIC) or tray daemon (KDE, Hyprland).
- **Ask AI** (off by default): describe what you want and get up to three themes to look at, from Claude Code,
  Codex, pi or Hermes (also on your own model server), or another installed coding agent of Maprisma's helpers list that can
  answer a one-off question (Antigravity, Cursor, Copilot, Grok, Oh My Pi, OpenClaw …; one nobody has tried yet
  is marked "(untested)"). It runs only when you click Ask. Each helper runs in its own no-tools, read-only or
  plan mode (Claude Code without tools, pi and Oh My Pi with `--no-tools`, Antigravity in plan mode, Cursor in
  ask mode, Copilot with shell, file read and write, web and memory tools and its built-in MCP servers denied,
  Grok read-only); only Codex additionally runs in a
  bubblewrap jail that shows it none of your files. With **Search the web for wallpapers** on, a helper's web
  search and fetch (now Claude Code) may be used to find up to three pictures per suggestion. It gets only your words, the installed themes' names and colors, the names of up to 300 omarchy.org catalog themes and your
  font names. **Ask AI for wallpapers** (on the wallpaper search page) sends your words and that theme's name
  and colors; with **Search the web for wallpapers** on (Settings → Ask AI, on by default) a helper with web
  tools (now Claude Code, with only its web search and fetch tools) may search the web for pictures. Those are
  downloaded only from public `https` addresses (every address the name resolves to is checked, curl is pinned
  to it with no proxy, no redirects, at most 50 MiB) into a private cache. Switch the setting off to keep Ask AI
  without web tools.
  **pi or Hermes on your own model server** (a loopback provider such as llama.cpp's `llama-server` on port 8080
  or Ollama on 11434) is used only when that server is the user's and already running: Maprisma Theme starts
  nothing for an Ask, a server that is down is an error ("Ollama is not running"), and the question is sent once
  (no retry). Maprisma Theme never promises that a question stays on your computer: next to every Ask (the
  Ask AI page and the wallpaper search) it always shows where the question goes (the helper, and for a model
  server its address, e.g. "pi · qwen3 through the model server “ollama” at 127.0.0.1:11434") and that the
  helper may pass the question on to other services (for example a cloud model), which Maprisma Theme cannot
  check. Automatic uses the order of every Maprisma app (llama-server / LM Studio, then Ollama, AI agents last);
  all of Maprisma Theme's helpers are AI agents, so it is the helpers list's order. A helper chosen in Maprisma
  Settings that is not ready, or a shared AI settings file that cannot be read, is an error, never another
  helper. A model an Ask loaded is unloaded again on request (through the local ports only).
- **Wallpapers made on this computer** (only after you agree to the download): Z-Image Turbo through
  stable-diffusion.cpp (Vulkan). The setup downloads the latest `sd-cli` Linux Vulkan release zip from GitHub
  (`leejet/stable-diffusion.cpp`, checked against the SHA-256 digest GitHub lists, every entry checked before it
  is unpacked and made executable) and three model files from Hugging Face (about 11 GB, each checked against
  its size and the SHA-256 written in the app), into `~/.local/share/maprisma-theme/generator`. When Maprisma
  Playground already holds the same checked files, they are hardlinked or copied instead. Pictures are then made
  by running that `sd-cli` locally (no shell, the prompt one argument).
- **Information page**: the author's other plugins and apps, from the Omarchy Plugin Marketplace catalog
  (`raw.githubusercontent.com/omacom/omarchy-plugin-marketplace`, read at most once an hour, at most 40 MiB, only
  the author's entries kept in a private cache); offline, the cached or built-in list is shown.
- **Interface languages**: English, Deutsch, Français, Español, Italiano, Português, Nederlands and Polski.
  Follow the system or choose one in **Settings → General → Language**; changes take effect immediately.
- **Backup and restore** of all settings.
- **What it writes on Hyprland** (with Maprisma Shell): the colours to the shell's
  `~/.local/state/maprisma-shell/scheme.json`, Hyprland's `~/.config/hypr/scheme/current.lua` (then `hyprctl
  reload`) and GTK's `~/.config/gtk-3.0/` and `gtk-4.0/` `colors.css` (imported from `gtk.css`); open terminals
  you own (`/dev/pts/*`) get the colours as escape sequences; the wallpaper is the `wallpaper` key of
  `~/.config/maprisma-shell/shell.json`; fonts go to gsettings, GTK's `settings.ini` and foot's `foot.ini`; blur
  to `~/.config/hypr/hypr-theme.lua` (one `require` line added to `hypr-user.lua`); workspace presets to
  `~/.config/hypr/maprisma-workspaces.lua` and live through `hyprctl`; the shared window style flag to
  `~/.config/maprisma/windows.json`.
- **Pictures** (wallpapers handed to the desktop, and every wallpaper and preview the app shows) are JPEG, PNG
  or still WebP of at most 50 MiB, 16384 px per side and 64 megapixels, with at most 2 MiB of metadata
  (compressed PNG text and colour profiles counted unpacked, any bytes after the picture included); animated
  pictures and other formats are refused with the reason. The command line (`maprisma-theme-core list`
  and `call`, which Maprisma Settings runs per request) remembers each check in
  `~/.cache/maprisma-theme/checks/wallpapers.json` (private, at most 4096 pictures), only for the very same
  file (path, size, modification and change time, inode) and only from the same version.
- **Corners** (**Settings → General → Corners**): like the desktop's windows, slightly rounded (6 px),
  rounded (12 px) or square. The window, cards, dialogs and menus take the full radius; buttons, choice boxes,
  fields, tooltips and key caps at most 8 px; check boxes, slider tracks, progress bars, colour swatches and
  tags at most 4 px. Square squares everything and keeps the slider knob small.
- **F12 saves a screenshot** of the Maprisma Theme window (on by default, **Settings → Screenshots**), for
  telling what is wrong: the window draws itself into a PNG (no screenshot program, nothing uploaded), saved to
  `~/Pictures/MaprismaTheme` (your XDG pictures folder) or a folder you choose, never over an older picture.
  An optional note goes next to it as a `.txt` with the same name. Only a folder of yours that others cannot
  write to is used (made private, 0700, when it is new); pictures and notes are private files (0600). F12 with
  Ctrl, Shift, Alt or Super does nothing.

## Build and install

Needs Flutter (Linux desktop), Dart, Rust (cargo) and, for COSMIC, the COSMIC development libraries.

```bash
tools/install-local          # build everything and install it for this user (~/.local, no root)
tools/install-local --no-build
```

`FLUTTER` may point to Flutter's `bin` folder if `flutter` is not on `PATH`. The app starts from the app
launcher as **Maprisma Theme**; `maprisma-theme --toggle` shows or hides it.

Coming from Omarchy? `tools/import-omarchy <folder>` copies your Omarchy themes, wallpapers and Theme Manager
settings over once.

## Repository

| Folder | What |
| --- | --- |
| `flutter_app/` | The Flutter app (`com.maprisma.Theme`) |
| `packages/maprisma_theme_core/` | The Dart core: themes, wallpapers, imports, Ask AI, automation, desktop backends; a JSON protocol for the app and a CLI |
| `cosmic/` | Rust: the COSMIC helper (applies themes, talks to the compositor) and the panel applet |
| `themes/`, `templates/` | Omarchy's system themes (colors and app configs) and app templates |
| `packaging/`, `tools/` | Desktop entries, icon, install and import scripts |
| `translations/` | Original Omarchy catalogs and port additions; compile with `tools/gen-translations` |
| `docs/` | Design notes: `plan.md`, `multi-desktop.md`, `theme-looks.md`, `protocol.md`, … |

Tests: `dart test` in `packages/maprisma_theme_core`, `flutter test` in `flutter_app`, and
`python3 -m unittest discover -s tests` for translation coverage and generated catalogs.

## Bundled themes and artwork

`themes/` holds the colors and app configs of Omarchy's system themes (MIT, see `themes/LICENSE.omarchy`).
Their **wallpapers, preview and unlock pictures are not included**: the rights to that artwork belong to its
artists. The app draws each theme's preview from its colors; add wallpapers per theme in the app, or import
them from your Omarchy install with `tools/import-omarchy`.

## License

MIT, see `LICENSE`. Omarchy's theme files: MIT, see `themes/LICENSE.omarchy`.
