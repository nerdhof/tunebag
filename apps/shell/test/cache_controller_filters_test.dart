import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/cache/cache_controller.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('CacheController list filters', () {
    late FakeDeviceCoreClient core;
    late ShellViewHub hub;
    late CacheController controller;

    Future<void> boot() async {
      core = FakeDeviceCoreClient();
      core.snapshotHooks['cache'] = () async => {
            'groups': [
              {
                'id': 'i1',
                'name': 'Warm',
                'mixes': [
                  {
                    'id': 'm1',
                    'title': 'Deep Forest',
                    'artist': 'DJ X',
                    'status': 'cached',
                    'platform': 'youtube',
                  },
                  {
                    'id': 'm2',
                    'title': 'Pending Mix',
                    'artist': 'DJ Y',
                    'status': 'pending',
                    'platform': 'bandcamp',
                  },
                  {
                    'id': 'm3',
                    'title': 'Fail Track',
                    'artist': 'DJ Z',
                    'status': 'failed',
                    'platform': 'youtube',
                  },
                  {
                    'id': 'm4',
                    'title': 'Soft Rejected',
                    'artist': 'DJ R',
                    'status': 'cached',
                    'platform': 'youtube',
                    'rejected': true,
                  },
                ],
              },
            ],
            'cache_summary': {'count': 1},
            'fill_in_progress': false,
            'downloads': <Object>[],
          };
      hub = ShellViewHub(core: core);
      controller = CacheController(core: core, hub: hub);
      addTearDown(() async {
        controller.dispose();
        await hub.dispose();
      });
      await hub.attach();
      await hub.requestRefresh(ShellSection.cache, ApplyStrength.hard);
      await settle();
    }

    test('name / status / platform filters drop empty groups', () async {
      await boot();

      controller.nameFilter = 'forest';
      expect(
        controller.visibleGroups.single['mixes'] as List,
        hasLength(1),
      );
      expect(
        (controller.visibleGroups.single['mixes'] as List).single['id'],
        'm1',
      );

      controller.nameFilter = '';
      controller.filterStatuses = ['pending', 'failed'];
      expect(
        (controller.visibleGroups.single['mixes'] as List)
            .map((m) => (m as Map)['id']),
        ['m2', 'm3'],
      );

      controller.filterStatuses = [];
      controller.filterPlatforms = ['youtube'];
      expect(
        (controller.visibleGroups.single['mixes'] as List)
            .map((m) => (m as Map)['id']),
        ['m1', 'm3'],
      );

      controller.nameFilter = 'nope';
      expect(controller.visibleGroups, isEmpty);
    });

    test('rejected mixes are hidden from Cache (Soft File may linger)', () async {
      await boot();

      final ids = (controller.visibleGroups.single['mixes'] as List)
          .map((m) => (m as Map)['id'])
          .toList();
      expect(ids, ['m1', 'm2', 'm3']);
      expect(ids, isNot(contains('m4')));
      expect(controller.isRejected({'id': 'm4', 'rejected': true}), isTrue);
    });

    test('reject hard-refreshes activity and intents', () async {
      await boot();
      hub.playbackIntentId = 'i1';
      core.snapshotPulls.clear();

      await controller.reject('m1');
      await settle();

      expect(core.mutationCalls, contains('reject:m1'));
      expect(
        core.snapshotPulls.toSet(),
        containsAll([
          'cache',
          'mixes',
          'playlog',
          'player',
          'intents',
          'activity',
        ]),
      );
    });
  });
}
