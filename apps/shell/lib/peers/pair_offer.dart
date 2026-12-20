import 'dart:convert';

/// Ephemeral pairing offer encoded in the host QR (companion / Shell parity).
class EphemeralPairOffer {
  const EphemeralPairOffer({
    required this.url,
    required this.pin,
    this.sessionId,
  });

  final String url;
  final String pin;
  final String? sessionId;
}

/// Parse a scanned QR payload. Returns null when not a v2 ephemeral offer.
EphemeralPairOffer? tryParseEphemeralPairOffer(String raw) {
  Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    return null;
  }
  if (decoded is! Map) {
    return null;
  }
  final map = Map<String, dynamic>.from(decoded);
  if (map['v'] != 2) {
    return null;
  }
  final url = map['url'];
  final pin = map['pin'];
  if (url is! String || url.isEmpty) {
    return null;
  }
  if (pin is! String || pin.isEmpty) {
    return null;
  }
  final sessionId = map['session_id'];
  return EphemeralPairOffer(
    url: url,
    pin: pin,
    sessionId: sessionId is String && sessionId.isNotEmpty ? sessionId : null,
  );
}
