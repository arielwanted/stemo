// Mundo visual «Focos de escenario»: escenario a oscuras, cada pista es un foco de su color.
import '../i18n.dart';

import 'package:flutter/material.dart';

import '../engine/stem_player.dart';

/// Elección del usuario: seguir al sistema, claro u oscuro.
enum AppThemeMode {
  dark,
  light,
  system;

  String get label => switch (this) {
    dark => tr('Oscuro', 'Dark'),
    light => tr('Claro', 'Light'),
    system => tr('Sistema', 'System'),
  };
}

/// Colores de la app. Son getters (no constantes) porque cambian con el modo; al cambiarlo,
/// `OpenStemsApp` repinta todo el árbol. El oscuro es el original; el claro mantiene los
/// mismos contrastes (texto 4,5:1 o más; las pistas son más oscuras para verse sobre claro).
abstract final class Palette {
  /// Lo fija `OpenStemsApp` antes de construir la interfaz.
  static bool light = false;

  static Color _c(int dark, int lightValue) => Color(light ? lightValue : dark);

  static Color get bg => _c(0xFF0E0F14, 0xFFF6F4EF);
  static Color get surface => _c(0xFF171922, 0xFFFFFFFF);
  // Hojas inferiores y elementos activos.
  static Color get raised => _c(0xFF20232E, 0xFFFFFFFF);
  static Color get line => _c(0xFF2A2C38, 0xFFD9D5CC);
  static Color get text => _c(0xFFF3F1EC, 0xFF1B1C22);
  // Oscuro: 6,6:1 sobre bg, 5,9:1 sobre surface. Claro: 5,6:1 sobre bg.
  static Color get muted => _c(0xFF9A9CA8, 0xFF5F616E);
  // Solo para cosas desactivadas o ya pasadas.
  static Color get faint => _c(0xFF5E6070, 0xFF9A9CA8);
  // Acordes y «lo que suena ahora».
  static Color get chord => _c(0xFFFFD36B, 0xFFA85F00);
  // Casilla que suena: oscuro, gris claro que no deslumbra; claro, gris oscuro.
  static Color get nowCell => _c(0xFFC9CCD6, 0xFF3A3D4A);
  static Color get danger => _c(0xFFFF7A6B, 0xFFC23B2E);

  /// Color de lo que va escrito o dibujado SOBRE un relleno vivo (pista, acorde, píldora).
  static Color get onFill => _c(0xFF0E0F14, 0xFFFFFFFF);

  static final _stemDark = {
    Stem.vocals: Color(0xFFA77BFF),
    Stem.drums: Color(0xFFFF8A3D),
    Stem.bass: Color(0xFF4C8DFF),
    Stem.other: Color(0xFF3FCF8E),
    Stem.guitar: Color(0xFFFF6FB5),
    Stem.piano: Color(0xFF3CC8E6),
  };
  static final _stemLight = {
    Stem.vocals: Color(0xFF6B3FD6),
    Stem.drums: Color(0xFFB8530A),
    Stem.bass: Color(0xFF1F5FD6),
    Stem.other: Color(0xFF12805A),
    Stem.guitar: Color(0xFFC21F7E),
    Stem.piano: Color(0xFF0A7F96),
  };
  static Map<Stem, Color> get stem => light ? _stemLight : _stemDark;

  /// Color de cualquier pista: las de una secuencia repiten la paleta.
  static Color of(Stem s) => stem[s] ?? stem[order[s.index % order.length]]!;

  /// Orden en pantalla (el motor usa drums, bass, other, vocals, guitar, piano).
  /// «Otros» al final: con 6 pistas es lo que queda tras sacar guitarra y piano.
  static const order = [
    Stem.vocals,
    Stem.drums,
    Stem.bass,
    Stem.guitar,
    Stem.piano,
    Stem.other,
  ];

  /// Las pistas de una canción en el orden de pantalla.
  static List<Stem> ordered(List<Stem> stems) => [
    for (final s in stems)
      if (s.isTrack) s,
    for (final s in order)
      if (stems.contains(s)) s,
  ];

  static const tabular = [FontFeature.tabularFigures()];

  static ThemeData theme() {
    final brightness = light ? Brightness.light : Brightness.dark;
    final scheme =
        ColorScheme.fromSeed(
          seedColor: _stemDark[Stem.vocals]!,
          brightness: brightness,
        ).copyWith(
          surface: bg,
          onSurface: text,
          onSurfaceVariant: muted,
          surfaceContainerLowest: bg,
          surfaceContainerLow: surface,
          surfaceContainer: surface,
          surfaceContainerHigh: raised,
          surfaceContainerHighest: raised,
          primary: text,
          onPrimary: onFill,
          secondaryContainer: raised,
          onSecondaryContainer: text,
          outline: line,
          outlineVariant: line,
          error: danger,
        );
    final base = ThemeData(colorScheme: scheme, useMaterial3: true);
    return base.copyWith(
      scaffoldBackgroundColor: bg,
      textTheme: base.textTheme.apply(bodyColor: text, displayColor: text),
      appBarTheme: AppBarTheme(
        backgroundColor: bg,
        foregroundColor: text,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: raised,
        showDragHandle: true,
        dragHandleColor: muted,
      ),
      dialogTheme: DialogThemeData(backgroundColor: raised),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: text,
        contentTextStyle: TextStyle(color: bg),
        behavior: SnackBarBehavior.floating,
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: text,
        inactiveTrackColor: line,
        thumbColor: text,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: text,
        linearTrackColor: line,
      ),
      // Selector: la opción elegida es una pastilla clara, como las pestañas.
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected) ? text : null,
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.disabled)
                ? faint
                : s.contains(WidgetState.selected)
                ? bg
                : text,
          ),
          side: WidgetStatePropertyAll(BorderSide(color: line)),
        ),
      ),
      dividerTheme: DividerThemeData(color: line, space: 1),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: chord,
        selectionColor: chord.withValues(alpha: 0.35),
        selectionHandleColor: chord,
      ),
    );
  }
}

String fmtTime(Duration d) =>
    '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
