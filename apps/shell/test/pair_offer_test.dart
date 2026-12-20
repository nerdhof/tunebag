import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/peers/pair_offer.dart';

void main() {
  group('tryParseEphemeralPairOffer', () {
    test('parses valid v2 offer with session_id', () {
      final offer = tryParseEphemeralPairOffer(
        '{"v":2,"url":"https://192.168.1.2:8443","pin":"12345678","session_id":"abc"}',
      );
      expect(offer, isNotNull);
      expect(offer!.url, 'https://192.168.1.2:8443');
      expect(offer.pin, '12345678');
      expect(offer.sessionId, 'abc');
    });

    test('parses valid v2 offer without session_id', () {
      final offer = tryParseEphemeralPairOffer(
        '{"v":2,"url":"https://example.test","pin":"87654321"}',
      );
      expect(offer, isNotNull);
      expect(offer!.sessionId, isNull);
    });

    test('rejects bad JSON', () {
      expect(tryParseEphemeralPairOffer('not-json'), isNull);
    });

    test('rejects wrong version', () {
      expect(
        tryParseEphemeralPairOffer(
          '{"v":1,"url":"https://example.test","pin":"12345678"}',
        ),
        isNull,
      );
    });

    test('rejects missing url or pin', () {
      expect(
        tryParseEphemeralPairOffer('{"v":2,"pin":"12345678"}'),
        isNull,
      );
      expect(
        tryParseEphemeralPairOffer('{"v":2,"url":"https://example.test"}'),
        isNull,
      );
      expect(
        tryParseEphemeralPairOffer('{"v":2,"url":"","pin":"12345678"}'),
        isNull,
      );
    });
  });
}
