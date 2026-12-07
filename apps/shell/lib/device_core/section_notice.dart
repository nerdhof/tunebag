/// Host→Dart push seam: coalesced Device section ids (ADR-0013, ViewNoticeBus).
///
/// The host sends JSON `{"section": "<id>"}` only. Catalog / Event payloads
/// never ride this channel; consumers pull snapshots with invokes.
library;

import 'dart:convert';

/// Device section ids (same set as companion view notices; Python
/// `UIViewSection`). **The** one list in Dart: [deviceCoreSectionIds] and the
/// hub's `ShellSection` both derive from it; `tests/` pins it to the host.
enum ShellSection {
  mixes('mixes'),
  playlog('playlog'),
  intents('intents'),
  peers('peers'),
  cache('cache'),
  activity('activity'),
  pairingSession('pairing_session'),
  player('player');

  const ShellSection(this.id);

  /// Wire id pushed by the Device core host.
  final String id;

  static ShellSection? fromId(String id) {
    for (final section in values) {
      if (section.id == id) {
        return section;
      }
    }
    return null;
  }
}

/// Section ids the Device core pushes.
final Set<String> deviceCoreSectionIds = {
  for (final section in ShellSection.values) section.id,
};

/// Decode one EventChannel event into a section id.
///
/// Accepts the host JSON string or an already-decoded map. Throws
/// [FormatException] on anything else (a malformed push is a host bug).
String parseSectionNotice(Object? event) {
  final Object? decoded = event is String ? jsonDecode(event) : event;
  if (decoded is! Map) {
    throw FormatException('section notice must be a JSON object', event);
  }
  final section = decoded['section'];
  if (section is! String || section.isEmpty) {
    throw FormatException('section notice missing "section" id', event);
  }
  return section;
}
