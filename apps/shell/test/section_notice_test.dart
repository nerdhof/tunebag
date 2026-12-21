import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/device_core_channel.dart';
import 'package:tunebag_shell/device_core/section_notice.dart';

void main() {
  channelTests();

  test('parses the host JSON push into a section id', () {
    expect(parseSectionNotice('{"section": "mixes"}'), 'mixes');
  });

  test('accepts an already-decoded map', () {
    expect(parseSectionNotice({'section': 'cache'}), 'cache');
  });

  test('rejects payloads without a section id', () {
    expect(() => parseSectionNotice('{"mixes": []}'), throwsFormatException);
    expect(() => parseSectionNotice('[]'), throwsFormatException);
    expect(() => parseSectionNotice(null), throwsFormatException);
    expect(() => parseSectionNotice('{"section": ""}'), throwsFormatException);
  });

  test('the push section set matches the ViewNoticeBus section ids', () {
    expect(deviceCoreSectionIds, {
      'mixes',
      'playlog',
      'intents',
      'peers',
      'cache',
      'activity',
      'pairing_session',
      'player',
    });
  });
}

void channelTests() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(debugResetDeviceCoreSectionNotices);
  tearDown(debugResetDeviceCoreSectionNotices);

  test('channel client maps EventChannel pushes to section ids', () async {
    const channel = EventChannel('dev.tunebag/device_core/notices');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
      channel,
      MockStreamHandler.inline(
        onListen: (arguments, events) {
          events.success('{"section": "mixes"}');
          events.success('{"section": "cache"}');
        },
      ),
    );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(channel, null),
    );

    final ids =
        await const DeviceCoreChannelClient().sectionNotices().take(2).toList();

    expect(ids, ['mixes', 'cache']);
  });

  test('channel client surfaces a malformed push as a stream error',
      () async {
    const channel = EventChannel('dev.tunebag/device_core/notices');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
      channel,
      MockStreamHandler.inline(
        onListen: (arguments, events) {
          events.success('{"mixes": []}');
        },
      ),
    );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(channel, null),
    );

    await expectLater(
      const DeviceCoreChannelClient().sectionNotices(),
      emitsError(isA<FormatException>()),
    );
  });

  test('concurrent sectionNotices listeners share one platform subscribe',
      () async {
    const channel = EventChannel('dev.tunebag/device_core/notices');
    var listens = 0;
    var cancels = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
      channel,
      MockStreamHandler.inline(
        onListen: (arguments, events) {
          listens++;
          events.success('{"section": "mixes"}');
        },
        onCancel: (arguments) {
          cancels++;
        },
      ),
    );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(channel, null),
    );

    const client = DeviceCoreChannelClient();
    final first = <String>[];
    final second = <String>[];
    final bothSaw = Completer<void>();
    void note(String id, List<String> into) {
      into.add(id);
      if (first.isNotEmpty && second.isNotEmpty && !bothSaw.isCompleted) {
        bothSaw.complete();
      }
    }

    final a = client.sectionNotices().listen((id) => note(id, first));
    final b = client.sectionNotices().listen((id) => note(id, second));
    await bothSaw.future;

    expect(listens, 1);
    expect(first, ['mixes']);
    expect(second, ['mixes']);

    await a.cancel();
    expect(cancels, 0);

    await b.cancel();
    expect(cancels, 1);
  });
}
