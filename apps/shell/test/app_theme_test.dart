import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/app_theme.dart';

void main() {
  Future<ThemeData> pumpUnderBrightness(
    WidgetTester tester,
    Brightness platformBrightness,
  ) async {
    tester.binding.platformDispatcher.platformBrightnessTestValue =
        platformBrightness;
    addTearDown(
      tester.binding.platformDispatcher.clearPlatformBrightnessTestValue,
    );

    late ThemeData captured;
    await tester.pumpWidget(
      MaterialApp(
        theme: tunebagLightTheme,
        darkTheme: tunebagDarkTheme,
        themeMode: ThemeMode.system,
        home: Builder(
          builder: (context) {
            captured = Theme.of(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    return captured;
  }

  testWidgets('ThemeMode.system follows light platform brightness',
      (tester) async {
    final theme = await pumpUnderBrightness(tester, Brightness.light);
    expect(theme.brightness, Brightness.light);
    expect(theme.colorScheme.brightness, Brightness.light);
  });

  testWidgets('ThemeMode.system follows dark platform brightness',
      (tester) async {
    final theme = await pumpUnderBrightness(tester, Brightness.dark);
    expect(theme.brightness, Brightness.dark);
    expect(theme.colorScheme.brightness, Brightness.dark);
  });

  test('light and dark schemes differ on surface/onSurface', () {
    expect(
      tunebagLightTheme.colorScheme.surface,
      isNot(tunebagDarkTheme.colorScheme.surface),
    );
    expect(
      tunebagLightTheme.colorScheme.onSurface,
      isNot(tunebagDarkTheme.colorScheme.onSurface),
    );
  });

  test('shell accents keep local blue / peer cyan / shared warning orange', () {
    expect(ShellAccents.localPlayback, ShellAccents.playlog);
    expect(ShellAccents.remotePlayback, ShellAccents.peers);
    expect(ShellAccents.warning, ShellAccents.activity);
    expect(ShellAccents.playlog, isNot(ShellAccents.peers));
    expect(ShellAccents.intents, isNot(ShellAccents.catalog));
  });
}
