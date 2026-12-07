/// Host→Dart push seam: coalesced Device section ids (ADR-0013, ViewNoticeBus).
///
/// The host sends JSON `{"section": "<id>"}` only. Catalog / Event payloads
/// never ride this channel; consumers pull snapshots with invokes.
library;

import 'dart:convert';

/// Section ids the Device core pushes (same set as companion view notices).
const deviceCoreSectionIds = <String>{
  'mixes',
  'playlog',
  'intents',
  'peers',
  'cache',
  'activity',
  'pairing_session',
  'player',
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
