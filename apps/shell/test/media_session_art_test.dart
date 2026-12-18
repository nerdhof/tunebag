import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tunebag_shell/playback/media_session_art.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('prepareMediaSessionArt centre-crops large covers to 320 square',
      () async {
    final tmp = await Directory.systemTemp.createTemp('tunebag_art_');
    addTearDown(() => tmp.delete(recursive: true));

    final source = File(p.join(tmp.path, 'large.png'));
    await _writePng(source, width: 1200, height: 800);

    final outPath = await prepareMediaSessionArt(
      sourcePath: source.path,
      artKey: 'mix-a',
      cacheDir: Directory(p.join(tmp.path, 'cache')),
    );
    expect(outPath, isNotNull);
    expect(outPath, isNot(source.path));
    expect(outPath, contains('_v2_320.png'));

    final bytes = await File(outPath!).readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    expect(frame.image.width, kMediaSessionArtEdge);
    expect(frame.image.height, kMediaSessionArtEdge);
    // Opaque corner (black backdrop or cover pixels — alpha fully set).
    final pixel = await frame.image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    expect(pixel, isNotNull);
    expect(pixel!.getUint8(3), 255);
    frame.image.dispose();
  });

  test('prepareMediaSessionArt re-encodes already-small covers to 320',
      () async {
    final tmp = await Directory.systemTemp.createTemp('tunebag_art_small_');
    addTearDown(() => tmp.delete(recursive: true));

    final source = File(p.join(tmp.path, 'small.png'));
    await _writePng(source, width: 128, height: 128);

    final outPath = await prepareMediaSessionArt(
      sourcePath: source.path,
      artKey: 'mix-b',
      cacheDir: Directory(p.join(tmp.path, 'cache')),
    );
    expect(outPath, isNot(source.path));
    final bytes = await File(outPath!).readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    expect(frame.image.width, kMediaSessionArtEdge);
    expect(frame.image.height, kMediaSessionArtEdge);
    frame.image.dispose();
  });

  test('prepareMediaSessionArt reuses cache when source mtime unchanged',
      () async {
    final tmp = await Directory.systemTemp.createTemp('tunebag_art_cache_');
    addTearDown(() => tmp.delete(recursive: true));
    final cache = Directory(p.join(tmp.path, 'cache'));

    final source = File(p.join(tmp.path, 'cover.png'));
    await _writePng(source, width: 400, height: 400);

    final first = await prepareMediaSessionArt(
      sourcePath: source.path,
      artKey: 'mix-c',
      cacheDir: cache,
    );
    final firstMtime = await File(first!).lastModified();

    await Future<void>.delayed(const Duration(milliseconds: 50));
    final second = await prepareMediaSessionArt(
      sourcePath: source.path,
      artKey: 'mix-c',
      cacheDir: cache,
    );
    expect(second, first);
    expect(await File(second!).lastModified(), firstMtime);
  });

  test('prepareMediaSessionArt regenerates when source is newer', () async {
    final tmp = await Directory.systemTemp.createTemp('tunebag_art_regen_');
    addTearDown(() => tmp.delete(recursive: true));
    final cache = Directory(p.join(tmp.path, 'cache'));

    final source = File(p.join(tmp.path, 'cover.png'));
    await _writePng(source, width: 400, height: 400, color: 0xFF336699);

    final first = await prepareMediaSessionArt(
      sourcePath: source.path,
      artKey: 'mix-d',
      cacheDir: cache,
    );
    final firstMtime = await File(first!).lastModified();

    await Future<void>.delayed(const Duration(milliseconds: 50));
    await _writePng(source, width: 400, height: 400, color: 0xFF993366);
    // Ensure source mtime is after the cache file.
    await source.setLastModified(DateTime.now().add(const Duration(seconds: 2)));

    final second = await prepareMediaSessionArt(
      sourcePath: source.path,
      artKey: 'mix-d',
      cacheDir: cache,
    );
    expect(second, first);
    expect(await File(second!).lastModified(), isNot(firstMtime));
  });

  test('prepareMediaSessionArt returns null for missing file', () async {
    final outPath = await prepareMediaSessionArt(
      sourcePath: '/tmp/tunebag-missing-cover-xyz',
      artKey: 'mix-missing',
    );
    expect(outPath, isNull);
  });

  test('mediaSessionPlaceholderArt is opaque 320 square', () async {
    final tmp = await Directory.systemTemp.createTemp('tunebag_art_ph_');
    addTearDown(() => tmp.delete(recursive: true));

    final path = await mediaSessionPlaceholderArt(
      cacheDir: Directory(p.join(tmp.path, 'cache')),
    );
    final bytes = await File(path).readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    expect(frame.image.width, kMediaSessionArtEdge);
    expect(frame.image.height, kMediaSessionArtEdge);
    final pixel = await frame.image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    expect(pixel!.getUint8(3), 255);
    frame.image.dispose();
  });
}

Future<void> _writePng(
  File file, {
  required int width,
  required int height,
  int color = 0xFF336699,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = ui.Color(color),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  await file.writeAsBytes(bytes!.buffer.asUint8List());
}
