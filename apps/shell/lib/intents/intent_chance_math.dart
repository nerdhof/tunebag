// Companion Intent rating-chance helpers (`app.js` chance grid).
//
// UI works in integer percents stepped by 10; core stores fractions 0..1
// under keys `five` / `four` / `three` / `two` / `one` / `unrated`.

const chanceIds = <String>[
  'five',
  'four',
  'three',
  'two',
  'one',
  'unrated',
];

const chanceRatingIds = <String>['five', 'four', 'three', 'two', 'one'];

const chanceDefaults = <String, int>{
  'five': 30,
  'four': 20,
  'three': 10,
  'two': 10,
  'one': 0,
  'unrated': 30,
};

const chanceLabels = <String, String>{
  'five': '5★',
  'four': '4★',
  'three': '3★',
  'two': '2★',
  'one': '1★',
  'unrated': '—',
};

int snapChancePct(num n) {
  if (n.isNaN || n.isInfinite) return 0;
  final snapped = (n / 10).round() * 10;
  if (snapped < 0) return 0;
  if (snapped > 100) return 100;
  return snapped;
}

int sumChances(Map<String, int> chances, [List<String> ids = chanceIds]) =>
    ids.fold<int>(0, (sum, id) => sum + (chances[id] ?? 0));

/// Reduce lowest positive among [ids] until [need] is removed (10% steps).
int reduceLowestPositive(Map<String, int> chances, List<String> ids, int need) {
  var remaining = need;
  while (remaining > 0) {
    String? bestId;
    var bestVal = 1 << 30;
    for (final id in ids) {
      final val = chances[id] ?? 0;
      if (val > 0 && val < bestVal) {
        bestId = id;
        bestVal = val;
      }
    }
    if (bestId == null) break;
    final take = bestVal < remaining ? bestVal : remaining;
    chances[bestId] = bestVal - take;
    remaining -= take;
  }
  return remaining;
}

/// Seed percent map from a core `distribution` object (fractions).
///
/// Accepts MethodChannel maps (`Map<Object?, Object?>`) via [Map.from].
Map<String, int> chancesFromDist(Object? dist) {
  final map = dist is Map ? Map<Object?, Object?>.from(dist) : null;
  double frac(String key, double fallback) {
    final raw = map?[key];
    if (raw is num) return raw.toDouble();
    return fallback;
  }

  final chances = <String, int>{
    'five': snapChancePct(frac('five', 0.3) * 100),
    'four': snapChancePct(frac('four', 0.2) * 100),
    'three': snapChancePct(frac('three', 0.1) * 100),
    'two': snapChancePct(frac('two', 0.1) * 100),
    'one': snapChancePct(frac('one', 0.0) * 100),
    'unrated': snapChancePct(frac('unrated', 0.3) * 100),
  };
  final total = sumChances(chances);
  if (total != 100) {
    final ratingsSum = sumChances(chances, chanceRatingIds);
    final rest = 100 - ratingsSum;
    if (rest >= 0) {
      chances['unrated'] = rest;
    } else {
      chances['unrated'] = 0;
      reduceLowestPositive(chances, chanceRatingIds, -rest);
    }
  }
  return chances;
}

/// After the user changes [changedId], rebalance so percents sum to 100.
Map<String, int> rebalanceChanceMap(
  Map<String, int> chances,
  String changedId,
) {
  final next = Map<String, int>.from(chances);
  var total = sumChances(next);
  if (total == 100) return next;

  if (changedId != 'unrated') {
    final ratingsSum = sumChances(next, chanceRatingIds);
    final rest = 100 - ratingsSum;
    if (rest >= 0) {
      next['unrated'] = rest;
    } else {
      next['unrated'] = 0;
      final others = [
        for (final id in chanceRatingIds)
          if (id != changedId) id,
      ];
      reduceLowestPositive(next, others, -rest);
      total = sumChances(next);
      if (total > 100) {
        reduceLowestPositive(next, chanceRatingIds, total - 100);
      }
    }
  } else if (total < 100) {
    next['five'] = (next['five']! + (100 - total)).clamp(0, 100);
    total = sumChances(next);
    if (total < 100) {
      for (final id in chanceRatingIds) {
        if (total >= 100) break;
        final room = 100 - next[id]!;
        final add = room < (100 - total) ? room : (100 - total);
        next[id] = next[id]! + add;
        total += add;
      }
    }
  } else {
    reduceLowestPositive(next, chanceRatingIds, total - 100);
  }
  return next;
}

/// Convert percent chances to core `distribution` fractions.
Map<String, double> chancesToDistribution(Map<String, int> chances) => {
      for (final id in chanceIds) id: (chances[id] ?? 0) / 100.0,
    };

/// One block per 0, 10, …, 90/100% (`app.js` `CHANCE_BLOCKS`, but 0% is a
/// regular space so zeros read as empty rather than braille blank).
const chanceBlocks = ' ▁▂▃▄▅▆▇▉▀';

String chanceBlock(int pct) {
  final idx = (pct / 10).round().clamp(0, chanceBlocks.length - 1);
  return chanceBlocks[idx];
}

/// Compact block-character preview for rating chances (5★…1★, unrated).
String formatChanceBlocksFromPct(Map<String, int> chances) =>
    chanceIds.map((id) => chanceBlock(chances[id] ?? 0)).join();

/// Tooltip percents for rating chances (`30 | 20 | …`).
String formatChancePercentsFromPct(Map<String, int> chances) =>
    chanceIds.map((id) => '${chances[id] ?? 0}').join(' | ');

/// Block preview from a core `distribution` object (fractions).
String formatChanceBlocks(Object? dist) =>
    formatChanceBlocksFromPct(chancesFromDist(dist));

/// Percent tip from a core `distribution` object (fractions).
String formatChancePercents(Object? dist) =>
    formatChancePercentsFromPct(chancesFromDist(dist));
