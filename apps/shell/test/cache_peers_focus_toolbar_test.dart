import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/cache/cache_page.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/peers/peers_page.dart';
import 'package:tunebag_shell/shared/focus_toolbar.dart';
import 'package:tunebag_shell/shell_scaffold.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('Cache Focus toolbar', () {
    late FakeDeviceCoreClient core;
    late ShellViewHub hub;

    setUp(() {
      core = FakeDeviceCoreClient();
      hub = ShellViewHub(core: core);
    });

    tearDown(() async {
      await hub.dispose();
    });

    Future<void> pumpCache(WidgetTester tester, {required double width}) async {
      await tester.runAsync(core.start);
      await tester.runAsync(() async {
        await hub.attach();
        await settle();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(size: Size(width, 800)),
            child: Scaffold(body: CachePage(core: core, hub: hub)),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();
    }

    testWidgets('wide: toolbar above the list', (tester) async {
      await pumpCache(tester, width: kShellWideBreakpoint);
      final toolbarTop = tester.getTopLeft(find.byType(FocusToolbar)).dy;
      final listTop = tester.getTopLeft(find.byType(ListView)).dy;
      expect(toolbarTop, lessThan(listTop));
    });

    testWidgets('narrow: toolbar below the list', (tester) async {
      await pumpCache(tester, width: 390);
      final toolbarTop = tester.getTopLeft(find.byType(FocusToolbar)).dy;
      final listTop = tester.getTopLeft(find.byType(ListView)).dy;
      expect(listTop, lessThan(toolbarTop));
    });

    testWidgets('Fill all action matches focus toolbar control height',
        (tester) async {
      await pumpCache(tester, width: kShellWideBreakpoint);
      final btn = find.byKey(const Key('cache-fill-all'));
      expect(tester.getSize(btn).height, kFocusToolbarControlHeight);
      expect(find.text('Fill all'), findsNothing);
      expect(find.byIcon(Icons.arrow_downward), findsOneWidget);
    });

    testWidgets('companion filters and Metered are present', (tester) async {
      await pumpCache(tester, width: kShellWideBreakpoint);
      expect(find.byKey(const Key('cache-name-filter')), findsOneWidget);
      expect(find.byKey(const Key('cache-status-filters')), findsOneWidget);
      expect(find.byKey(const Key('cache-source-filters')), findsOneWidget);
      expect(find.text('Metered'), findsOneWidget);
    });
  });

  group('Peers Focus toolbar', () {
    late FakeDeviceCoreClient core;
    late ShellViewHub hub;

    setUp(() {
      core = FakeDeviceCoreClient();
      hub = ShellViewHub(core: core);
    });

    tearDown(() async {
      await hub.dispose();
    });

    Future<void> pumpPeers(WidgetTester tester, {required double width}) async {
      await tester.runAsync(core.start);
      await tester.runAsync(() async {
        await hub.attach();
        await settle();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(size: Size(width, 800)),
            child: Scaffold(body: PeersPage(core: core, hub: hub)),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();
    }

    testWidgets('wide: toolbar above the list', (tester) async {
      await pumpPeers(tester, width: kShellWideBreakpoint);
      final toolbarTop = tester.getTopLeft(find.byType(FocusToolbar)).dy;
      final listTop = tester.getTopLeft(find.byType(ListView)).dy;
      expect(toolbarTop, lessThan(listTop));
    });

    testWidgets('narrow: toolbar below the list', (tester) async {
      await pumpPeers(tester, width: 390);
      final toolbarTop = tester.getTopLeft(find.byType(FocusToolbar)).dy;
      final listTop = tester.getTopLeft(find.byType(ListView)).dy;
      expect(listTop, lessThan(toolbarTop));
    });

    testWidgets('Sync action matches focus toolbar control height',
        (tester) async {
      await pumpPeers(tester, width: kShellWideBreakpoint);
      final btn = find.byKey(const Key('peers-sync-catalog'));
      expect(tester.getSize(btn).height, kFocusToolbarControlHeight);
    });
  });
}
