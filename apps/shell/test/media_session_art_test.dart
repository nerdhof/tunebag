import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tunebag_shell/playback/media_session_art.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('prepareMediaSessionArt downscales large covers to max edge', () async {
    final tmp = await Directory.systemTemp.createTemp('tunebag_art_');
    addTearDown(() => tmp.delete(recursive: true));

    final source = File(p.join(tmp.path, 'large.png'));
    await _writePng(source, width: 1200, height: 800);

    final outPath = await prepareMediaSessionArt(
      sourcePath: source.path,
      mediaId: 'mix-a',
      cacheDir: Directory(p.join(tmp.path, 'cache')),
    );
    expect(outPath, isNotNull);
    expect(outPath, isNot(source.path));

    final bytes = await File(outPath!).readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    expect(frame.image.width, lessThanOrEqualTo(kMediaSessionArtMaxEdge));
    expect(frame.image.height, lessThanOrEqualTo(kMediaSessionArtMaxEdge));
    expect(
      frame.image.width == kMediaSessionArtMaxEdge ||
          frame.image.height == kMediaSessionArtMaxEdge,
      isTrue,
    );
    frame.image.dispose();
  });

  test('prepareMediaSessionArt keeps already-small covers as-is', () async {
    final tmp = await Directory.systemTemp.createTemp('tunebag_art_small_');
    addTearDown(() => tmp.delete(recursive: true));

    final source = File(p.join(tmp.path, 'small.png'));
    await _writePng(source, width: 128, height: 128);

    final outPath = await prepareMediaSessionArt(
      sourcePath: source.path,
      mediaId: 'mix-b',
      cacheDir: Directory(p.join(tmp.path, 'cache')),
    );
    expect(outPath, source.path);
  });

  test('prepareMediaSessionArt returns null for missing file', () async {
    final outPath = await prepareMediaSessionArt(
      sourcePath: '/tmp/tunebag-missing-cover-xyz',
      mediaId: 'mix-missing',
    );
    expect(outPath, isNull);
  });
}

Future<void> _writePng(
  File file, {
  required int width,
  required int height,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF336699),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  await file.writeAsBytes(bytes!.buffer.asUint8List());
}
