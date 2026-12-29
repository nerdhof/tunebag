import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/discover/discover_page.dart';
import 'package:tunebag_shell/shell_scaffold.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

void main() {
  test('Discover sits after Catalog in nav', () {
    final labels = kShellNavItems.map((e) => e.label).toList();
    expect(labels.indexOf('Catalog'), 2);
    expect(labels.indexOf('Discover'), 3);
    expect(labels.indexOf('Cache'), 4);
    expect(kShellNavItems[3].icon, Icons.search);
  });

  testWidgets('origin_fetch false shows disabled copy', (tester) async {
    final core = FakeDeviceCoreClient()..originFetch = false;
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);
    await hub.attach();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DiscoverPage(core: core, hub: hub)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('discover-origin-disabled')), findsOneWidget);
    expect(find.byKey(const Key('discover-paste-urls')), findsNothing);
    expect(find.byKey(const Key('discover-search-submit')), findsOneWidget);
  });

  testWidgets('search lists hits and Add calls artistsAdd', (tester) async {
    final core = FakeDeviceCoreClient()
      ..originFetch = true
      ..artistsSearchHits = [
        {
          'platform': 'soundcloud',
          'platformId': '1',
          'name': 'Pingipung',
          'url': 'https://soundcloud.com/pingipung',
          'description': 'Berlin label / radio',
          'followers': 1200,
          'trackCount': 40,
        },
      ]
      ..artists = [
        {
          'id': 'a0',
          'name': 'Other',
          'url': 'https://soundcloud.com/other',
        },
      ];
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);
    await hub.attach();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DiscoverPage(core: core, hub: hub)),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.descendant(
        of: find.byKey(const Key('discover-search-field')),
        matching: find.byType(TextField),
      ),
      'Pingipung',
    );
    await tester.tap(find.byKey(const Key('discover-search-submit')));
    await tester.pumpAndSettle();

    expect(core.artistsSearchCalls, 1);
    expect(find.byKey(const Key('discover-hit-soundcloud-1')), findsOneWidget);
    expect(find.byKey(const Key('discover-add-1')), findsOneWidget);

    await tester.tap(find.byKey(const Key('discover-add-1')));
    await tester.pumpAndSettle();

    expect(
      core.mutationCalls,
      ['artistsAdd:https://soundcloud.com/pingipung'],
    );
    expect(find.text('In catalog'), findsOneWidget);
  });

  testWidgets('Enter in search field triggers artistsSearch', (tester) async {
    final core = FakeDeviceCoreClient()
      ..originFetch = true
      ..artistsSearchHits = [
        {
          'platform': 'soundcloud',
          'platformId': '1',
          'name': 'Pingipung',
          'url': 'https://soundcloud.com/pingipung',
        },
      ];
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);
    await hub.attach();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DiscoverPage(core: core, hub: hub)),
      ),
    );
    await tester.pumpAndSettle();

    final field = find.descendant(
      of: find.byKey(const Key('discover-search-field')),
      matching: find.byType(TextField),
    );
    await tester.enterText(field, 'Pingipung');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(core.artistsSearchCalls, 1);
    expect(find.byKey(const Key('discover-hit-soundcloud-1')), findsOneWidget);
  });

  testWidgets('expand shows description; avatar opens artist URL', (tester) async {
    final opened = <Uri>[];
    final core = FakeDeviceCoreClient()
      ..originFetch = true
      ..artistsSearchHits = [
        {
          'platform': 'soundcloud',
          'platformId': '1',
          'name': 'Pingipung',
          'url': 'https://soundcloud.com/pingipung',
          'description': 'Berlin label / radio',
          'followers': 1200,
          'trackCount': 40,
        },
      ];
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);
    await hub.attach();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DiscoverPage(
            core: core,
            hub: hub,
            openUrl: (uri) async {
              opened.add(uri);
              return true;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.descendant(
        of: find.byKey(const Key('discover-search-field')),
        matching: find.byType(TextField),
      ),
      'Pingipung',
    );
    await tester.tap(find.byKey(const Key('discover-search-submit')));
    await tester.pumpAndSettle();

    expect(find.text('Berlin label / radio'), findsOneWidget);
    expect(find.byKey(const Key('discover-description-1')), findsNothing);

    await tester.tap(find.byKey(const Key('discover-fold-1')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('discover-description-1')), findsOneWidget);
    expect(find.byKey(const Key('discover-stats-1')), findsOneWidget);
    expect(find.textContaining('1.2k followers'), findsOneWidget);

    await tester.tap(find.byKey(const Key('discover-avatar-1')));
    await tester.pumpAndSettle();
    expect(opened, [Uri.parse('https://soundcloud.com/pingipung')]);
  });

  testWidgets('busy artistsAdd shows snackbar', (tester) async {
    final core = FakeDeviceCoreClient()
      ..originFetch = true
      ..artistsAddReply = {
        'ok': true,
        'started': false,
        'busy': true,
      }
      ..artistsSearchHits = [
        {
          'platform': 'soundcloud',
          'platformId': '9',
          'name': 'Busy Artist',
          'url': 'https://soundcloud.com/busy',
        },
      ];
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);
    await hub.attach();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DiscoverPage(core: core, hub: hub)),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.descendant(
        of: find.byKey(const Key('discover-search-field')),
        matching: find.byType(TextField),
      ),
      'Busy',
    );
    await tester.tap(find.byKey(const Key('discover-search-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('discover-add-9')));
    await tester.pumpAndSettle();

    expect(find.textContaining('already running'), findsOneWidget);
  });
}
