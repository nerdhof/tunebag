import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/playback/seekable_audio.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    clearSeekableMemoryCache();
    tmp = await Directory.systemTemp.createTemp('tunebag_seekable_');
  });

  tearDown(() async {
    clearSeekableMemoryCache();
    if (await tmp.exists()) {
      await tmp.delete(recursive: true);
    }
  });

  Uint8List box(String fourcc, List<int> payload) {
    final body = Uint8List.fromList(payload);
    final out = ByteData(8 + body.length);
    out.setUint32(0, 8 + body.length);
    for (var i = 0; i < 4; i++) {
      out.setUint8(4 + i, fourcc.codeUnitAt(i));
    }
    final bytes = out.buffer.asUint8List();
    bytes.setRange(8, 8 + body.length, body);
    return bytes;
  }

  test('isIsoBmffFtyp detects ftyp box', () {
    expect(isIsoBmffFtyp(box('ftyp', 'M4A '.codeUnits)), isTrue);
    expect(isIsoBmffFtyp(Uint8List.fromList('ID3\x03'.codeUnits)), isFalse);
    expect(isIsoBmffFtyp(Uint8List(4)), isFalse);
  });

  test('looksLikeMp4 is false for MP3 / ID3', () async {
    final path = '${tmp.path}/track.mp3';
    await File(path).writeAsBytes([
      0x49, 0x44, 0x33, 0x04, 0x00, 0x00, 0x00, 0x00,
      0x00, 0x00, 0xff, 0xfb, 0x90, 0x00,
    ]);
    expect(await looksLikeMp4(path), isFalse);
  });

  test('looksLikeMp4 is true for ftyp', () async {
    final path = '${tmp.path}/track.m4a';
    await File(path).writeAsBytes(box('ftyp', 'M4A '.codeUnits));
    expect(await looksLikeMp4(path), isTrue);
  });

  test('needsSeekableRemux is true for multi-sidx', () async {
    final path = '${tmp.path}/frag.m4a';
    final bytes = BytesBuilder()
      ..add(box('ftyp', 'iso5'.codeUnits))
      ..add(box('sidx', List.filled(12, 0)))
      ..add(box('moof', List.filled(4, 0)))
      ..add(box('sidx', List.filled(12, 1)))
      ..add(box('mdat', List.filled(8, 2)));
    await File(path).writeAsBytes(bytes.toBytes());
    expect(await needsSeekableRemux(path), isTrue);
  });

  test('needsSeekableRemux is false for progressive / single sidx', () async {
    final progressive = '${tmp.path}/prog.m4a';
    await File(progressive).writeAsBytes(
      (BytesBuilder()
            ..add(box('ftyp', 'M4A '.codeUnits))
            ..add(box('moov', List.filled(32, 0)))
            ..add(box('mdat', List.filled(16, 0)))
          )
          .toBytes(),
    );
    expect(await needsSeekableRemux(progressive), isFalse);

    final one = '${tmp.path}/one.m4a';
    await File(one).writeAsBytes(
      (BytesBuilder()
            ..add(box('ftyp', 'dash'.codeUnits))
            ..add(box('sidx', List.filled(8, 0)))
            ..add(box('moov', List.filled(8, 0)))
          )
          .toBytes(),
    );
    expect(await needsSeekableRemux(one), isFalse);
  });

  test('ensureSeekableAudio no-ops on progressive without ffmpeg', () async {
    final path = '${tmp.path}/ok.m4a';
    await File(path).writeAsBytes(
      (BytesBuilder()
            ..add(box('ftyp', 'M4A '.codeUnits))
            ..add(box('moov', List.filled(8, 0)))
          )
          .toBytes(),
    );
    final before = await File(path).readAsBytes();
    await ensureSeekableAudio(path);
    expect(await File(path).readAsBytes(), before);
    expect(await File(seekableSidecarPath(path)).exists(), isTrue);
  });

  test('ensureSeekableAudio skips non-MP4 without sidecar', () async {
    final path = '${tmp.path}/song.mp3';
    await File(path).writeAsBytes([0x49, 0x44, 0x33, 0x04, 0x00, 0x00]);
    await ensureSeekableAudio(path);
    expect(await File(seekableSidecarPath(path)).exists(), isFalse);
  });

  test('sidecar hit skips re-work; invalidate on size change', () async {
    final path = '${tmp.path}/cached.m4a';
    await File(path).writeAsBytes(
      (BytesBuilder()
            ..add(box('ftyp', 'M4A '.codeUnits))
            ..add(box('moov', List.filled(8, 0)))
          )
          .toBytes(),
    );
    await writeSeekableSidecar(path);
    expect(await seekableSidecarValid(path), isTrue);

    clearSeekableMemoryCache();
    var busyCalls = <bool>[];
    await ensureSeekableAudio(
      path,
      onRemuxBusy: busyCalls.add,
    );
    expect(busyCalls, isEmpty);

    // Grow file → sidecar stale.
    await File(path).writeAsBytes(
      (BytesBuilder()
            ..add(box('ftyp', 'M4A '.codeUnits))
            ..add(box('moov', List.filled(32, 0)))
          )
          .toBytes(),
    );
    expect(await seekableSidecarValid(path), isFalse);
  });

  test('onRemuxBusy is not called for progressive skip', () async {
    final path = '${tmp.path}/quiet.m4a';
    await File(path).writeAsBytes(
      (BytesBuilder()
            ..add(box('ftyp', 'M4A '.codeUnits))
            ..add(box('moov', List.filled(8, 0)))
          )
          .toBytes(),
    );
    final calls = <bool>[];
    await ensureSeekableAudio(path, onRemuxBusy: calls.add);
    expect(calls, isEmpty);
  });
}
