import 'i18n.dart';
import 'posix.dart';
import 'store.dart' show writeAtomic;
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Image checks before anything is decoded (theme_core.py): the size an
/// image header declares, PNG metadata budgets, the HEIC/HEIF canvas, and
/// the type of image bytes by their magic. Only headers and block lengths
/// are read, never pixel data.

const maxImageSide = 16384;
const maxImagePixels = 64000000; // width × height × frames, ~256 MiB RGBA
const maxBackgroundBytes = 50 * 1024 * 1024; // one wallpaper, whatever its source

const pngMaxTextChunks = 32;
const pngMaxCompressedMetadata = 32 * 1024; // the one iCCP stripPngMetadata keeps, in file bytes
// Metadata a picture may carry (all but the image itself: EXIF, XMP, ICC, APPn and comment
// segments, text and unknown chunks, bytes after the end), zTXt/compressed iTXt/iCCP counted at
// their inflated size, the way a decoder sees them. A camera ICC profile (~600 KiB) fits.
const maxImageMetadata = 2 * 1024 * 1024;
const maxJpegScans = 64; // progressive JPEGs use about a dozen
const _maxImageWalk = 100000; // segments/chunks walked in one image
const _maxJpegStuffing = 4000000; // 0xFF bytes skipped inside a JPEG's image data
const pngMaxChunks = 1000000;
const pngKeepChunks = {'IHDR', 'PLTE', 'IDAT', 'IEND', 'tRNS', 'gAMA', 'cHRM', 'sRGB', 'iCCP', 'sBIT', 'bKGD', 'pHYs'};
const pngSignature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
const heifMaxMetaBytes = 4 * 1024 * 1024;

String get unsupportedImage => tr("not a supported image (JPG, PNG, WebP)");

/// A seekable byte source: bytes in memory.
abstract class _Source {
  int get pos;
  set pos(int value);
  int get length;
  Uint8List read(int n);
  void skip(int n) => pos = pos + n;
}

final class _BytesSource extends _Source {
  _BytesSource(this.data);
  final Uint8List data;
  int _pos = 0;
  @override
  int get pos => _pos;
  @override
  set pos(int value) => _pos = value < 0 ? 0 : value;
  @override
  int get length => data.length;
  @override
  Uint8List read(int n) {
    if (_pos >= data.length || n <= 0) return Uint8List(0);
    final end = (_pos + n).clamp(0, data.length);
    final out = Uint8List.sublistView(data, _pos, end);
    _pos = end;
    return out;
  }
}

int _be(List<int> b, int start, int count) {
  var v = 0;
  for (var i = 0; i < count; i++) {
    v = (v << 8) | b[start + i];
  }
  return v;
}

int _le(List<int> b, int start, int count) {
  var v = 0;
  for (var i = count - 1; i >= 0; i--) {
    v = (v << 8) | b[start + i];
  }
  return v;
}

int _le32s(List<int> b, int start) {
  final v = _le(b, start, 4);
  return v >= 0x80000000 ? v - 0x100000000 : v;
}

bool _startsWith(List<int> data, List<int> prefix, [int offset = 0]) {
  if (data.length < offset + prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (data[offset + i] != prefix[i]) return false;
  }
  return true;
}

bool _ascii(List<int> data, int offset, String text) => _startsWith(data, text.codeUnits, offset);

bool isPng(List<int> data) => _startsWith(data, pngSignature);

/// WebP, PNG or JPEG by magic bytes (what Wallhaven serves).
bool isImageData(List<int> data) =>
    (_ascii(data, 0, 'RIFF') && _ascii(data, 8, 'WEBP')) || isPng(data) || _startsWith(data, const [0xff, 0xd8, 0xff]);

/// The wallpaper file extension for image bytes by their magic, else null.
String? imageExtension(List<int> data) {
  if (_startsWith(data, const [0xff, 0xd8, 0xff])) return '.jpg';
  if (isPng(data)) return '.png';
  if (_ascii(data, 0, 'RIFF') && _ascii(data, 8, 'WEBP')) return '.webp';
  if (_ascii(data, 0, 'GIF87a') || _ascii(data, 0, 'GIF89a')) return '.gif';
  if (_ascii(data, 0, 'BM')) return '.bmp';
  return null;
}

const _mimeExts = {
  'image/png': '.png',
  'image/jpeg': '.jpg',
  'image/jpg': '.jpg',
  'image/webp': '.webp',
};

/// The file extension for a clipboard image type, or null (SVG and the like
/// are not wallpapers).
String? extensionForMime(String mime) => _mimeExts[mime.split(';').first.trim().toLowerCase()];

// --- header sizes --------------------------------------------------------------

(int, int, int)? _headerSize(_Source s) {
  final head = s.read(32);
  if (isPng(head)) {
    if (head.length < 24 || !_ascii(head, 12, 'IHDR')) return null;
    return (_be(head, 16, 4), _be(head, 20, 4), 1);
  }
  if (_startsWith(head, const [0xff, 0xd8, 0xff])) return _jpegSize(s);
  if (_ascii(head, 0, 'GIF87a') || _ascii(head, 0, 'GIF89a')) return head.length < 13 ? null : _gifSize(s, head);
  if (_ascii(head, 0, 'RIFF') && _ascii(head, 8, 'WEBP')) return _webpSize(s);
  if (_ascii(head, 0, 'BM') && head.length >= 26) {
    if (_le(head, 14, 4) == 12) return (_le(head, 18, 2), _le(head, 20, 2), 1); // OS/2 core header
    return (_le32s(head, 18).abs(), _le32s(head, 22).abs(), 1); // negative height = top-down rows
  }
  return null;
}

(int, int, int)? _jpegSize(_Source s) {
  s.pos = 2;
  var fill = 0; // 0xFF fill bytes before markers count against the walk too
  for (var i = 0; i < 10000; i++) {
    final byte = s.read(1);
    if (byte.isEmpty || byte[0] != 0xff) return null;
    var marker = s.read(1);
    while (marker.isNotEmpty && marker[0] == 0xff) {
      if (++fill > _maxImageWalk) return null;
      marker = s.read(1);
    }
    if (marker.isEmpty) return null;
    final code = marker[0];
    if (code == 0x01 || (code >= 0xD0 && code <= 0xD7)) continue;
    if (code == 0xD9 || code == 0xDA) return null;
    final lenBytes = s.read(2);
    if (lenBytes.length < 2) return null;
    final length = _be(lenBytes, 0, 2);
    if (length < 2) return null;
    if (code >= 0xC0 && code <= 0xCF && code != 0xC4 && code != 0xC8 && code != 0xCC) {
      if (length < 8) return null; // precision, height, width and the component count
      final data = s.read(5);
      if (data.length < 5) return null;
      return (_be(data, 3, 2), _be(data, 1, 2), 1);
    }
    s.skip(length - 2);
  }
  return null;
}

(int, int, int)? _gifSize(_Source s, Uint8List head) {
  var width = _le(head, 6, 2), height = _le(head, 8, 2);
  var pos = 13;
  if (head[10] & 0x80 != 0) pos += 3 << ((head[10] & 0x07) + 1);
  s.pos = pos;
  var frames = 0;
  bool skipSubBlocks() {
    while (true) {
      final size = s.read(1);
      if (size.isEmpty) return false;
      if (size[0] == 0) return true;
      s.skip(size[0]);
    }
  }

  var blocks = 0;
  for (; blocks < _maxImageWalk; blocks++) {
    final block = s.read(1);
    if (block.isEmpty) break;
    if (block[0] == 0x2c) {
      final desc = s.read(9);
      if (desc.length < 9) break;
      frames++;
      width = width > _le(desc, 0, 2) + _le(desc, 4, 2) ? width : _le(desc, 0, 2) + _le(desc, 4, 2);
      height = height > _le(desc, 2, 2) + _le(desc, 6, 2) ? height : _le(desc, 2, 2) + _le(desc, 6, 2);
      if (desc[8] & 0x80 != 0) s.skip(3 << ((desc[8] & 0x07) + 1));
      s.read(1); // LZW minimum code size
      if (!skipSubBlocks()) break;
      if (width * height * frames > maxImagePixels) break;
    } else if (block[0] == 0x21) {
      s.read(1);
      if (!skipSubBlocks()) break;
    } else {
      break;
    }
  }
  if (blocks >= _maxImageWalk) return null; // too many blocks to walk: not shown
  return frames > 0 ? (width, height, frames) : null;
}

(int, int, int)? _webpSize(_Source s) {
  s.pos = 12;
  (int, int)? size;
  var frames = 0;
  for (var i = 0; i < 100000; i++) {
    final header = s.read(8);
    if (header.length < 8) break;
    final kind = String.fromCharCodes(header.sublist(0, 4));
    final length = _le(header, 4, 4);
    final data = s.read(length < 10 ? length : 10);
    if (kind == 'VP8X' && data.length >= 10) {
      size = (1 + _le(data, 4, 3), 1 + _le(data, 7, 3));
    } else if (kind == 'VP8 ' && data.length >= 10 && size == null) {
      size = (_le(data, 6, 2) & 0x3FFF, _le(data, 8, 2) & 0x3FFF);
    } else if (kind == 'VP8L' && data.length >= 5 && size == null) {
      final bits = _le(data, 1, 4);
      size = (1 + (bits & 0x3FFF), 1 + ((bits >> 14) & 0x3FFF));
    } else if (kind == 'ANMF') {
      frames++;
      if (size != null && size.$1 * size.$2 * frames > maxImagePixels) break;
    }
    s.skip(length + (length & 1) - data.length);
    if (s.pos >= s.length) break;
  }
  return size == null ? null : (size.$1, size.$2, frames > 1 ? frames : 1);
}

// --- PNG metadata ----------------------------------------------------------------

/// Why a PNG's metadata chunks must not reach a decoder, or null: COSMIC's
/// and Flutter's decoders inflate text chunks before pixels, so repeated
/// compressed chunks are a memory bomb the pixel cap does not see.
String? pngMetadataProblem(List<int> data) {
  try {
    _pngMetadata(_BytesSource(Uint8List.fromList(data)), _Budget(maxImageMetadata));
    return null;
  } on _Refused catch (e) {
    return e.message;
  }
}

/// An image the checks refuse, with the reason shown.
final class _Refused implements Exception {
  const _Refused(this.message);
  final String message;
}

String get _damagedPng => tr("damaged PNG");
String get _unreadable => tr("unreadable image");

/// What is left of [maxImageMetadata] while one picture is walked.
final class _Budget {
  _Budget(this.left);
  int left;

  void take(int count) {
    left -= count;
    if (left < 0) throw _Refused(tr("image has too much metadata"));
  }
}

/// Counts inflated bytes against the budget (stops the decoder as soon as it runs over) and
/// keeps their Adler-32, which ends a complete zlib stream.
final class _InflatedSink implements Sink<List<int>> {
  _InflatedSink(this.budget);
  final _Budget budget;
  int _a = 1, _b = 0;
  int count = 0;

  int get adler => (_b << 16) | _a;

  @override
  void add(List<int> data) {
    count += data.length;
    budget.take(data.length);
    var a = _a, b = _b;
    for (var i = 0; i < data.length; i++) {
      a += data[i];
      if (a >= 65521) a -= 65521;
      b += a;
      if (b >= 65521) b -= 65521;
    }
    _a = a;
    _b = b;
  }

  @override
  void close() {}
}

/// Inflates [length] zlib bytes at the source's position; the larger of the raw and the inflated
/// size counts against the budget (so neither a bomb nor a long run of empty blocks or padding
/// after the stream's end gets past it). A broken or cut-off stream is refused: dart:io's decoder
/// doesn't tell a stream that stops early, so its last four bytes must be the Adler-32 of
/// everything it inflated to.
void _inflate(_Source s, int length, _Budget budget) {
  if (length > budget.left) budget.take(length);
  final sink = _InflatedSink(budget);
  final decoder = ZLibDecoder().startChunkedConversion(sink);
  final tail = <int>[];
  var left = length;
  var closed = false;
  try {
    while (left > 0) {
      final piece = s.read(left < 4096 ? left : 4096);
      if (piece.isEmpty) throw _Refused(_damagedPng);
      left -= piece.length;
      decoder.add(piece);
      tail.addAll(piece.length > 4 ? Uint8List.sublistView(piece, piece.length - 4) : piece);
      if (tail.length > 4) tail.removeRange(0, tail.length - 4);
    }
    closed = true;
    decoder.close();
  } on FormatException {
    throw _Refused(_damagedPng);
  } finally {
    if (!closed) {
      try {
        decoder.close(); // frees the native stream; the picture is refused already
      } on Object {
        // ignored
      }
    }
  }
  if (tail.length < 4 || _be(tail, 0, 4) != sink.adler) throw _Refused(_damagedPng);
  if (length > sink.count) budget.take(length - sink.count);
}

const _pngImageChunks = {'IHDR', 'PLTE', 'IDAT', 'IEND', 'tRNS'};
const _pngAnimationChunks = {'acTL', 'fcTL', 'fdAT'};

/// The largest PLTE and tRNS chunks (256 RGB entries).
const _pngMaxPalette = 768;

/// Walks every chunk to IEND: APNG and damaged chunk lists are refused (IHDR of 13 bytes first and
/// once, PLTE and tRNS of at most 768 bytes, at least one IDAT, an empty IEND); every chunk but
/// the image's own counts against [budget] (12 bytes of framing plus its body, zlib bodies at the
/// larger of their raw and inflated size), and so does anything after IEND.
void _pngMetadata(_Source s, _Budget budget) {
  s.pos = 8;
  var texts = 0, chunks = 0;
  var idat = false;
  final seen = <String>{};
  while (true) {
    chunks++;
    if (chunks > pngMaxChunks) throw _Refused(tr("PNG has too many chunks"));
    final head = s.read(8);
    if (head.length < 8) throw _Refused(_damagedPng);
    final length = _be(head, 0, 4);
    final kind = String.fromCharCodes(head, 4);
    if (length > 0x7FFFFFFF) throw _Refused(_damagedPng);
    final start = s.pos, end = start + length + 4;
    if (end > s.length) throw _Refused(_damagedPng);
    if (_pngAnimationChunks.contains(kind)) throw _Refused(tr("animated PNG is not supported"));
    final spec = switch (kind) {
      'IHDR' => chunks == 1 && length == 13,
      'PLTE' || 'tRNS' => length <= _pngMaxPalette && !idat && seen.add(kind), // once, before the image data
      'IEND' => length == 0 && idat,
      _ => chunks > 1,
    };
    if (!spec) throw _Refused(_damagedPng);
    if (kind == 'IDAT') idat = true;
    if (kind == 'tEXt' || kind == 'zTXt' || kind == 'iTXt') {
      texts++;
      if (texts > pngMaxTextChunks) throw _Refused(tr("PNG has too many text chunks"));
    }
    if (!_pngImageChunks.contains(kind)) _pngChunkMetadata(s, kind, start, length, budget);
    if (kind == 'IEND') {
      budget.take(s.length - end);
      return;
    }
    s.pos = end;
  }
}

/// One metadata chunk against the budget: zTXt and iCCP (keyword, NUL, method 0, zlib data) and
/// a compressed iTXt (keyword, NUL, flag 1, method 0, language, NUL, translated keyword, NUL,
/// zlib text) at their inflated size, any other chunk at its size.
void _pngChunkMetadata(_Source s, String kind, int start, int length, _Budget budget) {
  budget.take(12);
  int? zlibAt;
  if (kind == 'zTXt' || kind == 'iCCP') {
    final head = s.read(length < 81 ? length : 81);
    final nul = head.indexOf(0);
    if (nul < 1 || nul + 1 >= head.length || head[nul + 1] != 0) throw _Refused(_damagedPng);
    zlibAt = nul + 2;
  } else if (kind == 'iTXt') {
    final head = s.read(length < 65536 ? length : 65536);
    final nul = head.indexOf(0);
    if (nul >= 0 && nul + 1 < head.length && head[nul + 1] == 1) {
      if (nul + 2 >= head.length || head[nul + 2] != 0) throw _Refused(_damagedPng);
      final lang = head.indexOf(0, nul + 3);
      final translated = lang < 0 ? -1 : head.indexOf(0, lang + 1);
      if (translated < 0) throw _Refused(_damagedPng);
      zlibAt = translated + 1;
    }
  }
  if (zlibAt == null) {
    budget.take(length);
    return;
  }
  budget.take(zlibAt);
  s.pos = start + zlibAt;
  _inflate(s, length - zlibAt, budget);
}

/// The sized segments a still JPEG has: SOFn, DHT, DAC, SOS, DQT, DRI, APPn, COM. Any other marker
/// (0xFF00, reserved ones, DNL/DHP/EXP, JPGn) is refused: a decoder skips such bytes as extraneous
/// and would read markers hidden in what this walk took for one segment's body.
bool _jpegSegment(int m) =>
    (m >= 0xc0 && m <= 0xcf && m != 0xc8) || m == 0xda || m == 0xdb || m == 0xdd || (m >= 0xe0 && m <= 0xef) || m == 0xfe;

/// Walks a JPEG's segments to EOI, the scans' image data included (metadata may follow any scan
/// of a progressive JPEG): APPn and comment segments and anything after EOI count against
/// [budget]; more than [maxJpegScans] scans are refused.
void _jpegMetadata(Uint8List d, _Budget budget) {
  var pos = 2, steps = 0, scans = 0, frames = 0;
  while (true) {
    steps++;
    if (steps > _maxImageWalk || pos + 2 > d.length || d[pos] != 0xff) throw _Refused(_unreadable);
    final marker = d[pos + 1];
    if (marker == 0xff) {
      pos++; // fill byte
      continue;
    }
    if (marker == 0xd9) {
      if (scans == 0) throw _Refused(_unreadable);
      budget.take(d.length - pos - 2);
      return;
    }
    if (marker == 0xd8) throw _Refused(_unreadable); // a second picture inside
    if (marker == 0x01 || (marker >= 0xd0 && marker <= 0xd7)) {
      pos += 2;
      continue;
    }
    if (!_jpegSegment(marker)) throw _Refused(_unreadable);
    if (pos + 4 > d.length) throw _Refused(_unreadable);
    if (marker >= 0xc0 && marker <= 0xcf && marker != 0xc4 && marker != 0xc8 && marker != 0xcc) {
      frames++;
      if (frames > 1) throw _Refused(_unreadable); // one frame header, the one whose size was checked
      if (_be(d, pos + 2, 2) < 8) throw _Refused(_unreadable);
    }
    final length = _be(d, pos + 2, 2);
    final end = pos + 2 + length;
    if (length < 2 || end > d.length) throw _Refused(_unreadable);
    if ((marker >= 0xe0 && marker <= 0xef) || marker == 0xfe) budget.take(end - pos);
    pos = end;
    if (marker == 0xda) {
      scans++;
      if (scans > maxJpegScans) throw _Refused(tr("JPEG has too many scans"));
      pos = _entropyEnd(d, pos);
    }
  }
}

/// Where a scan's image data ends: the next 0xFF that starts a marker (0xFF00 is a stuffed byte,
/// 0xFFD0–D7 are restart markers inside the data).
int _entropyEnd(Uint8List d, int pos) {
  for (var i = 0; i < _maxJpegStuffing; i++) {
    final found = d.indexOf(0xff, pos);
    if (found < 0 || found + 1 >= d.length) throw _Refused(_unreadable);
    final follow = d[found + 1];
    if (follow == 0x00 || (follow >= 0xd0 && follow <= 0xd7)) {
      pos = found + 2;
      continue;
    }
    return found;
  }
  throw _Refused(_unreadable);
}

const _webpImageChunks = {'VP8X', 'VP8 ', 'VP8L', 'ALPH'};

/// Walks a still WebP's chunks to its RIFF size: ANIM/ANMF chunks and a VP8X with the animation
/// flag are refused; VP8X must be 10 bytes, and exactly one VP8/VP8L bitstream must declare a size
/// within the caps (the canvas's, when there is a VP8X). Every other chunk (EXIF, XMP, ICCP,
/// unknown ones) and anything after the RIFF size count against [budget].
void _webpMetadata(Uint8List d, _Budget budget) {
  if (d.length < 12) throw _Refused(_unreadable);
  final limit = 8 + _le(d, 4, 4);
  if (limit > d.length || limit < 20) throw _Refused(_unreadable);
  budget.take(d.length - limit);
  var pos = 12, steps = 0;
  (int, int)? canvas, frame;
  var alpha = false;
  while (pos < limit) {
    steps++;
    if (steps > _maxImageWalk || pos + 8 > limit) throw _Refused(_unreadable);
    final kind = String.fromCharCodes(d, pos, pos + 4);
    final size = _le(d, pos + 4, 4);
    final end = pos + 8 + size + (size & 1);
    if (end > limit) throw _Refused(_unreadable);
    final body = pos + 8;
    if (kind == 'ANIM' || kind == 'ANMF') throw _Refused(tr("animated WebP is not supported"));
    if (kind == 'VP8X') {
      if (size != 10 || canvas != null || pos != 12) throw _Refused(_unreadable);
      if (d[body] & 0x02 != 0) throw _Refused(tr("animated WebP is not supported"));
      canvas = (1 + _le(d, body + 4, 3), 1 + _le(d, body + 7, 3));
    } else if (kind == 'ALPH') {
      if (canvas == null || frame != null || alpha) throw _Refused(_unreadable); // once, after VP8X, before the frame
      alpha = true;
    } else if (kind == 'VP8 ' || kind == 'VP8L') {
      if (frame != null) throw _Refused(_unreadable);
      if (kind == 'VP8 ') {
        // a key frame: its start code before the size
        if (size < 10 || d[body] & 1 != 0 || d[body + 3] != 0x9d || d[body + 4] != 0x01 || d[body + 5] != 0x2a) {
          throw _Refused(_unreadable);
        }
        frame = (_le(d, body + 6, 2) & 0x3FFF, _le(d, body + 8, 2) & 0x3FFF);
      } else {
        if (size < 5 || d[body] != 0x2f) throw _Refused(_unreadable);
        final bits = _le(d, body + 1, 4);
        frame = (1 + (bits & 0x3FFF), 1 + ((bits >> 14) & 0x3FFF));
      }
      final (w, h) = frame;
      if (w == 0 || h == 0 || w > maxImageSide || h > maxImageSide || w * h > maxImagePixels) {
        throw _Refused(trf("image too large to show ({0}×{1})", [w, h]));
      }
    }
    if (!_webpImageChunks.contains(kind)) budget.take(end - pos);
    pos = end;
  }
  if (frame == null) throw _Refused(_unreadable);
  if (canvas != null && canvas != frame) throw _Refused(_unreadable);
}

/// JPEG, PNG and still WebP: the pictures the desktop is handed (by their first bytes).
bool _wallpaperType(List<int> head) =>
    isPng(head) || _startsWith(head, const [0xff, 0xd8, 0xff]) || (_ascii(head, 0, 'RIFF') && _ascii(head, 8, 'WEBP'));

String get _notWallpaperType => tr("wallpapers must be JPEG, PNG or still WebP");

/// The PNG with only pixel, palette and colour chunks ([pngKeepChunks], at
/// most one small iCCP); text, EXIF and unknown chunks and anything after
/// IEND are dropped. Pixels are copied byte for byte, never decoded.
/// Throws [FormatException] for a damaged chunk list.
Uint8List stripPngMetadata(Uint8List data) {
  if (!isPng(data)) throw FormatException(tr("not a PNG"));
  final out = BytesBuilder(copy: false)..add(pngSignature);
  var pos = 8, count = 0, haveIccp = false;
  while (true) {
    count++;
    if (count > pngMaxChunks || pos + 8 > data.length) throw FormatException(tr("damaged PNG"));
    final length = _be(data, pos, 4);
    final kind = String.fromCharCodes(data.sublist(pos + 4, pos + 8));
    final end = pos + 12 + length;
    if (length > 0x7FFFFFFF || end > data.length) throw FormatException(tr("damaged PNG"));
    var keep = pngKeepChunks.contains(kind);
    if (keep && kind == 'iCCP') {
      if (haveIccp || length > pngMaxCompressedMetadata) {
        keep = false;
      } else {
        haveIccp = true;
      }
    }
    if (keep) out.add(Uint8List.sublistView(data, pos, end));
    if (kind == 'IEND') break;
    pos = end;
  }
  return out.takeBytes();
}

// --- the checks ------------------------------------------------------------------

String? _sizeVerdict((int, int, int)? size, String? meta) {
  if (meta != null) return meta;
  if (size == null) return unsupportedImage;
  final (w, h, frames) = size;
  if (w == 0 || h == 0) return tr("image has no size");
  if (w > maxImageSide || h > maxImageSide || w * h * frames > maxImagePixels) {
    return frames > 1 ? 'image too large to show ($w×$h × $frames frames)' : trf("image too large to show ({0}×{1})", [w, h]);
  }
  return null;
}

/// The one image check (JPEG, PNG or still WebP only, walked to its end; the source is in memory).
String? _check(_BytesSource s) {
  if (!_wallpaperType(s.read(12))) return _notWallpaperType;
  s.pos = 0;
  final size = _headerSize(s);
  s.pos = 0;
  final head = s.read(12);
  String? meta;
  if (size != null) {
    final budget = _Budget(maxImageMetadata);
    try {
      if (isPng(head)) {
        _pngMetadata(s, budget);
      } else if (_startsWith(head, const [0xff, 0xd8, 0xff])) {
        _jpegMetadata(s.data, budget);
      } else {
        _webpMetadata(s.data, budget);
      }
    } on _Refused catch (e) {
      meta = e.message;
    }
  }
  return _sizeVerdict(size, meta);
}

String get _tooLarge => tr("image too large (max 50 MiB)");

/// Why the picture at [path] must not be shown or handed to the desktop, or null: the one rule
/// for every picture the app or the desktop decodes (wallpapers, theme previews, downloads).
/// The desktop gets the original file (not a cleaned copy), so: JPEG, PNG or still WebP only
/// (as the Omarchy plugin), at most [maxBackgroundBytes], the header's size within the caps, and
/// walked to its end (metadata within [maxImageMetadata], at most [maxJpegScans] scans, no
/// animation). Only a regular file is read, opened non-blocking and checked on the descriptor
/// (a FIFO swapped in is refused, never waited on). Every backend's setWallpaper runs it right
/// before the desktop call; lists use [cachedWallpaperProblem].
String? wallpaperProblem(String path) {
  try {
    final stat = FileStat.statSync(path);
    if (stat.type != FileSystemEntityType.file) return _unreadable;
    if (stat.size > maxBackgroundBytes) return _tooLarge;
  } on FileSystemException {
    return _unreadable;
  }
  final data = Posix.instance.readRegular(path, maxBackgroundBytes);
  if (data == null) return _unreadable; // gone, not a regular file now, or grown past the cap
  return wallpaperBytesProblem(data);
}

/// [wallpaperProblem] for the bytes of a picture.
String? wallpaperBytesProblem(Uint8List data) {
  if (data.length > maxBackgroundBytes) return _tooLarge;
  try {
    return _check(_BytesSource(data));
  } on RangeError {
    return _unreadable;
  }
}

/// What tells one file from another: size, modification and change time (ns), inode, device.
typedef _FileKey = (int, int, int, int, int);

/// [wallpaperProblem], remembered per file for the lists that are read again and again: each
/// picture is walked once while it stays the very same file (path and [_FileKey]; a rewrite
/// changes the change time even when the modification time is set back). At most [_maxChecks]
/// are remembered; then the oldest go. A process started again and again (the CLI's `list`, run
/// per call by Maprisma Settings) keeps them on disk: [useWallpaperCheckFile].
final _checks = <String, (_FileKey, String?)>{};
const _maxChecks = 8192;

String? cachedWallpaperProblem(String path) {
  final key = Posix.instance.fileKey(path);
  if (key == null) return _unreadable;
  final known = _checks[path];
  if (known != null && known.$1 == key) return known.$2;
  final problem = wallpaperProblem(path);
  _checks.remove(path);
  _checks[path] = (key, problem);
  while (_checks.length > _maxChecks) {
    _checks.remove(_checks.keys.first);
  }
  if (_checkFile != null) _checksChanged = true;
  return problem;
}

String? _checkFile;
String _checkStamp = '';
bool _checksChanged = false;

/// Entries [saveWallpaperChecks] keeps (the newest), paths longer than [_maxSavedPath] left out:
/// the file stays well below [_maxCheckFileBytes].
const _maxSavedChecks = 4096;
const _maxSavedPath = 1024;
const _maxCheckFileBytes = 8 * 1024 * 1024;

/// Keeps [cachedWallpaperProblem]'s results in [file] between runs: a 0600 file in a private
/// cache folder of this account's (the caller makes sure of the folder), read without following a
/// link. Entries made under another [stamp] (the core version, whose rules made them, and the
/// language of their reasons) are ignored, and so is a file that is unreadable, too large or not
/// such a list; each entry only counts for a file whose key is still the same. Null stops it.
void useWallpaperCheckFile(String? file, {String stamp = ''}) {
  _checkFile = file;
  _checkStamp = stamp;
  _checksChanged = false;
  if (file == null) return;
  final bytes = Posix.instance.readRegular(file, _maxCheckFileBytes, follow: false);
  if (bytes == null) return;
  final Object? saved;
  try {
    saved = jsonDecode(utf8.decode(bytes));
  } on FormatException {
    return;
  }
  if (saved is! Map || saved['stamp'] != stamp || saved['checks'] is! List) return;
  final entries = saved['checks'] as List;
  for (final e in entries.length > _maxSavedChecks ? entries.sublist(entries.length - _maxSavedChecks) : entries) {
    if (e is! List || e.length != 7) continue;
    final [path, size, modified, changed, inode, device, problem] = e;
    if (path is! String || size is! int || modified is! int || changed is! int || inode is! int || device is! int) continue;
    if (problem != null && problem is! String) continue;
    _checks.putIfAbsent(path, () => ((size, modified, changed, inode, device), problem as String?));
  }
  while (_checks.length > _maxChecks) {
    _checks.remove(_checks.keys.first);
  }
}

/// Writes the remembered checks to [useWallpaperCheckFile]'s file when they changed (atomically,
/// a new 0600 file renamed over it, never through a link). Throws [FileSystemException].
void saveWallpaperChecks() {
  final file = _checkFile;
  if (file == null || !_checksChanged) return;
  final rows = [
    for (final MapEntry(key: path, value: (key, problem)) in _checks.entries)
      if (path.length <= _maxSavedPath) [path, key.$1, key.$2, key.$3, key.$4, key.$5, problem],
  ];
  final keep = rows.length > _maxSavedChecks ? rows.sublist(rows.length - _maxSavedChecks) : rows;
  writeAtomic(file, utf8.encode(jsonEncode({'stamp': _checkStamp, 'checks': keep})));
  _checksChanged = false;
}

/// Forgets every remembered check (tests).
void forgetWallpaperChecks() => _checks.clear();

// --- HEIC / HEIF -----------------------------------------------------------------

Iterable<(String, int, int)> _bmffBoxes(Uint8List data, [int start = 0, int? end]) sync* {
  final stop = end ?? data.length;
  var pos = start;
  for (var i = 0; i < 10000; i++) {
    if (pos + 8 > stop) return;
    var size = _be(data, pos, 4);
    final kind = String.fromCharCodes(data.sublist(pos + 4, pos + 8));
    var header = 8;
    if (size == 1) {
      if (pos + 16 > stop) return;
      size = _be(data, pos + 8, 8);
      header = 16;
    } else if (size == 0) {
      size = stop - pos;
    }
    if (size < header || pos + size > stop) return;
    yield (kind, pos + header, pos + size);
    pos += size;
  }
}

Uint8List? _heifMeta(Uint8List file) {
  var pos = 0;
  for (var i = 0; i < 64; i++) {
    if (pos + 8 > file.length) return null;
    var size = _be(file, pos, 4);
    final kind = String.fromCharCodes(file.sublist(pos + 4, pos + 8));
    var offset = 8;
    if (size == 1) {
      if (pos + 16 > file.length) return null;
      size = _be(file, pos + 8, 8);
      offset = 16;
    }
    if (kind == 'meta') {
      if (!(offset < size && size <= heifMaxMetaBytes + offset)) return null;
      if (pos + size > file.length) return null;
      return Uint8List.sublistView(file, pos + offset, pos + size);
    }
    if (size < offset) return null;
    pos += size;
  }
  return null;
}

Map<int, String> _heifItemTypes(Uint8List meta, (int, int)? iinf) {
  final types = <int, String>{};
  if (iinf == null) return types;
  final (a, b) = iinf;
  final version = meta[a];
  final first = a + 4 + (version == 0 ? 2 : 4);
  for (final (kind, ea, eb) in _bmffBoxes(meta, first, b)) {
    if (kind != 'infe' || eb - ea < 4) continue;
    final v = meta[ea];
    if (v == 2 && eb - ea >= 12) {
      types[_be(meta, ea + 4, 2)] = String.fromCharCodes(meta.sublist(ea + 8, ea + 12));
    } else if (v == 3 && eb - ea >= 14) {
      types[_be(meta, ea + 4, 4)] = String.fromCharCodes(meta.sublist(ea + 10, ea + 14));
    }
  }
  return types;
}

Map<int, Uint8List?> _heifItemData(Uint8List file, Uint8List meta, Map<String, (int, int)> boxes, List<int> items) {
  final out = <int, Uint8List?>{for (final i in items) i: null};
  final iloc = boxes['iloc'];
  if (iloc == null) return out;
  final (a, b) = iloc;
  final version = meta[a];
  var pos = a + 4;
  final offsetSize = meta[pos] >> 4, lengthSize = meta[pos] & 15;
  final baseSize = meta[pos + 1] >> 4;
  final indexSize = (version == 1 || version == 2) ? meta[pos + 1] & 15 : 0;
  // ISO/IEC 14496-12: each field is 0, 4 or 8 bytes. Extents of 0-byte fields read nothing, so
  // the extents of all items together are capped (else 65535 × 65535 empty steps).
  for (final size in [offsetSize, lengthSize, baseSize, indexSize]) {
    if (size != 0 && size != 4 && size != 8) throw FormatException(tr("truncated iloc"));
  }
  var extentsLeft = _maxImageWalk;
  pos += 2;
  int take(int n) {
    if (pos + n > b) throw FormatException(tr("truncated iloc"));
    final v = n == 0 ? 0 : _be(meta, pos, n);
    pos += n;
    return v;
  }

  final count = take(version < 2 ? 2 : 4);
  final idat = boxes['idat'];
  for (var n = 0; n < count && n < 65535; n++) {
    final item = take(version < 2 ? 2 : 4);
    final method = (version == 1 || version == 2) ? take(2) & 15 : 0;
    take(2); // data reference index
    final base = take(baseSize);
    final extents = take(2);
    extentsLeft -= extents;
    if (extentsLeft < 0) throw FormatException(tr("truncated iloc"));
    int? first;
    for (var e = 0; e < extents; e++) {
      if (indexSize > 0) take(indexSize);
      final extentOffset = take(offsetSize);
      take(lengthSize);
      if (e == 0) first = base + extentOffset;
    }
    if (!out.containsKey(item) || first == null) continue;
    if (method == 1 && idat != null) {
      final start = idat.$1 + first;
      final end = start + 12 < idat.$2 ? start + 12 : idat.$2;
      out[item] = start < end ? Uint8List.sublistView(meta, start, end) : Uint8List(0);
    } else if (method == 0) {
      final end = first + 12 < file.length ? first + 12 : file.length;
      out[item] = first < end ? Uint8List.sublistView(file, first, end) : Uint8List(0);
    }
  }
  return out;
}

/// Why a HEIC/HEIF file (its bytes) must not be handed to the decoder, or
/// null. Reads only the 'meta' box: every image extent ('ispe') and the
/// canvas of every grid item; overlay images are refused.
String? heifSizeProblem(Uint8List file) {
  final sizes = <(int, int)>[];
  try {
    final meta = _heifMeta(file);
    if (meta == null || meta.length < 4) return tr("not a readable HEIC/HEIF photo");
    final boxes = <String, (int, int)>{};
    for (final (kind, a, b) in _bmffBoxes(meta, 4)) {
      boxes.putIfAbsent(kind, () => (a, b));
    }
    final iprp = boxes['iprp'];
    if (iprp != null) {
      for (final (kind, a, b) in _bmffBoxes(meta, iprp.$1, iprp.$2)) {
        if (kind != 'ipco') continue;
        for (final (prop, pa, pb) in _bmffBoxes(meta, a, b)) {
          if (prop == 'ispe' && pb - pa >= 12) sizes.add((_be(meta, pa + 4, 4), _be(meta, pa + 8, 4)));
        }
      }
    }
    if (sizes.isEmpty) return tr("HEIC/HEIF photo declares no image size");
    final types = _heifItemTypes(meta, boxes['iinf']);
    if (types.values.contains('iovl')) return tr("HEIC/HEIF overlay images are not supported");
    final grids = [for (final e in types.entries) if (e.value == 'grid') e.key];
    if (grids.isNotEmpty) {
      for (final data in _heifItemData(file, meta, boxes, grids).values) {
        if (data == null || data.length < 8) return tr("unreadable HEIC/HEIF grid");
        if (data[1] & 1 != 0) {
          if (data.length < 12) return tr("unreadable HEIC/HEIF grid");
          sizes.add((_be(data, 4, 4), _be(data, 8, 4)));
        } else {
          sizes.add((_be(data, 4, 2), _be(data, 6, 2)));
        }
      }
    }
  } on RangeError {
    return tr("not a readable HEIC/HEIF photo");
  } on FormatException {
    return tr("not a readable HEIC/HEIF photo");
  }
  for (final (w, h) in sizes) {
    if (w == 0 || h == 0) return tr("image has no size");
    if (w > maxImageSide || h > maxImageSide || w * h > maxImagePixels) return trf("image too large to convert ({0}×{1})", [w, h]);
  }
  return null;
}
