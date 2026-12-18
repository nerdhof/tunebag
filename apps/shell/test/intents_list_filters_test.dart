import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/intents/intents_controller.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

Map<String, dynamic> intent(
  String id, {
  String name = 'Intent',
  List<String>? tags,
  List<String>? artistIds,
  List<String>? platforms,
}) =>
    {
      'id': id,
      'name': name,
      'tags': tags ?? <String>[],
      'artist_ids': artistIds ?? <String>[],
      'platforms': platforms ?? <String>[],
      'device_hours': <Object>[],
      'coverage': <Object>[],
    };

void main() {
  group('IntentsController list filters', () {
    late FakeDeviceCoreClient core;
    late ShellViewHub hub;
    late IntentsController controller;

    Future<void> boot(List<Map<String, dynamic>> intents) async {
      core = FakeDeviceCoreClient();
      core.snapshotHooks['intents'] = () async => {
            'intents': intents,
            'devices': <Object>[],
          };
      hub = ShellViewHub(core: core);
      controller = IntentsController(core: core, hub: hub);
      addTearDown(() async {
        controller.dispose();
        await hub.dispose();
      });
      await hub.attach();
      await hub.requestRefresh(ShellSection.intents, ApplyStrength.hard);
      await settle();
    }

    test('name / tags AND / artists OR / platforms OR', () async {
      await boot([
        intent(
          'a',
          name: 'Warmup',
          tags: ['house', 'deep'],
          artistIds: ['art1'],
          platforms: ['youtube'],
        ),
        intent(
          'b',
          name: 'Night',
          tags: ['house'],
          artistIds: ['art2'],
          platforms: ['bandcamp', 'youtube'],
        ),
        intent(
          'c',
          name: 'Drive',
          tags: ['techno'],
          artistIds: ['art1', 'art2'],
          platforms: ['soundcloud'],
        ),
      ]);

      controller.nameFilter = 'war';
      expect(controller.visibleIntents.map((i) => i['id']), ['a']);

      controller.nameFilter = '';
      controller.listFilterTags = ['house'];
      expect(controller.visibleIntents.map((i) => i['id']), ['a', 'b']);

      controller.listFilterTags = ['house', 'deep'];
      expect(controller.visibleIntents.map((i) => i['id']), ['a']);

      controller.listFilterTags = [];
      controller.listFilterArtistIds = ['art2'];
      expect(controller.visibleIntents.map((i) => i['id']), ['b', 'c']);

      controller.listFilterArtistIds = [];
      controller.listFilterPlatforms = ['youtube'];
      expect(controller.visibleIntents.map((i) => i['id']), ['a', 'b']);
    });

    test('meta editor Intent stays visible while filtered out', () async {
      await boot([
        intent('a', name: 'Keep'),
        intent('b', name: 'Hide'),
      ]);

      controller.openEditIntent('b');
      controller.nameFilter = 'keep';

      expect(controller.visibleIntents.map((i) => i['id']), ['a', 'b']);
    });
  });
}
