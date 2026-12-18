import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';
import 'package:tunebag_shell/player/player_bar.dart';
import 'package:tunebag_shell/playlog/playlog_screen.dart';
import 'package:tunebag_shell/shared/platform_source_link.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub_scope.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('resolveSourcePageHref', () {
    test('prefers release url over artist url', () {
      expect(
        resolveSourcePageHref(
          url: 'https://soundcloud.com/a/track',
          artistUrl: 'https://soundcloud.com/a',
        ),
        (href: 'https://soundcloud.com/a/track', page: 'release'),
      );
    });

    test('falls back to artist url', () {
      expect(
        resolveSourcePageHref(url: '', artistUrl: 'https://bandcamp.com/x'),
        (href: 'https://bandcamp.com/x', page: 'artist'),
      );
    });

    test('null when neither url is set', () {
      expect(resolveSourcePageHref(url: null, artistUrl: '  '), isNull);
    });
  });

  group('PlatformSourceLink', () {
    testWidgets('opens release url on tap', (tester) async {
      Uri? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlatformSourceLink(
              platform: 'soundcloud',
              url: 'https://soundcloud.com/dj/mix',
              onOpen: (uri) async {
                opened = uri;
                return true;
              },
            ),
          ),
        ),
      );

      expect(
        find.byTooltip('Open release page on SoundCloud'),
        findsOneWidget,
      );
      await tester.tap(find.byType(InkWell));
      await tester.pump();
      expect(opened, Uri.parse('https://soundcloud.com/dj/mix'));
    });

    testWidgets('hides when no href', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: PlatformSourceLink(platform: 'youtube'),
          ),
        ),
      );
      expect(find.byType(InkWell), findsNothing);
    });
  });

  group('Player + Playlog surface wiring', () {
    late FakeDeviceCoreClient core;
    late ShellViewHub hub;
    late ShellPlaybackController playback;

    setUp(() {
      core = FakeDeviceCoreClient()
        ..intentSummaries = [
          const IntentSummary(id: 'i1', name: 'One'),
        ];
      hub = ShellViewHub(core: core);
      playback = ShellPlaybackController(
        core: core,
        decode: FakeDecodePort(),
        media: FakeMediaSessionPort(),
      );
    });

    tearDown(() async {
      await hub.dispose();
    });

    testWidgets('PlayerBar shows platform source link', (tester) async {
      core.snapshotHooks['player'] = () async => {
            'current_mix_id': 'mix-a',
            'intent_id': 'i1',
            'title': 'Title A',
            'artist': 'Artist',
            'platform': 'youtube',
            'url': 'https://youtu.be/abc',
            'playing': false,
            'position_seconds': 0,
            'duration_seconds': 60,
            'stars': null,
            'rejected': false,
            'tags': <String>[],
          };
      core.snapshotHooks['playlog'] = () async => {
            'intent_id': 'i1',
            'focused_intent_id': 'i1',
            'items': <Map<String, dynamic>>[],
          };

      await tester.runAsync(() async {
        await hub.attach();
        await settle();
      });
      await tester.pumpWidget(
        ShellViewHubScope(
          hub: hub,
          child: MaterialApp(
            home: Scaffold(
              body: PlayerBar(core: core, playback: playback, hub: hub),
            ),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();

      expect(find.byType(PlatformSourceLink), findsOneWidget);
      expect(
        find.byTooltip('Open release page on YouTube'),
        findsOneWidget,
      );
    });

    testWidgets('PlaylogScreen shows platform source link on rows',
        (tester) async {
      core.snapshotHooks['playlog'] = () async => {
            'intent_id': 'i1',
            'focused_intent_id': 'i1',
            'playing': false,
            'items': [
              {
                'id': 'mix-1',
                'offset': 1,
                'title': 'Track',
                'artist': 'DJ',
                'platform': 'bandcamp',
                'url': 'https://dj.bandcamp.com/track/x',
                'playable': true,
                'rejected': false,
                'soft_rejected': false,
                'cache_status': 'cached',
              },
            ],
          };

      await tester.runAsync(() async {
        await hub.attach();
        await settle();
      });
      await tester.pumpWidget(
        ShellViewHubScope(
          hub: hub,
          child: MaterialApp(
            home: Scaffold(
              body: PlaylogScreen(core: core, playback: playback, hub: hub),
            ),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(PlatformSourceLink), findsOneWidget);
      expect(
        find.byTooltip('Open release page on Bandcamp'),
        findsOneWidget,
      );
    });
  });
}
