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

  test('sniffs MPEG frame after leading zero padding as mp3', () {
    // hearthis-style blob: kilobytes of zeros, then FF FB MPEG-1 Layer III.
    final header = Uint8List(1048);
    header[1044] = 0xff;
    header[1045] = 0xfb;
    header[1046] = 0xe0;
    header[1047] = 0x60;
    expect(extensionForAudioHeader(header), '.mp3');
  });

  test('unknown prefix still defaults to m4a', () {
    final header = Uint8List.fromList([0x00, 0x01, 0x02, 0x03, 0x04, 0x05]);
    expect(extensionForAudioHeader(header), '.m4a');
  });
}
