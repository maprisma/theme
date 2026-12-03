import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:maprisma_theme_core/maprisma_theme_core.dart';
import 'package:maprisma_theme_core/src/extract.dart' show headerSizeProblem, readCheckedImage;
import 'package:maprisma_theme_core/src/images.dart';
import 'package:maprisma_theme_core/src/trash.dart';
import 'package:maprisma_theme_core/src/wallhaven.dart';
import 'package:maprisma_theme_core/src/wallpapers.dart';
import 'package:test/test.dart';

import 'support.dart';

List<int> _chunk(String type, List<int> data) => [
  ...[(data.length >> 24) & 255, (data.length >> 16) & 255, (data.length >> 8) & 255, data.length & 255],
  ...ascii.encode(type),
  ...data,
  0, 0, 0, 0, // CRC (not checked)
];

/// A PNG with [width]×[height] in its IHDR and the given extra chunks before IDAT.
Uint8List png({int width = 1, int height = 1, List<List<int>> extra = const []}) {
  int b(int v, int s) => (v >> s) & 255;
  final ihdr = [b(width, 24), b(width, 16), b(width, 8), b(width, 0), b(height, 24), b(height, 16), b(height, 8), b(height, 0), 8, 6, 0, 0, 0];
  return Uint8List.fromList([
    ...pngSignature,
    ..._chunk('IHDR', ihdr),
    for (final e in extra) ...e,
    ..._chunk('IDAT', [0x78, 0x9C, 0x63, 0, 1, 0, 0, 5, 0, 1]),
    ..._chunk('IEND', []),
  ]);
}

/// A minimal JPEG header with a SOF0 of [width]×[height].
Uint8List jpeg(int width, int height) => Uint8List.fromList([
  0xff, 0xd8, 0xff, 0xe0, 0, 16, ...ascii.encode('JFIF'), 0, 1, 1, 0, 0, 1, 0, 1, 0, 0,
  0xff, 0xc0, 0, 11, 8, height >> 8, height & 255, width >> 8, width & 255, 1, 1, 0x11, 0,
  0xff, 0xd9,
]);

/// zlib data that inflates to [size] bytes (zeros: a few KiB on disk).
List<int> _zlib(int size) => ZLibEncoder(level: 9).convert(Uint8List(size));

/// A JPEG the full walk reads to EOI: [segments] (whole segments, marker included) before SOF0,
/// then [scans] scans with a little entropy data each (a stuffed 0xFF00 and a restart marker).
Uint8List scanJpeg({int scans = 1, List<List<int>> segments = const [], List<int> after = const []}) => Uint8List.fromList([
  0xff, 0xd8, 0xff, 0xe0, 0, 16, ...ascii.encode('JFIF'), 0, 1, 1, 0, 0, 1, 0, 1, 0, 0,
  for (final seg in segments) ...seg,
  0xff, 0xc0, 0, 11, 8, 0, 16, 0, 16, 1, 1, 0x11, 0,
  for (var i = 0; i < scans; i++) ...[0xff, 0xda, 0, 8, 1, 1, 0, 0, 0x3f, 0, 0x12, 0xff, 0x00, 0x34, 0xff, 0xd0, 0x56],
  0xff, 0xd9,
  ...after,
]);

/// A JPEG APPn (or COM) segment with [size] bytes of payload (at most 65533).
List<int> _segment(int marker, int size) => [0xff, marker, (size + 2) >> 8, (size + 2) & 255, ...List.filled(size, 7)];

/// A still lossless WebP of 16×16 with [extra] chunks after the image.
Uint8List webp({List<List<int>> extra = const [], List<int> after = const []}) {
  List<int> chunk(String kind, List<int> data) =>
      [...ascii.encode(kind), data.length & 255, (data.length >> 8) & 255, (data.length >> 16) & 255, data.length >> 24, ...data, if (data.length.isOdd) 0];
  const bits = 15 | (15 << 14);
  final body = [...ascii.encode('WEBP'), ...chunk('VP8L', [0x2f, bits & 255, (bits >> 8) & 255, (bits >> 16) & 255, bits >> 24, 0, 0]), for (final e in extra) ...e];
  return Uint8List.fromList([...ascii.encode('RIFF'), body.length & 255, (body.length >> 8) & 255, (body.length >> 16) & 255, body.length >> 24, ...body, ...after]);
}

List<int> _webpChunk(String kind, int size) =>
    [...ascii.encode(kind), size & 255, (size >> 8) & 255, (size >> 16) & 255, size >> 24, ...List.filled(size + (size & 1), 3)];

/// support.dart's tinyPng with its IDAT length fixed (it says 13 for 10
/// bytes, which the strict chunk walk calls a damaged PNG).
final validPng = Uint8List.fromList(tinyPng)..[36] = 0x0A;

/// [TestEnv.addTheme] with valid PNG wallpapers.
String addTheme(TestEnv env, String slug, {bool system = false, List<String> wallpapers = const ['1.png']}) {
  final dir = env.addTheme(slug, system: system, wallpapers: wallpapers);
  for (final w in wallpapers) {
    File('$dir/backgrounds/$w').writeAsBytesSync(validPng);
  }
  return dir;
}

Future<Map<String, dynamic>> list(TestEnv env, String slug) => env.core.call('wallpapers.list', {'slug': slug});

List<String> names(Map<String, dynamic> listing, {bool? hidden}) => [
  for (final w in listing['wallpapers'] as List)
    if (hidden == null || w['hidden'] == hidden) w['name'] as String,
];

void main() {
  group('images', () {
    test('header sizes and limits', () {
      expect(wallpaperBytesProblem(validPng), isNull);
      expect(wallpaperBytesProblem(png(width: 20000, height: 10)), contains('too large'));
      expect(wallpaperBytesProblem(png(width: 10000, height: 10000)), contains('too large'));
      expect(wallpaperBytesProblem(scanJpeg()), isNull);
      expect(wallpaperBytesProblem(scanJpeg()..[27] = 17000 >> 8..[28] = 17000 & 255), contains('17000×16'));
      expect(wallpaperBytesProblem(Uint8List.fromList(ascii.encode('<svg></svg>'))), 'wallpapers must be JPEG, PNG or still WebP');
      expect(imageExtension(jpeg(1, 1)), '.jpg');
      expect(imageExtension(tinyPng), '.png');
      expect(imageExtension(ascii.encode('GIF89a......')), '.gif');
    });

    test('PNG metadata limits and stripping', () {
      final many = png(extra: [for (var i = 0; i < 40; i++) _chunk('tEXt', ascii.encode('k\x00v'))]);
      expect(pngMetadataProblem(many), 'PNG has too many text chunks');
      final big = png(extra: [_chunk('zTXt', [...ascii.encode('k'), 0, 0, ...ZLibEncoder(level: 9).convert(Uint8List(3 << 20))])]);
      expect(pngMetadataProblem(big), 'image has too much metadata');
      final stripped = stripPngMetadata(many);
      expect(pngMetadataProblem(stripped), isNull);
      expect(stripped.length, lessThan(many.length));
      expect(String.fromCharCodes(stripped).contains('tEXt'), isFalse);
    });

    group('wallpaper checks (what the desktop gets)', () {
      test('PNG: compressed metadata counts at its inflated size', () {
        final ztxt = png(extra: [_chunk('zTXt', [...ascii.encode('Comment'), 0, 0, ..._zlib(3 << 20)])]);
        expect(ztxt.length, lessThan(16 * 1024));
        expect(wallpaperBytesProblem(ztxt), 'image has too much metadata');
        final itxt = png(extra: [_chunk('iTXt', [...ascii.encode('XML'), 0, 1, 0, ...ascii.encode('en'), 0, 0, ..._zlib(3 << 20)])]);
        expect(itxt.length, lessThan(16 * 1024));
        expect(wallpaperBytesProblem(itxt), 'image has too much metadata');
        final iccp = png(extra: [_chunk('iCCP', [...ascii.encode('icc'), 0, 0, ..._zlib(3 << 20)])]);
        expect(wallpaperBytesProblem(iccp), 'image has too much metadata');
        // Many small ones add up.
        final many = png(extra: [for (var i = 0; i < 30; i++) _chunk('zTXt', [...ascii.encode('k'), 0, 0, ..._zlib(100 * 1024)])]);
        expect(wallpaperBytesProblem(many), 'image has too much metadata');
      });

      test('PNG: a camera colour profile and small text pass', () {
        final profile = List<int>.generate(600 * 1024, (i) => (i * 31 + i ~/ 7) & 255);
        final iccp = png(extra: [
          _chunk('iCCP', [...ascii.encode('Camera RGB'), 0, 0, ...ZLibEncoder().convert(profile)]),
          _chunk('zTXt', [...ascii.encode('Comment'), 0, 0, ...ZLibEncoder().convert(ascii.encode('hello'))]),
          _chunk('iTXt', [...ascii.encode('Title'), 0, 0, 0, 0, 0, ...ascii.encode('plain')]),
        ]);
        expect(wallpaperBytesProblem(iccp), isNull);
        expect(wallpaperBytesProblem(validPng), isNull);
      });

      test('PNG: broken or cut-off zlib, APNG, data after IEND', () {
        final z = ZLibEncoder().convert(ascii.encode('hello hello hello'));
        expect(wallpaperBytesProblem(png(extra: [_chunk('zTXt', [...ascii.encode('k'), 0, 0, ...z.sublist(0, z.length - 2)])])), 'damaged PNG');
        expect(wallpaperBytesProblem(png(extra: [_chunk('zTXt', [...ascii.encode('k'), 0, 0, ...z, 1, 2, 3, 4])])), 'damaged PNG');
        expect(wallpaperBytesProblem(png(extra: [_chunk('zTXt', [...ascii.encode('k'), 0, 0, ...List.filled(64, 9)])])), 'damaged PNG');
        expect(wallpaperBytesProblem(png(extra: [_chunk('acTL', [0, 0, 0, 2, 0, 0, 0, 0])])), 'animated PNG is not supported');
        expect(wallpaperBytesProblem(png(extra: [_chunk('fcTL', List.filled(26, 0))])), 'animated PNG is not supported');
        expect(wallpaperBytesProblem(Uint8List.fromList([...validPng, ...List.filled(3 << 20, 0)])), 'image has too much metadata');
        expect(wallpaperBytesProblem(Uint8List.fromList([...validPng, ...List.filled(1024, 0)])), isNull);
      });

      test('JPEG: APPn/COM segments and trailing bytes count; at most 64 scans', () {
        expect(wallpaperBytesProblem(scanJpeg()), isNull);
        expect(wallpaperBytesProblem(scanJpeg(segments: [for (var i = 0; i < 40; i++) _segment(0xe3, 65533)])), 'image has too much metadata');
        expect(wallpaperBytesProblem(scanJpeg(segments: [for (var i = 0; i < 40; i++) _segment(0xfe, 65533)])), 'image has too much metadata');
        expect(wallpaperBytesProblem(scanJpeg(segments: [for (var i = 0; i < 9; i++) _segment(0xe2, 65533)])), isNull); // ~600 KiB ICC
        expect(wallpaperBytesProblem(scanJpeg(after: List.filled(3 << 20, 0))), 'image has too much metadata');
        expect(wallpaperBytesProblem(scanJpeg(scans: 64)), isNull);
        expect(wallpaperBytesProblem(scanJpeg(scans: 65)), 'JPEG has too many scans');
        expect(wallpaperBytesProblem(jpeg(16, 16)), 'unreadable image'); // no image data at all
        // the header walk stops after a bounded run of 0xFF fill bytes (no size read at all)
        final sof = scanJpeg().sublist(20);
        final fill = Uint8List.fromList([0xff, 0xd8, ...List.filled(100002, 0xff), ...sof.sublist(1)]);
        expect(wallpaperBytesProblem(fill), unsupportedImage);
      });

      test('JPEG: only the markers of a still JPEG (0xFF00 can hide a huge frame)', () {
        // a 16500×100 SOF0 and EXIF inside 0xFF00 <len>: a decoder skips the two bytes and reads them
        final hidden = [..._segment(0xe1, 1000), 0xff, 0xc0, 0, 11, 8, 0, 100, 16500 >> 8, 16500 & 255, 1, 1, 0x11, 0];
        final good = scanJpeg();
        final sof = good.indexOf(0xc0) - 1;
        final sneaky = Uint8List.fromList([...good.sublist(0, sof), 0xff, 0x00, (hidden.length + 2) >> 8, (hidden.length + 2) & 255, ...hidden, ...good.sublist(sof)]);
        expect(wallpaperBytesProblem(sneaky), 'unreadable image');
        for (final m in [0x02, 0xbf, 0xc8, 0xdc, 0xde, 0xdf, 0xf0, 0xfd]) {
          expect(wallpaperBytesProblem(scanJpeg(segments: [_segment(m, 100)])), 'unreadable image', reason: m.toRadixString(16));
        }
        expect(wallpaperBytesProblem(scanJpeg(segments: [_segment(0xdb, 65), _segment(0xc4, 17), _segment(0xdd, 2)])), isNull);
      });

      test('WebP: one alpha chunk, after VP8X and before the frame', () {
        List<int> chunk(String kind, List<int> data) =>
            [...ascii.encode(kind), data.length & 255, (data.length >> 8) & 255, 0, 0, ...data, if (data.length.isOdd) 0];
        Uint8List riff(List<List<int>> chunks) {
          final body = [...ascii.encode('WEBP'), for (final c in chunks) ...c];
          return Uint8List.fromList([...ascii.encode('RIFF'), body.length & 255, (body.length >> 8) & 255, (body.length >> 16) & 255, 0, ...body]);
        }
        final vp8x = chunk('VP8X', [0x10, 0, 0, 0, 15, 0, 0, 15, 0, 0]);
        const bits = 15 | (15 << 14);
        final frame = chunk('VP8L', [0x2f, bits & 255, (bits >> 8) & 255, (bits >> 16) & 255, bits >> 24, 0, 0]);
        final alph = chunk('ALPH', List.filled(20, 0));
        expect(wallpaperBytesProblem(riff([vp8x, alph, frame])), isNull);
        expect(wallpaperBytesProblem(riff([vp8x, alph, alph, frame])), 'unreadable image');
        expect(wallpaperBytesProblem(riff([vp8x, frame, alph])), 'unreadable image');
        expect(wallpaperBytesProblem(riff([alph, frame])), 'unreadable image');
      });

      test('WebP: unknown chunks and data past the RIFF size count', () {
        expect(wallpaperBytesProblem(webp()), isNull);
        expect(wallpaperBytesProblem(webp(extra: [_webpChunk('EXIF', 1024)])), isNull);
        expect(wallpaperBytesProblem(webp(extra: [_webpChunk('ABCD', 3 << 20)])), 'image has too much metadata');
        expect(wallpaperBytesProblem(webp(extra: [_webpChunk('XMP ', 3 << 20)])), 'image has too much metadata');
        expect(wallpaperBytesProblem(webp(after: List.filled(3 << 20, 0))), 'image has too much metadata');
      });

      test('PNG: raw zlib size counts too; chunk sizes as the spec has them', () {
        // Empty stored blocks: megabytes on disk that inflate to nothing.
        final empty = [0x78, 0x01, for (var i = 0; i < 700000; i++) ...[0, 0, 0, 0xff, 0xff], 1, 0, 0, 0xff, 0xff, 0, 0, 0, 1];
        expect(wallpaperBytesProblem(png(extra: [_chunk('zTXt', [...ascii.encode('k'), 0, 0, ...empty])])), 'image has too much metadata');
        // Padding after the stream's end that repeats its checksum.
        final z = ZLibEncoder().convert(ascii.encode('hi'));
        final padded = [...z, ...List.filled(3 << 20, 0), ...z.sublist(z.length - 4)];
        expect(wallpaperBytesProblem(png(extra: [_chunk('iCCP', [...ascii.encode('icc'), 0, 0, ...padded])])), 'image has too much metadata');
        final small = [...z, ...List.filled(64, 0), ...z.sublist(z.length - 4)];
        expect(wallpaperBytesProblem(png(extra: [_chunk('zTXt', [...ascii.encode('k'), 0, 0, ...small])])), isNull);
        // Image chunks of impossible sizes.
        expect(wallpaperBytesProblem(png(extra: [_chunk('PLTE', List.filled(3 << 20, 0))])), 'damaged PNG');
        expect(wallpaperBytesProblem(png(extra: [_chunk('tRNS', List.filled(769, 0))])), 'damaged PNG');
        final iend = Uint8List.fromList([...validPng.sublist(0, validPng.length - 12), ..._chunk('IEND', List.filled(1024, 0))]);
        expect(wallpaperBytesProblem(iend), 'damaged PNG');
        final noIdat = Uint8List.fromList([...pngSignature, ...validPng.sublist(8, 33), ..._chunk('IEND', [])]);
        expect(wallpaperBytesProblem(noIdat), 'damaged PNG');
        expect(wallpaperBytesProblem(png(extra: [_chunk('IHDR', List.filled(13, 0))])), 'damaged PNG');
      });

      test('only JPEG, PNG and still WebP go to the desktop', () {
        final gif = Uint8List.fromList([...ascii.encode('GIF89a'), 1, 0, 1, 0, 0, 0, 0, 0x2c, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 0, 0x3b]);
        expect(wallpaperBytesProblem(gif), 'wallpapers must be JPEG, PNG or still WebP');
        final bmp = Uint8List.fromList([...ascii.encode('BM'), ...List.filled(12, 0), 40, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, ...List.filled(30, 0)]);
        expect(wallpaperBytesProblem(bmp), 'wallpapers must be JPEG, PNG or still WebP');
        List<int> vp8x(int flags, {int size = 10, int w = 16, int h = 16}) =>
            [...ascii.encode('VP8X'), size, 0, 0, 0, flags, 0, 0, 0, (w - 1) & 255, (w - 1) >> 8, 0, (h - 1) & 255, (h - 1) >> 8, 0, ...List.filled(size - 10, 0)];
        Uint8List withVp8x(List<int> head, {bool bitstream = true}) {
          final still = webp();
          final body = [...ascii.encode('WEBP'), ...head, if (bitstream) ...still.sublist(12)];
          return Uint8List.fromList([...ascii.encode('RIFF'), body.length & 255, (body.length >> 8) & 255, body.length >> 16, 0, ...body]);
        }

        expect(wallpaperBytesProblem(withVp8x(vp8x(0))), isNull);
        expect(wallpaperBytesProblem(withVp8x(vp8x(0x02))), 'animated WebP is not supported');
        expect(wallpaperBytesProblem(webp(extra: [_webpChunk('ANIM', 6)])), 'animated WebP is not supported');
        expect(wallpaperBytesProblem(webp(extra: [_webpChunk('ANMF', 64)])), 'animated WebP is not supported');
        expect(wallpaperBytesProblem(withVp8x(vp8x(0, size: 12))), 'unreadable image');
        expect(wallpaperBytesProblem(withVp8x(vp8x(0), bitstream: false)), 'unreadable image');
        expect(wallpaperBytesProblem(withVp8x(vp8x(0, w: 8000, h: 8000))), 'unreadable image'); // canvas ≠ bitstream
        // JPEG: one picture, one frame header.
        expect(wallpaperBytesProblem(scanJpeg(segments: [[0xff, 0xd8]])), isNotNull); // a second SOI
        final twoSof = Uint8List.fromList([...scanJpeg().sublist(0, scanJpeg().length - 2), 0xff, 0xc2, 0, 11, 8, 0x40, 0, 0x40, 0, 1, 1, 0x11, 0, 0xff, 0xd9]);
        expect(wallpaperBytesProblem(twoSof), 'unreadable image');
      });

      test('strict headers: SOF length, one PLTE/tRNS before IDAT, VP8 key frames', () {
        final shortSof = scanJpeg()..[23] = 6; // SOF0 length 6: no component count
        expect(wallpaperBytesProblem(shortSof), isNotNull);
        expect(wallpaperBytesProblem(png(extra: [_chunk('PLTE', List.filled(6, 0)), _chunk('PLTE', List.filled(6, 0))])), 'damaged PNG');
        final afterIdat = Uint8List.fromList([...validPng.sublist(0, validPng.length - 12), ..._chunk('tRNS', [0, 0]), ...validPng.sublist(validPng.length - 12)]);
        expect(wallpaperBytesProblem(afterIdat), 'damaged PNG');
        List<int> vp8(List<int> frame) => [...ascii.encode('VP8 '), frame.length, 0, 0, 0, ...frame];
        Uint8List lossy(List<int> chunk) =>
            Uint8List.fromList([...ascii.encode('RIFF'), (4 + chunk.length) & 255, (4 + chunk.length) >> 8, 0, 0, ...ascii.encode('WEBP'), ...chunk]);
        expect(wallpaperBytesProblem(lossy(vp8([0x10, 0, 0, 0x9d, 0x01, 0x2a, 16, 0, 16, 0]))), isNull);
        expect(wallpaperBytesProblem(lossy(vp8([0x11, 0, 0, 0x9d, 0x01, 0x2a, 16, 0, 16, 0]))), isNotNull); // not a key frame
        expect(wallpaperBytesProblem(lossy(vp8([0x10, 0, 0, 0x9d, 0x01, 0x2b, 16, 0, 16, 0]))), isNotNull); // no start code
      });

      test('pictures the app decodes itself pass the same walk', () {
        final dir = Directory.systemTemp.createTempSync('wp-extract-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final bomb = File('${dir.path}/b.png')..writeAsBytesSync(png(extra: [_chunk('zTXt', [...ascii.encode('k'), 0, 0, ..._zlib(3 << 20)])]));
        expect(() => readCheckedImage(bomb.path), throwsA(isA<FormatException>().having((e) => e.message, 'message', 'image has too much metadata')));
        final ok = File('${dir.path}/ok.png')..writeAsBytesSync(validPng);
        expect(readCheckedImage(ok.path), isNotEmpty);
        expect(headerSizeProblem(scanJpeg(scans: 65)), 'JPEG has too many scans');
      });

      test('files: regular, at most 50 MiB', () {
        final dir = Directory.systemTemp.createTempSync('wp-check-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final ok = File('${dir.path}/ok.jpg')..writeAsBytesSync(scanJpeg());
        expect(wallpaperProblem(ok.path), isNull);
        final big = File('${dir.path}/big.png')..writeAsBytesSync(validPng);
        big.openSync(mode: FileMode.append)
          ..truncateSync(maxBackgroundBytes + 1)
          ..closeSync();
        expect(wallpaperProblem(big.path), 'image too large (max 50 MiB)');
        expect(wallpaperProblem(dir.path), 'unreadable image');
        expect(wallpaperProblem('${dir.path}/missing.png'), 'unreadable image');
      });
    });

    test('HEIF: no meta box is refused before any decoder', () {
      expect(heifSizeProblem(Uint8List.fromList([0, 0, 0, 16, ...ascii.encode('ftypheic'), 0, 0, 0, 0])),
          'not a readable HEIC/HEIF photo');
    });

    test('HEIF: an iloc of empty extents is refused, not walked billions of times', () {
      List<int> be(int v, int n) => [for (var i = n - 1; i >= 0; i--) (v >> (8 * i)) & 255];
      List<int> box(String kind, List<int> body) => [...be(body.length + 8, 4), ...ascii.encode(kind), ...body];
      final ispe = box('ispe', [0, 0, 0, 0, ...be(64, 4), ...be(64, 4)]);
      final infe = box('infe', [2, 0, 0, 0, ...be(1, 2), 0, 0, ...ascii.encode('grid'), 0]);
      List<int> iloc(int sizes) => box('iloc', [
        1, 0, 0, 0, sizes, 0, ...be(65535, 2),
        for (var n = 0; n < 65535; n++) ...[...be(n + 1, 2), 0, 0, 0, 0, ...be(65535, 2)],
      ]);
      Uint8List heif(int sizes) => Uint8List.fromList([
        ...box('ftyp', ascii.encode('heic\x00\x00\x00\x00')),
        ...box('meta', [0, 0, 0, 0, ...box('iprp', box('ipco', ispe)), ...box('iinf', [0, 0, 0, 0, ...be(1, 2), ...infe]), ...iloc(sizes)]),
      ]);
      final watch = Stopwatch()..start();
      expect(heifSizeProblem(heif(0)), 'not a readable HEIC/HEIF photo'); // 0-byte offsets and lengths
      expect(heifSizeProblem(heif(0x33)), 'not a readable HEIC/HEIF photo'); // 3-byte fields: not in the spec
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('file lists: file URIs and absolute paths that exist, at most 10', () {
      final dir = Directory.systemTemp.createTempSync('wp-list-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final a = File('${dir.path}/a b.png')..writeAsBytesSync(validPng);
      final text = 'copy\nfile://${Uri.encodeFull(a.path)}\nhttps://example.com/x.png\n/nonexistent.png\n${a.path}\n';
      expect(parseFileList(text), [a.path, a.path]);
      expect(parseFileList(List.filled(20, a.path).join('\n')).length, 10);
    });

    test('sanitized names', () {
      expect(sanitizeName('../x/..'), 'image');
      expect(sanitizeName('a:b*c.png'), 'a_b_c.png');
      expect(sanitizeName('.hidden.png'), 'hidden.png');
    });
  });

  group('wallpapers', () {
    late TestEnv env;
    setUp(() => env = TestEnv.create());
    tearDown(() => env.dispose());

    test('add bytes: PNG metadata stripped, unique names, type from the bytes', () async {
      addTheme(env, 'nord', system: true);
      final withText = png(extra: [_chunk('tEXt', ascii.encode('Comment\x00hello'))]);
      final r = await env.core.call('wallpapers.add_bytes', {'slug': 'nord', 'data': base64Encode(withText), 'type': 'image/png'});
      expect(r['added'], ['dropped-image.png']);
      final stored = File(r['path'] as String).readAsBytesSync();
      expect(String.fromCharCodes(stored).contains('hello'), isFalse);
      final r2 = await env.core.call('wallpapers.add_bytes', {
        'slug': 'nord', 'data': base64Encode(scanJpeg()), 'type': 'application/octet-stream;name="cat.png"',
      });
      expect(r2['added'], ['cat.jpg']);
      final r3 = await env.core.call('wallpapers.add_bytes', {'slug': 'nord', 'data': base64Encode(withText)});
      expect(r3['added'], ['dropped-image-2.png']);
      expect(names(await list(env, 'nord')), containsAll(['1.png', 'dropped-image.png', 'cat.jpg']));
      expect(
        () => env.core.call('wallpapers.add_bytes', {'slug': 'nord', 'data': base64Encode(png(width: 30000))}),
        throwsA(isA<RouteError>().having((e) => e.code, 'code', 'bad_image')),
      );
      expect(
        () => env.core.call('wallpapers.add_bytes', {'slug': 'nord', 'data': base64Encode(utf8.encode('hello world, no image'))}),
        throwsA(isA<RouteError>()),
      );
    });

    test('add bytes from a private drop file in the runtime folder only', () async {
      addTheme(env, 'nord');
      Directory(env.paths.runtime).createSync(recursive: true);
      final drop = File('${env.paths.runtime}/drop-1')..writeAsBytesSync(validPng);
      final r = await env.core.call('wallpapers.add_bytes', {'slug': 'nord', 'file': drop.path, 'type': 'image/png'});
      expect(r['added'], ['dropped-image.png']);
      expect(drop.existsSync(), isFalse);
      final outside = File('${env.root.path}/drop-2')..writeAsBytesSync(validPng);
      expect(() => env.core.call('wallpapers.add_bytes', {'slug': 'nord', 'file': outside.path}), throwsA(isA<RouteError>()));
    });

    test('add files: size cap, non-images and metadata', () async {
      addTheme(env, 'nord');
      final src = Directory('${env.root.path}/pics')..createSync();
      File('${src.path}/ok.png').writeAsBytesSync(validPng);
      File('${src.path}/notes.txt').writeAsStringSync('x');
      final huge = File('${src.path}/huge.jpg')..writeAsBytesSync(jpeg(10, 10));
      final raf = huge.openSync(mode: FileMode.append)..truncateSync(51 * 1024 * 1024);
      raf.closeSync();
      File('${src.path}/meta.png').writeAsBytesSync(png(extra: [for (var i = 0; i < 40; i++) _chunk('tEXt', ascii.encode('k\x00v'))]));
      File('${src.path}/giant.png').writeAsBytesSync(png(width: 16385, height: 2));
      final r = await env.core.call('wallpapers.add_files', {
        'slug': 'nord',
        'paths': ['ok.png', 'notes.txt', 'huge.jpg', 'meta.png', 'giant.png'].map((n) => '${src.path}/$n').toList(),
      });
      expect(r['added'], ['ok.png', 'meta.png']);
      final errors = (r['errors'] as List).join('\n');
      expect(errors, contains('notes.txt: not an image'));
      expect(errors, contains('huge.jpg: image too large (max 50 MiB)'));
      expect(errors, contains('giant.png: image too large to show'));
      final meta = File('${env.paths.backgrounds}/nord/meta.png').readAsBytesSync();
      expect(pngMetadataProblem(meta), isNull);
    });

    test('a wallpaper that fails the checks never reaches the desktop', () async {
      final dir = addTheme(env, 'nord', wallpapers: ['a.png', 'b.png']);
      await env.core.call('themes.apply', {'slug': 'nord'});
      final bomb = '$dir/backgrounds/b.png';
      File(bomb).writeAsBytesSync(png(extra: [_chunk('zTXt', [...ascii.encode('k'), 0, 0, ..._zlib(3 << 20)])]));
      env.desktop.calls.clear();
      final current = env.desktop.wallpaper();
      await expectLater(
        env.core.call('themes.apply', {'slug': 'nord', 'wallpaper': bomb}),
        throwsA(isA<RouteError>().having((e) => e.code, 'code', 'bad_image').having((e) => e.message, 'message', 'image has too much metadata')),
      );
      await expectLater(
        env.core.call('wallpapers.set', {'slug': 'nord', 'path': bomb}),
        throwsA(isA<RouteError>().having((e) => e.code, 'code', 'bad_image')),
      );
      await expectLater(env.core.call('wallpapers.preview', {'path': bomb}), throwsA(isA<RouteError>()));
      expect(env.desktop.calls, isEmpty);
      expect(env.desktop.wallpaper(), current);
    });

    test('lists walk the whole picture as the desktop hand-off does (cached per file)', () async {
      final dir = addTheme(env, 'nord', wallpapers: ['a.png']);
      final scans = '$dir/backgrounds/b.jpg';
      File(scans).writeAsBytesSync(scanJpeg(scans: 65));
      final listed = {for (final w in (await list(env, 'nord'))['wallpapers'] as List) w['name']: w['problem']};
      expect(listed, {'a.png': null, 'b.jpg': 'JPEG has too many scans'});
      expect(flipWallpapers(env.core.ctx, env.core.ctx.theme('nord'), isCurrent: false), ['$dir/backgrounds/a.png']);
      File(scans).writeAsBytesSync(scanJpeg(scans: 3)); // changed: walked again
      expect(cachedWallpaperProblem(scans), isNull);
    });

    test('the CLI keeps the checks on disk, trusted only for the very same file', () async {
      final dir = addTheme(env, 'nord', wallpapers: ['a.png']);
      final bad = '$dir/backgrounds/b.jpg';
      File(bad).writeAsBytesSync(scanJpeg(scans: 65));
      forgetWallpaperChecks();
      expect(await runCli(['call', 'wallpapers.list', '{"slug": "nord"}'], service: env.core), 0);
      final folder = '${env.paths.cache}/checks';
      final file = File('$folder/wallpapers.json');
      expect(FileStat.statSync(folder).mode & 511, 448); // 0700
      expect(file.statSync().mode & 511, 384); // 0600
      final saved = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final stamp = saved['stamp'] as String;
      expect(stamp, startsWith(coreVersion));
      List<dynamic> row(Map<String, dynamic> data, String name) =>
          (data['checks'] as List).cast<List<dynamic>>().firstWhere((r) => (r[0] as String).endsWith('/$name'));
      expect(row(saved, 'a.png')[6], isNull);
      expect(row(saved, 'b.jpg')[6], 'JPEG has too many scans');
      final path = row(saved, 'b.jpg')[0] as String;

      // A new run reads the file: an entry for an unchanged file is taken as it is (here, a
      // forged "fine" shows it is not walked again) …
      void forge() {
        final data = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
        row(data, 'b.jpg')[6] = null;
        file.writeAsStringSync(jsonEncode(data));
      }

      forge();
      forgetWallpaperChecks();
      useWallpaperCheckFile(file.path, stamp: stamp);
      expect(cachedWallpaperProblem(path), isNull);
      // … but the same path holding a rewritten file is walked again.
      File(bad).writeAsBytesSync(scanJpeg(scans: 65));
      expect(cachedWallpaperProblem(path), 'JPEG has too many scans');
      saveWallpaperChecks();

      forge();
      for (final (label, setUp, useStamp) in [
        ('another version or language', () {}, 'other'),
        ('a corrupt file', () => file.writeAsStringSync('{"stamp": "$stamp", "checks": [["$path", 1'), stamp),
        ('a link', () {
          file.renameSync('$folder/elsewhere.json');
          Link(file.path).createSync('$folder/elsewhere.json');
        }, stamp),
      ]) {
        setUp();
        forgetWallpaperChecks();
        useWallpaperCheckFile(file.path, stamp: useStamp);
        expect(cachedWallpaperProblem(path), 'JPEG has too many scans', reason: label);
      }
      useWallpaperCheckFile(null);
    });

    test('a GIF in a theme folder is listed with the reason and left out of the flip', () async {
      final dir = addTheme(env, 'nord', wallpapers: ['a.png']);
      File('$dir/backgrounds/b.gif').writeAsBytesSync([...ascii.encode('GIF89a'), 1, 0, 1, 0, 0, 0, 0, 0x2c, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 0, 0x3b]);
      final listed = {for (final w in (await list(env, 'nord'))['wallpapers'] as List) w['name']: w['problem']};
      expect(listed, {'a.png': null, 'b.gif': 'wallpapers must be JPEG, PNG or still WebP'});
      expect(flipWallpapers(env.core.ctx, env.core.ctx.theme('nord'), isCurrent: false), ['$dir/backgrounds/a.png']);
    });

    test('hide and unhide: added files move to .hidden, shipped ones are listed; last visible refused', () async {
      addTheme(env, 'nord', system: true, wallpapers: ['a.png', 'b.png']);
      await env.core.call('wallpapers.add_bytes', {'slug': 'nord', 'data': base64Encode(validPng)});
      await env.core.call('wallpapers.hide', {'slug': 'nord', 'name': 'dropped-image.png', 'hidden': true});
      expect(File('${env.paths.backgrounds}/nord/.hidden/dropped-image.png').existsSync(), isTrue);
      await env.core.call('wallpapers.hide', {'slug': 'nord', 'name': 'a.png', 'hidden': true});
      expect(loadHiddenWallpapers(env.paths)['nord'], {'a.png'});
      expect(names(await list(env, 'nord'), hidden: false), ['b.png']);
      expect(
        () => env.core.call('wallpapers.hide', {'slug': 'nord', 'name': 'b.png', 'hidden': true}),
        throwsA(isA<RouteError>().having((e) => e.code, 'code', 'last_visible')),
      );
      await env.core.call('wallpapers.hide', {'slug': 'nord', 'name': 'dropped-image.png', 'hidden': false});
      await env.core.call('wallpapers.hide', {'slug': 'nord', 'name': 'a.png', 'hidden': false});
      expect(names(await list(env, 'nord'), hidden: false), ['a.png', 'b.png', 'dropped-image.png']);
      expect(File('${env.paths.backgrounds}/nord/dropped-image.png').existsSync(), isTrue);
    });

    test('hiding the wallpaper on the desktop moves to the next visible one', () async {
      addTheme(env, 'nord', wallpapers: ['a.png', 'b.png']);
      await env.core.call('themes.apply', {'slug': 'nord'});
      expect(Current(env.paths).wallpaper, endsWith('/a.png'));
      await env.core.call('wallpapers.hide', {'slug': 'nord', 'name': 'a.png', 'hidden': true});
      expect(env.desktop.wallpaper(), endsWith('/b.png'));
      expect(Current(env.paths).wallpaper, endsWith('/b.png'));
    });

    test('delete rules: added and custom yes, git and built-in no; undo from the trash', () async {
      addTheme(env, 'sys', system: true, wallpapers: ['s.png', 't.png']);
      addTheme(env, 'mine', wallpapers: ['m.png', 'n.png']);
      File('${env.paths.userThemes}/mine/theme-manager.json').writeAsStringSync('{}');
      addTheme(env, 'gitty', wallpapers: ['g.png', 'h.png']);
      Directory('${env.paths.userThemes}/gitty/.git').createSync();
      await env.core.call('wallpapers.add_bytes', {'slug': 'sys', 'data': base64Encode(validPng)});

      final listing = await list(env, 'sys');
      final byName = {for (final w in listing['wallpapers'] as List) w['name']: w};
      expect(byName['s.png']['deletable'], isFalse);
      expect(byName['dropped-image.png']['deletable'], isTrue);
      expect(
        () => env.core.call('wallpapers.delete', {'slug': 'sys', 'name': 's.png'}),
        throwsA(isA<RouteError>().having((e) => e.code, 'code', 'locked')),
      );
      expect(
        () => env.core.call('wallpapers.delete', {'slug': 'gitty', 'name': 'g.png'}),
        throwsA(isA<RouteError>().having((e) => e.message, 'message', lockGit)),
      );

      final r = await env.core.call('wallpapers.delete', {'slug': 'sys', 'name': 'dropped-image.png'});
      expect(r['receipt'], isA<String>());
      expect(names(await list(env, 'sys')), isNot(contains('dropped-image.png')));
      expect(File('${env.paths.trash}/files/dropped-image.png').existsSync(), isTrue);
      final info = File('${env.paths.trash}/info/dropped-image.png.trashinfo').readAsStringSync();
      expect(info, startsWith('[Trash Info]\nPath=${env.paths.backgrounds}/sys/dropped-image.png\nDeletionDate='));
      expect(File('${env.paths.trash}/info/dropped-image.png.trashinfo').statSync().mode & 511, 384);

      final m = await env.core.call('wallpapers.delete', {'slug': 'mine', 'name': 'm.png'});
      expect(File('${env.paths.userThemes}/mine/backgrounds/m.png').existsSync(), isFalse);

      await env.core.call('wallpapers.undo_delete', {'receipt': r['receipt']});
      await env.core.call('wallpapers.undo_delete', {'receipt': m['receipt']});
      expect(names(await list(env, 'sys')), contains('dropped-image.png'));
      expect(File('${env.paths.userThemes}/mine/backgrounds/m.png').existsSync(), isTrue);
      expect(File('${env.paths.trash}/info/dropped-image.png.trashinfo').existsSync(), isFalse);
      expect(
        () => env.core.call('wallpapers.undo_delete', {'receipt': r['receipt']}),
        throwsA(isA<RouteError>().having((e) => e.code, 'code', 'expired')),
      );
    });

    test('undo refuses when the place is taken again; trash names do not clash', () async {
      addTheme(env, 'nord', system: true);
      await env.core.call('wallpapers.add_bytes', {'slug': 'nord', 'data': base64Encode(validPng)});
      final r1 = await env.core.call('wallpapers.delete', {'slug': 'nord', 'name': 'dropped-image.png'});
      await env.core.call('wallpapers.add_bytes', {'slug': 'nord', 'data': base64Encode(validPng)});
      await env.core.call('wallpapers.delete', {'slug': 'nord', 'name': 'dropped-image.png'});
      expect(File('${env.paths.trash}/files/dropped-image.2.png').existsSync(), isTrue);
      await env.core.call('wallpapers.add_bytes', {'slug': 'nord', 'data': base64Encode(validPng)});
      expect(
        () => env.core.call('wallpapers.undo_delete', {'receipt': r1['receipt']}),
        throwsA(isA<RouteError>().having((e) => e.code, 'code', 'undo_failed')),
      );
    });

    test('theme delete to the trash and undo; the active and built-in themes are refused', () async {
      addTheme(env, 'keep');
      addTheme(env, 'gone');
      addTheme(env, 'builtin', system: true);
      await env.core.call('themes.apply', {'slug': 'keep'});
      expect(() => env.core.call('themes.delete', {'slug': 'keep'}),
          throwsA(isA<RouteError>().having((e) => e.code, 'code', 'current')));
      expect(() => env.core.call('themes.delete', {'slug': 'builtin'}),
          throwsA(isA<RouteError>().having((e) => e.code, 'code', 'locked')));
      final r = await env.core.call('themes.delete', {'slug': 'gone'});
      expect(Directory('${env.paths.userThemes}/gone').existsSync(), isFalse);
      expect(Directory('${env.paths.trash}/files/gone').existsSync(), isTrue);
      await env.core.call('themes.undo_delete', {'receipt': r['receipt']});
      expect(File('${env.paths.userThemes}/gone/colors.toml').existsSync(), isTrue);
    });

    test('preview leaves Current alone and preview_end restores it', () async {
      addTheme(env, 'nord', wallpapers: ['a.png', 'b.png']);
      await env.core.call('themes.apply', {'slug': 'nord'});
      final a = Current(env.paths).wallpaper!;
      final b = '${env.paths.userThemes}/nord/backgrounds/b.png';
      await env.core.call('wallpapers.preview', {'path': b});
      expect(env.desktop.wallpaper(), b);
      expect(Current(env.paths).wallpaper, a);
      expect(chosenWallpapers(env.core.ctx), isEmpty);
      await env.core.call('wallpapers.preview_end');
      expect(env.desktop.wallpaper(), a);
    });

    test('set: the current theme changes the desktop, another theme only remembers', () async {
      addTheme(env, 'nord', wallpapers: ['a.png', 'b.png']);
      addTheme(env, 'other', wallpapers: ['x.png', 'y.png']);
      await env.core.call('themes.apply', {'slug': 'nord'});
      final b = '${env.paths.userThemes}/nord/backgrounds/b.png';
      expect((await env.core.call('wallpapers.set', {'slug': 'nord', 'path': b}))['set'], isTrue);
      expect(env.desktop.wallpaper(), b);
      expect(chosenWallpapers(env.core.ctx)['nord'], 'b.png');
      final y = '${env.paths.userThemes}/other/backgrounds/y.png';
      final r = await env.core.call('wallpapers.set', {'slug': 'other', 'path': y});
      expect(r['set'], isFalse);
      expect(env.desktop.wallpaper(), b);
      expect(chosenWallpapers(env.core.ctx)['other'], 'y.png');
      expect(() => env.core.call('wallpapers.set', {'slug': 'nord', 'path': '/etc/passwd'}), throwsA(isA<RouteError>()));
    });
  });

  group('wallhaven', () {
    late TestEnv env;
    setUp(() => env = TestEnv.create());
    tearDown(() => env.dispose());

    Map<String, dynamic> result(String id, {String? path, String? url, String purity = 'sfw'}) => {
      'id': id,
      'url': url ?? 'https://wallhaven.cc/w/$id',
      'purity': purity,
      'resolution': '1920x1080',
      'file_size': 12345,
      'path': path ?? 'https://w.wallhaven.cc/full/${id.substring(0, 2)}/wallhaven-$id.jpg',
      'thumbs': {'lg': 'https://th.wallhaven.cc/lg/${id.substring(0, 2)}/$id.jpg'},
    };

    final fixture = jsonEncode({
      'data': [
        result('abc123'),
        result('zz9999', path: 'https://evil.example/full/zz/wallhaven-zz9999.jpg'),
        result('qq1111', url: 'https://wallhaven.cc/w/other1'),
        result('nsfw01', purity: 'nsfw'),
        'junk',
      ],
      'meta': {'current_page': 1, 'last_page': 7},
    });

    test('reply parsing keeps only exact shapes', () {
      final (results, last) = parseResults(fixture);
      expect(results.map((r) => r.id), ['abc123']);
      expect(results.first.fileName, 'wallhaven-abc123.jpg');
      expect(last, 7);
      expect(parseResults('not json').$1, isEmpty);
      expect(parseResults('not json').$2, 0);
      expect(parseResults('{"data": 5}').$1, isEmpty);
    });

    test('search URL encodes the query and keeps the fixed filters', () {
      final url = Uri.parse(searchUrl('blue  sky&purity=111\n', page: 2));
      expect(url.host, 'wallhaven.cc');
      expect(url.queryParameters['q'], 'blue sky&purity=111');
      expect(url.queryParameters['purity'], '100');
      expect(url.queryParameters['page'], '2');
    });

    test('add downloads into the theme, refuses non-images and repeats', () async {
      addTheme(env, 'nord');
      final asked = <String>[];
      final web = Wallhaven(env.core.ctx, fetch: (url, max, timeout) async {
        asked.add(url);
        if (url.startsWith('https://wallhaven.cc/api/')) return Uint8List.fromList(utf8.encode(fixture));
        if (url.contains('/full/')) return scanJpeg();
        return validPng;
      });
      final (results, _) = await web.search('mountains');
      final w = results.single;
      final path = await web.add('nord', w);
      expect(path, '${env.paths.backgrounds}/nord/wallhaven-abc123.jpg');
      expect(web.alreadyAdded('nord', w), isTrue);
      await expectLater(web.add('nord', w), throwsA(isA<RouteError>().having((e) => e.code, 'code', 'exists')));
      final thumb = await web.thumb(w);
      expect(thumb, '${env.paths.cache}/wallhaven/thumbs/abc123.jpg');
      expect(asked.every((u) => u.startsWith('https://')), isTrue);

      final bad = Wallhaven(env.core.ctx, fetch: (url, max, timeout) async => Uint8List.fromList(utf8.encode('<html>')));
      await expectLater(bad.add('nord', WebWallpaper.check({...result('def456')})!), throwsA(isA<RouteError>()));
    });

    test('the GUI can only hand back items in the exact shape', () async {
      addTheme(env, 'nord');
      expect(
        () => env.core.call('wallhaven.add', {'slug': 'nord', 'item': {...result('abc123'), 'path': 'https://w.wallhaven.cc/full/ab/../x.jpg'}}),
        throwsA(isA<RouteError>().having((e) => e.code, 'code', 'bad_params')),
      );
      expect(() => env.core.call('wallhaven.open', {'page': 'https://evil.example/'}), throwsA(isA<RouteError>()));
    });
  });
}
