import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:hotkey_manager/hotkey_manager.dart';

import 'api.dart';
import 'diagnostics.dart';
import 'dictation.dart';
import 'prefs.dart';
import 'host.dart';

/// Dictate anywhere (#355): a global shortcut on the Mac starts dictation in
/// whatever app has the focus, and the text lands where the cursor is.
///
/// ⌥ Space held is push-to-talk — released, the text goes in. A short tap
/// is hands-free: it listens until the next tap. While it listens a small
/// panel at the bottom of the screen shows the waveform and the words
/// (native, MainFlutterWindow.swift); it never takes the focus.
///
/// Recognition runs on the Mac with the model picked in settings, kept
/// loaded between dictations so a press starts listening at once. The
/// recognised text is then cleaned up by the instance when that is switched
/// on and possible — one fast turn, text only — and put in with ⌘V.
class DictateAnywhere extends ChangeNotifier {
  DictateAnywhere._();

  static final DictateAnywhere instance = DictateAnywhere._();

  /// Only the Mac for now; Windows and Linux would need their own insertion.
  /// Not in the Mac App Store build: the sandbox does not let it post a
  /// keystroke to another app ([Host.appStore]).
  static bool get supported => Host.isMacOS && !Host.appStore;

  static const _channel = MethodChannel('covey/flow');

  /// What is clicked on the capsule: `done` or `cancel`.
  static const _capsule = MethodChannel('covey/flow/capsule');
  static const _enabledKey = 'flow.enabled';
  static const _cleanKey = 'flow.clean';
  static const _contextKey = 'flow.context';
  final _prefs = Prefs.instance;

  static const _hotKeyKey = 'flow.hotkey';

  /// ⌃⌥ Space unless one was recorded in settings. ⌥ Space alone is taken
  /// by several assistants (Claude, ChatGPT, Raycast), and macOS gives a
  /// combination to whoever registered it first — silently.
  static final defaultHotKey = HotKey(
    key: PhysicalKeyboardKey.space,
    modifiers: [HotKeyModifier.control, HotKeyModifier.alt],
    scope: HotKeyScope.system,
  );
  HotKey hotKey = defaultHotKey;

  bool enabled = false;
  bool clean = true;

  /// Send where the text goes with the cleanup: window, field, the text
  /// around the cursor (#362).
  bool useContext = true;

  /// Whether the instance can clean up (it has a model credential).
  bool cleanAvailable = false;

  /// Whether macOS lets the app type into other apps.
  bool trusted = false;

  /// Strings for the panel, in the app's language; set by the UI.
  String listening = 'Listening …';
  String cleaning = 'Cleaning up …';
  String loading = 'Loading the speech model …';

  /// What the capsule's two buttons are called.
  String cancelLabel = 'Discard the dictation';
  String doneLabel = 'Keep the dictation';

  /// Makes the dictation; a test hands in one without a microphone.
  @visibleForTesting
  Dictation Function(CoveyApi api) dictationFor = _dictationFor;
  static Dictation _dictationFor(CoveyApi api) => Dictation(api: api, keepModelLoaded: true);

  CoveyApi? _api;
  Dictation? _dictation;
  bool _registered = false;
  AppLifecycleListener? _lifecycle;
  Timer? _trustPoll;

  // One dictation's state.
  DateTime? _pressedAt;
  bool _handsFree = false;
  bool _busy = false;

  /// Called off while the text was being finished: it is not inserted (#976).
  bool _calledOff = false;

  /// From the press until the microphone is open.
  bool _starting = false;

  /// Counts the presses and their ends: what a press began goes on only
  /// while it is the last of them (#971).
  int _press = 0;
  String? _targetApp;
  Map<String, Object?> _focus = const {};
  DateTime _lastPush = DateTime.fromMillisecondsSinceEpoch(0);

  /// Connects to the instance the app is signed in to; registers the
  /// shortcut when dictate-anywhere is on.
  Future<void> attach(CoveyApi api) async {
    if (!supported) return;
    _api = api;
    _drop();
    _dictation = dictationFor(api)..addListener(_push);
    _capsule.setMethodCallHandler((call) async {
      if (call.method == 'cancel') await cancel();
      if (call.method == 'done') await _finish();
    });
    try {
      enabled = await _prefs.read(_enabledKey) == 'on';
      clean = await _prefs.read(_cleanKey) != 'off';
      useContext = await _prefs.read(_contextKey) != 'off';
      final saved = await _prefs.read(_hotKeyKey);
      if (saved != null) {
        final k = HotKey.fromJson(jsonDecode(saved) as Map<String, dynamic>);
        hotKey = HotKey(key: k.key, modifiers: k.modifiers, scope: HotKeyScope.system);
      }
    } catch (_) {
      // Unreadable: the defaults.
    }
    await refresh();
    if (enabled) await _register();
    // The permission is granted in System Settings, outside the app: asked
    // again whenever the app comes back to the front.
    _lifecycle ??= AppLifecycleListener(onResume: () => unawaited(refresh()));
    notifyListeners();
  }

  /// Rereads what can change outside the app: the Accessibility permission
  /// and whether the instance can clean up.
  Future<void> refresh() async {
    try {
      trusted = await _channel.invokeMethod<bool>('trusted') ?? false;
    } on Exception {
      trusted = false;
    }
    final api = _api;
    if (api != null) {
      try {
        cleanAvailable = (await api.speechModel()).clean;
      } on ApiException {
        cleanAvailable = false;
      }
    }
    notifyListeners();
  }

  Future<void> setEnabled(bool on) async {
    enabled = on;
    if (on) {
      await _register();
      if (!trusted) await askTrust();
    } else {
      await _unregister();
    }
    notifyListeners();
    await _save(_enabledKey, on ? 'on' : 'off');
  }

  Future<void> setContext(bool on) async {
    useContext = on;
    notifyListeners();
    await _save(_contextKey, on ? 'on' : 'off');
  }

  Future<void> setClean(bool on) async {
    clean = on;
    notifyListeners();
    await _save(_cleanKey, on ? 'on' : 'off');
  }

  /// Asks macOS for the Accessibility permission: the system's own prompt,
  /// then its settings pane, where the switch is.
  Future<void> askTrust() async {
    try {
      trusted = await _channel.invokeMethod<bool>('askTrust') ?? false;
      diag('flow', 'accessibility asked: ${trusted ? 'granted' : 'not granted'}');
      if (!trusted) await _channel.invokeMethod<void>('openAccessibilitySettings');
    } on Exception catch (e) {
      diag('flow', 'accessibility: $e');
    }
    notifyListeners();
    // Then watched for two minutes: the switch is flipped in System
    // Settings while the app waits in the background.
    _trustPoll?.cancel();
    var left = 60;
    _trustPoll = Timer.periodic(const Duration(seconds: 2), (t) async {
      if (--left <= 0 || trusted) {
        t.cancel();
        return;
      }
      final now = await _channel.invokeMethod<bool>('trusted') ?? false;
      if (now != trusted) {
        trusted = now;
        diag('flow', 'accessibility now ${now ? 'granted' : 'not granted'}');
        notifyListeners();
      }
    });
  }

  Future<void> _save(String key, String value) async {
    try {
      await _prefs.write(key, value);
    } catch (_) {
      // Kept for this run.
    }
  }

  /// Takes a new shortcut: at least one modifier, so typing never triggers
  /// it.
  Future<bool> setHotKey(HotKey k) async {
    if ((k.modifiers ?? const []).isEmpty) return false;
    final was = _registered;
    await _unregister();
    hotKey = HotKey(key: k.key, modifiers: k.modifiers, scope: HotKeyScope.system);
    if (was || enabled) await _register();
    notifyListeners();
    await _save(_hotKeyKey, jsonEncode(hotKey.toJson()));
    return true;
  }

  /// Lets go of the shortcut while a new one is recorded, so pressing the
  /// old one does not start a dictation.
  Future<void> pause() => _unregister();
  Future<void> resume() async {
    if (enabled) await _register();
  }

  /// The shortcut as the Mac writes it: ⌃⌥ Space.
  String label({String space = 'Space'}) {
    const symbols = {
      HotKeyModifier.control: '⌃',
      HotKeyModifier.alt: '⌥',
      HotKeyModifier.shift: '⇧',
      HotKeyModifier.meta: '⌘',
      HotKeyModifier.capsLock: '⇪',
      HotKeyModifier.fn: 'fn ',
    };
    final mods = [
      for (final m in [
        HotKeyModifier.control,
        HotKeyModifier.alt,
        HotKeyModifier.shift,
        HotKeyModifier.meta,
        HotKeyModifier.capsLock,
        HotKeyModifier.fn,
      ])
        if (hotKey.modifiers?.contains(m) ?? false) symbols[m],
    ].join();
    final key = hotKey.physicalKey == PhysicalKeyboardKey.space ? space : hotKey.physicalKey.keyLabel.toUpperCase();
    return '$mods $key';
  }

  Future<void> _register() async {
    if (_registered) return;
    try {
      await hotKeyManager.register(
        hotKey,
        keyDownHandler: (_) {
          diag('flow', 'shortcut pressed');
          keyDown();
        },
        keyUpHandler: (_) => keyUp(),
      );
      _registered = true;
      diag('flow', 'shortcut registered: ${label()}');
    } catch (e) {
      diag('flow', 'shortcut not registered: $e');
    }
  }

  Future<void> _unregister() async {
    if (!_registered) return;
    await hotKeyManager.unregister(hotKey);
    _registered = false;
  }

  /// Escape ends a dictation without a word (#976). It is taken from the
  /// other apps only while one runs; with the shortcut held down it arrives
  /// together with the shortcut's own modifiers.
  final _escapes = <HotKey>[];

  Future<void> _takeEscape(int press) async {
    final held = hotKey.modifiers ?? const <HotKeyModifier>[];
    // ⌥⌘⎋ is the system's: it opens the window to force an app to quit.
    final system = held.contains(HotKeyModifier.meta) && held.contains(HotKeyModifier.alt);
    for (final m in [const <HotKeyModifier>[], if (held.isNotEmpty && !system) held]) {
      final key = HotKey(key: PhysicalKeyboardKey.escape, modifiers: m);
      _escapes.add(key);
      try {
        await hotKeyManager.register(key, keyDownHandler: (_) => unawaited(cancel()));
      } catch (e) {
        diag('flow', 'escape not registered: $e');
      }
    }
    // Over before the system had answered.
    if (press != _press) await _giveEscapeBack();
  }

  Future<void> _giveEscapeBack() async {
    final keys = List.of(_escapes);
    _escapes.clear();
    for (final k in keys) {
      try {
        await hotKeyManager.unregister(k);
      } catch (e) {
        diag('flow', 'escape not given back: $e');
      }
    }
  }

  /// Ends the dictation and inserts nothing, wherever it stands: loading,
  /// listening, or being cleaned up.
  Future<void> cancel() async {
    final d = _dictation;
    if (d == null) return;
    if (_busy) {
      if (_calledOff) return;
      _calledOff = true;
      diag('flow', 'called off');
      await _channel.invokeMethod<void>('hide');
      return;
    }
    if (!d.running && !_starting) return;
    _busy = true;
    _starting = false;
    _press++;
    diag('flow', 'called off');
    try {
      unawaited(_giveEscapeBack());
      await _channel.invokeMethod<void>('hide');
      await d.cancel();
    } finally {
      _busy = false;
      _pressedAt = null;
      _handsFree = false;
    }
  }

  /// The shortcut went down.
  @visibleForTesting
  void keyDown() {
    final d = _dictation;
    if (d == null || _busy) return;
    if (d.running || _starting) {
      // The second tap of a hands-free dictation.
      if (_handsFree) unawaited(_finish());
      return;
    }
    _pressedAt = DateTime.now();
    _handsFree = false;
    _starting = true;
    unawaited(_start(d, ++_press));
  }

  /// The shortcut was let go.
  @visibleForTesting
  void keyUp() {
    final at = _pressedAt;
    if (at == null || _handsFree || _busy) return;
    // A tap, not a hold: hands-free until the next tap.
    if (DateTime.now().difference(at) < const Duration(milliseconds: 350)) {
      _handsFree = true;
      diag('flow', 'hands-free');
      return;
    }
    unawaited(_finish());
  }

  /// Where the text would go. A field that cannot be looked up counts as a
  /// secure one: nothing says it is not.
  Future<Map<String, Object?>> _lookUp() async {
    try {
      return (await _channel.invokeMapMethod<String, Object?>('focus')) ?? const {};
    } on Exception {
      return const {'secure': true};
    }
  }

  Future<void> _start(Dictation d, int press) async {
    try {
      await _listen(d, press);
    } finally {
      if (press == _press) _starting = false;
    }
  }

  Future<void> _listen(Dictation d, int press) async {
    final focus = await _lookUp();
    // Released, or detached, while the field was looked up.
    if (press != _press) return;
    _focus = focus;
    _targetApp = _focus['app'] as String?;
    diag(
      'flow',
      _focus['secure'] == true
          ? 'target: a secure field in $_targetApp'
          : 'target: $_targetApp · ${_focus['field'] ?? '?'} · ${(_focus['before'] as String?)?.length ?? 0} characters before',
    );
    diag('flow', 'start');
    await _channel.invokeMethod<void>('show', {'cancel': cancelLabel, 'done': doneLabel});
    if (press != _press) return;
    unawaited(_takeEscape(press));
    _push(force: true);
    final ok = await d.start();
    if (press != _press) return;
    _starting = false;
    if (!ok) {
      diag('flow', 'dictation did not start: ${d.failure?.name} ${d.detail ?? ''}');
      await _channel.invokeMethod<void>('update', {'text': d.detail ?? d.failure?.name ?? '', 'levels': <double>[]});
      await Future<void>.delayed(const Duration(seconds: 2));
      if (press != _press) return;
      await _channel.invokeMethod<void>('hide');
      await _giveEscapeBack();
      _pressedAt = null;
    }
  }

  Future<void> _finish() async {
    final d = _dictation;
    final api = _api;
    if (d == null || api == null || _busy) return;
    // The capsule's button, once nothing is running any more.
    if (!d.running && !_starting) return;
    _busy = true;
    _calledOff = false;
    final starting = _starting;
    _starting = false;
    _press++;
    try {
      if (starting) {
        // Ended before the microphone was open: nothing was heard, and it
        // stays closed. The model may go on loading, for the next time.
        diag('flow', 'ended before it listened');
        unawaited(d.stop());
        return;
      }
      var text = (await d.stop()).trim();
      if (text.isEmpty) {
        diag('flow', 'nothing recognised');
        return;
      }
      // What goes into a secure field, a password, does not leave this Mac:
      // it is inserted as recognised. Asked again, since the text lands
      // where the cursor is now.
      final secure = _focus['secure'] == true || (await _lookUp())['secure'] == true;
      if (clean && cleanAvailable && !secure) {
        await _channel.invokeMethod<void>('update', {'text': cleaning, 'levels': <double>[], 'busy': true});
        final watch = Stopwatch()..start();
        final context = useContext
            ? {
                'window': _focus['window'] as String? ?? '',
                'field': _focus['field'] as String? ?? '',
                'before': _focus['before'] as String? ?? '',
                'after': _focus['after'] as String? ?? '',
              }
            : null;
        try {
          text = await api.cleanDictation(text, app: _targetApp, context: context);
          diag('flow', 'cleaned in ${watch.elapsedMilliseconds} ms');
        } on ApiException catch (e) {
          // The raw text is better than none.
          diag('flow', 'cleanup failed, inserting as recognised: ${e.message}');
        }
      }
      if (!secure) {
        text = seam(text, before: _focus['before'] as String? ?? '', after: _focus['after'] as String? ?? '');
      }
      if (_calledOff) return;
      final ok = await _channel.invokeMethod<bool>('insert', {'text': text}) ?? false;
      // Not even the length of a password is written down.
      final what = secure ? 'inserted into a secure field' : 'inserted ${text.length} characters';
      diag('flow', ok ? what : 'not inserted: no Accessibility permission');
      if (!ok) {
        trusted = false;
        notifyListeners();
      }
    } finally {
      if (!_calledOff) await _channel.invokeMethod<void>('hide');
      await _giveEscapeBack();
      _busy = false;
      _pressedAt = null;
      _handsFree = false;
    }
  }

  /// The panel follows the dictation: the words, or the model's download,
  /// and the waveform — at most twenty times a second.
  void _push({bool force = false}) {
    final d = _dictation;
    if (d == null || _busy) return;
    final now = DateTime.now();
    if (!force && now.difference(_lastPush) < const Duration(milliseconds: 50)) return;
    _lastPush = now;
    // No placeholder while listening: the waveform says it, and the capsule
    // stays small until there are words.
    final text = d.preparing ? loading : d.text;
    final levels = d.levels.length > 40 ? d.levels.sublist(d.levels.length - 40) : d.levels;
    unawaited(
      _channel.invokeMethod<void>('update', {
        // The whole text: the capsule fits what it can and keeps the end.
        'text': text.length > 4000 ? text.substring(text.length - 4000) : text,
        'levels': levels,
        'busy': d.preparing,
      }),
    );
  }

  /// Lets go of the dictation, and of a press that is still starting it.
  void _drop() {
    _press++;
    unawaited(_giveEscapeBack());
    _starting = false;
    _dictation?.dispose();
    _dictation = null;
  }

  Future<void> detach() async {
    _trustPoll?.cancel();
    _lifecycle?.dispose();
    _lifecycle = null;
    await _unregister();
    _drop();
    _api = null;
  }
}

/// The joint between what is in the field and what is inserted (#362): a
/// space where the text before does not end in one (or in an opening
/// bracket or quote), a space after where a word follows directly. The case
/// of the first letter is left alone — in German a capital may be a noun,
/// and the cleanup, which sees the context, decides it.
String seam(String text, {required String before, required String after}) {
  if (text.isEmpty) return text;
  var t = text;
  // Characters after which the text follows without a space, and with which
  // it may begin without one.
  const opens = ' \t\n([{"\'/-„“‚‘«»';
  const closes = ' \t\n.,;:!?)]}';
  if (before.isNotEmpty && !opens.contains(before[before.length - 1]) && !closes.contains(t[0])) {
    t = ' $t';
  }
  if (after.isNotEmpty && RegExp(r'^[\p{L}\p{N}]', unicode: true).hasMatch(after) && !t.endsWith(' ')) {
    t = '$t ';
  }
  return t;
}
