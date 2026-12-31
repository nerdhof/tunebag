import 'package:flutter/material.dart';

/// Flutter's default Material 3 seed — keeps light mode identical to an
/// unthemed [MaterialApp].
const Color kTunebagSeedColor = Color(0xFF6750A4);

/// Which nav / chrome role an accent paints.
enum ShellAccentRole {
  /// Playlog tab.
  playlog,

  /// Cache tab + local seek / soft-skip / remote takeover Play.
  cache,

  /// Intents tab.
  intents,

  /// Catalog tab.
  catalog,

  /// Discover tab (platform artist search).
  discover,

  /// Peers + remote transport / status / seek rail.
  remote,

  /// Activity tab + warning / pending / stars.
  activity,
}

/// Cyberpunk accents tuned per brightness.
///
/// Light: deeper mid-tones so neon still reads on white surfaces.
/// Dark: brighter neons against Material dark surfaces.
/// Playlog (pink) vs Intents (blue) vs Cache (cyan) vs remote (violet) stay
/// distinct in both modes.
final class ShellAccentPalette {
  const ShellAccentPalette({
    required this.playlog,
    required this.cache,
    required this.cacheFree,
    required this.remote,
    required this.intents,
    required this.catalog,
    required this.discover,
    required this.activity,
  });

  /// Playlog tab.
  final Color playlog;

  /// Cache tab / local seek / soft-skip / remote takeover Play.
  final Color cache;

  /// Cache Total free-space bar + label (blue; distinct from cyan [cache]).
  final Color cacheFree;

  /// Peers / remote playback chrome.
  final Color remote;

  final Color intents;
  final Color catalog;

  /// Discover tab (muted steel / greyish; distinct from Intents blue).
  final Color discover;

  /// Activity tab; also warning / cache-pending / stars.
  final Color activity;

  Color get cacheCached => cache;
  Color get peers => remote;
  Color get warning => activity;
  /// Local seek / soft-skip arm / Play-here (Cache cyan).
  Color get localPlayback => cache;
  Color get remotePlayback => remote;

  Color resolve(ShellAccentRole role) => switch (role) {
        ShellAccentRole.playlog => playlog,
        ShellAccentRole.cache => cache,
        ShellAccentRole.intents => intents,
        ShellAccentRole.catalog => catalog,
        ShellAccentRole.discover => discover,
        ShellAccentRole.remote => remote,
        ShellAccentRole.activity => activity,
      };
}

/// Resolves [ShellAccentPalette] for the active theme brightness.
abstract final class ShellAccents {
  /// Light: inkier hues so accents stay readable on pale surfaces.
  static const light = ShellAccentPalette(
    playlog: Color(0xFFD81B60), // pink / hot rose
    cache: Color(0xFF008EA8), // teal-cyan
    cacheFree: Color(0xFF1565C0), // same blue as intents
    remote: Color(0xFF6A3DE8), // violet
    intents: Color(0xFF1565C0), // blue
    catalog: Color(0xFF1B9E6E), // emerald / green
    discover: Color(0xFF5C7A94), // steel / greyish
    activity: Color(0xFFC45C00), // deep amber-orange
  );

  /// Dark: neon accents against Material dark surfaces.
  static const dark = ShellAccentPalette(
    playlog: Color(0xFFFF2A6D), // pink
    cache: Color(0xFF05D9E8), // cyan
    cacheFree: Color(0xFF4C9BFF), // same blue as intents
    remote: Color(0xFFB388FF), // violet
    intents: Color(0xFF4C9BFF), // blue
    catalog: Color(0xFF34D399), // green
    discover: Color(0xFF8FA8C0), // soft steel / greyish
    activity: Color(0xFFFF8A1A), // orange
  );

  static ShellAccentPalette of(BuildContext context) =>
      ofBrightness(Theme.of(context).brightness);

  static ShellAccentPalette ofBrightness(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;

  /// Cover transport sits on the darkened disc; always use neon [dark]
  /// accents so glyphs stay bright over the already-darkened art.
  static const ShellAccentPalette cover = dark;
}

ThemeData get tunebagLightTheme => ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: kTunebagSeedColor,
        brightness: Brightness.light,
      ),
      useMaterial3: true,
    );

ThemeData get tunebagDarkTheme => ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: kTunebagSeedColor,
        brightness: Brightness.dark,
      ),
      useMaterial3: true,
    );
