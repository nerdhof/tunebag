import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/playback/seekable_audio.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('tunebag_seekable_');
  });

  tearDown(() async {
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
  });
}
