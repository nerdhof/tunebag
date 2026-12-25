/// Device core's transport choice as the Shell applies it. Core chooses; the
/// Shell only decodes (ADR-0013). Each core reply shape reads into one
/// [Transport].
library;

import '../device_core/playback_core_client.dart';

/// What the Shell does with a [Transport].
enum TransportApply {
  /// Nothing to decode.
  stop,

  /// Core already armed transport (and yielded Peers): decode what it chose.
  loadArmed,

  /// The Shell arms with `beginTransport`, then decodes.
  loadUnarmed,
}

class Transport {
  const Transport._(
    this.apply, {
    this.intentId,
    this.mixId,
    this.positionSeconds,
    this.holdPlayhead = false,
    this.outgoingSilent = false,
    this.message,
  });

  /// A Shell gesture core has not armed yet. [positionSeconds] is an explicit
  /// start (seek / restart); core picks the position when it is null.
  const Transport.loadUnarmed({
    required String intentId,
    required String mixId,
    double? positionSeconds,
    bool holdPlayhead = false,
  }) : this._(
          TransportApply.loadUnarmed,
          intentId: intentId,
          mixId: mixId,
          positionSeconds: positionSeconds,
          holdPlayhead: holdPlayhead,
        );

  /// Core already armed; [positionSeconds] is where it armed, or null to decode
  /// from its stored Playhead.
  const Transport.loadArmed({
    required String intentId,
    required String mixId,
    double? positionSeconds,
  }) : this._(
          TransportApply.loadArmed,
          intentId: intentId,
          mixId: mixId,
          positionSeconds: positionSeconds,
        );

  /// `playIntent` / `resumeListening` / `previousRestore` reply. [intentId]
  /// applies when the reply names none.
  factory Transport.fromReply(
    Map<String, dynamic> reply, {
    String? intentId,
  }) =>
      Transport._chosen(
        playing: reply['playing'] == true,
        intentId: reply['intentId'] as String? ?? intentId,
        mixId: reply['mixId'] as String?,
        positionSeconds: (reply['positionSeconds'] as num?)?.toDouble(),
        message: reply['message'] as String?,
      );

  /// Mark played / Skip / Reject reply.
  factory Transport.fromAdvance(
    AdvanceReply reply, {
    required String intentId,
  }) =>
      Transport._chosen(
        playing: reply.playing,
        intentId: intentId,
        mixId: reply.mixId,
        outgoingSilent: true,
        message: reply.message,
      );

  /// `reportReleaseEnd` reply: `outcome` says whether core armed what is next.
  factory Transport.fromReleaseEnd(
    Map<String, dynamic> end, {
    String? intentId,
  }) {
    final outcome = end['outcome'];
    return Transport._chosen(
      playing: outcome == 'track_advance' || outcome == 'release_continue',
      intentId: intentId,
      mixId: end['mixId'] as String?,
      positionSeconds: (end['positionSeconds'] as num?)?.toDouble(),
      outgoingSilent: true,
    );
  }

  /// Core's choice: decode it when armed and fully named, else stop.
  factory Transport._chosen({
    required bool playing,
    required String? intentId,
    required String? mixId,
    double? positionSeconds,
    bool outgoingSilent = false,
    String? message,
  }) =>
      Transport._(
        playing && intentId != null && mixId != null
            ? TransportApply.loadArmed
            : TransportApply.stop,
        intentId: intentId,
        mixId: mixId,
        positionSeconds: positionSeconds,
        outgoingSilent: outgoingSilent,
        message: message,
      );

  final TransportApply apply;

  /// Non-null, like [mixId], unless [apply] is [TransportApply.stop].
  final String? intentId;

  /// Mesh Current. On [TransportApply.stop], null means there is none to keep.
  final String? mixId;

  /// Album-timeline start.
  final double? positionSeconds;

  /// Resume an unstopped Release at its stored Playhead whatever its age.
  final bool holdPlayhead;

  /// The outgoing decode is already stopped or finished, so [mixId] is Current
  /// even before (or without) a load.
  final bool outgoingSilent;

  /// Core's note on why there is nothing to decode.
  final String? message;
}
