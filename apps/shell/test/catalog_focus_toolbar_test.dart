import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/catalog/catalog_page.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/shared/focus_toolbar.dart';
import 'package:tunebag_shell/shell_scaffold.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('Catalog Focus toolbar', () {
    late FakeDeviceCoreClient core;
    late ShellViewHub hub;

    setUp(() {
      core = FakeDeviceCoreClient()
        ..snapshotHooks['mixes'] = () async => {
              'mixes': <Map<String, dynamic>>[],
            };
      hub = ShellViewHub(core: core);
    });

    tearDown(() async {
      await hub.dispose();
    });

    Future<void> pumpCatalog(WidgetTester tester, {required double width}) async {
      await tester.runAsync(() async {
        await hub.attach();
        await settle();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(size: Size(width, 800)),
            child: Scaffold(
              body: CatalogPage(core: core, hub: hub),
            ),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();
    }

    testWidgets('wide: toolbar above the list', (tester) async {
      await pumpCatalog(tester, width: kShellWideBreakpoint);

      final toolbarTop = tester.getTopLeft(find.byType(FocusToolbar)).dy;
      final listTop = tester.getTopLeft(find.byType(ListView)).dy;
      expect(toolbarTop, lessThan(listTop));
    });

    testWidgets('narrow: toolbar below the list', (tester) async {
      await pumpCatalog(tester, width: 390);

      final toolbarTop = tester.getTopLeft(find.byType(FocusToolbar)).dy;
      final listTop = tester.getTopLeft(find.byType(ListView)).dy;
      expect(listTop, lessThan(toolbarTop));
    });

    testWidgets('wide: filter field matches TextButton height as a stadium',
        (tester) async {
      await pumpCatalog(tester, width: kShellWideBreakpoint);

      final chrome = find.byKey(const Key('catalog-filter-field'));
      expect(tester.getSize(chrome).height, kFocusToolbarControlHeight);
      expect(
        tester.widget<Material>(chrome).shape,
        isA<StadiumBorder>(),
      );
    });

    testWidgets('narrow: filter field uses roomier toolbar height',
        (tester) async {
      await pumpCatalog(tester, width: 390);

      final chrome = find.byKey(const Key('catalog-filter-field'));
      expect(
        tester.getSize(chrome).height,
        kFocusToolbarControlHeightNarrow,
      );
      expect(
        tester.getSize(find.byKey(const Key('catalog-add-artists'))).height,
        kFocusToolbarControlHeightNarrow,
      );
    });

    testWidgets('companion filters and symbol actions are present',
        (tester) async {
      await pumpCatalog(tester, width: kShellWideBreakpoint);

      expect(find.byKey(const Key('catalog-tag-filters')), findsOneWidget);
      expect(find.byKey(const Key('catalog-source-filters')), findsOneWidget);
      expect(find.byKey(const Key('catalog-star-filters')), findsOneWidget);
      expect(find.byKey(const Key('catalog-show-rejected')), findsOneWidget);
      expect(find.text('♲\uFE0E'), findsOneWidget);
      expect(find.byKey(const Key('catalog-add-artists')), findsOneWidget);
      expect(find.byKey(const Key('catalog-refresh-all')), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const Key('catalog-add-artists'))).height,
        kFocusToolbarControlHeight,
      );
      expect(find.text('Add artists'), findsNothing);
      expect(find.text('Rejected'), findsNothing);
    });

    testWidgets('rejected filter tap cycle keeps unfilled recycle glyph',
        (tester) async {
      await pumpCatalog(tester, width: kShellWideBreakpoint);

      final chip = find.byKey(const Key('catalog-show-rejected'));
      expect(chip, findsOneWidget);
      expect(find.text('♲\uFE0E'), findsOneWidget);

      await tester.tap(chip);
      await tester.pump();
      expect(find.text('♲\uFE0E'), findsOneWidget);

      await tester.tap(chip);
      await tester.pump();
      expect(find.text('♲\uFE0E'), findsOneWidget);

      await tester.tap(chip);
      await tester.pump();
      expect(find.text('♲\uFE0E'), findsOneWidget);
    });

    testWidgets('wide: star floor stays packed 22×30', (tester) async {
      await pumpCatalog(tester, width: kShellWideBreakpoint);

      final first = tester.getRect(find.byKey(const Key('star-floor-1')));
      final second = tester.getRect(find.byKey(const Key('star-floor-2')));
      expect(first.width, 22);
      expect(first.height, kFocusToolbarControlHeight);
      expect(second.left - first.left, 22);
    });

    testWidgets('narrow: star floor stays packed 22×32', (tester) async {
      await pumpCatalog(tester, width: 390);

      final first = tester.getRect(find.byKey(const Key('star-floor-1')));
      final second = tester.getRect(find.byKey(const Key('star-floor-2')));
      expect(first.width, 22);
      expect(first.height, kFocusToolbarControlHeightNarrow);
      expect(second.left - first.left, 22);
    });
  });
}
