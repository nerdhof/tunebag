import '../device_core/device_core_client.dart';
import '../shared/reject_visibility.dart';

class CatalogController {
  CatalogController({required DeviceCoreClient core}) : _core = core;

  final DeviceCoreClient _core;

  List<Map<String, dynamic>> mixes = [];
  List<Map<String, dynamic>> artists = [];
  String filter = '';
  bool showRejectedOnly = false;
  String? pendingMixId;
  bool originFetch = true;

  Iterable<Map<String, dynamic>> get visibleMixes {
    final now = DateTime.now();
    return mixes.where((mix) {
      final title = (mix['title'] as String? ?? '').toLowerCase();
      final tags = (mix['tags'] as List?)?.join(' ').toLowerCase() ?? '';
      if (filter.isNotEmpty &&
          !title.contains(filter.toLowerCase()) &&
          !tags.contains(filter.toLowerCase())) {
        return false;
      }
      if (showRejectedOnly) {
        return RejectVisibility.isRejected(mix);
      }
      return RejectVisibility.visibleInCatalogDefault(mix, now);
    });
  }

  Future<void> refresh() async {
    originFetch = await _core.originFetchEnabled();
    final mixSnap = await _core.mixesSnapshot();
    final artistSnap = await _core.artistsSnapshot();
    mixes = _asMaps(mixSnap['mixes']);
    artists = _asMaps(artistSnap['artists']);
  }

  Future<void> rate(String mixId, int stars) async {
    pendingMixId = mixId;
    await _core.mixRate(mixId, stars);
    await refresh();
    pendingMixId = null;
  }

  Future<void> reject(String mixId) async {
    await _core.mixReject(mixId);
    await refresh();
  }

  Future<void> unreject(String mixId) async {
    await _core.mixUnreject(mixId);
    await refresh();
  }

  Future<void> tag(String mixId, String tag) async {
    await _core.mixTag(mixId, tag);
    await refresh();
  }

  Future<List<Map<String, dynamic>>> matchingIntents(String mixId) async {
    final snap = await _core.mixMatchingIntents(mixId);
    return _asMaps(snap['intents']);
  }

  Future<void> queue({
    required String mixId,
    required String intentId,
    required String position,
  }) async {
    await _core.intentSequenceQueue(
      intentId: intentId,
      mixId: mixId,
      position: position,
    );
  }

  Future<void> addArtists(List<String> urls) async {
    await _core.artistsAdd(urls);
    await refresh();
  }

  Future<void> refreshArtists({List<String>? artistIds}) async {
    await _core.artistsRefresh(artistIds: artistIds);
    await refresh();
  }

  Future<void> deleteArtist(String artistId) async {
    await _core.artistDelete(artistId);
    await refresh();
  }

  List<Map<String, dynamic>> _asMaps(Object? raw) {
    if (raw is! List) return [];
    return raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }
}