import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/intents/intent_chance_math.dart';

void main() {
  group('intent chance math', () {
    test('chancesFromDist snaps and renormalizes to 100', () {
      final chances = chancesFromDist({
        'five': 0.3,
        'four': 0.2,
        'three': 0.1,
        'two': 0.1,
        'one': 0.0,
        'unrated': 0.3,
      });
      expect(sumChances(chances), 100);
      expect(chances['five'], 30);
      expect(chances['unrated'], 30);
    });

    test('rebalanceChanceMap fills unrated when a rating grows', () {
      final base = Map<String, int>.from(chanceDefaults);
      base['five'] = 50;
      final next = rebalanceChanceMap(base, 'five');
      expect(sumChances(next), 100);
      expect(next['five'], 50);
      expect(next['unrated'], 10);
    });

    test('rebalanceChanceMap reduces others when ratings overflow', () {
      final base = Map<String, int>.from(chanceDefaults);
      base['five'] = 80;
      base['four'] = 40;
      final next = rebalanceChanceMap(base, 'five');
      expect(sumChances(next), 100);
      expect(next['unrated'], 0);
    });

    test('chancesToDistribution divides by 100', () {
      expect(
        chancesToDistribution(chanceDefaults),
        {
          'five': 0.3,
          'four': 0.2,
          'three': 0.1,
          'two': 0.1,
          'one': 0.0,
          'unrated': 0.3,
        },
      );
    });

    test('chanceBlock maps 10% steps to unicode bars', () {
      expect(chanceBlock(0), ' ');
      expect(chanceBlock(30), '▃');
      expect(chanceBlock(100), '▀');
    });

    test('formatChanceBlocks/Percents match defaults', () {
      expect(formatChanceBlocksFromPct(chanceDefaults), '▃▂▁▁ ▃');
      expect(
        formatChancePercentsFromPct(chanceDefaults),
        '30 | 20 | 10 | 10 | 0 | 30',
      );
      expect(
        formatChanceBlocks({
          'five': 0.3,
          'four': 0.2,
          'three': 0.1,
          'two': 0.1,
          'one': 0.0,
          'unrated': 0.3,
        }),
        '▃▂▁▁ ▃',
      );
    });

    test('chancesFromDist accepts MethodChannel Map<Object?, Object?>', () {
      final raw = <Object?, Object?>{
        'five': 0.3,
        'four': 0.2,
        'three': 0.1,
        'two': 0.1,
        'one': 0.0,
        'unrated': 0.3,
      };
      expect(formatChanceBlocks(raw), '▃▂▁▁ ▃');
      expect(sumChances(chancesFromDist(raw)), 100);
    });
  });
}