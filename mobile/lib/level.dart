import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'models.dart';
import 'prefs.dart';

/// How much of an agent's work a person wants to see (#864, #869), as the
/// web has it (web/src/level.ts).
///
/// Three levels. They change what is shown, never what somebody may do —
/// access stays with the roles, and an approval, an answer or the stop
/// control is there on every one of them:
///
///   simple    the answers, questions and approvals; no steps, no engine
///   standard  the steps of a piece of work can be unfolded
///   tech      every step with its command, the model, where the agent runs
///
/// The choice belongs to the account (#931): made once, it holds in the web
/// and in every app. The device keeps a copy in [Prefs], for the first frame
/// and for a time without a connection. Until somebody chooses, it is
/// [Level.standard].
///
/// On the technical level the conversations have a choice of their own (#960),
/// the same three steps: the settings can be technical and the talk quiet.
enum Level {
  simple,
  standard,
  tech;

  /// At least this much detail? `atLeast(Level.standard)` is false only on
  /// simple.
  bool atLeast(Level need) => index >= need.index;
}

abstract final class LevelPref {
  static const _key = 'level', _chatKey = 'level.chat';

  /// Set while the account does not have the device's choice yet.
  static const _unsent = 'level.unsent';

  /// The connection whose account keeps the level; null for an instance that
  /// does not know it.
  static CoveyApi? _api;

  /// Whether that instance knows the choice for the conversations.
  static bool _apiChat = false;

  /// The level in force. Screens listen and rebuild.
  static final ValueNotifier<Level> level = ValueNotifier(Level.standard);

  /// The choice made for the conversations; null while they follow the level.
  static final ValueNotifier<Level?> chat = ValueNotifier(null);

  /// What the conversations show. [changes] tells when it may be another.
  static Level get inChat => level.value == Level.tech ? chat.value ?? Level.tech : level.value;
  static final Listenable changes = Listenable.merge([level, chat]);

  static Level? _named(String? v) => Level.values.where((l) => l.name == v).firstOrNull;
  static Level _parse(String? v) => _named(v) ?? Level.standard;

  static Future<void> load() async {
    try {
      level.value = _parse(await Prefs.instance.read(_key));
      chat.value = _named(await Prefs.instance.read(_chatKey));
    } catch (_) {
      // Unreadable: the default.
    }
  }

  /// Brings device and account together, with every answer of `/auth/me`: the
  /// account's level applies here, unless a choice made here has not reached
  /// it. An account without one takes the device's.
  static Future<void> sync(CoveyApi api, Me me) async {
    _api = me.level == null ? null : api;
    _apiChat = me.chatLevel != null;
    if (_api == null) return;
    final here = await chosen();
    if (here && (me.level!.isEmpty || await _read(_unsent) == '1')) {
      await load();
      return _send();
    }
    if (me.level!.isEmpty) return;
    level.value = _parse(me.level);
    await Prefs.instance.write(_key, level.value.name);
    if (!_apiChat) return;
    chat.value = _named(me.chatLevel);
    await Prefs.instance.write(_chatKey, chat.value?.name);
  }

  static Future<String?> _read(String key) async {
    try {
      return await Prefs.instance.read(key);
    } catch (_) {
      return null;
    }
  }

  /// Hands the choice to the account. What fails goes with the next [sync].
  static Future<void> _send() async {
    final sent = level.value, sentChat = chat.value;
    try {
      await _api?.setLevel(sent.name, chat: _apiChat ? sentChat?.name : null);
      if (level.value == sent && chat.value == sentChat) await Prefs.instance.write(_unsent, null);
    } catch (_) {
      // It stays marked.
    }
  }

  /// Whether somebody chose on this device. The first start asks (#873); what
  /// cannot be read does not hold anybody up at the door.
  static Future<bool> chosen() async {
    try {
      final v = await Prefs.instance.read(_key);
      return Level.values.any((l) => l.name == v);
    } catch (_) {
      return true;
    }
  }

  static Future<void> set(Level value) async {
    level.value = value;
    await Prefs.instance.write(_key, value.name);
    await Prefs.instance.write(_unsent, '1');
    unawaited(_send());
  }

  static Future<void> setChat(Level value) async {
    chat.value = value;
    await Prefs.instance.write(_chatKey, value.name);
    await Prefs.instance.write(_unsent, '1');
    unawaited(_send());
  }
}

/// Whether the agent's panel stands open beside the conversation where there
/// is room for it (#869). Kept on the device; closed until somebody opens it.
abstract final class PanelPref {
  static const _key = 'panel.open';

  static const _widthKey = 'panel.width';

  static final ValueNotifier<bool> open = ValueNotifier(false);

  /// How wide the person has drawn the panel (#883); null: as it comes.
  static final ValueNotifier<double?> width = ValueNotifier(null);

  static Future<void> load() async {
    try {
      open.value = await Prefs.instance.read(_key) == '1';
      width.value = double.tryParse(await Prefs.instance.read(_widthKey) ?? '');
    } catch (_) {
      // Unreadable: closed.
    }
  }

  static Future<void> set(bool value) async {
    open.value = value;
    await Prefs.instance.write(_key, value ? '1' : '0');
  }

  /// Keeps the width as drawn, once the handle is let go.
  static Future<void> keepWidth() async {
    await Prefs.instance.write(_widthKey, width.value?.round().toString() ?? '');
  }
}
