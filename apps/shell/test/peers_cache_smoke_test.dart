import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';

void main() {
  test('fake peers cache api exposes pairing and cache headline', () async {
    final core = FakeDeviceCoreClient(headlineKind: 'waiting_for_peer');
    await core.start();
    final started = await core.startPairingSession();
    expect(started['pin'], isNotNull);
    final headline = await core.cacheSupplyHeadline();
    expect(headline['kind'], 'waiting_for_peer');
  });
}