import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/catalog/catalog_page.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

void main() {
  testWidgets('Add artists dialog submits parsed URLs', (tester) async {
    final core = FakeDeviceCoreClient()
      ..originFetch = true
      ..snapshotHooks['mixes'] = () async => {
            'mixes': <Map<String, dynamic>>[],
          };
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);
    await hub.attach();
    await hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: CatalogPage(core: core, hub: hub)),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('catalog-add-artists')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byType(TextField).last,
      'https://soundcloud.com/a\nhttps://hearthis.at/b/',
    );
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    expect(
      core.mutationCalls,
      ['artistsAdd:https://soundcloud.com/a,https://hearthis.at/b/'],
    );
  });

  testWidgets('Add artists hidden when origin_fetch is false', (tester) async {
    final core = FakeDeviceCoreClient()
      ..originFetch = false
      ..snapshotHooks['mixes'] = () async => {
            'mixes': <Map<String, dynamic>>[],
          };
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);
    await hub.attach();
    await hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: CatalogPage(core: core, hub: hub)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('catalog-add-artists')), findsNothing);
    expect(find.byKey(const Key('catalog-refresh-all')), findsNothing);
  });
}
