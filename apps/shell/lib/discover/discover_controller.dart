import 'package:flutter/foundation.dart';

import '../device_core/device_core_client.dart';
import '../view_hub/shell_view_hub.dart';

/// One platform artist hit from `artistsSearch`.
class DiscoverHit {
  const DiscoverHit({
    required this.platform,
    required this.platformId,
    required this.name,
    required this.url,
    this.imageUrl,
    this.description,
    this.followers,
    this.trackCount,
    this.inCatalog = false,
  });

  final String platform;
  final String platformId;
  final String name;
  final String url;
  final String? imageUrl;
  final String? description;
  final int? followers;
  final int? trackCount;
  final bool inCatalog;

  /// Compact "N followers · M releases" when either count is present.
  String? get statsLine {
    final parts = <String>[];
    if (followers != null) {
      parts.add('${_formatCount(followers!)} followers');
    }
    if (trackCount != null) {
      parts.add('${_formatCount(trackCount!)} releases');
    }
    if (parts.isEmpty) return null;
    return parts.join(' · ');
  }

  DiscoverHit copyWith({bool? inCatalog}) => DiscoverHit(
        platform: platform,
        platformId: platformId,
        name: name,
        url: url,
        imageUrl: imageUrl,
        description: description,
        followers: followers,
        trackCount: trackCount,
        inCatalog: inCatalog ?? this.inCatalog,
      );

  static DiscoverHit? fromJson(Map<String, dynamic> raw) {
    final url = raw['url']?.toString().trim() ?? '';
    final name = raw['name']?.toString().trim() ?? '';
    if (url.isEmpty || name.isEmpty) {
      return null;
    }
    final desc = raw['description']?.toString().trim();
    return DiscoverHit(
      platform: raw['platform']?.toString() ?? '',
      platformId: raw['platformId']?.toString() ?? '',
      name: name,
      url: url,
      imageUrl: raw['imageUrl']?.toString(),
      description: (desc == null || desc.isEmpty) ? null : desc,
      followers: _asNonNegInt(raw['followers']),
      trackCount: _asNonNegInt(raw['trackCount']),
    );
  }

  static int? _asNonNegInt(Object? raw) {
    int? n;
    if (raw is int) {
      n = raw;
    } else if (raw is num) {
      n = raw.toInt();
    } else {
      n = int.tryParse(raw?.toString() ?? '');
    }
    if (n == null || n < 0) return null;
    return n;
  }

  static String _formatCount(int n) {
    if (n >= 1000000) {
      final v = n / 1000000;
      return v >= 10 ? '${v.round()}M' : '${v.toStringAsFixed(1)}M';
    }
    if (n >= 1000) {
      final v = n / 1000;
      return v >= 10 ? '${v.round()}k' : '${v.toStringAsFixed(1)}k';
    }
    return '$n';
  }
}

/// One upload row from `artistsListUploads`.
class DiscoverUpload {
  const DiscoverUpload({
    required this.platformId,
    required this.title,
    required this.url,
    required this.durationSeconds,
    this.coverUrl,
    this.releaseYear,
    this.trackCount = 0,
  });

  final String platformId;
  final String title;
  final String url;
  final int durationSeconds;
  final String? coverUrl;
  final int? releaseYear;
  final int trackCount;

  /// Compact "title · year · duration" secondary line pieces after title.
  String? get metaLine {
    final parts = <String>[];
    if (releaseYear != null) {
      parts.add('$releaseYear');
    }
    if (durationSeconds > 0) {
      parts.add(_formatDuration(durationSeconds));
    }
    if (parts.isEmpty) return null;
    return parts.join(' · ');
  }

  static DiscoverUpload? fromJson(Map<String, dynamic> raw) {
    final title = raw['title']?.toString().trim() ?? '';
    final url = raw['url']?.toString().trim() ?? '';
    if (title.isEmpty || url.isEmpty) return null;
    return DiscoverUpload(
      platformId: raw['platformId']?.toString() ?? '',
      title: title,
      url: url,
      durationSeconds: DiscoverHit._asNonNegInt(raw['durationSeconds']) ?? 0,
      coverUrl: raw['coverUrl']?.toString(),
      releaseYear: DiscoverHit._asNonNegInt(raw['releaseYear']),
      trackCount: DiscoverHit._asNonNegInt(raw['trackCount']) ?? 0,
    );
  }

  static String _formatDuration(int seconds) {
    final h = seconds ~/ 3600;
    final m = (seconds % 3600) ~/ 60;
    if (h > 0) {
      return '${h}h ${m.toString().padLeft(2, '0')}m';
    }
    if (m > 0) {
      final s = seconds % 60;
      return s > 0 ? '${m}m ${s.toString().padLeft(2, '0')}s' : '${m}m';
    }
    return '${seconds}s';
  }
}

/// Session cache entry for a hit's upload preview.
sealed class DiscoverUploadsState {
  const DiscoverUploadsState();
}

class DiscoverUploadsLoading extends DiscoverUploadsState {
  const DiscoverUploadsLoading();
}

class DiscoverUploadsLoaded extends DiscoverUploadsState {
  const DiscoverUploadsLoaded(this.uploads);
  final List<DiscoverUpload> uploads;
}

class DiscoverUploadsError extends DiscoverUploadsState {
  const DiscoverUploadsError(this.message);
  final String message;
}

/// Ephemeral Discover search state (no ShellSection).
class DiscoverController extends ChangeNotifier {
  DiscoverController({
    required DeviceCoreClient core,
    required ShellViewHub hub,
  })  : _core = core,
        _hub = hub;

  final DeviceCoreClient _core;
  final ShellViewHub _hub;

  String _query = '';
  List<String> _platforms = <String>[];
  List<DiscoverHit> _hits = const [];
  Set<String> _catalogUrls = {};
  final Map<String, DiscoverUploadsState> _uploadsByUrl = {};
  bool _originFetch = true;
  bool _searching = false;
  bool _adding = false;
  String? _lastError;
  String? _lastNotice;

  String get query => _query;
  List<String> get platforms => List.unmodifiable(_platforms);
  List<DiscoverHit> get hits => List.unmodifiable(_hits);
  bool get originFetch => _originFetch;
  bool get searching => _searching;
  bool get adding => _adding;
  String? get lastError => _lastError;
  String? get lastNotice => _lastNotice;

  /// Session cache for expand-time upload previews (keyed by normalized URL).
  DiscoverUploadsState? uploadsFor(DiscoverHit hit) =>
      _uploadsByUrl[_normalizeUrl(hit.url)];

  void clearMessages() {
    _lastError = null;
    _lastNotice = null;
  }

  set query(String value) {
    if (_query == value) return;
    _query = value;
    notifyListeners();
  }

  set platforms(List<String> value) {
    _platforms = List<String>.from(value);
    notifyListeners();
  }

  Future<void> loadCapabilities() async {
    try {
      _originFetch = await _core.originFetchEnabled();
      await _refreshCatalogUrls();
      _lastError = null;
    } catch (e) {
      _lastError = e.toString();
    }
    notifyListeners();
  }

  Future<void> search() async {
    final q = _query.trim();
    if (!_originFetch) {
      _lastError = null;
      _lastNotice = 'Origin discovery needs a full SKU. Catalog still arrives via Peer Sync.';
      notifyListeners();
      return;
    }
    if (q.isEmpty) {
      _hits = const [];
      _uploadsByUrl.clear();
      _lastNotice = null;
      notifyListeners();
      return;
    }
    _searching = true;
    _lastError = null;
    _lastNotice = null;
    notifyListeners();
    try {
      await _refreshCatalogUrls();
      final reply = await _core.artistsSearch(
        query: q,
        platforms: _platforms.isEmpty ? null : _platforms,
      );
      final rawHits = reply['hits'];
      final parsed = <DiscoverHit>[];
      if (rawHits is List) {
        for (final item in rawHits) {
          if (item is Map) {
            final hit = DiscoverHit.fromJson(Map<String, dynamic>.from(item));
            if (hit != null) {
              parsed.add(
                hit.copyWith(inCatalog: _catalogContains(hit.url)),
              );
            }
          }
        }
      }
      _hits = parsed;
      _uploadsByUrl.clear();
    } catch (e) {
      _lastError = e.toString();
      _hits = const [];
      _uploadsByUrl.clear();
    } finally {
      _searching = false;
      notifyListeners();
    }
  }

  /// Lazy-load upload preview for [hit] on expand. No-op when cached or loading.
  Future<void> ensureUploads(DiscoverHit hit) async {
    if (!_originFetch) return;
    final key = _normalizeUrl(hit.url);
    final existing = _uploadsByUrl[key];
    if (existing is DiscoverUploadsLoading || existing is DiscoverUploadsLoaded) {
      return;
    }
    _uploadsByUrl[key] = const DiscoverUploadsLoading();
    notifyListeners();
    try {
      final reply = await _core.artistsListUploads(url: hit.url);
      final raw = reply['uploads'];
      final uploads = <DiscoverUpload>[];
      if (raw is List) {
        for (final item in raw) {
          if (item is Map) {
            final u = DiscoverUpload.fromJson(Map<String, dynamic>.from(item));
            if (u != null) uploads.add(u);
          }
        }
      }
      _uploadsByUrl[key] = DiscoverUploadsLoaded(uploads);
    } catch (e) {
      _uploadsByUrl[key] = DiscoverUploadsError(e.toString());
    }
    notifyListeners();
  }

  Future<bool> addHit(DiscoverHit hit) async {
    if (!_originFetch || hit.inCatalog || _adding) {
      return false;
    }
    _adding = true;
    _lastError = null;
    _lastNotice = null;
    notifyListeners();
    try {
      final reply = await _hub.runMutation<Map<String, dynamic>>(
        invoke: () async {
          final raw = await _core.artistsAdd([hit.url]);
          return Map<String, dynamic>.from(raw);
        },
        hardSections: const [ShellSection.mixes],
      );
      if (reply['busy'] == true) {
        _lastNotice = 'Artist ingest already running — try again in a moment.';
        return false;
      }
      _catalogUrls.add(_normalizeUrl(hit.url));
      _hits = [
        for (final h in _hits)
          h.url == hit.url ? h.copyWith(inCatalog: true) : h,
      ];
      _lastNotice = 'Adding ${hit.name}…';
      return true;
    } catch (e) {
      _lastError = e.toString();
      return false;
    } finally {
      _adding = false;
      notifyListeners();
    }
  }

  Future<void> addUrls(List<String> urls) async {
    final cleaned = [
      for (final u in urls)
        if (u.trim().isNotEmpty) u.trim(),
    ];
    if (cleaned.isEmpty || !_originFetch) return;
    _adding = true;
    _lastError = null;
    _lastNotice = null;
    notifyListeners();
    try {
      final reply = await _hub.runMutation<Map<String, dynamic>>(
        invoke: () async {
          final raw = await _core.artistsAdd(cleaned);
          return Map<String, dynamic>.from(raw);
        },
        hardSections: const [ShellSection.mixes],
      );
      if (reply['busy'] == true) {
        _lastNotice = 'Artist ingest already running — try again in a moment.';
      } else {
        for (final u in cleaned) {
          _catalogUrls.add(_normalizeUrl(u));
        }
        _hits = [
          for (final h in _hits)
            _catalogContains(h.url) ? h.copyWith(inCatalog: true) : h,
        ];
        _lastNotice = 'Adding ${cleaned.length} artist URL(s)…';
      }
    } catch (e) {
      _lastError = e.toString();
    } finally {
      _adding = false;
      notifyListeners();
    }
  }

  Future<void> _refreshCatalogUrls() async {
    final snap = await _core.artistsSnapshot();
    final artists = snap['artists'];
    final urls = <String>{};
    if (artists is List) {
      for (final item in artists) {
        if (item is Map && item['url'] != null) {
          urls.add(_normalizeUrl(item['url'].toString()));
        }
      }
    }
    _catalogUrls = urls;
  }

  bool _catalogContains(String url) => _catalogUrls.contains(_normalizeUrl(url));

  /// Match Rust `normalize_artist_url`: YouTube → `…/releases`, Bandcamp → `…/music`.
  /// Lowercased so catalog `/@NIN/releases` matches search `/@NIN`.
  static String _normalizeUrl(String url) {
    final trimmed = url.trim();
    final youtube = _youtubeCanonical(trimmed);
    if (youtube != null) return youtube;
    final bandcamp = _bandcampCanonical(trimmed);
    if (bandcamp != null) return bandcamp;
    var u = trimmed;
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u.toLowerCase();
  }

  static final _youtubeHosts = RegExp(
    r'^(?:www\.|m\.|music\.)?youtube\.com$|^youtu\.be$',
    caseSensitive: false,
  );
  static const _youtubeTabs = {
    '',
    'releases',
    'videos',
    'playlists',
    'featured',
    'about',
    'streams',
    'shorts',
  };

  /// `https://www.youtube.com{/@handle|/channel/…|/c/…|/user/…}/releases`, or null.
  static String? _youtubeCanonical(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return null;
    final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
    if (!_youtubeHosts.hasMatch(host) && !host.endsWith('.youtube.com')) {
      return null;
    }
    final parts = uri.pathSegments.where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return null;
    final head = parts.first;
    final tabOk = (int idx) {
      final tab = idx < parts.length ? parts[idx].toLowerCase() : '';
      return _youtubeTabs.contains(tab);
    };
    String? channelPath;
    if (head.startsWith('@') && tabOk(1)) {
      channelPath = '/$head';
    } else if (head.toLowerCase() == 'channel' &&
        parts.length >= 2 &&
        tabOk(2)) {
      channelPath = '/channel/${parts[1]}';
    } else if ((head.toLowerCase() == 'c' || head.toLowerCase() == 'user') &&
        parts.length >= 2 &&
        tabOk(2)) {
      channelPath = '/${head.toLowerCase()}/${parts[1]}';
    }
    if (channelPath == null) return null;
    return 'https://www.youtube.com$channelPath/releases'.toLowerCase();
  }

  /// `{scheme}://{artist}.bandcamp.com/music`, or null.
  static String? _bandcampCanonical(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return null;
    final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
    if (!host.endsWith('.bandcamp.com') || host == 'bandcamp.com') {
      return null;
    }
    final path = uri.path.toLowerCase().replaceAll(RegExp(r'/+$'), '');
    if (path.isNotEmpty && path != '/music') return null;
    final scheme = uri.scheme.isEmpty ? 'https' : uri.scheme.toLowerCase();
    return '$scheme://$host/music';
  }
}
