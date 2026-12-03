import 'i18n.dart';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'colors.dart';
import 'images.dart';
import 'posix.dart';

/// Pictures read by the custom module (colors from a wallpaper, the
/// preview's background): a regular file of at most [maxImageBytes], checked
/// by images.dart's [wallpaperBytesProblem] before anything is decoded (the
/// same walk a wallpaper passes before the desktop gets it), and the colors a
/// theme takes from it (theme_custom.palette_from_pixels).

const maxImageBytes = maxBackgroundBytes;

/// The kind of picture by its first bytes: png, jpeg, webp (what the checks let through); else null.
String? imageKind(Uint8List b) => switch (imageExtension(b)) {
  '.png' => 'png',
  '.jpg' => 'jpeg',
  '.webp' => 'webp',
  _ => null,
};

/// Why these image bytes must not be decoded, or null ([wallpaperBytesProblem]).
String? headerSizeProblem(Uint8List bytes) => wallpaperBytesProblem(bytes);

/// The bytes of a picture that is safe to decode, or throws [FormatException]
/// with the reason (missing, not a regular file, too large, bad picture).
Uint8List readCheckedImage(String path) {
  final bytes = Posix.instance.readRegular(path, maxImageBytes);
  if (bytes == null) throw FormatException(tr("cannot read the image (missing, not a file, or over 50 MiB)"));
  final problem = wallpaperBytesProblem(bytes);
  if (problem != null) throw FormatException(problem);
  return bytes;
}

/// Decodes checked bytes (the first frame only) as 8-bit RGBA; null when the
/// decoder fails. Call it on bytes [readCheckedImage] returned.
img.Image? decodeChecked(Uint8List bytes) {
  final img.Decoder decoder = switch (imageKind(bytes)) {
    'png' => img.PngDecoder(),
    'jpeg' => img.JpegDecoder(),
    'webp' => img.WebPDecoder(),
    _ => throw FormatException(tr("not a supported image")),
  };
  try {
    final image = decoder.decode(bytes, frame: 0);
    if (image == null || image.width < 1 || image.height < 1) return null;
    return image.convert(format: img.Format.uint8, numChannels: 4);
  } catch (_) {
    return null;
  }
}

// --- HLS (Python's colorsys) ------------------------------------------------------

(double, double, double) rgbToHls(double r, double g, double b) {
  final maxc = math.max(r, math.max(g, b)), minc = math.min(r, math.min(g, b));
  final l = (minc + maxc) / 2;
  if (minc == maxc) return (0, l, 0);
  final d = maxc - minc;
  final s = l <= 0.5 ? d / (maxc + minc) : d / (2 - maxc - minc);
  final rc = (maxc - r) / d, gc = (maxc - g) / d, bc = (maxc - b) / d;
  double h;
  if (r == maxc) {
    h = bc - gc;
  } else if (g == maxc) {
    h = 2 + rc - bc;
  } else {
    h = 4 + gc - rc;
  }
  return ((h / 6) % 1.0, l, s);
}

(double, double, double) hlsToRgb(double h, double l, double s) {
  if (s == 0) return (l, l, l);
  final m2 = l <= 0.5 ? l * (1 + s) : l + s - l * s;
  final m1 = 2 * l - m2;
  double v(double hue) {
    hue %= 1.0;
    if (hue < 1 / 6) return m1 + (m2 - m1) * hue * 6;
    if (hue < 0.5) return m2;
    if (hue < 2 / 3) return m1 + (m2 - m1) * (2 / 3 - hue) * 6;
    return m1;
  }

  return (v(h + 1 / 3), v(h), v(h - 1 / 3));
}

String _hex01(double r, double g, double b) =>
    hexOf((r * 255).round().clamp(0, 255), (g * 255).round().clamp(0, 255), (b * 255).round().clamp(0, 255));

/// A color from hue (0..1, wraps), lightness and saturation (clamped).
String fromHls(double h, double l, double s) {
  final (r, g, b) = hlsToRgb(h % 1.0, l.clamp(0.0, 1.0), s.clamp(0.0, 1.0));
  return _hex01(r, g, b);
}

(double, double, double) hlsOf(String hex) {
  final (r, g, b) = rgbOf(hex);
  return rgbToHls(r / 255, g / 255, b / 255);
}

// --- colors from a picture ------------------------------------------------------------

/// Where each terminal color sits on the color wheel (degrees) when the
/// picture offers nothing close to it.
const ansiHues = {
  'red': 355, 'orange': 25, 'yellow': 48, 'green': 120, 'cyan': 180, 'blue': 215, 'magenta': 295, 'brown': 25,
};

/// The picture scaled down to fit about [size]×[size], as RGB triples 0..1
/// (transparent pixels left out).
List<(double, double, double)> imagePixels(img.Image image, {int size = 64}) {
  final scale = math.min(1.0, size / math.max(image.width, image.height));
  final w = math.max(1, (image.width * scale).round()), h = math.max(1, (image.height * scale).round());
  final small = (w == image.width && h == image.height)
      ? image
      : img.copyResize(image, width: w, height: h, interpolation: img.Interpolation.average);
  final out = <(double, double, double)>[];
  for (final p in small) {
    if (p.a < 128) continue;
    out.add((p.r / 255, p.g / 255, p.b / 255));
  }
  return out;
}

double _meanHue(List<(double, double, double)> items) {
  var x = 0.0, y = 0.0;
  for (final (h, _, _) in items) {
    x += math.cos(h * 2 * math.pi);
    y += math.sin(h * 2 * math.pi);
  }
  return (math.atan2(y, x) / (2 * math.pi)) % 1.0;
}

/// Moves [color]'s lightness away from [bg] until it has at least
/// [minimum] contrast (or the end of the scale is reached).
String _readable(String color, String bg, double minimum) {
  if (contrast(color, bg) >= minimum) return color;
  final (h, l0, s) = hlsOf(color);
  final up = luminance(bg) < 0.5;
  var l = l0;
  var out = color;
  for (var i = 0; i < 50 && contrast(out, bg) < minimum; i++) {
    l = (l + (up ? 0.02 : -0.02)).clamp(0.0, 1.0);
    out = fromHls(h, l, s);
    if (l == 0.0 || l == 1.0) break;
  }
  return out;
}

/// The main colors of a theme that matches a picture: the background takes
/// the picture's main hue (very dark, or very light for bright pictures),
/// the accent its most vivid frequent color, and every terminal color the
/// picture's own shade of that hue where it has one, all at one lightness so
/// they stay readable on the background. Returns background, foreground,
/// accent, selection, muted and the eight palette colors (derive the rest).
Map<String, String> colorsFromPixels(List<(double, double, double)> pixels) {
  if (pixels.isEmpty) throw FormatException(tr("the image has no visible pixels"));
  final hls = [for (final (r, g, b) in pixels) rgbToHls(r, g, b)];
  final brightness = hls.fold(0.0, (a, p) => a + p.$2) / hls.length;
  final dark = brightness < 0.6;
  // Group colors into hue slices of 15°; greys go into their own group.
  final groups = <int, List<(double, double, double)>>{};
  for (final p in hls) {
    final (h, l, s) = p;
    final key = (s < 0.12 || l < 0.06 || l > 0.96) ? -1 : (h * 24).floor();
    groups.putIfAbsent(key, () => []).add(p);
  }
  final colored = {for (final e in groups.entries) if (e.key >= 0) e.key: e.value};
  final total = hls.length;
  double meanSat(List<(double, double, double)> items) => items.fold(0.0, (a, p) => a + p.$3) / items.length;

  // The main hue: the biggest colored group (none: a neutral grey).
  double mainHue = 0.6, mainSat = 0.0;
  if (colored.isNotEmpty) {
    final mainItems = colored.values.reduce((a, b) => b.length > a.length ? b : a);
    mainHue = _meanHue(mainItems);
    mainSat = math.min(0.35, meanSat(mainItems));
  }
  // The accent: vivid and not rare. Weighted by chroma (how colorful a
  // color really looks) and by its share of the picture.
  double vividness(List<(double, double, double)> items) {
    final chroma = items.fold(0.0, (a, p) => a + p.$3 * (1 - (2 * p.$2 - 1).abs())) / items.length;
    return chroma * math.sqrt(items.length / total);
  }

  List<(double, double, double)>? accentItems;
  for (final items in colored.values) {
    if (accentItems == null || vividness(items) > vividness(accentItems)) accentItems = items;
  }
  final accentHue = accentItems != null ? _meanHue(accentItems) : mainHue;
  final accentSat = accentItems != null ? meanSat(accentItems).clamp(0.55, 0.85) : 0.0;

  String bg, fg, accent;
  double lightness, saturation;
  if (dark) {
    bg = fromHls(mainHue, 0.11, mainSat * 0.6);
    fg = fromHls(mainHue, 0.88, math.min(0.15, mainSat));
    accent = fromHls(accentHue, 0.66, accentSat);
    lightness = 0.68;
    saturation = 0.62;
  } else {
    bg = fromHls(mainHue, 0.95, mainSat * 0.5);
    fg = fromHls(mainHue, 0.16, math.min(0.2, mainSat));
    accent = fromHls(accentHue, 0.42, accentSat);
    lightness = 0.42;
    saturation = 0.65;
  }
  fg = _readable(fg, bg, 7.0);
  accent = _readable(accent, bg, 3.0);
  final colors = <String, String>{
    'background': bg,
    'foreground': fg,
    'accent': accent,
    'selection': mixColor(bg, accent, 0.28),
    'muted': mixColor(fg, bg, 0.5),
  };
  final hues = {for (final e in colored.entries) e.key: _meanHue(e.value)};
  for (final MapEntry(key: key, value: deg) in ansiHues.entries) {
    var hue = deg / 360;
    // The picture's own version of this hue, if it has a fair amount of it.
    (double, int)? best;
    for (final e in colored.entries) {
      final h = hues[e.key]!;
      final distance = math.min((h - hue).abs(), 1 - (h - hue).abs()) * 360;
      if (distance <= 20 && e.value.length >= total * 0.01 && (best == null || e.value.length > best.$2)) {
        best = (h, e.value.length);
      }
    }
    if (best != null) hue = best.$1;
    colors[key] = key == 'brown'
        ? fromHls(hue, dark ? 0.35 : 0.3, 0.45)
        : _readable(fromHls(hue, lightness, saturation), bg, 3.0);
  }
  return colors;
}

Map<String, String> _colorsFromBytes(Uint8List bytes) {
  final image = decodeChecked(bytes);
  if (image == null) throw FormatException(tr("cannot read the image"));
  return colorsFromPixels(imagePixels(image));
}

/// The main colors for a picture file (decoded in a separate isolate).
/// Throws [FormatException] with a reason.
Future<Map<String, String>> colorsFromImageFile(String path) async {
  final bytes = readCheckedImage(path);
  return Isolate.run(() => _colorsFromBytes(bytes));
}
