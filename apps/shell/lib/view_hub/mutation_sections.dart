import '../device_core/section_notice.dart' show ShellSection;

/// Shared post-mutation hard-refresh section lists for Shell surfaces.
///
/// Surfaces pick a list by verb family; they do not invent ad-hoc mixes of
/// section ids. Annotate on Player/Playlog deliberately omits [ShellSection.mixes]
/// (full `mixesSnapshot` is expensive; soft notices cover Catalog). Catalog /
/// Cache annotate own Mixes and hard-pull it.
class MutationSections {
  MutationSections._();

  /// Rate / Tag / Reject / Un-reject from Playlog or Player (no hard mixes).
  static const annotateLight = [
    ShellSection.playlog,
    ShellSection.player,
  ];

  /// Rate / Tag / Reject / Un-reject from Catalog. Still hard-pulls mixes in
  /// the background (`awaitRefresh: false`); soft notices also cover Catalog.
  static const annotateCatalog = [
    ShellSection.mixes,
    ShellSection.playlog,
    ShellSection.player,
  ];

  /// Reject from Cache (fillup touches assignments + Event feed).
  static const annotateCacheReject = [
    ShellSection.cache,
    ShellSection.mixes,
    ShellSection.playlog,
    ShellSection.player,
    ShellSection.intents,
    ShellSection.activity,
  ];

  /// Drop / Queue / Bring to front (Sequence + Playlog upcoming).
  static const sequenceEdit = [
    ShellSection.intents,
    ShellSection.playlog,
  ];

  /// Play / Pause / Stop / Skip (mesh Current + Playlog window).
  static const transport = [
    ShellSection.player,
    ShellSection.playlog,
  ];

  /// Mark played (advance + Sequence fillup).
  static const markPlayed = [
    ShellSection.player,
    ShellSection.playlog,
    ShellSection.intents,
  ];

  /// Reject Current + advance (Player / Playlog swipe / AnnotateKit on Current).
  static const rejectCurrent = [
    ShellSection.player,
    ShellSection.playlog,
  ];
}
