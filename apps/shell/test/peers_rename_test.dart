import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_name.dart';
import 'package:tunebag_shell/peers/peers_controller.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('PeersController renameLocalDevice updates fake core + prefs', () async {
    SharedPreferences.setMockInitialValues({});
    final core = FakeDeviceCoreClient(localDeviceName: 'MacBag');
    await core.start(deviceName: 'MacBag');
    final hub = ShellViewHub(core: core);
    await hub.requestRefresh(ShellSection.peers, ApplyStrength.hard);
    final controller = PeersController(
      core: core,
      hub: hub,
      deviceName: 'MacBag',
      statusPollInterval: const Duration(days: 1),
    );
    addTearDown(controller.dispose);

    expect(controller.localDeviceName, 'MacBag');
    expect(controller.canRenameLocalDevice, isTrue);

    await controller.renameLocalDevice('Kitchen Mac');
    expect(controller.error, isNull);
    expect(core.localDeviceName, 'Kitchen Mac');
    expect(controller.localDeviceName, 'Kitchen Mac');

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kDeviceNamePreferenceKey), 'Kitchen Mac');
  });

  test('sanitizeDeviceName rejects blank rename input', () {
    expect(sanitizeDeviceName('   '), isNull);
    expect(sanitizeDeviceName('A/B'), 'A_B');
  });
}
