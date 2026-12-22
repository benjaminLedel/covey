import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// The covey mark: seven dots, a flock in formation, on an ink tile.
///
/// Drawn from the same numbers as web/src/components/BirdMark.tsx — a 64
/// unit tile with radius 14, and the seven dots of an 80 unit field placed
/// into the tile's inner 46 units. Painted rather than shipped as an image,
/// so it stays sharp at every size, needs no SVG package, and can be drawn in
/// stages for the start animation (#332). The colours are literals, as on the
/// web: a tile does not change with the appearance.
class CoveyMark extends StatelessWidget {
  const CoveyMark({super.key, this.size = 56});

  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CustomPaint(painter: MarkPainter()),
  );
}

/// Paints the mark, optionally part-way: [tile] scales the ink tile in,
/// [dots] holds how far each dot has arrived (0..1), and [flight] lets the
/// flock drift a little, each dot out of step with the others — the one
/// moment the mark moves.
class MarkPainter extends CustomPainter {
  MarkPainter({this.tile = 1, this.dots = const [1, 1, 1, 1, 1, 1, 1], this.flight = 0, this.radius = 14});

  final double tile;

  /// The tile's corner radius in the 64-unit space. 0 for the iOS app icon,
  /// whose corners the system rounds itself (#335).
  final double radius;
  final List<double> dots;
  final double flight;

  /// The tile. The web's value, not the text ink: the tile is the same on
  /// the website, in the browser tab and here.
  static const ink = Color(0xFF0B0B0F);

  /// How many dots the mark has, for whoever stages them.
  static const count = 7;

  // Each dot: centre x, centre y, radius — in the web's 80 unit field, whose
  // origin is (7, 8).
  static const _dots = [
    [18.3, 64.6, 5.92],
    [35.4, 45.7, 7.06],
    [35.8, 72.5, 4.88],
    [53.7, 38.7, 6.34],
    [57.6, 58.5, 4.73],
    [63.3, 24.8, 5.99],
    [75.6, 65.9, 7.01],
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 64;
    canvas.scale(s);
    if (tile > 0) {
      canvas.save();
      canvas.translate(32, 32);
      canvas.scale(tile);
      canvas.translate(-32, -32);
      canvas.drawRRect(
        RRect.fromRectAndRadius(const Rect.fromLTWH(0, 0, 64, 64), Radius.circular(radius)),
        Paint()..color = ink,
      );
      canvas.restore();
    }
    // The field of 80 units into the inner 46 of the tile.
    canvas.translate(9, 9);
    canvas.scale(46 / 80);
    canvas.translate(-7, -8);
    final fill = Paint()..color = const Color(0xFFFFFFFF);
    // The envelope is zero at both ends, so the last frame is exactly the
    // resting mark — the hand-over to the static one does not jump.
    final envelope = math.sin(math.pi * flight);
    for (var i = 0; i < _dots.length; i++) {
      final t = i < dots.length ? dots[i].clamp(0.0, 1.0) : 1.0;
      if (t <= 0) continue;
      final d = _dots[i];
      final phase = flight * math.pi * 2 + i * 1.3;
      final dx = 1.6 * envelope * math.cos(phase);
      final dy = -2.4 * envelope * (1 + 0.4 * math.sin(phase));
      canvas.drawCircle(Offset(d[0] + dx, d[1] + dy), d[2] * t, fill);
    }
  }

  @override
  bool shouldRepaint(MarkPainter old) =>
      old.tile != tile || old.flight != flight || old.radius != radius || !_same(old.dots, dots);

  static bool _same(List<double> a, List<double> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
