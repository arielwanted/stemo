// Diagramas de acordes: mástil (guitarra, ukelele, bajo) y teclado (piano).
// Geometría tomada de ChordDiagram/KeyboardDiagram del Himnario, dibujada con CustomPaint.
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../engine/chord_shapes.dart';
import 'palette.dart';

/// Un diagrama, del tipo que toque según la posición.
class VoicingDiagram extends StatelessWidget {
  const VoicingDiagram({
    super.key,
    required this.voicing,
    required this.instrument,
    required this.width,
    this.rootPc,
    this.fingers = true,
  });

  final Voicing voicing;
  final Instrument instrument;
  final double width;
  final int? rootPc;
  final bool fingers;

  @override
  Widget build(BuildContext context) => switch (voicing) {
    final FretVoicing v => FretDiagram(
      voicing: v,
      instrument: instrument,
      width: width,
      fingers: fingers,
    ),
    final KeyVoicing v => KeyboardDiagram(
      voicing: v,
      width: width,
      rootPc: rootPc,
    ),
  };
}

class FretDiagram extends StatelessWidget {
  const FretDiagram({
    super.key,
    required this.voicing,
    required this.instrument,
    required this.width,
    this.fingers = true,
  });

  final FretVoicing voicing;
  final Instrument instrument;
  final double width;
  final bool fingers;

  @override
  Widget build(BuildContext context) {
    // Con 4 cuerdas el mástil es más estrecho: misma separación que la guitarra.
    final n = voicing.frets.length;
    final w = n >= 6 ? width : width * (0.5 + 0.1 * n);
    return Semantics(
      image: true,
      label: voicing.describe(instrument),
      child: ExcludeSemantics(
        child: CustomPaint(
          size: Size(w, width * 1.24),
          painter: _FretPainter(voicing, instrument.fret, fingers),
        ),
      ),
    );
  }
}

class _FretPainter extends CustomPainter {
  _FretPainter(this.v, this.inst, this.fingers);

  final FretVoicing v;
  final FretInstrument inst;
  final bool fingers;

  static Color get _grid => Palette.muted;
  static Color get _ink => Palette.text;

  final bool light = Palette.light; // para repintar al cambiar de modo

  @override
  void paint(Canvas canvas, Size size) {
    final n = inst.stringCount;
    final (:start, :end) = v.window();
    final cells = end - start + 1;
    final ref =
        size.height / 1.24; // escala común aunque el mástil sea estrecho
    final font = math.max(9.0, ref * 0.085);
    final markerFont = math.max(10.0, ref * 0.1);
    final pad = math.max(3.0, ref * 0.035);
    final top = markerFont * 1.25 + pad;
    final fretGap = (size.height - top - pad) / cells;
    final labelW = font * 1.4;
    // A la izquierda cabe el número de traste sin que lo tape el punto de la
    // primera cuerda; a la derecha, solo medio punto.
    final rMax = 0.3 * fretGap;
    final left = math.max(labelW + rMax + 3, size.width * 0.08);
    final right = math.max(rMax + 2, size.width * 0.06);
    final stringGap = (size.width - left - right) / (n - 1);
    final r = math.max(3.0, math.min(0.3 * stringGap, rMax));
    double x(int s) => left + s * stringGap;
    double y(int f) => top + (f - start + 0.5) * fretGap;
    double lineY(int o) => top + o * fretGap;

    final grid = Paint()
      ..color = _grid
      ..strokeWidth = 1.2;
    final ink = Paint()..color = _ink;

    // X (apagada) y O (al aire) encima de la cejuela.
    final my = top - markerFont * 0.85;
    final marker = Paint()
      ..color = _grid
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    for (final (s, f) in v.frets.indexed) {
      final cx = x(s);
      if (f < 0) {
        final a = markerFont * 0.28;
        canvas.drawLine(Offset(cx - a, my - a), Offset(cx + a, my + a), marker);
        canvas.drawLine(Offset(cx - a, my + a), Offset(cx + a, my - a), marker);
      } else if (f == 0) {
        canvas.drawCircle(Offset(cx, my), markerFont * 0.3, marker);
      }
    }

    // Cejuela gruesa, o número del primer traste si la ventana empieza más arriba.
    if (start == 1) {
      canvas.drawLine(
        Offset(x(0), lineY(0)),
        Offset(x(n - 1), lineY(0)),
        Paint()
          ..color = _ink
          ..strokeWidth = math.max(3.0, stringGap * 0.16),
      );
    } else {
      canvas.drawLine(Offset(x(0), lineY(0)), Offset(x(n - 1), lineY(0)), grid);
      _text(
        canvas,
        '$start',
        Offset(left - r - 3, y(start)),
        font,
        Palette.muted,
        align: -1,
      );
    }
    for (var s = 0; s < n; s++) {
      canvas.drawLine(
        Offset(x(s), lineY(0)),
        Offset(x(s), lineY(cells)),
        Paint()
          ..color = _grid
          ..strokeWidth = 1.2 * inst.stringWidth,
      );
    }
    for (var i = 1; i <= cells; i++) {
      canvas.drawLine(Offset(x(0), lineY(i)), Offset(x(n - 1), lineY(i)), grid);
    }

    for (final b in v.barres) {
      canvas.drawRRect(
        RRect.fromLTRBR(
          x(b.from) - r,
          y(b.fret) - r,
          x(b.to) + r,
          y(b.fret) + r,
          Radius.circular(r),
        ),
        ink,
      );
    }
    bool inBarre(int s, int f) =>
        v.barres.any((b) => b.fret == f && s >= b.from && s <= b.to);
    for (final (s, f) in v.frets.indexed) {
      if (f <= 0) continue;
      final c = Offset(x(s), y(f));
      if (!inBarre(s, f)) canvas.drawCircle(c, r, ink);
      final finger = v.fingers[s];
      if (fingers &&
          finger > 0 &&
          (!inBarre(s, f) || s == v.barres.first.from)) {
        _text(canvas, '$finger', c, font, Palette.onFill, bold: true);
      }
    }
  }

  void _text(
    Canvas canvas,
    String s,
    Offset at,
    double size,
    Color color, {
    bool bold = false,
    int align = 0, // -1 = termina en at.dx
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(
          color: color,
          fontSize: size,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w600,
          fontFeatures: Palette.tabular,
        ),
      ),
      textDirection: TextDirection.ltr,
      // Dentro del dibujo el texto escala con el dibujo, no con la preferencia del sistema.
      textScaler: TextScaler.noScaling,
    )..layout();
    final dx = align < 0 ? at.dx - tp.width : at.dx - tp.width / 2;
    tp.paint(canvas, Offset(dx, at.dy - tp.height / 2));
  }

  @override
  bool shouldRepaint(_FretPainter old) =>
      old.light != light ||
      old.v != v ||
      old.inst != inst ||
      old.fingers != fingers;
}

class KeyboardDiagram extends StatelessWidget {
  const KeyboardDiagram({
    super.key,
    required this.voicing,
    required this.width,
    this.rootPc,
  });

  final KeyVoicing voicing;
  final double width;
  final int? rootPc;

  @override
  Widget build(BuildContext context) => Semantics(
    image: true,
    label: voicing.describe(),
    child: ExcludeSemantics(
      child: CustomPaint(
        size: Size(width, width * 0.3 + 18),
        painter: _KeysPainter(voicing, rootPc),
      ),
    ),
  );
}

class _KeysPainter extends CustomPainter {
  _KeysPainter(this.v, this.rootPc);

  final KeyVoicing v;
  final int? rootPc;

  static const _white = [0, 2, 4, 5, 7, 9, 11];
  static const _whiteKey = Color(0xFFE9E7E2);
  static const _tint = Color(0xFFC9CCD6); // mismo gris que la casilla que suena
  static const _blackKey = Color(0xFF1A1B22);
  static const _dot = Color(0xFF2A2C38);
  static const _blackDot = Color(
    0xFFF3F1EC,
  ); // punto sobre tecla negra (fija en ambos modos)

  final bool light = Palette.light; // para repintar al cambiar de modo

  @override
  void paint(Canvas canvas, Size size) {
    final notes = v.notes;
    final lo = notes.isEmpty ? 48 : notes.first;
    final hi = notes.isEmpty ? 60 : notes.last;
    // Teclas blancas visibles: de la blanca bajo la nota más grave a la de la más
    // aguda, con una de margen a cada lado.
    var from = lo;
    while (!_white.contains(from % 12)) {
      from--;
    }
    from--;
    while (!_white.contains(from % 12)) {
      from--;
    }
    var to = hi;
    while (!_white.contains(to % 12)) {
      to++;
    }
    to++;
    while (!_white.contains(to % 12)) {
      to++;
    }
    final whites = [
      for (var m = from; m <= to; m++)
        if (_white.contains(m % 12)) m,
    ];
    const labelH = 18.0;
    final ww = size.width / whites.length;
    final h = size.height - labelH;
    final bw = ww * 0.62, bh = h * 0.62;
    final active = notes.toSet();
    final r = math.max(4.0, math.min(ww, h) * 0.28);
    final border = Paint()
      ..color = Palette.line
      ..style = PaintingStyle.stroke;

    final blackRects = <int, Rect>{};
    for (final (i, m) in whites.indexed) {
      final rect = Rect.fromLTWH(i * ww, labelH, ww, h);
      canvas.drawRect(
        rect,
        Paint()..color = active.contains(m) ? _tint : _whiteKey,
      );
      canvas.drawRect(rect, border);
      if (m + 1 <= to && !_white.contains((m + 1) % 12)) {
        blackRects[m + 1] = Rect.fromLTWH(
          (i + 1) * ww - bw / 2,
          labelH,
          bw,
          bh,
        );
      }
      if (m % 12 == 0 && ww >= 14) {
        final tp = TextPainter(
          text: TextSpan(
            text: midiToNoteLabel(m),
            style: TextStyle(
              color: Palette.muted,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
          textDirection: TextDirection.ltr,
          textScaler: TextScaler.noScaling,
        )..layout();
        tp.paint(canvas, Offset(i * ww + (ww - tp.width) / 2, 2));
      }
    }
    for (final MapEntry(key: m, value: rect) in blackRects.entries) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(2)),
        Paint()
          ..color = active.contains(m) ? const Color(0xFF5E6070) : _blackKey,
      );
    }
    for (final m in notes) {
      final black = blackRects[m];
      final Offset c;
      if (black != null) {
        c = Offset(black.center.dx, labelH + bh * 0.62);
      } else {
        final i = whites.indexOf(m);
        if (i < 0) continue;
        c = Offset(i * ww + ww / 2, labelH + h - r * 1.5);
      }
      final root = rootPc != null && m % 12 == rootPc;
      canvas.drawCircle(
        c,
        math.min(r, black != null ? bw * 0.42 : r),
        Paint()
          ..color = root ? Palette.chord : (black != null ? _blackDot : _dot),
      );
      if (root) canvas.drawCircle(c, r * 0.34, Paint()..color = Palette.onFill);
    }
    // Separación entre manos: una raya fina entre la izquierda y la derecha.
    if (v.leftHand.isNotEmpty && v.rightHand.isNotEmpty) {
      final a = v.leftHand.last, b = v.rightHand.first;
      double cx(int m) {
        final black = blackRects[m];
        if (black != null) return black.center.dx;
        return whites.indexOf(m) * ww + ww / 2;
      }

      final mid = (cx(a) + cx(b)) / 2;
      canvas.drawLine(
        Offset(mid, labelH - 4),
        Offset(mid, labelH + h + 0),
        Paint()
          ..color = Palette.chord.withValues(alpha: 0.5)
          ..strokeWidth = 1.5,
      );
    }
  }

  @override
  bool shouldRepaint(_KeysPainter old) =>
      old.light != light || old.v != v || old.rootPc != rootPc;
}
