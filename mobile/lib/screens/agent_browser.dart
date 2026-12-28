import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../api.dart';
import '../api_browser.dart';
import '../face.dart';
import '../i18n.dart';
import '../icons.dart';
import '../models.dart';
import '../theme.dart';

const _reload = AppIcon(Icons.refresh_rounded, CupertinoIcons.refresh);
const _pause = AppIcon(Icons.pause_rounded, CupertinoIcons.pause);
const _play = AppIcon(Icons.play_arrow_rounded, CupertinoIcons.play);
const _back = AppIcon(Icons.chevron_left_rounded, CupertinoIcons.chevron_left);

/// The agent's open browser, live (#887): its page, what it does there, and
/// the way to pause it or take over. The server decides who may, and ends a
/// takeover by itself once nobody asks for the picture any more.
///
/// It asks only while [active], and gives a takeover back when that ends.
class AgentBrowser extends StatefulWidget {
  const AgentBrowser({
    super.key,
    required this.api,
    required this.me,
    required this.agent,
    required this.active,
    this.mayGive = false,
  });

  /// May change what this agent has access to.
  final bool mayGive;

  final CoveyApi api;
  final Me me;
  final AgentDetail agent;
  final bool active;

  @override
  State<AgentBrowser> createState() => _AgentBrowserState();
}

class _AgentBrowserState extends State<AgentBrowser> {
  LiveBrowser? _now;
  BrowserPage? _page;
  Uint8List? _image;
  String _rev = '';
  String? _error;
  Timer? _timer;
  bool _asking = false, _again = false;
  int _width = 800;

  /// Acts go out one after the other: a click has to arrive before what is
  /// typed into it.
  Future<void> _queue = Future.value();

  final _address = TextEditingController();
  final _addressFocus = FocusNode();
  final _text = TextEditingController();
  final _picture = FocusNode();

  /// The place the page is shown in.
  ({int width, int height})? _window;

  /// The pointer's way, played one place after the other: a look brings
  /// several at once, and shown as they arrive only the last would be seen.
  static const _stepTime = Duration(milliseconds: 160);
  final _way = <BrowserMove>[];
  final _clicks = <BrowserMove>[];
  BrowserMove? _at;
  int? _seen;
  Timer? _wayTimer;

  /// Opened from here: taken over as soon as the sandbox is up.
  bool _opening = false, _wasOpening = false;

  /// Where a browser opened by hand begins when it has been nowhere yet.
  static const _start = 'https://www.bing.com/';

  Offset _wheel = Offset.zero;
  Offset _wheelAt = Offset.zero;
  Timer? _wheelTimer;

  bool get _mine => (_now?.live ?? false) && _now!.mode == 'taken' && _now!.mine;
  String get _id => widget.agent.id;

  @override
  void initState() {
    super.initState();
    if (widget.active) _ask();
  }

  @override
  void didUpdateWidget(AgentBrowser old) {
    super.didUpdateWidget(old);
    if (old.agent.id != _id) {
      _letGo(old.agent.id);
      _now = null;
      _page = null;
      _image = null;
      _rev = '';
      _opening = _wasOpening = false;
      _seen = null;
      _at = null;
      _way.clear();
      _clicks.clear();
      if (widget.active) _ask();
    } else if (old.active && !widget.active) {
      _letGo(_id);
      _timer?.cancel();
    } else if (!old.active && widget.active) {
      _ask();
    }
  }

  @override
  void dispose() {
    _letGo(_id);
    _timer?.cancel();
    _wheelTimer?.cancel();
    _wayTimer?.cancel();
    _address.dispose();
    _addressFocus.dispose();
    _text.dispose();
    _picture.dispose();
    super.dispose();
  }

  void _letGo(String id) {
    if (!_mine) return;
    unawaited(widget.api.controlBrowser(id, 'agent').catchError((_) => null));
  }

  Future<void> _ask() async {
    if (_asking) {
      _again = true;
      return;
    }
    _timer?.cancel();
    final life = WidgetsBinding.instance.lifecycleState;
    final hidden = life == AppLifecycleState.hidden || life == AppLifecycleState.paused;
    if (!hidden) {
      _asking = true;
      final id = _id;
      try {
        final v = await widget.api.liveBrowser(id, width: _width, have: _rev, window: _window);
        if (!mounted) return;
        if (id == _id) {
          setState(() {
            _now = v;
            _error = null;
            if (v.page != null) {
              _page = v.page;
              _image = v.image ?? _image;
              _rev = v.rev;
            } else if (v.state == 'withheld') {
              // Otherwise the last picture stays: while a page is loading, and
              // once the agent is done.
              _page = null;
              _image = null;
              _rev = '';
            }
          });
          if (!_addressFocus.hasFocus) _address.text = _page?.url ?? '';
          _follow(v.page?.trail ?? const []);
          _opened(v);
        }
      } on ApiException catch (e) {
        // An instance from before the live browser knows no such address and
        // says so in plain text; its own refusals carry a sentence (#904).
        final unknown = e.status == 404 && e.message.startsWith('HTTP 404');
        if (mounted) setState(() => _error = unknown ? Strings.of(context).t('liveBrowser.tooOld') : e.message);
      } finally {
        _asking = false;
      }
    }
    if (!mounted || !widget.active) return;
    if (_again) {
      _again = false;
      return _ask();
    }
    final open = !hidden && _error == null && (_now?.state == 'open' || _now?.state == 'busy');
    _timer = Timer(Duration(milliseconds: open ? 500 : (_opening ? 1000 : 4000)), _ask);
  }

  void _follow(List<BrowserMove> trail) {
    final last = trail.isEmpty ? 0 : trail.last.n;
    // What was there when the view opened is not played, and a lower count is a
    // browser that started anew.
    if (_seen == null || last < _seen!) {
      _seen = last;
      _way.clear();
      return;
    }
    _way.addAll(trail.where((m) => m.n > _seen!));
    _seen = last;
    if (_wayTimer?.isActive != true) _playWay();
  }

  void _playWay() {
    if (_way.isEmpty || !mounted) return;
    final m = _way.removeAt(0);
    setState(() {
      _at = m;
      if (m.click) _clicks.add(m);
      if (_clicks.length > 4) _clicks.removeAt(0);
    });
    _wayTimer = Timer(_stepTime, _playWay);
  }

  Future<void> _open() async {
    setState(() {
      _opening = true;
      _error = null;
    });
    try {
      await widget.api.openBrowser(_id);
      if (mounted) await _ask();
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _opening = false;
          _error = e.message;
        });
      }
    }
  }

  /// The browser asked for is there, or did not come.
  void _opened(LiveBrowser v) {
    if (!_opening) return;
    if (v.opening) _wasOpening = true;
    if (v.state == 'none' || v.state == 'open') {
      setState(() => _opening = _wasOpening = false);
      _control('taken');
      if (v.state == 'none') _act({'type': 'navigate', 'url': _page?.url.isNotEmpty == true ? _page!.url : _start});
    } else if (_wasOpening && !v.opening) {
      setState(() {
        _opening = _wasOpening = false;
        _error = Strings.of(context).t('liveBrowser.openFailed');
      });
    }
  }

  Widget? _openButton(BuildContext context) {
    final now = _now;
    if (now == null || !now.mayAct || (now.state != 'asleep' && now.state != 'none')) return null;
    return OutlinedButton(
      key: const ValueKey('open-browser'),
      onPressed: _opening ? null : _open,
      child: Text(_opening ? context.t('liveBrowser.opening') : context.t('liveBrowser.open')),
    );
  }

  /// Hovering, a few times a second and never behind anything else.
  bool _hovering = false;
  void _hover(Offset p) {
    if (_hovering || !_mine) return;
    _hovering = true;
    _queue = _queue.then((_) async {
      try {
        if (mounted && _mine) {
          await widget.api.browserInput(_id, {'type': 'move', 'x': p.dx.round(), 'y': p.dy.round()});
        }
      } on ApiException catch (_) {
        // The next one says it again, or the click does.
      }
      Timer(const Duration(milliseconds: 80), () => _hovering = false);
    });
  }

  DateTime _tapped = DateTime(0);
  Offset _tappedAt = Offset.zero;
  int _taps = 0;
  void _click(Offset p) {
    final now = DateTime.now();
    final again = now.difference(_tapped) < const Duration(milliseconds: 400) && (p - _tappedAt).distance < 12;
    _taps = again ? math.min(_taps + 1, 3) : 1;
    _tapped = now;
    _tappedAt = p;
    _act({'type': 'click', 'x': p.dx.round(), 'y': p.dy.round(), 'count': _taps});
  }

  Offset? _dragFrom, _dragTo;

  void _send(Future<void> Function() call) {
    _queue = _queue.then((_) async {
      if (!mounted) return;
      try {
        await call();
        if (mounted && _error != null) setState(() => _error = null);
        if (mounted && widget.active) await _ask();
      } on ApiException catch (e) {
        if (mounted) setState(() => _error = e.message);
      }
    });
  }

  void _control(String mode, {bool done = false, bool keep = false}) {
    setState(() {
      _stay = null;
      _notKept = null;
    });
    _send(() async {
      final why = await widget.api.controlBrowser(_id, mode, done: done, keep: keep);
      if (mounted && why != null) setState(() => _notKept = why);
    });
  }

  void _act(Map<String, Object?> event) => _send(() => widget.api.browserInput(_id, event));

  /// Why the agent did not stay signed in; stands until the browser changes
  /// hands again.
  String? _notKept;

  /// Whoever signed in decides whether the agent stays signed in (#980); null
  /// until they did. It is suggested where the agent had asked for the step.
  bool? _stay;

  /// The site it is about; empty where there is nothing to decide.
  String _stayOn(LiveBrowser? now) {
    final at = Uri.tryParse(now?.page?.url ?? '');
    if (!_mine || !now!.mayKeep || at == null || !at.isScheme('https')) return '';
    return at.host.replaceFirst(RegExp(r'^www\.'), '');
  }

  bool _stays(LiveBrowser now) => _stayOn(now).isNotEmpty && (_stay ?? now.asks.isNotEmpty);

  Widget _staying(BuildContext context, LiveBrowser now, String site) => CheckboxListTile(
    key: const ValueKey('browser-stay'),
    value: _stays(now),
    onChanged: (v) => setState(() => _stay = v),
    controlAffinity: ListTileControlAffinity.leading,
    dense: true,
    visualDensity: VisualDensity.compact,
    title: Text(
      context.t('liveBrowser.stay', args: {'name': widget.agent.displayName, 'site': site}),
      style: context.type.bodyMedium,
    ),
  );

  void _navigate(String to) {
    final u = to.trim();
    if (u.isEmpty) return;
    _act({'type': 'navigate', 'url': RegExp('^https?://', caseSensitive: false).hasMatch(u) ? u : 'https://$u'});
  }

  /// Gathers a wheel's or finger's way, so that one turn is a few requests.
  void _scrollBy(Offset at, Offset by) {
    _wheel += by;
    _wheelAt = at;
    _wheelTimer ??= Timer(const Duration(milliseconds: 120), () {
      _wheelTimer = null;
      _act({
        'type': 'scroll',
        'x': _wheelAt.dx.round(),
        'y': _wheelAt.dy.round(),
        'dx': _wheel.dx.round(),
        'dy': _wheel.dy.round(),
      });
      _wheel = Offset.zero;
    });
  }

  static final _keys = {
    LogicalKeyboardKey.enter: 'Enter',
    LogicalKeyboardKey.numpadEnter: 'Enter',
    LogicalKeyboardKey.tab: 'Tab',
    LogicalKeyboardKey.backspace: 'Backspace',
    LogicalKeyboardKey.delete: 'Delete',
    LogicalKeyboardKey.escape: 'Escape',
    LogicalKeyboardKey.arrowUp: 'ArrowUp',
    LogicalKeyboardKey.arrowDown: 'ArrowDown',
    LogicalKeyboardKey.arrowLeft: 'ArrowLeft',
    LogicalKeyboardKey.arrowRight: 'ArrowRight',
    LogicalKeyboardKey.home: 'Home',
    LogicalKeyboardKey.end: 'End',
    LogicalKeyboardKey.pageUp: 'PageUp',
    LogicalKeyboardKey.pageDown: 'PageDown',
  };

  KeyEventResult _typed(FocusNode _, KeyEvent e) {
    if (!_mine || e is KeyUpEvent) return KeyEventResult.ignored;
    final board = HardwareKeyboard.instance;
    if (board.isMetaPressed || board.isControlPressed) {
      if (e.logicalKey != LogicalKeyboardKey.keyV) return KeyEventResult.ignored;
      unawaited(
        Clipboard.getData(Clipboard.kTextPlain).then((d) {
          final s = d?.text ?? '';
          if (mounted && _mine && s.isNotEmpty) _act({'type': 'text', 'text': s});
        }),
      );
      return KeyEventResult.handled;
    }
    final key = _keys[e.logicalKey];
    if (key != null) {
      _act({'type': 'key', 'key': board.isShiftPressed ? 'Shift+$key' : key});
      return KeyEventResult.handled;
    }
    final c = e.character;
    if (c == null || c.isEmpty || c.codeUnitAt(0) < 32) return KeyEventResult.ignored;
    _act({'type': 'text', 'text': c});
    return KeyEventResult.handled;
  }

  String _step(BuildContext context, BrowserStep s) => context.t('liveBrowser.step.${s.action}');

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final now = _now, page = _page, image = _image;
    final open = now != null && page != null && image != null;
    return Padding(
      padding: EdgeInsets.fromLTRB(8, 0, 8, 8 + MediaQuery.paddingOf(context).bottom),
      child: LayoutBuilder(
        builder: (context, box) {
          final want = math.min(box.maxWidth * math.min(MediaQuery.devicePixelRatioOf(context), 2), 1600);
          _width = (want / 100).ceil() * 100;
          // Before the first picture: the whole view less the bars around the page.
          _window ??= (width: box.maxWidth.round(), height: math.max(box.maxHeight - 150, 300).round());
          return Material(
            color: c.surface2,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: c.hairline, width: 0.5),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (now != null && now.asks.isNotEmpty) _asked(context, now.asks),
                Expanded(child: open ? _browser(context, now, page, image) : _nothing(context)),
              ],
            ),
          );
        },
      ),
    );
  }

  /// What the agent waits for somebody at this page for (#959).
  Widget _asked(BuildContext context, String asks) {
    final c = context.colors;
    return ColoredBox(
      color: c.bgWait,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.t('liveBrowser.asks', args: {'name': widget.agent.displayName}),
              style: context.type.bodyMedium?.copyWith(color: c.textWait, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(
              asks,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: context.type.bodySmall?.copyWith(color: c.textPrimary),
            ),
          ],
        ),
      ),
    );
  }

  bool _giving = false;

  Future<void> _give() async {
    setState(() => _giving = true);
    try {
      await widget.api.giveBrowser(_id, enabled: _now!.enabled);
      if (mounted) await _ask();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _giving = false);
    }
  }

  /// The agent has no browser at all: said so, with the one step to one.
  List<Widget> _unequipped(BuildContext context) {
    final args = {'name': widget.agent.displayName};
    final may = widget.mayGive && (_now!.enabled || widget.me.role == 'org_admin' || widget.me.role == 'security');
    return [
      Text(
        context.t('liveBrowser.unequipped', args: args),
        textAlign: TextAlign.center,
        style: context.type.titleMedium,
      ),
      const SizedBox(height: 6),
      Text(
        context.t(may ? 'liveBrowser.giveHint' : 'liveBrowser.giveAsk', args: args),
        textAlign: TextAlign.center,
        style: context.type.bodyMedium?.copyWith(color: context.colors.textSecondary),
      ),
      if (may) ...[
        const SizedBox(height: 16),
        FilledButton(
          key: const ValueKey('give-browser'),
          onPressed: _giving ? null : _give,
          child: Text(context.t('liveBrowser.give')),
        ),
      ],
    ];
  }

  Widget _nothing(BuildContext context) {
    final a = widget.agent;
    final key = switch (_now?.state) {
      'none' => 'liveBrowser.none',
      'asleep' => 'liveBrowser.asleep',
      'unsupported' => 'liveBrowser.unsupported',
      'withheld' => 'liveBrowser.withheld',
      _ => 'liveBrowser.loading',
    };
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 300),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Face(
                slug: a.slug,
                state: faceStateOf(killed: a.killed, status: a.status),
                size: 72,
              ),
              const SizedBox(height: 12),
              if (_error == null && _now?.state == 'unequipped')
                ..._unequipped(context)
              else
                Text(
                  _error ?? context.t(key, args: {'name': a.displayName}),
                  textAlign: TextAlign.center,
                  style: context.type.bodyMedium?.copyWith(color: context.colors.textSecondary),
                ),
              if (_openButton(context) case final button?) ...[const SizedBox(height: 16), button],
            ],
          ),
        ),
      ),
    );
  }

  Widget _browser(BuildContext context, LiveBrowser now, BrowserPage page, Uint8List image) {
    final c = context.colors;
    final line = Divider(height: 0.5, thickness: 0.5, color: c.hairline);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ColoredBox(
          color: c.fill,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: c.surface2,
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
                ),
                child: Text(
                  page.title.isEmpty ? page.url : page.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.type.bodySmall?.copyWith(color: c.textPrimary, fontWeight: FontWeight.w500),
                ),
              ),
            ),
          ),
        ),
        _bar(context, page),
        line,
        Expanded(child: _canvas(context, now, page, image)),
        line,
        if (_mine) _typing(context),
        if (_stayOn(now) case final site when site.isNotEmpty) _staying(context, now, site),
        _status(context, now),
        if (now.steps.isNotEmpty) ...[line, _steps(context, now.steps)],
      ],
    );
  }

  Widget _mark(AppIcon icon, String label, VoidCallback? onTap) => IconButton(
    onPressed: onTap,
    tooltip: context.t(label),
    constraints: const BoxConstraints(minWidth: 34, minHeight: 40),
    padding: EdgeInsets.zero,
    style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
    color: context.colors.textPrimary,
    disabledColor: context.colors.textMuted.withValues(alpha: 0.6),
    icon: Icon(icon.of(context), size: 18),
  );

  Widget _bar(BuildContext context, BrowserPage page) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 8, 4),
      child: Row(
        children: [
          _mark(_back, 'liveBrowser.back', _mine && page.back ? () => _act({'type': 'back'}) : null),
          _mark(
            AppIcons.chevron,
            'liveBrowser.forward',
            _mine && page.forward ? () => _act({'type': 'forward'}) : null,
          ),
          _mark(_reload, 'liveBrowser.reload', _mine ? () => _act({'type': 'reload'}) : null),
          const SizedBox(width: 6),
          Expanded(
            child: Container(
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(color: c.fill, borderRadius: BorderRadius.circular(17)),
              child: Row(
                children: [
                  if (page.url.startsWith('https:')) ...[
                    Icon(AppIcons.lock.of(context), size: 13, color: c.textSuccess),
                    const SizedBox(width: 6),
                  ],
                  Expanded(
                    child: Semantics(
                      label: context.t('liveBrowser.address'),
                      child: TextField(
                        controller: _address,
                        focusNode: _addressFocus,
                        readOnly: !_mine,
                        autocorrect: false,
                        enableSuggestions: false,
                        keyboardType: TextInputType.url,
                        textInputAction: TextInputAction.go,
                        onSubmitted: _mine ? _navigate : null,
                        style: context.type.bodySmall?.copyWith(
                          fontFamily: 'Menlo',
                          fontFamilyFallback: const ['monospace'],
                          color: c.textPrimary,
                        ),
                        decoration: const InputDecoration.collapsed(hintText: ''),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _canvas(BuildContext context, LiveBrowser now, BrowserPage page, Uint8List image) {
    final touch = switch (defaultTargetPlatform) {
      TargetPlatform.iOS || TargetPlatform.android => true,
      _ => false,
    };
    final takes = now.live && now.mayAct && now.mode != 'taken';
    return LayoutBuilder(
      builder: (context, box) {
        _window = (width: box.maxWidth.round(), height: box.maxHeight.round());
        final scale = page.width > 0 ? box.maxWidth / page.width : 1.0;
        final height = page.height > 0 ? page.height * scale : box.maxHeight;
        Offset at(Offset p) => p / scale;
        Widget picture = Image.memory(
          image,
          width: box.maxWidth,
          height: height,
          fit: BoxFit.fill,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
          semanticLabel: context.t('liveBrowser.picture', args: {'name': widget.agent.displayName}),
        );
        final x = _at?.x ?? page.x, y = _at?.y ?? page.y;
        if (now.live) {
          picture = Stack(
            clipBehavior: Clip.none,
            children: [
              picture,
              for (final m in _clicks)
                Positioned(
                  key: ValueKey('click:${m.n}'),
                  left: m.x * scale - 18,
                  top: m.y * scale - 18,
                  child: const IgnorePointer(child: _Ring()),
                ),
              // One's own hand is the cursor itself.
              if (!_mine && x != null && y != null)
                AnimatedPositioned(
                  duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : _stepTime,
                  left: x * scale,
                  top: y * scale,
                  child: IgnorePointer(child: _Pointer(name: now.mode == 'taken' ? now.by : widget.agent.displayName)),
                ),
            ],
          );
        }
        // The first click takes the browser over and does nothing on the page:
        // nobody should press a button there by reaching for it.
        if (takes) {
          picture = Tooltip(
            message: context.t('liveBrowser.clickToControl'),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _control('taken'),
              child: MouseRegion(cursor: SystemMouseCursors.click, child: picture),
            ),
          );
        }
        if (_mine) {
          picture = Focus(
            focusNode: _picture,
            onKeyEvent: _typed,
            child: Listener(
              onPointerSignal: (e) {
                if (e is! PointerScrollEvent) return;
                GestureBinding.instance.pointerSignalResolver.register(
                  e,
                  (_) => _scrollBy(at(e.localPosition), e.scrollDelta),
                );
              },
              onPointerPanZoomUpdate: (e) => _scrollBy(at(e.localPosition), -e.localPanDelta),
              onPointerHover: (e) => _hover(at(e.localPosition)),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (d) {
                  _picture.requestFocus();
                  _click(at(d.localPosition));
                },
                // With a mouse a drag is one on the page; a finger scrolls it.
                onPanStart: touch ? null : (d) => _dragFrom = _dragTo = at(d.localPosition),
                onPanUpdate: touch ? null : (d) => _dragTo = at(d.localPosition),
                onPanEnd: touch
                    ? null
                    : (_) {
                        final from = _dragFrom!, to = _dragTo!;
                        _act({
                          'type': 'drag',
                          'x': from.dx.round(),
                          'y': from.dy.round(),
                          'tx': to.dx.round(),
                          'ty': to.dy.round(),
                        });
                      },
                onVerticalDragUpdate: touch ? (d) => _scrollBy(at(d.localPosition), -d.delta / scale) : null,
                child: picture,
              ),
            ),
          );
        }
        final content = ColoredBox(
          color: Colors.white,
          child: SizedBox(width: box.maxWidth, height: height, child: picture),
        );
        // A desktop page on a phone is small: two fingers bring it closer.
        if (touch) {
          return ClipRect(
            child: InteractiveViewer(
              maxScale: 5,
              constrained: false,
              boundaryMargin: EdgeInsets.only(bottom: math.max(0, box.maxHeight - height)),
              child: content,
            ),
          );
        }
        return SingleChildScrollView(physics: _mine ? const NeverScrollableScrollPhysics() : null, child: content);
      },
    );
  }

  Widget _typing(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 8, 6, 0),
    child: Row(
      children: [
        Expanded(
          child: Container(
            constraints: const BoxConstraints(minHeight: 40),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(color: context.colors.fill, borderRadius: BorderRadius.circular(20)),
            child: TextField(
              controller: _text,
              autocorrect: false,
              enableSuggestions: false,
              onSubmitted: (_) => _insert(),
              decoration: InputDecoration.collapsed(hintText: context.t('liveBrowser.typeHere')),
            ),
          ),
        ),
        _mark(AppIcons.send, 'liveBrowser.insert', _insert),
        _mark(
          const AppIcon(Icons.backspace_outlined, CupertinoIcons.delete_left),
          'liveBrowser.delete',
          () => _act({'type': 'key', 'key': 'Backspace'}),
        ),
        _mark(
          const AppIcon(Icons.keyboard_tab_rounded, CupertinoIcons.arrow_right_to_line),
          'liveBrowser.tabKey',
          () => _act({'type': 'key', 'key': 'Tab'}),
        ),
        _mark(
          const AppIcon(Icons.keyboard_return_rounded, CupertinoIcons.return_icon),
          'liveBrowser.enter',
          () => _act({'type': 'key', 'key': 'Enter'}),
        ),
      ],
    ),
  );

  void _insert() {
    if (_text.text.isEmpty) return;
    _act({'type': 'text', 'text': _text.text});
    _text.clear();
  }

  Widget _status(BuildContext context, LiveBrowser now) {
    final c = context.colors;
    final a = widget.agent;
    final name = a.displayName;
    final (who, what) = switch (now.live ? now.mode : 'last') {
      'last' => (
        context.t('liveBrowser.last'),
        now.at == null ? '' : DateFormat.yMMMd(Strings.of(context).language).add_Hm().format(now.at!),
      ),
      'paused' => (
        context.t('liveBrowser.agentPaused', args: {'name': name}),
        context.t('liveBrowser.pausedBy', args: {'by': now.by}),
      ),
      'taken' => (
        now.mine ? context.t('liveBrowser.youHave') : context.t('liveBrowser.otherHas', args: {'by': now.by}),
        context.t('liveBrowser.waits', args: {'name': name}),
      ),
      _ => (
        context.t('liveBrowser.agentHas', args: {'name': name}),
        now.steps.isEmpty ? context.t('liveBrowser.idle') : _step(context, now.steps.last),
      ),
    };
    final small = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(44, 40)),
      padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14)),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Row(
        children: [
          Face(
            slug: a.slug,
            state: now.mode == 'agent' ? faceStateOf(killed: a.killed, status: a.status) : FaceState.waiting,
            size: 36,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(who, style: context.type.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                  Text(what, style: context.type.bodySmall?.copyWith(color: c.textSecondary)),
                  if (_error ??
                          (_notKept == null ? null : context.t('liveBrowser.notKept', args: {'reason': _notKept!}))
                      case final wrong?)
                    Text(wrong, style: context.type.bodySmall?.copyWith(color: c.textDanger)),
                ],
              ),
            ),
          ),
          if (_openButton(context) case final button?) ...[const SizedBox(width: 6), button],
          if (now.live && now.mayAct && now.mode != 'taken') ...[
            _mark(
              now.mode == 'paused' ? _play : _pause,
              now.mode == 'paused' ? 'liveBrowser.resume' : 'liveBrowser.pause',
              () => _control(now.mode == 'paused' ? 'agent' : 'paused'),
            ),
            const SizedBox(width: 6),
            OutlinedButton(
              style: small,
              onPressed: () => _control('taken'),
              child: Text(context.t('liveBrowser.takeOver')),
            ),
          ],
          if (_mine) ...[
            const SizedBox(width: 6),
            if (now.asks.isEmpty)
              FilledButton(
                style: small,
                onPressed: () => _control('agent', keep: _stays(now)),
                child: Text(context.t('liveBrowser.giveBack')),
              )
            else
              // Giving it back without the step is leaving the view.
              FilledButton(
                key: const ValueKey('browser-done'),
                style: small,
                onPressed: () => _control('agent', done: true, keep: _stays(now)),
                child: Text(context.t('liveBrowser.done')),
              ),
          ],
        ],
      ),
    );
  }

  Widget _steps(BuildContext context, List<BrowserStep> steps) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          Text(context.t('liveBrowser.steps'), style: context.type.bodySmall?.copyWith(color: c.textSecondary)),
          const SizedBox(width: 14),
          Expanded(
            child: Wrap(
              spacing: 12,
              runSpacing: 6,
              children: [
                for (final (i, s) in steps.indexed)
                  Tooltip(
                    message: s.target.isEmpty ? _step(context, s) : '${_step(context, s)} · ${s.target}',
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: s.failed
                            ? c.textDanger
                            : i == steps.length - 1
                            ? c.textPrimary
                            : c.borderStrong,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A click, as a ring that opens.
class _Ring extends StatelessWidget {
  const _Ring();

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: const Duration(milliseconds: 900),
    curve: Curves.easeOut,
    builder: (context, v, _) => Opacity(
      opacity: 1 - v,
      child: Transform.scale(
        scale: 0.3 + v,
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: const Color(0x4DFF9500),
            border: Border.all(color: const Color(0xF2FF9500), width: 2),
          ),
        ),
      ),
    ),
  );
}

/// Where the agent points, with its name at it.
class _Pointer extends StatelessWidget {
  const _Pointer({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const CustomPaint(size: Size(18, 21), painter: _Arrow()),
        Padding(
          padding: const EdgeInsets.only(top: 17),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(color: const Color(0xFF111111), borderRadius: BorderRadius.circular(10)),
            child: Text(
              name,
              style: context.type.labelSmall?.copyWith(color: Colors.white, fontWeight: FontWeight.w600),
            ),
          ),
        ),
      ],
    ),
  );
}

class _Arrow extends CustomPainter {
  const _Arrow();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(1.3);
    final p = Path()
      ..moveTo(0, 0)
      ..lineTo(12, 8)
      ..lineTo(6.5, 9.2)
      ..lineTo(3.8, 15)
      ..close();
    canvas.drawPath(p, Paint()..color = const Color(0xFF111111));
    canvas.drawPath(
      p,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
  }

  @override
  bool shouldRepaint(_Arrow oldDelegate) => false;
}
