/// Release line: `artist · YYYY · title` (omit year when unknown).
///
/// Same middle-dot rhythm as the Player artist/year line. Rust snapshots may
/// still send raw titles with artist/year baked in; [displayTitleCleanup]
/// strips those for display before this formatter re-adds structured fields.
String formatReleaseLabel({
  String? artist,
  String? title,
  Object? releaseYear,
}) {
  final a = (artist == null || artist.trim().isEmpty) ? 'Unknown' : artist.trim();
  final t = displayTitleCleanup(
    title,
    artist: artist,
    releaseYear: releaseYear,
  );
  final y = _formatReleaseYear(releaseYear);
  if (t.isNotEmpty && y.isNotEmpty) {
    return '$a · $y · $t';
  }
  if (t.isNotEmpty) {
    return '$a · $t';
  }
  return a;
}

/// Format from a playlog / intent-sequence / catalog mix map.
String formatReleaseLabelFromMap(Map<String, dynamic> data) => formatReleaseLabel(
      artist: data['artist'] as String?,
      title: data['title'] as String?,
      releaseYear: data['release_year'],
    );

/// Catalog browse under an artist group: `YYYY · title`, or title alone.
///
/// Display cleanup so artist/year are not duplicated inside [title].
String formatCatalogTitle(
  String? title,
  Object? releaseYear, {
  String? artist,
}) {
  final t = displayTitleCleanup(
    title,
    artist: artist,
    releaseYear: releaseYear,
  );
  final y = _formatReleaseYear(releaseYear);
  if (t.isNotEmpty && y.isNotEmpty) {
    return '$y · $t';
  }
  return t;
}

/// Display-only title cleanup (Catalog / Event data stay raw).
///
/// Strips EN/DE upload packaging tags, a matching leading artist + separator,
/// a release-type prefix (`Album - …`, `EP - …`, …), then a release-year
/// prefix (`YYYY - …`) or trailing `(YYYY)`. Leaves Live / feat / remaster /
/// soundtrack suffixes alone.
String displayTitleCleanup(
  String? title, {
  String? artist,
  Object? releaseYear,
}) {
  final original = (title ?? '').trim();
  if (original.isEmpty) {
    return '';
  }

  var text = original;

  text = _stripPackagingBrackets(text);
  text = text.replaceFirst(_trailingPackaging, '').trim();
  text = text.replaceAll(_multiSpace, ' ').trim();

  final name = (artist ?? '').trim();
  if (name.isNotEmpty) {
    final stripped = _stripArtistPrefix(text, name);
    if (stripped.isNotEmpty) {
      text = stripped;
    }
  }

  text = _stripReleaseTypePrefix(text);

  final knownYear = _formatReleaseYear(releaseYear);
  final afterYearPrefix = _stripYearPrefix(text, knownYear: knownYear);
  if (afterYearPrefix.isNotEmpty) {
    text = afterYearPrefix;
  }

  // Year-then-type forms like `2003 - Album - Title`.
  text = _stripReleaseTypePrefix(text);

  final afterYearSuffix = _stripYearSuffix(text, knownYear: knownYear);
  if (afterYearSuffix.isNotEmpty) {
    text = afterYearSuffix;
  }

  text = text.replaceAll(_multiSpace, ' ').replaceAll(_edgeSeparators, '').trim();
  return text.isEmpty ? original : text;
}

final _titleSeparator = RegExp(r'[-–—:]');
final _multiSpace = RegExp(r'\s{2,}');
final _edgeSeparators = RegExp(r'^[\s\-–—|:]+|[\s\-–—|:]+$');
final _bracketGroup = RegExp(r'[\(\[\{]([^\)\]\}]*)[\)\]\}]');

/// YouTube Music / Discogs-style release kind before the real title.
final _releaseTypePrefix = RegExp(
  r'^(Album|EP|Single|LP|Mixtape|Compilation)\s*[-–—:]\s*',
  caseSensitive: false,
);

// Optional trailing "track" covers "(OFFICIAL VISUALIZER TRACK)".
const _packagingKind =
    r'(?:lyrics?\s*video|lyric\s*videos?|music\s*video|video|audio|visuali[sz]er|version)(?:\s+track)?';

/// Entire bracket / paren inner text that is upload packaging, not song identity.
final _packagingInner = RegExp(
  r'^\s*(?:'
  r'official(?:\s+(?:hd|4k|8k|hq))?(?:\s+(?:' +
      _packagingKind +
      r'))?(?:\s+(?:hd|4k|8k|hq))?'
  r'|(?:official\s+)?(?:' +
      _packagingKind +
      r')'
  r'|audio(?:\s+only)?'
  r'|performance\s+video'
  r'|animated\s+music\s+video'
  r'|promo\s+video'
  r'|360\s+reality\s+audio\s*/\s*official\s+audio'
  r'|offizielles?(?:\s+(?:(?:musik|muisk)video|video(?:\s*[-–—]\s*refurbished\s*\d{4})?|version))?(?:\s+(?:hd|4k|8k|hq))?'
  r'|(?:hd|4k|8k|hq)\s+version'
  r'|(?:4k|8k|1080p|720p|480p|hd|hq)'
  r')\s*$',
  caseSensitive: false,
);

/// Trailing unbracketed packaging after a separator or space.
final _trailingPackaging = RegExp(
  r'(?:\s*[-–—|:]\s*|\s+)'
  r'(?:'
  r'(?:offizielles?|official)(?:\s+(?:hd|4k|8k|hq))?(?:\s+(?:' +
      _packagingKind +
      r'|(?:musik|muisk)video))?(?:\s+(?:hd|4k|8k|hq))?'
  r'|(?:official\s+)?(?:' +
      _packagingKind +
      r')'
  r'|lyric\s*videos?'
  r'|lyrics?\s*video'
  r')\s*$',
  caseSensitive: false,
);

String _stripReleaseTypePrefix(String title) {
  final match = _releaseTypePrefix.firstMatch(title);
  if (match == null) {
    return title;
  }
  final rest = title.substring(match.end).trim();
  return rest.isEmpty ? title : rest;
}

String _stripArtistPrefix(String title, String artist) {
  if (title.length < artist.length) {
    return title;
  }
  final head = title.substring(0, artist.length);
  if (head.toLowerCase() != artist.toLowerCase()) {
    return title;
  }
  var i = artist.length;
  while (i < title.length && title[i] == ' ') {
    i++;
  }
  if (i >= title.length || !_titleSeparator.hasMatch(title[i])) {
    return title;
  }
  i++;
  while (i < title.length && title[i] == ' ') {
    i++;
  }
  return title.substring(i).trim();
}

/// Remove bracket groups whose entire inner text is packaging vocabulary.
String _stripPackagingBrackets(String text) {
  var current = text;
  String? prev;
  while (prev != current) {
    prev = current;
    current = current.replaceAllMapped(_bracketGroup, (match) {
      final inner = match.group(1)!;
      if (_packagingInner.hasMatch(inner)) {
        return '';
      }
      return match.group(0)!;
    });
    current = current.replaceAll(_multiSpace, ' ').trim();
  }
  return current;
}

/// Leading `YYYY` + separator. Matches [knownYear] when set; else any 19xx/20xx.
String _stripYearPrefix(String title, {required String knownYear}) {
  final match = RegExp(r'^(\d{4})\s*[-–—:]\s*').firstMatch(title);
  if (match == null) {
    return title;
  }
  final year = match.group(1)!;
  if (!_yearAllowed(year, knownYear: knownYear)) {
    return title;
  }
  return title.substring(match.end).trim();
}

/// Trailing `(YYYY)`. Matches [knownYear] when set; else any 19xx/20xx.
String _stripYearSuffix(String title, {required String knownYear}) {
  final match = RegExp(r'\s*\((\d{4})\)\s*$').firstMatch(title);
  if (match == null) {
    return title;
  }
  final year = match.group(1)!;
  if (!_yearAllowed(year, knownYear: knownYear)) {
    return title;
  }
  return title.substring(0, match.start).trim();
}

bool _yearAllowed(String year, {required String knownYear}) {
  if (knownYear.isNotEmpty) {
    return year == knownYear;
  }
  final n = int.tryParse(year);
  if (n == null) {
    return false;
  }
  return n >= 1900 && n <= 2099;
}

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
