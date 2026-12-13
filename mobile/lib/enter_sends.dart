import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'host.dart';

/// Enter sends and Shift+Enter breaks the line wherever the text is typed on
/// a hardware keyboard, as in every chat there (#374, #490): macOS, Windows,
/// Linux, an iPad or iPhone with a keyboard attached, the iPhone app on a Mac.
///
/// An on-screen keyboard sends no key events on iOS, so its return key stays
/// a line break and the send button sends. Android's on-screen keyboards may
/// send Enter as a key, so there Enter keeps breaking the line. A word an
/// input method is still composing keeps its Enter everywhere.
class EnterSends extends StatelessWidget {
  const EnterSends({super.key, required this.controller, required this.onSend, required this.child});

  final TextEditingController controller;

  /// Null: nothing to send right now; Enter is swallowed, not a line break.
  final VoidCallback? onSend;
  final Widget child;

  /// Whether Enter sends on this system at all.
  static bool get applies => !Host.isAndroid;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: applies ? (_, event) => handle(event, controller, onSend) : null,
    child: child,
  );

  @visibleForTesting
  static KeyEventResult handle(KeyEvent event, TextEditingController controller, VoidCallback? onSend) {
    if (event is! KeyDownEvent ||
        (event.logicalKey != LogicalKeyboardKey.enter && event.logicalKey != LogicalKeyboardKey.numpadEnter) ||
        HardwareKeyboard.instance.isShiftPressed ||
        controller.value.composing.isValid) {
      return KeyEventResult.ignored;
    }
    onSend?.call();
    return KeyEventResult.handled;
  }
}
