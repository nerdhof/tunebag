/// Helpers for MethodChannel maps (`_Map<Object?, Object?>` ≠ `Map<String, dynamic>`).
library;

typedef CoreJson = Map<String, dynamic>;

CoreJson? asCoreJson(Object? raw) {
  if (raw is Map) {
    return Map<String, dynamic>.from(raw);
  }
  return null;
}

List<CoreJson> asCoreJsonList(Object? raw) {
  if (raw is! List) {
    return const [];
  }
  return [
    for (final item in raw)
      if (item is Map) Map<String, dynamic>.from(item),
  ];
}
