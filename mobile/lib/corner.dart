import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'diagnostics.dart';
import 'host.dart';
import 'i18n.dart';
import 'models.dart';
import 'prefs.dart';

/// The birds in a corner of the Mac's screen (#913), seen from the app: how
/// many, and the connection they speak through.
///
/// The birds are drawn by an engine of their own in a panel of their own
/// (native, MainFlutterWindow.swift; Dart, corner_panel.dart), so that they
/// stand above other programs while the app's window is closed. They are
/// handed the connection on screen, over a channel inside this process.
class CornerBirds extends ChangeNotifier {
  CornerBirds._();

  static final instance = CornerBirds._();

  static bool get supported => Host.isMacOS;

  static const _channel = MethodChannel('covey/corner');
  static const _countKey = 'corner.count';

  /// As many as stand side by side without being in the way.
  static const most = 4;

  /// How many birds the person wants there; none until they say so.
  int count = 0;
  bool _loaded = false;
  CoveyApi? _api;
  Strings? _strings;

  /// Links to open in the app: a click on "open" at a bird.
  final _opens = StreamController<Uri>.broadcast();
  Stream<Uri> get opens => _opens.stream;

  /// Follows the connection on screen; null takes the birds away.
  Future<void> attach(CoveyApi? api, Strings? strings) async {
    if (!supported) return;
    _api = api;
    _strings = strings;
    if (!_loaded) {
      _loaded = true;
      _channel.setMethodCallHandler(_heard);
      count = (int.tryParse(await Prefs.instance.read(_countKey) ?? '') ?? 0).clamp(0, most);
      notifyListeners();
    }
    await _apply();
  }

  Future<void> setCount(int n) async {
    count = n.clamp(0, most);
    notifyListeners();
    await Prefs.instance.write(_countKey, count == 0 ? null : '$count');
    await _apply();
  }

  Future<void> _apply() async {
    final api = _api;
    final strings = _strings;
    try {
      if (count == 0 || api == null || strings == null) {
        await _channel.invokeMethod<void>('hide');
      } else {
        await _channel.invokeMethod<void>('show', {
          'instance': '${api.base}',
          'key': api.key,
          'language': strings.language,
          'count': count,
        });
      }
    } on PlatformException catch (e) {
      diag('corner', 'not shown: ${e.code}');
    } on MissingPluginException catch (_) {}
  }

  Future<void> _heard(MethodCall call) async {
    switch (call.method) {
      case 'open':
        _opens.add(Uri.parse('covey://team/${call.arguments}'));
      case 'off':
        await setCount(0);
      case 'read':
        // Read at the bird: the list drops its badge at once.
        threadsRead.value++;
    }
  }
}

/// Whom the corner shows: the agents last written with, [most] at most, filled
/// up with other colleagues while there are fewer. Whoever stood there already
/// keeps their place ([before]) — a bird must not change seats under the
/// pointer because another one answered.
List<Agent> cornerBirds(
  List<Agent> agents,
  Map<String, ThreadState> threads, {
  List<String> before = const [],
  int most = CornerBirds.most,
}) {
  DateTime last(Agent a) => threads[a.id]?.lastAt ?? DateTime(0);
  final chosen = (agents.where((a) => a.isColleague).toList()..sort((a, b) => last(b).compareTo(last(a))))
      .take(most)
      .toList();
  final stay = {for (final a in chosen) a.id: a};
  final seats = <Agent?>[for (final id in before.take(most)) stay.remove(id)];
  final fresh = chosen.where((a) => stay.containsKey(a.id)).iterator;
  for (var i = 0; i < seats.length; i++) {
    if (seats[i] == null && fresh.moveNext()) seats[i] = fresh.current;
  }
  while (fresh.moveNext()) {
    seats.add(fresh.current);
  }
  return seats.nonNulls.toList();
}
