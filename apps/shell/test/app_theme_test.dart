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

  test('shell accents: playlog pink ≠ intents blue ≠ cache cyan ≠ remote violet',
      () {
    expect(ShellAccents.light.localPlayback, ShellAccents.light.playlog);
    expect(ShellAccents.light.remotePlayback, ShellAccents.light.peers);
    expect(ShellAccents.light.warning, ShellAccents.light.activity);
    expect(ShellAccents.light.cacheCached, ShellAccents.light.cache);

    expect(ShellAccents.light.playlog, isNot(ShellAccents.light.intents));
    expect(ShellAccents.light.playlog, isNot(ShellAccents.light.cache));
    expect(ShellAccents.light.playlog, isNot(ShellAccents.light.remote));
    expect(ShellAccents.light.intents, isNot(ShellAccents.light.cache));
    expect(ShellAccents.light.cache, isNot(ShellAccents.light.remote));
    expect(ShellAccents.dark.playlog, isNot(ShellAccents.dark.intents));
    expect(ShellAccents.dark.playlog, isNot(ShellAccents.dark.cache));
    expect(ShellAccents.light.playlog, isNot(ShellAccents.dark.playlog));
    expect(ShellAccents.light.cacheFree, ShellAccents.light.intents);

    expect(
      ShellAccents.ofBrightness(Brightness.light),
      same(ShellAccents.light),
    );
    expect(
      ShellAccents.ofBrightness(Brightness.dark),
      same(ShellAccents.dark),
    );
    expect(ShellAccents.cover, same(ShellAccents.dark));
  });
}
