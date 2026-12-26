import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';

import 'bridge/bridge_manager.dart';
import 'features/logcat/pages/logcat_page.dart';
import 'core/theme/palette.dart';
import 'core/theme/theme_pref.dart';

/// Root application widget configuring themes and initial routes.
///
/// Also owns the embedded bridge's lifetime: screens may come and go, but the
/// bridge runs until the app ends.
class LogcatApp extends StatefulWidget {
  const LogcatApp({super.key});

  @override
  State<LogcatApp> createState() => _LogcatAppState();
}

class _LogcatAppState extends State<LogcatApp> {
  AppThemeChoice _themeChoice = AppThemeChoice.androidStudio;
  bool _userChangedTheme = false;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        // Quitting does not dispose widgets, and adb, scrcpy or a recording
        // on the device would keep running without this.
        await stopBridge();
        return AppExitResponse.exit;
      },
    );
    loadThemeChoice().then((choice) {
      if (mounted && !_userChangedTheme) setState(() => _themeChoice = choice);
    });
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    unawaited(stopBridge());
    super.dispose();
  }

  void _setThemeChoice(AppThemeChoice choice) {
    _userChangedTheme = true;
    setState(() => _themeChoice = choice);
    saveThemeChoice(choice);
  }

  @override
  Widget build(BuildContext context) {
    final darkPalette = switch (_themeChoice) {
      AppThemeChoice.vsDark => kVsDarkPalette,
      AppThemeChoice.darkModern => kDarkModernPalette,
      _ => kAndroidStudioPalette,
    };

    return MaterialApp(
      title: 'ThruWire',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(Brightness.light, kLightPalette),
      darkTheme: buildAppTheme(Brightness.dark, darkPalette),
      themeMode: switch (_themeChoice) {
        AppThemeChoice.system => ThemeMode.system,
        AppThemeChoice.light => ThemeMode.light,
        AppThemeChoice.androidStudio ||
        AppThemeChoice.darkModern ||
        AppThemeChoice.vsDark => ThemeMode.dark,
      },
      home: LogcatPage(
        themeChoice: _themeChoice,
        onThemeChoice: _setThemeChoice,
      ),
    );
  }
}
