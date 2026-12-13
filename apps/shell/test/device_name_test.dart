import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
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

  group('preferBagName', () {
    test('returns null when empty', () {
      expect(preferBagName(const []), isNull);
    });

    test('returns sole bag', () {
      expect(
        preferBagName([
          (
            name: 'laptop',
            size: 100,
            modified: DateTime(2024),
          ),
        ]),
        'laptop',
      );
    });

    test('prefers newest among populated bags', () {
      expect(
        preferBagName([
          (
            name: 'testing',
            size: 10 * 1024 * 1024,
            modified: DateTime(2024, 1, 1),
          ),
          (
            name: 'laptop',
            size: 9 * 1024 * 1024,
            modified: DateTime(2026, 12, 6),
          ),
          (
            name: 'Tunebag',
            size: 4096,
            modified: DateTime(2026, 12, 7),
          ),
        ]),
        'laptop',
      );
    });
  });

  group('resolveDeviceName', () {
    late Directory tmpRoot;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      tmpRoot = Directory.systemTemp.createTempSync('tunebag-bags-');
    });

    tearDown(() {
      if (tmpRoot.existsSync()) {
        tmpRoot.deleteSync(recursive: true);
      }
    });

    void writeBag(String name, {required int size, DateTime? modified}) {
      final dir = Directory('${tmpRoot.path}/$name')..createSync();
      final file = File('${dir.path}/tunebag.sqlite')
        ..writeAsBytesSync(List<int>.filled(size, 1));
      if (modified != null) {
        file.setLastModifiedSync(modified);
      }
    }

    test('TUNEBAG_DEVICE_NAME wins over prefs and on-disk bags', () async {
      writeBag('laptop', size: 2 * 1024 * 1024);
      SharedPreferences.setMockInitialValues({
        kDeviceNamePreferenceKey: 'laptop',
      });
      final name = await resolveDeviceName(
        tunebagRoot: tmpRoot,
        environment: {'TUNEBAG_DEVICE_NAME': 'rust-shell'},
      );
      expect(name, 'rust-shell');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kDeviceNamePreferenceKey), 'laptop');
    });

    test('ignores blank TUNEBAG_DEVICE_NAME', () async {
      writeBag('laptop', size: 1000);
      final name = await resolveDeviceName(
        tunebagRoot: tmpRoot,
        environment: {'TUNEBAG_DEVICE_NAME': '  '},
      );
      expect(name, 'laptop');
    });

    test('defaults to Tunebag when no bags', () async {
      final name = await resolveDeviceName(tunebagRoot: tmpRoot);
      expect(name, kDefaultDeviceName);
    });

    test('picks sole existing bag', () async {
      writeBag('laptop', size: 1000);
      final name = await resolveDeviceName(tunebagRoot: tmpRoot);
      expect(name, 'laptop');
    });

    test('migrates empty Tunebag prefs to newest populated bag', () async {
      writeBag(
        'testing',
        size: 2 * 1024 * 1024,
        modified: DateTime(2024, 1, 1),
      );
      writeBag(
        'laptop',
        size: 2 * 1024 * 1024,
        modified: DateTime(2026, 12, 6),
      );
      writeBag('Tunebag', size: 4096, modified: DateTime(2026, 12, 7));
      SharedPreferences.setMockInitialValues({
        kDeviceNamePreferenceKey: 'Tunebag',
      });
      final name = await resolveDeviceName(tunebagRoot: tmpRoot);
      expect(name, 'laptop');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kDeviceNamePreferenceKey), 'laptop');
    });

    test('keeps stored populated preference', () async {
      writeBag('laptop', size: 2 * 1024 * 1024);
      writeBag('testing', size: 3 * 1024 * 1024);
      SharedPreferences.setMockInitialValues({
        kDeviceNamePreferenceKey: 'laptop',
      });
      final name = await resolveDeviceName(tunebagRoot: tmpRoot);
      expect(name, 'laptop');
    });

    test('sandbox layout skips HOME and defaults without scanning bags', () async {
      writeBag('laptop', size: 2 * 1024 * 1024);
      final name = await resolveDeviceName(
        environment: const {},
        scanHomeBags: false,
      );
      expect(name, kDefaultDeviceName);
    });
  });
}
