import 'package:flutter/material.dart';

/// Flutter's default Material 3 seed — keeps light mode identical to an
/// unthemed [MaterialApp].
const Color kTunebagSeedColor = Color(0xFF6750A4);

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
