import 'package:flutter/material.dart';

import 'face.dart';

/// The flock that greets (the web's `Trupp`, web/src/public/chrome.tsx): four
/// birds of different size and mood, shoulder to shoulder. The slugs are
/// chosen for their plumage — coral, green, blue and yellow.
class GreetingFlock extends StatelessWidget {
  const GreetingFlock({super.key, this.scale = 1});

  final double scale;

  static const _birds = [
    ('gruss-runa-3', FaceState.sleeping, 54.0),
    ('gruss-egon-6', FaceState.working, 76.0),
    ('gruss-ada-2', FaceState.waiting, 90.0),
    ('gruss-mira-6', FaceState.thinking, 68.0),
  ];

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (final (slug, state, size) in _birds)
          // They stand closer than their boxes are wide.
          Align(
            widthFactor: 1 - 12 / size,
            child: Face(slug: slug, state: state, size: size * scale),
          ),
      ],
    ),
  );
}
