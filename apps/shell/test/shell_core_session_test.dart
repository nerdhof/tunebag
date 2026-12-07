import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/view_hub/shell_core_session.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub_scope.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  ({FakeDeviceCoreClient core, ShellViewHub hub, ShellCoreSession session})
      rig() {
    final core = FakeDeviceCoreClient();
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);
    return (
      core: core,
      hub: hub,
      session: ShellCoreSession(core: core, hub: hub),
    );
  }

  test('start attaches the hub after core.start so notices are pulled',
      () async {
    final r = rig();

    await r.session.start(deviceName: 'phone', dataDir: '/tmp/bag');
    expect(r.core.noticeListenerCount, 1);

    r.core.emitSectionNotice('peers');
    await settle();
    expect(r.core.snapshotPulls, ['peers']);
  });

  test('restart stops the core and re-attaches exactly one subscription',
      () async {
    final r = rig();
    await r.session.start();

    await r.session.restart();
    expect(r.core.noticeListenerCount, 1);

    r.core.emitSectionNotice('activity');
    await settle();
    expect(r.core.snapshotPulls, ['activity']);
  });

  test('stop detaches the hub: later notices are not pulled', () async {
    final r = rig();
    await r.session.start();

    await r.session.stop();
    expect(r.core.noticeListenerCount, 0);

    r.core.emitSectionNotice('mixes');
    await settle();
    expect(r.core.snapshotPulls, isEmpty);
  });

  testWidgets('surfaces find the hub through ShellViewHubScope',
      (tester) async {
    final r = rig();
    ShellViewHub? found;

    await tester.pumpWidget(
      ShellViewHubScope(
        hub: r.hub,
        child: Builder(
          builder: (context) {
            found = ShellViewHubScope.of(context);
            return const SizedBox();
          },
        ),
      ),
    );

    expect(found, same(r.hub));
  });
}
