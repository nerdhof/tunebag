import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/playback/just_audio_decode_port.dart';

void main() {
  test('sniffs ftyp as m4a', () {
    final header = Uint8List.fromList([
      0x00, 0x00, 0x00, 0x20,
      ...'ftyp'.codeUnits,
      ...'M4A '.codeUnits,
    ]);
    expect(extensionForAudioHeader(header), '.m4a');
  });

  test('sniffs ID3 as mp3', () {
    final header = Uint8List.fromList([...'ID3'.codeUnits, 0, 0, 0]);
    expect(extensionForAudioHeader(header), '.mp3');
  });

  test('sniffs EBML as webm', () {
    final header = Uint8List.fromList([
      0x1a, 0x45, 0xdf, 0xa3,
      0x9f, 0x42, 0x86, 0x81,
    ]);
    expect(extensionForAudioHeader(header), '.webm');
  });
}
