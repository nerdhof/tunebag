/// Catalog Rejected filter chip cycle (mute hard → include → only rejected).
enum CatalogRejectedFilter {
  /// Soft + non-rejected; hard hidden (default).
  muteHard,

  /// Soft + hard + non-rejected.
  include,

  /// Soft + hard only.
  onlyRejected,
}

extension CatalogRejectedFilterCycle on CatalogRejectedFilter {
  CatalogRejectedFilter get next => switch (this) {
        CatalogRejectedFilter.muteHard => CatalogRejectedFilter.include,
        CatalogRejectedFilter.include => CatalogRejectedFilter.onlyRejected,
        CatalogRejectedFilter.onlyRejected => CatalogRejectedFilter.muteHard,
      };
}

/// Soft/hard Rejected visibility (UI-ACTIONS; 5-minute window from Reject time).
class RejectVisibility {
  static const softWindow = Duration(minutes: 5);

  static bool isRejected(Map<String, dynamic> mix) => mix['rejected'] == true;

  static DateTime? rejectedAt(Map<String, dynamic> mix) {
    final raw = mix['rejected_at'];
    if (raw is! String || raw.isEmpty) return null;
    return DateTime.tryParse(raw);
  }

  static bool isSoftRejected(Map<String, dynamic> mix, DateTime now) {
    if (!isRejected(mix)) return false;
    final at = rejectedAt(mix);
    if (at == null) return true;
    return now.difference(at) < softWindow;
  }

  static bool isHardRejected(Map<String, dynamic> mix, DateTime now) {
    if (!isRejected(mix)) return false;
    final at = rejectedAt(mix);
    if (at == null) return false;
    return now.difference(at) >= softWindow;
  }

  /// Default catalog list: hide hard-rejected; show soft-rejected muted.
  static bool visibleInCatalogDefault(
    Map<String, dynamic> mix,
    DateTime now,
  ) {
    if (!isRejected(mix)) return true;
    return !isHardRejected(mix, now);
  }
}