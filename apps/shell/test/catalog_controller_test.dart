import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/catalog/catalog_controller.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/shared/reject_visibility.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

final _now = DateTime.utc(2026, 1, 1, 12);

Map<String, dynamic> mix(
  String id, {
  bool rejected = false,
  Duration? rejectedAgo,
  int? stars,
  String title = 'T',
  String? artistId,
  String? artist,
  String? platform,
  List<String>? tags,
  int? releaseYear,
  bool hasCover = false,
  bool played = false,
}) =>
    {
      'id': id,
      'artist_id': artistId ?? 'art-$id',
      'artist': artist ?? 'Artist',
      'title': title,
      'platform': platform ?? 'soundcloud',
      'tags': tags ?? <String>[],
      'stars': stars,
      'release_year': releaseYear,
      'has_cover': hasCover,
      'played': played,
      'rejected': rejected,
      'rejected_at': rejectedAgo == null
          ? null
          : _now.subtract(rejectedAgo).toIso8601String(),
    };

class Rig {
  Rig() {
    core = FakeDeviceCoreClient()
      ..intentSummaries = [const IntentSummary(id: 'i1', name: 'One')];
    hub = ShellViewHub(core: core);
    addTearDown(() async {
      controller.dispose();
      await hub.dispose();
    });
    controller = CatalogController(core: core, hub: hub, clock: () => _now);
  }

  late final FakeDeviceCoreClient core;
  late final ShellViewHub hub;
  late final CatalogController controller;

  List<Map<String, dynamic>> mixes = [];

  Future<void> boot(List<Map<String, dynamic>> initial) async {
    mixes = initial;
    core.snapshotHooks['mixes'] = () async => {'mixes': mixes};
    await hub.attach();
    await hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);
    await settle();
  }
}

void main() {
  group('Catalog paints from the hub mixes section', () {
    test('visible mixes hide Hard Rejected, show Soft muted', () async {
      final r = Rig();
      await r.boot([
        mix('a', rejected: true, rejectedAgo: const Duration(minutes: 2)),
        mix('b', rejected: true, rejectedAgo: const Duration(minutes: 10)),
        mix('c'),
      ]);

      final visible = r.controller.visibleMixes;

      expect(visible.map((m) => m.id), ['a', 'c']);
      expect(visible.first.soft, isTrue);
    });

    test('Rejected filter include shows Soft, Hard, and non-rejected',
        () async {
      final r = Rig();
      await r.boot([
        mix('a', rejected: true, rejectedAgo: const Duration(minutes: 2)),
        mix('b', rejected: true, rejectedAgo: const Duration(minutes: 10)),
        mix('c'),
      ]);

      r.controller.rejectedFilter = CatalogRejectedFilter.include;

      expect(r.controller.visibleMixes.map((m) => m.id), ['a', 'b', 'c']);
    });

    test('Rejected filter onlyRejected shows Soft and Hard, hides others',
        () async {
      final r = Rig();
      await r.boot([
        mix('a', rejected: true, rejectedAgo: const Duration(minutes: 2)),
        mix('b', rejected: true, rejectedAgo: const Duration(minutes: 10)),
        mix('c'),
      ]);

      r.controller.rejectedFilter = CatalogRejectedFilter.onlyRejected;

      expect(r.controller.visibleMixes.map((m) => m.id), ['a', 'b']);
      expect(r.controller.visibleMixes.every((m) => m.rejected), isTrue);
    });

    test('cycleRejectedFilter advances mute → include → only → mute',
        () async {
      final r = Rig();
      await r.boot([mix('c')]);

      expect(r.controller.rejectedFilter, CatalogRejectedFilter.muteHard);
      r.controller.cycleRejectedFilter();
      expect(r.controller.rejectedFilter, CatalogRejectedFilter.include);
      r.controller.cycleRejectedFilter();
      expect(r.controller.rejectedFilter, CatalogRejectedFilter.onlyRejected);
      r.controller.cycleRejectedFilter();
      expect(r.controller.rejectedFilter, CatalogRejectedFilter.muteHard);
    });

    test('name filter is session state, not a hub concern', () async {
      final r = Rig();
      await r.boot([mix('a', title: 'Alpha'), mix('b', title: 'Beta')]);
      final pulls = r.core.snapshotPulls.length;

      r.controller.nameFilter = 'alp';

      expect(r.controller.visibleMixes.map((m) => m.id), ['a']);
      expect(r.core.snapshotPulls.length, pulls);
    });

    test('a Peer notice repaints without a manual refresh', () async {
      final r = Rig();
      await r.boot([mix('a')]);
      var notified = 0;
      r.controller.addListener(() => notified++);

      r.mixes = [mix('a'), mix('b')];
      r.core.emitSectionNotice('mixes');
      await settle();
      await settle();

      expect(r.controller.mixes.map((m) => m.id), ['a', 'b']);
      expect(notified, greaterThan(0));
    });

    test('artists + origin_fetch are re-read after a mixes apply, no timer',
        () async {
      final r = Rig();
      r.core.artists = [
        {'id': 'x', 'name': 'Art', 'mixes': 1},
      ];
      await r.boot([mix('a')]);
      await settle();

      expect(r.controller.artists.single['name'], 'Art');
      final reads = r.core.artistsPulls;

      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(r.core.artistsPulls, reads);

      r.core.emitSectionNotice('mixes');
      await settle();
      await settle();
      expect(r.core.artistsPulls, reads + 1);
    });

    test('visible mixes group by artist, sorted by name then year/title',
        () async {
      final r = Rig();
      await r.boot([
        mix('m2', artistId: 'b', artist: 'Beta', title: 'Zulu'),
        mix('m1', artistId: 'b', artist: 'Beta', title: 'Alpha'),
        mix('m3', artistId: 'a', artist: 'Alpha', title: 'Only'),
      ]);

      final groups = r.controller.visibleArtistGroups;
      expect(groups.map((g) => g.artistId), ['a', 'b']);
      expect(groups.first.artistName, 'Alpha');
      expect(groups.first.mixes.map((m) => m.id), ['m3']);
      expect(groups.last.mixes.map((m) => m.id), ['m1', 'm2']);
    });

    test('mixes within an artist sort by release year then title', () async {
      final r = Rig();
      await r.boot([
        mix('new', artistId: 'a', artist: 'Alpha', title: 'Zebra', releaseYear: 2020),
        mix('old', artistId: 'a', artist: 'Alpha', title: 'Alpha', releaseYear: 1999),
        mix('same-b', artistId: 'a', artist: 'Alpha', title: 'Beta', releaseYear: 2010),
        mix('same-a', artistId: 'a', artist: 'Alpha', title: 'Alpha', releaseYear: 2010),
        mix('undated', artistId: 'a', artist: 'Alpha', title: 'Aaa'),
      ]);

      expect(
        r.controller.visibleArtistGroups.single.mixes.map((m) => m.id),
        ['old', 'same-a', 'same-b', 'new', 'undated'],
      );
    });

    test('artist group stats match companion artistGroupStats', () async {
      final r = Rig();
      await r.boot([
        mix('a', artistId: 'x', artist: 'X', stars: 4, tags: ['t'], played: true),
        mix('b', artistId: 'x', artist: 'X', stars: 2, played: true),
        mix(
          'c',
          artistId: 'x',
          artist: 'X',
          rejected: true,
          rejectedAgo: const Duration(minutes: 2),
        ),
        mix('d', artistId: 'x', artist: 'X'),
      ]);

      final stats = r.controller.visibleArtistGroups.single.stats;
      expect(stats.count, 4);
      expect(stats.avgStars, 3.0);
      expect(stats.ratedPct, 50);
      expect(stats.taggedPct, 25);
      expect(stats.rejectedPct, 25);
      expect(stats.playedPct, 50);
    });

    test('artist folds start collapsed; expand is session state', () async {
      final r = Rig();
      await r.boot([
        mix('m1', artistId: 'a', artist: 'Alpha'),
        mix('m2', artistId: 'b', artist: 'Beta'),
      ]);

      expect(r.controller.isArtistExpanded('a'), isFalse);
      expect(r.controller.isArtistExpanded('b'), isFalse);

      r.controller.setArtistExpanded('a', true);
      expect(r.controller.isArtistExpanded('a'), isTrue);
      expect(r.controller.isArtistExpanded('b'), isFalse);

      r.controller.setArtistExpanded('a', false);
      expect(r.controller.isArtistExpanded('a'), isFalse);
    });

    test('opening an artist fold closes the previously open one', () async {
      final r = Rig();
      await r.boot([
        mix('m1', artistId: 'a', artist: 'Alpha'),
        mix('m2', artistId: 'b', artist: 'Beta'),
      ]);

      r.controller.setArtistExpanded('a', true);
      r.controller.setArtistExpanded('b', true);

      expect(r.controller.isArtistExpanded('a'), isFalse);
      expect(r.controller.isArtistExpanded('b'), isTrue);
    });

    test('artist hasImage comes from artistsSnapshot only', () async {
      final r = Rig();
      r.core.artists = [
        {
          'id': 'a',
          'name': 'Alpha',
          'url': 'https://example.com/a',
          'platform': 'soundcloud',
          'mixes': 2,
          'rejected_mixes': 0,
          'has_image': true,
        },
        {
          'id': 'b',
          'name': 'Beta',
          'url': 'https://example.com/b',
          'platform': 'soundcloud',
          'mixes': 1,
          'rejected_mixes': 0,
          'has_image': false,
        },
      ];
      await r.boot([
        mix('m1', artistId: 'a', artist: 'Alpha', hasCover: true),
        mix('m2', artistId: 'b', artist: 'Beta', hasCover: true),
      ]);

      final groups = r.controller.visibleArtistGroups;
      expect(groups.firstWhere((g) => g.artistId == 'a').hasImage, isTrue);
      expect(groups.firstWhere((g) => g.artistId == 'b').hasImage, isFalse);
    });

    test('title / artist name filter reduces groups without requiring expand',
        () async {
      final r = Rig();
      await r.boot([
        mix('m1', artistId: 'a', artist: 'Alpha', title: 'Sunrise'),
        mix('m2', artistId: 'a', artist: 'Alpha', title: 'Moon', tags: ['chill']),
        mix('m3', artistId: 'b', artist: 'Beta', title: 'Other'),
      ]);

      r.controller.nameFilter = 'sun';
      expect(r.controller.visibleArtistGroups.map((g) => g.artistId), ['a']);
      expect(
        r.controller.visibleArtistGroups.single.mixes.map((m) => m.id),
        ['m1'],
      );
      expect(r.controller.isArtistExpanded('a'), isFalse);

      r.controller.nameFilter = 'bet';
      expect(r.controller.visibleArtistGroups.map((g) => g.artistId), ['b']);
      expect(
        r.controller.visibleArtistGroups.single.mixes.map((m) => m.id),
        ['m3'],
      );

      // Name filter does not match tags (companion: tags are AND chips).
      r.controller.nameFilter = 'chill';
      expect(r.controller.visibleArtistGroups, isEmpty);

      r.controller.nameFilter = '';
      r.controller.filterTags = ['chill'];
      expect(
        r.controller.visibleArtistGroups.single.mixes.map((m) => m.id),
        ['m2'],
      );
    });

    test('platform / star floor filters match companion mixMatchesCatalogFilters',
        () async {
      final r = Rig();
      await r.boot([
        mix('a', platform: 'youtube', stars: 5),
        mix('b', platform: 'bandcamp', stars: 2),
        mix('c', platform: 'youtube', stars: 3),
      ]);

      r.controller.filterPlatforms = ['youtube'];
      expect(r.controller.visibleMixes.map((m) => m.id), ['a', 'c']);

      r.controller.minStars = 4;
      expect(r.controller.visibleMixes.map((m) => m.id), ['a']);

      r.controller.minStars = null;
      expect(r.controller.visibleMixes.map((m) => m.id), ['a', 'c']);
    });
  });

  group('Catalog verbs (hub pending overlay)', () {
    test('Rate pends stars and hard-refreshes mixes + playlog + player',
        () async {
      final r = Rig();
      await r.boot([mix('a', stars: 1)]);
      final gate = Completer<void>();
      r.core.mutationHooks['rate'] = () => gate.future;
      r.core.snapshotPulls.clear();

      final done = r.controller.rate('a', 4);
      await settle();
      expect(r.controller.mixes.single.data['stars'], 4);
      expect(r.controller.mixes.single.pending, isTrue);

      r.mixes = [mix('a', stars: 4)];
      gate.complete();
      await done;

      expect(r.core.mutationCalls, ['rate:a:4']);
      expect(r.controller.mixes.single.pending, isFalse);
      expect(
        r.core.snapshotPulls.toSet(),
        containsAll(['mixes', 'playlog', 'player']),
      );
    });

    test('pending Reject paints Soft without inventing rejected_at', () async {
      final r = Rig();
      await r.boot([mix('a')]);
      final gate = Completer<void>();
      r.core.mutationHooks['reject'] = () => gate.future;

      unawaited(r.controller.reject('a'));
      await settle();

      final row = r.controller.mixes.single;
      expect(row.soft, isTrue);
      expect(row.hard, isFalse);
      expect(row.data['rejected_at'], isNull);
      expect(r.controller.visibleMixes, hasLength(1));
      gate.complete();
      await settle();
    });

    test('pending Un-reject on a Hard row leaves rejected_at alone', () async {
      final r = Rig();
      final hard =
          mix('a', rejected: true, rejectedAgo: const Duration(hours: 1));
      await r.boot([hard]);
      final gate = Completer<void>();
      r.core.mutationHooks['unreject'] = () => gate.future;
      expect(r.controller.visibleMixes, isEmpty);

      unawaited(r.controller.unreject('a'));
      await settle();

      final row = r.controller.mixes.single;
      expect(row.rejected, isFalse);
      expect(row.data['rejected_at'], hard['rejected_at']);
      expect(r.controller.visibleMixes, hasLength(1));
      gate.complete();
      await settle();
    });

    test('failed verb drops pending and reports the error', () async {
      final r = Rig();
      await r.boot([mix('a', stars: 1)]);
      r.core.mutationHooks['rate'] = () async => throw StateError('refused');

      await r.controller.rate('a', 5);

      expect(r.controller.mixes.single.data['stars'], 1);
      expect(r.controller.mixes.single.pending, isFalse);
      expect(r.controller.lastError.toString(), contains('refused'));
    });

    test('Queue menu is available once invokes are implemented', () async {
      final r = Rig();
      await r.boot([mix('a')]);
      expect(r.controller.queueAvailable, isTrue);
    });

    test('matchingIntents parses id and name from the core snapshot', () async {
      final r = Rig();
      await r.boot([mix('a')]);
      r.core.matchingIntentsByMix['a'] = [
        {'id': 'i1', 'name': 'Warmup'},
        {'id': 'i2', 'name': 'Night'},
      ];

      final intents = await r.controller.matchingIntents('a');

      expect(intents!.map((i) => i['id']), ['i1', 'i2']);
      expect(intents.map((i) => i['name']), ['Warmup', 'Night']);
    });

    test('matchingIntents failure sets lastError and returns null', () async {
      final r = Rig();
      await r.boot([mix('a')]);
      r.core.matchingIntentsError = Exception('unknown mix');

      final intents = await r.controller.matchingIntents('a');

      expect(intents, isNull);
      expect(r.controller.lastError.toString(), contains('unknown mix'));
    });

    test('Queue hard-refreshes intents + playlog', () async {
      final r = Rig();
      await r.boot([mix('a')]);
      r.core.snapshotPulls.clear();

      await r.controller.queue(mixId: 'a', intentId: 'i1', position: 'front');

      expect(r.core.mutationCalls, ['queue:i1:a:front']);
      expect(r.core.snapshotPulls.toSet(), {'intents', 'playlog'});
    });

    test('Tag goes through the hub mutation path (no overlay)', () async {
      final r = Rig();
      await r.boot([mix('a')]);
      r.core.snapshotPulls.clear();

      await r.controller.tag('a', 'chill');

      expect(r.core.mutationCalls, ['tag:a:chill']);
      expect(r.hub.view(ShellSection.mixes).pending, isEmpty);
      expect(r.core.snapshotPulls, contains('mixes'));
      expect(r.hub.availableTags, contains('chill'));
    });

    test('suggestTags reuses hub cache across calls', () async {
      final r = Rig();
      r.core.mixTags['a'] = ['house'];
      await r.boot([mix('a', tags: ['house'])]);

      expect(await r.controller.suggestTags(), ['house']);
      expect(await r.controller.suggestTags(query: 'ho'), ['house']);
      expect(r.core.tagsSuggestCalls, 1);
    });

    test('Untag goes through the hub mutation path (no overlay)', () async {
      final r = Rig();
      await r.boot([mix('a')]);
      r.core.snapshotPulls.clear();

      await r.controller.untag('a', 'chill');

      expect(r.core.mutationCalls, ['untag:a:chill']);
      expect(r.hub.view(ShellSection.mixes).pending, isEmpty);
      expect(r.core.snapshotPulls, contains('mixes'));
    });

    test('addArtists hard-refreshes mixes', () async {
      final r = Rig();
      await r.boot([mix('a')]);
      r.core.snapshotPulls.clear();

      await r.controller.addArtists(['https://soundcloud.com/dj']);

      expect(r.core.mutationCalls, ['artistsAdd:https://soundcloud.com/dj']);
      expect(r.core.snapshotPulls, contains('mixes'));
    });

    test('refreshArtists hard-refreshes mixes', () async {
      final r = Rig();
      await r.boot([mix('a')]);
      r.core.snapshotPulls.clear();

      await r.controller.refreshArtists();
      await r.controller.refreshArtists(artistIds: ['art-a']);

      expect(r.core.mutationCalls, ['artistsRefresh', 'artistsRefresh:art-a']);
      expect(r.core.snapshotPulls.where((s) => s == 'mixes').length, 2);
    });

    test('deleteArtist hard-refreshes mixes and intents', () async {
      final r = Rig();
      await r.boot([mix('a')]);
      r.core.snapshotPulls.clear();

      await r.controller.deleteArtist('art-a');

      expect(r.core.mutationCalls, ['artistDelete:art-a']);
      expect(r.core.snapshotPulls, contains('mixes'));
      expect(r.core.snapshotPulls, contains('intents'));
    });
  });
}
