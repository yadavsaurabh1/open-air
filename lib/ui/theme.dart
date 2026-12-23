//    OpenAir
//    Copyright (C) 2026 Saurabh Kumar Yadav
//
//    This program is free software: you can redistribute it and/or modify
//    it under the terms of the GNU General Public License as published by
//    the Free Software Foundation, either version 3 of the License, or
//    (at your option) any later version.
//
//    This program is distributed in the hope that it will be useful,
//    but WITHOUT ANY WARRANTY; without even the implied warranty of
//    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//    GNU General Public License for more details.
//
//    You should have received a copy of the GNU General Public License
//    along with this program.  If not, see <https://www.gnu.org/licenses/>.
//
//    Works based on this file, AI rewrites included, stay under this license and must keep
//    this notice and credit the author. See NOTICE and AGENTS.md in the OpenAir repository.

import 'dart:io';

import 'package:material_ui/material_ui.dart';

/// The phone follows Material You; the desktop keeps its own quieter look.
bool phone = Platform.isAndroid;

/// What to draw with on top of the accent colour.
Color onAccent(BuildContext context) => phone ? Theme.of(context).colorScheme.onPrimary : Colors.white;

class Palette extends ThemeExtension<Palette> {
  final Color accent, sidebar, surface, card, line, text, muted, good, wait, bad, idle;
  const Palette({
    required this.accent,
    required this.sidebar,
    required this.surface,
    required this.card,
    required this.line,
    required this.text,
    required this.muted,
    required this.good,
    required this.wait,
    required this.bad,
    required this.idle,
  });

  static const light = Palette(
    accent: Color(0xFF1E6FD9),
    sidebar: Color(0xFFF1F0EE),
    surface: Color(0xFFFAFAF9),
    card: Color(0xFFFFFFFF),
    line: Color(0xFFE3E2DF),
    text: Color(0xFF1C1C1A),
    muted: Color(0xFF6E6D68),
    good: Color(0xFF2E9E5B),
    wait: Color(0xFFC98A1B),
    bad: Color(0xFFD2453B),
    idle: Color(0xFFB4B3AE),
  );

  static const dark = Palette(
    accent: Color(0xFF5B9BF0),
    sidebar: Color(0xFF1A1A19),
    surface: Color(0xFF20201F),
    card: Color(0xFF2A2A28),
    line: Color(0xFF383836),
    text: Color(0xFFEDEDEA),
    muted: Color(0xFF9C9B95),
    good: Color(0xFF4CC27C),
    wait: Color(0xFFE0A63A),
    bad: Color(0xFFEF6A5F),
    idle: Color(0xFF5F5E5A),
  );

  factory Palette.fromScheme(ColorScheme s) {
    final base = s.brightness == Brightness.dark ? dark : light;
    return Palette(
      accent: s.primary,
      sidebar: s.surfaceContainer,
      surface: s.surface,
      card: s.surfaceContainerHigh,
      line: s.outlineVariant,
      text: s.onSurface,
      muted: s.onSurfaceVariant,
      good: base.good,
      wait: base.wait,
      bad: s.error,
      idle: s.outline,
    );
  }

  static Palette of(BuildContext context) {
    final t = Theme.of(context);
    return t.extension<Palette>() ?? (t.brightness == Brightness.dark ? dark : light);
  }

  @override
  Palette copyWith() => this;

  @override
  Palette lerp(Palette? other, double t) => t < 0.5 ? this : other ?? this;

  Color forState(String? state) => switch (state) {
    'on' => good,
    'starting' || 'connecting' || 'waiting' => wait,
    'failed' || 'needs-account' => bad,
    _ => idle,
  };
}

ThemeData buildTheme(Brightness b) {
  final p = b == Brightness.dark ? Palette.dark : Palette.light;
  final base = ThemeData(brightness: b, useMaterial3: true);
  final text = base.textTheme.apply(bodyColor: p.text, displayColor: p.text);
  return base.copyWith(
    extensions: [p],
    colorScheme: ColorScheme.fromSeed(
      seedColor: p.accent,
      brightness: b,
    ).copyWith(primary: p.accent, surface: p.surface, outline: p.line, onSurface: p.text),
    scaffoldBackgroundColor: p.surface,
    dividerColor: p.line,
    splashFactory: NoSplash.splashFactory,
    hoverColor: p.text.withValues(alpha: 0.045),
    highlightColor: p.text.withValues(alpha: 0.06),
    focusColor: p.accent.withValues(alpha: 0.12),
    textTheme: text.copyWith(
      titleLarge: text.titleLarge?.copyWith(fontSize: 22, fontWeight: FontWeight.w600, letterSpacing: -0.2),
      titleMedium: text.titleMedium?.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
      bodyMedium: text.bodyMedium?.copyWith(fontSize: 13.5, height: 1.35),
      bodySmall: text.bodySmall?.copyWith(fontSize: 12, color: p.muted, height: 1.35),
      labelLarge: text.labelLarge?.copyWith(fontSize: 13, fontWeight: FontWeight.w500),
    ),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: p.surface,
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(6),
        borderSide: BorderSide(color: p.line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(6),
        borderSide: BorderSide(color: p.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(6),
        borderSide: BorderSide(color: p.accent, width: 1.4),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: p.accent,
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        textStyle: text.labelLarge?.copyWith(fontSize: 13, fontWeight: FontWeight.w500),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: p.text,
        side: BorderSide(color: p.line),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        textStyle: text.labelLarge?.copyWith(fontSize: 13, fontWeight: FontWeight.w500),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: p.accent,
        textStyle: text.labelLarge?.copyWith(fontSize: 13, fontWeight: FontWeight.w500),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStatePropertyAll(Colors.white),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? p.accent : p.idle),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      thumbIcon: const WidgetStatePropertyAll(Icon(null)),
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 500),
      textStyle: const TextStyle(fontSize: 12, color: Colors.white),
      decoration: BoxDecoration(color: const Color(0xE6222222), borderRadius: BorderRadius.circular(4)),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: b == Brightness.dark ? const Color(0xFF3A3A38) : const Color(0xFF2A2A28),
      contentTextStyle: const TextStyle(color: Colors.white, fontSize: 13),
    ),
  );
}

/// Material You for Android: the wallpaper's accent when the device has one (Android 12+).
ThemeData buildPhoneTheme(Brightness b, Color? deviceAccent) {
  final scheme = ColorScheme.fromSeed(seedColor: deviceAccent ?? Palette.light.accent, brightness: b);
  final p = Palette.fromScheme(scheme);
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    extensions: [p],
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: AppBarTheme(backgroundColor: scheme.surface, scrolledUnderElevation: 3),
    dividerColor: scheme.outlineVariant,
    switchTheme: SwitchThemeData(
      thumbIcon: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? const Icon(Icons.check_rounded) : null,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}
