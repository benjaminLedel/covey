import 'package:flutter/material.dart';

import 'theme.dart';

/// Where the light falls off to the sides.
enum LightFade {
  /// Towards the list on the left: a conversation.
  start,

  /// Towards both sides: a conversation with the agent's sheet beside it.
  both,

  /// Not at all: a sheet of its own.
  none,
}

/// An agent's colour as light from above (the web's `.tm-thread::before` and
/// `.tm-panel`): the plumage falls into the top of the place that is the
/// agent's and is gone after 300 points, with no edge at the bottom or towards
/// the list. Weaker in dark, where the same share would swallow the quiet inks.
///
/// [child] is a page with its bar; both are drawn clear on top of the light.
/// Without a [tint] (a group, a conversation between people) there is none.
class PlumageLight extends StatelessWidget {
  const PlumageLight({super.key, required this.tint, this.fade = LightFade.none, required this.child});

  final Color? tint;
  final LightFade fade;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tint = this.tint;
    return ColoredBox(
      color: context.colors.surface0,
      child: CustomPaint(
        painter: tint == null ? null : _Light(tint, fade, theme.brightness == Brightness.dark),
        child: Theme(
          data: theme.copyWith(
            scaffoldBackgroundColor: Colors.transparent,
            appBarTheme: theme.appBarTheme.copyWith(backgroundColor: Colors.transparent),
          ),
          child: child,
        ),
      ),
    );
  }
}

class _Light extends CustomPainter {
  const _Light(this.tint, this.fade, this.dark);

  final Color tint;
  final LightFade fade;
  final bool dark;

  static const _height = 300.0;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(0, 0, size.width, _height);
    canvas.clipRect(Offset.zero & size);
    final sheet = fade == LightFade.none;
    final down = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        for (final a
            in sheet
                ? (dark ? const [0.10, 0.0] : const [0.22, 0.0])
                : (dark ? const [0.12, 0.08, 0.03, 0.0] : const [0.30, 0.18, 0.07, 0.0]))
          tint.withValues(alpha: a),
      ],
      stops: sheet ? null : const [0, 0.22, 0.55, 1],
    );
    if (sheet) {
      canvas.drawRect(rect, Paint()..shader = down.createShader(rect));
      return;
    }
    final across = LinearGradient(
      colors: [
        const Color(0x00000000),
        const Color(0xFF000000),
        if (fade == LightFade.both) ...[const Color(0xFF000000), const Color(0x00000000)],
      ],
      stops: fade == LightFade.both ? const [0, 0.45, 0.55, 1] : const [0, 0.46],
    );
    canvas
      ..saveLayer(rect, Paint())
      ..drawRect(rect, Paint()..shader = down.createShader(rect))
      ..drawRect(
        rect,
        Paint()
          ..shader = across.createShader(rect)
          ..blendMode = BlendMode.dstIn,
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_Light old) => old.tint != tint || old.fade != fade || old.dark != dark;
}
