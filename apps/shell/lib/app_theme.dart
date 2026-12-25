import 'package:flutter/material.dart';

/// Flutter's default Material 3 seed — keeps light mode identical to an
/// unthemed [MaterialApp].
const Color kTunebagSeedColor = Color(0xFF6750A4);

/// Cyberpunk section accents: selected nav chrome + matching playback surfaces.
///
/// Local Playlog / seek → [playlog]. Peer tab / remote transport → [peers].
/// Cache pending, activity warnings, and stars share [warning].
abstract final class ShellAccents {
  /// Local Playlog tab + local seek progress.
  static const Color playlog = Color(0xFF4C9BFF);

  /// Intents tab.
  static const Color intents = Color(0xFFBB86FC);

  /// Catalog tab (greenish).
  static const Color catalog = Color(0xFF5CDB95);

  /// Peers tab + remote playing controls / status / seek rail.
  static const Color peers = Color(0xFF00E5FF);

  /// Activity tab.
  static const Color activity = Color(0xFFFF8A1A);

  /// Cache pending, WARNING logs, rating stars — same intense orange as Activity.
  static const Color warning = activity;

  static const Color localPlayback = playlog;
  static const Color remotePlayback = peers;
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
