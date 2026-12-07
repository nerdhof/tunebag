/// Companion-style release line: `artist - YYYY - title` (omit year when unknown).
///
/// Matches `formatReleaseLabel` in `src/tunebag/static/app.js`. Core snapshots
/// already send cleaned [title] (no artist prefix) plus separate `artist` /
/// `release_year` fields.
String formatReleaseLabel({
  String? artist,
  String? title,
  Object? releaseYear,
}) {
  final a = (artist == null || artist.trim().isEmpty) ? 'Unknown' : artist.trim();
  final t = (title ?? '').trim();
  final y = _formatReleaseYear(releaseYear);
  if (t.isNotEmpty && y.isNotEmpty) {
    return '$a - $y - $t';
  }
  if (t.isNotEmpty) {
    return '$a - $t';
  }
  return a;
}

/// Format from a playlog / intent-sequence / catalog mix map.
String formatReleaseLabelFromMap(Map<String, dynamic> data) => formatReleaseLabel(
      artist: data['artist'] as String?,
      title: data['title'] as String?,
      releaseYear: data['release_year'],
    );

String _formatReleaseYear(Object? releaseYear) {
  if (releaseYear == null) {
    return '';
  }
  if (releaseYear is num) {
    return '${releaseYear.truncate()}';
  }
  final parsed = num.tryParse(releaseYear.toString().trim());
  if (parsed == null) {
    return '';
  }
  return '${parsed.truncate()}';
}
