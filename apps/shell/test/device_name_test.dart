import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_name.dart';

void main() {
  group('resolveTunebagRoot', () {
    test('uses HOME on Unix', () {
      expect(
        resolveTunebagRoot({'HOME': '/home/alice'}),
        '/home/alice${Platform.pathSeparator}.tunebag',
      );
    });

    test('uses USERPROFILE on Windows when HOME absent', () {
      expect(
        resolveTunebagRoot({'USERPROFILE': r'C:\Users\alice'}),
        'C:\\Users\\alice${Platform.pathSeparator}.tunebag',
      );
    });

    test('throws when no home directory in environment', () {
      expect(
        () => resolveTunebagRoot({}),
        throwsA(isA<StateError>()),
      );
    });
  });
}