import 'package:flutter/material.dart';

import 'tokens.dart';

export 'tokens.dart';

/// As cores do DropWith no tema actual (ver design/tokens.json).
class DwTheme extends ThemeExtension<DwTheme> {
  const DwTheme(this.colors);

  final DwColors colors;

  @override
  DwTheme copyWith() => this;

  @override
  DwTheme lerp(DwTheme? other, double t) =>
      other == null || t < 0.5 ? this : other;
}

extension DwContext on BuildContext {
  DwColors get dw =>
      Theme.of(this).extension<DwTheme>()?.colors ??
      (Theme.of(this).brightness == Brightness.dark
          ? DwColors.dark
          : DwColors.light);

  /// Duracao de uma animacao, ou zero se o sistema pede movimento reduzido.
  Duration motion(Duration duration) =>
      MediaQuery.disableAnimationsOf(this) ? Duration.zero : duration;
}

/// Algarismos de largura fixa: os numeros do progresso nao dancam.
const tabular = [FontFeature.tabularFigures()];

ThemeData dropwithTheme(Brightness brightness) {
  final c = brightness == Brightness.dark ? DwColors.dark : DwColors.light;
  final scheme =
      ColorScheme.fromSeed(
        seedColor: c.primary,
        brightness: brightness,
      ).copyWith(
        primary: c.primary,
        onPrimary: c.onPrimary,
        secondary: c.accent,
        surface: c.bg,
        onSurface: c.text,
        onSurfaceVariant: c.dim,
        surfaceContainerLowest: c.bg,
        surfaceContainerLow: c.surface,
        surfaceContainer: c.surface,
        surfaceContainerHigh: c.elevated,
        surfaceContainerHighest: c.elevated,
        secondaryContainer: c.accentSoft,
        onSecondaryContainer: c.text,
        outline: c.border,
        outlineVariant: c.border,
        error: c.error,
      );
  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    fontFamily: 'Inter',
    scaffoldBackgroundColor: c.bg,
    extensions: [DwTheme(c)],
  );
  final small = BorderRadius.circular(DwRadius.small);
  final buttonShape = RoundedRectangleBorder(borderRadius: small);
  const buttonText = TextStyle(
    fontFamily: 'Inter',
    fontSize: 14,
    fontWeight: FontWeight.w600,
  );
  return base.copyWith(
    textTheme: base.textTheme.copyWith(
      headlineSmall: base.textTheme.headlineSmall?.copyWith(
        fontSize: 24,
        fontWeight: FontWeight.w600,
      ),
      titleMedium: base.textTheme.titleMedium?.copyWith(
        fontSize: 16,
        fontWeight: FontWeight.w600,
      ),
      titleSmall: base.textTheme.titleSmall?.copyWith(
        fontSize: 15,
        fontWeight: FontWeight.w600,
      ),
      bodyMedium: base.textTheme.bodyMedium?.copyWith(fontSize: 14),
      bodySmall: base.textTheme.bodySmall?.copyWith(
        fontSize: 12.5,
        color: c.dim,
      ),
    ),
    cardTheme: CardThemeData(
      color: c.surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DwRadius.medium),
        side: BorderSide(color: c.border),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.elevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DwRadius.large),
        side: BorderSide(color: c.border),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.elevated,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(DwRadius.large),
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: buttonShape,
        textStyle: buttonText,
        minimumSize: const Size(0, 44),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: buttonShape,
        textStyle: buttonText,
        foregroundColor: c.text,
        side: BorderSide(color: c.border),
        minimumSize: const Size(0, 44),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: buttonShape,
        textStyle: buttonText,
        foregroundColor: c.accent,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.ghost,
      border: OutlineInputBorder(
        borderRadius: small,
        borderSide: BorderSide(color: c.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: small,
        borderSide: BorderSide(color: c.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: small,
        borderSide: BorderSide(color: c.accent, width: 1.5),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      indicatorColor: c.accentSoft,
      height: 68,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => TextStyle(
          fontFamily: 'Inter',
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: states.contains(WidgetState.selected) ? c.text : c.dim,
        ),
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          size: 22,
          color: states.contains(WidgetState.selected) ? c.accent : c.dim,
        ),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: c.elevated,
      contentTextStyle: TextStyle(fontFamily: 'Inter', color: c.text),
      actionTextColor: c.accent,
      shape: RoundedRectangleBorder(
        borderRadius: small,
        side: BorderSide(color: c.border),
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: c.accent,
      linearTrackColor: c.ghost,
      linearMinHeight: 6,
      borderRadius: BorderRadius.circular(3),
    ),
    dividerTheme: DividerThemeData(color: c.border, space: 1, thickness: 1),
    popupMenuTheme: PopupMenuThemeData(
      color: c.elevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DwRadius.medium),
        side: BorderSide(color: c.border),
      ),
    ),
    switchTheme: SwitchThemeData(
      trackColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected) ? c.primary : c.ghost,
      ),
      thumbColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected) ? c.onPrimary : c.dim,
      ),
    ),
  );
}
