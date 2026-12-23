import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'admin/targets_bits.dart' show openBrowser;
import 'api.dart';
import 'chat_text.dart';
import 'corner.dart';
import 'face.dart';
import 'i18n.dart';
import 'icons.dart';
import 'live.dart';
import 'models.dart';
import 'theme.dart';

/// The panel in the corner of the Mac's screen (#913). It runs in an engine of
/// its own (`cornerMain` in main.dart) that has no plugins: what it needs from
/// the system goes over [cornerChannel].
const cornerChannel = MethodChannel('covey/corner-panel');

/// What the panel is told: where to speak to, in which language, and how many
/// birds the person wants.
typedef CornerConfig = ({CoveyApi api, Strings strings, int count});

Future<CornerConfig?> _config(Object? raw, CoveyApi? now) async {
  if (raw is! Map) return null;
  final instance = raw['instance'], key = raw['key'];
  if (instance is! String || key is! String) return null;
  final next = CoveyApi(parseInstance(instance), key);
  return (
    // The same connection keeps its birds and its stream: only their number
    // changed.
    api: now != null && now.fingerprint == next.fingerprint ? now : next,
    strings: await Strings.load(Locale(raw['language'] as String? ?? 'en')),
    count: raw['count'] as int? ?? CornerBirds.most,
  );
}

void runCorner() {
  WidgetsFlutterBinding.ensureInitialized();
  openBrowser = (uri) async => await cornerChannel.invokeMethod<bool>('browse', '$uri') ?? false;
  runApp(const CornerApp());
}

class CornerApp extends StatefulWidget {
  const CornerApp({super.key});

  @override
  State<CornerApp> createState() => _CornerAppState();
}

class _CornerAppState extends State<CornerApp> {
  CornerConfig? _now;
  bool _left = false, _top = false;

  @override
  void initState() {
    super.initState();
    cornerChannel.setMethodCallHandler((call) async {
      if (call.method == 'config') await _take(call.arguments);
      if (call.method == 'corner') _place(call.arguments);
    });
    unawaited(_start());
  }

  Future<void> _start() async {
    _place(await cornerChannel.invokeMethod<Object?>('corner'));
    await _take(await cornerChannel.invokeMethod<Object?>('config'));
  }

  void _place(Object? c) {
    if (c is! Map || !mounted) return;
    setState(() {
      _left = c['left'] == true;
      _top = c['top'] == true;
    });
  }

  Future<void> _take(Object? raw) async {
    final next = await _config(raw, _now?.api);
    if (!mounted) return;
    if (next == null) {
      LiveEvents.instance.stop();
    } else {
      LiveEvents.instance.start(next.api);
    }
    setState(() => _now = next);
  }

  @override
  Widget build(BuildContext context) {
    final now = _now;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      color: Colors.transparent,
      theme: coveyTheme(Brightness.light),
      darkTheme: coveyTheme(Brightness.dark),
      home: now == null
          ? const SizedBox.shrink()
          : StringsScope(
              strings: now.strings,
              child: Corner(
                key: ValueKey(now.api),
                api: now.api,
                count: now.count,
                left: _left,
                top: _top,
                window: const CornerWindow(),
              ),
            ),
    );
  }
}

/// The panel's window. Swapped in tests.
class CornerWindow {
  const CornerWindow();

  Future<void> size(Size s) => cornerChannel.invokeMethod<void>('size', {'width': s.width, 'height': s.height});

  /// `start`, `move` or `end`: the window follows the pointer, and goes to the
  /// nearest corner when it is let go.
  void drag(String phase) => cornerChannel.invokeMethod<void>('drag', phase).ignore();

  /// Takes the keyboard, without bringing the app forward, or gives it back.
  void focus(bool on) => cornerChannel.invokeMethod<void>('focus', on).ignore();
  void open(String agentId) => cornerChannel.invokeMethod<void>('open', agentId).ignore();
  void read() => cornerChannel.invokeMethod<void>('read').ignore();
  void off() => cornerChannel.invokeMethod<void>('off').ignore();
}

/// The birds, and the small conversation at one of them.
class Corner extends StatefulWidget {
  const Corner({
    super.key,
    required this.api,
    required this.window,
    this.count = CornerBirds.most,
    this.left = false,
    this.top = false,
  });

  final CoveyApi api;
  final CornerWindow window;

  /// How many birds at most.
  final int count;

  /// Which corner it stands in: the conversation opens towards the screen's
  /// middle.
  final bool left, top;

  static const bird = 58.0;
  static const _overlap = 8.0;
  static const _pad = 14.0;

  /// Above the birds: where the name of the one under the pointer stands.
  static const _names = 22.0;
  static const chat = Size(348, 452);

  static Size sizeFor(int birds, {required bool open}) {
    if (birds == 0) return Size.zero;
    final row = birds * bird - (birds - 1) * _overlap + 2 * _pad;
    const height = _names + bird + 2 * _pad;
    return open
        ? Size(row > chat.width + 2 * _pad ? row : chat.width + 2 * _pad, height + chat.height)
        : Size(row, height);
  }

  @override
  State<Corner> createState() => _CornerState();
}

class _CornerState extends State<Corner> {
  List<Agent> _birds = const [];
  Map<String, ThreadState> _threads = const {};
  String? _open;
  bool _over = false;

  /// The bird under the pointer.
  String? _at;

  /// Where the button went down, and whether the pointer has since gone far
  /// enough to mean a drag. A click with a hand that is not quite still is a
  /// click.
  Offset? _down;
  bool _dragging = false;
  static const _slack = 6.0;

  void _move(PointerMoveEvent e) {
    final down = _down;
    if (down == null) return;
    if (_dragging) return widget.window.drag('move');
    if ((e.position - down).distance < _slack) return;
    _dragging = true;
    widget.window.drag('start');
  }

  void _up() {
    _down = null;
    if (!_dragging) return;
    widget.window.drag('end');
    // The tap that belongs to this release comes after it.
    Timer.run(() => _dragging = false);
  }

  /// The birds move for a moment now and then, while the pointer is on them,
  /// and while a conversation is open. Four birds drawn at every frame all day
  /// would be felt in the battery.
  bool _lively = true;
  Timer? _rest, _wake, _poll;
  StreamSubscription<void>? _live;
  final _reads = Latest();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    _live = LiveEvents.instance.of({'chat', 'task', 'agent_status', 'roster'}).listen((_) => unawaited(_load()));
    _poll = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!LiveEvents.instance.connected) unawaited(_load());
    });
    _wake = Timer.periodic(const Duration(seconds: 25), (_) => _stir());
    _stir();
  }

  @override
  void dispose() {
    _rest?.cancel();
    _wake?.cancel();
    _poll?.cancel();
    _live?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(Corner old) {
    super.didUpdateWidget(old);
    if (old.count != widget.count) unawaited(_load());
  }

  void _stir() {
    _rest?.cancel();
    if (!_lively) setState(() => _lively = true);
    _rest = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _lively = false);
    });
  }

  Future<void> _load() async {
    final ticket = _reads.begin();
    try {
      final (agents, threads) = await (widget.api.agents(), widget.api.threads()).wait;
      if (!mounted || !_reads.isCurrent(ticket)) return;
      final before = [for (final b in _birds) b.id];
      var next = cornerBirds(agents, threads, before: before, most: widget.count);
      // The one being talked to stays until the conversation is closed.
      final open = _open;
      if (open != null && !next.any((a) => a.id == open)) {
        final talking = agents.where((a) => a.id == open && a.isColleague).firstOrNull;
        next = talking == null ? next : [...next.take(widget.count - 1), talking];
        if (talking == null) _open = null;
      }
      final news = next.any((a) => _news(a.id, threads) && !_news(a.id, _threads));
      if (next.length != _birds.length || _open != open) {
        await widget.window.size(Corner.sizeFor(next.length, open: _open != null));
        if (!mounted) return;
      }
      setState(() {
        _birds = next;
        _threads = threads;
      });
      if (news) _stir();
    } catch (_) {
      // They stay as they were; the next event or the net asks again.
    }
  }

  static bool _news(String id, Map<String, ThreadState> threads) => (threads[id]?.unread ?? 0) > 0;

  /// The window grows before the conversation is drawn and shrinks after it
  /// is gone, so that neither is cut off.
  Future<void> _toggle(String? id) async {
    final next = id == _open ? null : id;
    if (next != null && _open == null) {
      await widget.window.size(Corner.sizeFor(_birds.length, open: true));
      if (!mounted) return;
    }
    setState(() => _open = next);
    widget.window.focus(next != null);
    if (next == null) {
      await WidgetsBinding.instance.endOfFrame;
      await widget.window.size(Corner.sizeFor(_birds.length, open: false));
    }
  }

  Future<void> _menu() async {
    // The menu needs the room the conversation takes.
    final closed = _open == null;
    if (closed) await widget.window.size(Corner.sizeFor(_birds.length, open: true));
    if (!mounted) return;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    final box = context.size ?? Size.zero;
    final picked = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        widget.left ? Corner._pad : box.width - Corner._pad,
        widget.top ? Corner.bird + Corner._names + Corner._pad : box.height - Corner.bird - 80,
        widget.left ? box.width : Corner._pad,
        0,
      ),
      items: [PopupMenuItem(value: 'off', child: Text(context.t('mobile.eckeAusblenden')))],
    );
    if (picked == 'off') return widget.window.off();
    if (closed && mounted) await widget.window.size(Corner.sizeFor(_birds.length, open: false));
  }

  @override
  Widget build(BuildContext context) {
    final open = _birds.where((a) => a.id == _open).firstOrNull;
    final birds = MouseRegion(
      onEnter: (_) => setState(() => _over = true),
      onExit: (_) => setState(() => _over = false),
      child: MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(disableAnimations: MediaQuery.disableAnimationsOf(context) || !(_lively || _over || open != null)),
        child: CustomPaint(
          painter: _birds.isEmpty ? null : BranchPainter(fromLeft: widget.left),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Corner._pad, 0, Corner._pad, Corner._pad),
            child: Listener(
              onPointerDown: (e) => _down = e.buttons == kPrimaryButton ? e.position : null,
              onPointerMove: _move,
              onPointerUp: (_) => _up(),
              onPointerCancel: (_) => _up(),
              child: GestureDetector(
                onSecondaryTapUp: (_) => _menu(),
                child: SizedBox(
                  height: Corner._names + Corner._pad + Corner.bird,
                  width: _birds.isEmpty ? 0 : _birds.length * Corner.bird - (_birds.length - 1) * Corner._overlap,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      for (final (i, a) in _birds.indexed)
                        Positioned(
                          left: i * (Corner.bird - Corner._overlap),
                          bottom: 0,
                          child: _Bird(
                            agent: a,
                            thread: _threads[a.id],
                            open: a.id == _open,
                            over: a.id == _at,
                            onOver: (on) => setState(() => _at = on ? a.id : (_at == a.id ? null : _at)),
                            onTap: () {
                              if (!_dragging) unawaited(_toggle(a.id));
                            },
                          ),
                        ),
                      for (final (i, a) in _birds.indexed)
                        if (a.id == _at && _open == null)
                          Positioned.fill(
                            left: -Corner._pad,
                            right: -Corner._pad,
                            child: IgnorePointer(
                              child: CustomSingleChildLayout(
                                delegate: _Over(Corner._pad + i * (Corner.bird - Corner._overlap) + Corner.bird / 2),
                                child: _Name(a.displayName),
                              ),
                            ),
                          ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final chat = open == null
        ? null
        : SizedBox.fromSize(
            size: Corner.chat,
            child: CornerChat(
              key: ValueKey(open.id),
              api: widget.api,
              agent: open,
              onClose: () => _toggle(null),
              onOpen: () {
                widget.window.open(open.id);
                unawaited(_toggle(null));
              },
              onRead: () {
                widget.window.read();
                unawaited(_load());
              },
            ),
          );
    return Material(
      type: MaterialType.transparency,
      child: Align(
        alignment: Alignment(widget.left ? -1 : 1, widget.top ? -1 : 1),
        // While the window changes its size a frame may be drawn at the old
        // one.
        child: OverflowBox(
          alignment: Alignment(widget.left ? -1 : 1, widget.top ? -1 : 1),
          minWidth: 0,
          minHeight: 0,
          maxWidth: double.infinity,
          maxHeight: double.infinity,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: widget.left ? CrossAxisAlignment.start : CrossAxisAlignment.end,
            children: [
              for (final w in widget.top ? [birds, chat] : [chat, birds])
                if (w != null)
                  identical(w, birds)
                      ? w
                      : Padding(
                          padding: const EdgeInsets.symmetric(horizontal: Corner._pad),
                          child: w,
                        ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The branch the birds sit on: it grows in from the edge of the screen,
/// thins out towards the middle, and ends in a few leaves. Drawn under the
/// feet, which hold on to it.
class BranchPainter extends CustomPainter {
  const BranchPainter({required this.fromLeft});

  final bool fromLeft;

  static const _bark = Color(0xFF8D6B4E), _light = Color(0xFFAE8A69), _dark = Color(0xFF6B4F39);
  static const _leaf = Color(0xFF86B86B), _leaf2 = Color(0xFF6FA257);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    // Drawn as if it grew from the right.
    if (fromLeft) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }
    final w = size.width;
    // Where the feet stand (face.dart: 95 of 100).
    const y = Corner._names + Corner._pad + Corner.bird * 0.95;
    final wood = Path()
      ..moveTo(w, y - 3)
      ..cubicTo(w * 0.72, y - 1, w * 0.4, y - 1.5, 7, y - 0.5)
      ..quadraticBezierTo(3, y + 1, 7, y + 2.5)
      ..cubicTo(w * 0.4, y + 5, w * 0.7, y + 7, w, y + 10)
      ..close();
    // A side twig, hanging down behind the wood.
    final fork = Offset(w * 0.62, y + 4);
    final twig = Path()
      ..moveTo(fork.dx, fork.dy)
      ..quadraticBezierTo(fork.dx - 10, fork.dy + 2, fork.dx - 18, fork.dy + 8);
    canvas.drawPath(
      twig,
      Paint()
        ..color = _dark
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round,
    );
    _drawLeaf(canvas, fork + const Offset(-17, 7), 2.75, 11, _leaf2);
    _drawLeaf(canvas, fork + const Offset(-12, 5), 1.9, 9, _leaf);
    canvas.drawPath(
      wood,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [_light, _bark, _dark],
          stops: [0, 0.45, 1],
        ).createShader(Rect.fromLTRB(0, y - 3, w, y + 10)),
    );
    final grain = Paint()
      ..color = _dark.withValues(alpha: 0.45)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..strokeCap = StrokeCap.round;
    for (final (from, to, down) in const [(0.93, 0.8, 4.5), (0.72, 0.64, 2.6), (0.45, 0.36, 2.0)]) {
      canvas.drawLine(Offset(w * from, y + down), Offset(w * to, y + down - 0.8), grain);
    }
    _drawLeaf(canvas, const Offset(8, y), 3.7, 11, _leaf);
    _drawLeaf(canvas, const Offset(9, y + 1.5), 2.6, 10, _leaf2);
    canvas.restore();
  }

  void _drawLeaf(Canvas canvas, Offset at, double angle, double length, Color color) {
    canvas.save();
    canvas.translate(at.dx, at.dy);
    canvas.rotate(angle);
    final half = length * 0.36;
    canvas.drawPath(
      Path()
        ..quadraticBezierTo(length * 0.45, -half * 1.5, length, 0)
        ..quadraticBezierTo(length * 0.45, half * 1.5, 0, 0),
      Paint()..color = color,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(BranchPainter old) => old.fromLeft != fromLeft;
}

/// Centred over [x], within the row.
class _Over extends SingleChildLayoutDelegate {
  const _Over(this.x);

  final double x;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints c) => BoxConstraints(maxWidth: c.maxWidth - 4);

  @override
  Offset getPositionForChild(Size size, Size child) =>
      Offset((x - child.width / 2).clamp(2, math.max(2, size.width - child.width - 2)), 1);

  @override
  bool shouldRelayout(_Over old) => old.x != x;
}

/// Who it is, over the bird under the pointer. On a ground of its own: what
/// is behind the panel may have any colour.
class _Name extends StatelessWidget {
  const _Name(this.name);

  final String name;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ExcludeSemantics(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2.5),
        decoration: BoxDecoration(
          color: c.surface0,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: c.hairline),
        ),
        child: Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.type.labelMedium?.copyWith(color: c.textPrimary),
        ),
      ),
    );
  }
}

class _Bird extends StatelessWidget {
  const _Bird({
    required this.agent,
    required this.thread,
    required this.open,
    required this.over,
    required this.onOver,
    required this.onTap,
  });

  final Agent agent;
  final ThreadState? thread;
  final bool open, over;
  final ValueChanged<bool> onOver;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final a = agent;
    final unread = (thread?.unread ?? 0) > 0;
    final asks = unread && thread?.lastKind == 'question';
    final up = over || open;
    return Semantics(
      button: true,
      label: a.displayName,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => onOver(true),
        onExit: (_) => onOver(false),
        child: GestureDetector(
          key: ValueKey('corner-bird:${a.slug}'),
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          // Under the pointer it hops up from the branch and grows a little.
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: up ? 1 : 0),
            duration: const Duration(milliseconds: 220),
            curve: up ? Curves.easeOutBack : Curves.easeOutCubic,
            builder: (context, t, child) => Transform.translate(
              offset: Offset(0, -5 * t),
              child: Transform.scale(scale: 1 + 0.12 * t, alignment: Alignment.bottomCenter, child: child),
            ),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Face(
                  slug: a.slug,
                  size: Corner.bird,
                  state: asks && !a.killed
                      ? FaceState.waiting
                      // Woken by the pointer: a sleeping one opens its eyes.
                      : faceStateOf(killed: a.killed, status: unread || up ? 'working' : a.status),
                ),
                if (unread)
                  Positioned(
                    right: 6,
                    top: 2,
                    child: Container(
                      key: ValueKey('corner-unread:${a.slug}'),
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: c.signal,
                        shape: BoxShape.circle,
                        border: Border.all(color: c.surface0, width: 2),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The conversation at a bird: what was said last, an agent's suggested
/// answers, a line to write in. Everything else is in the app, one click away.
class CornerChat extends StatefulWidget {
  const CornerChat({
    super.key,
    required this.api,
    required this.agent,
    required this.onClose,
    required this.onOpen,
    required this.onRead,
  });

  final CoveyApi api;
  final Agent agent;
  final VoidCallback onClose, onOpen, onRead;

  /// How many of the last lines are drawn.
  static const lines = 30;

  @override
  State<CornerChat> createState() => _CornerChatState();
}

class _CornerChatState extends State<CornerChat> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  List<ThreadEntry>? _entries;
  bool _pending = false, _sending = false;
  String? _error;
  DateTime? _readUpTo;
  Timer? _poll;
  StreamSubscription<void>? _live;
  final _reads = Latest();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    _live = LiveEvents.instance
        .of({'chat', 'task'}, agentId: widget.agent.id, settle: const Duration(milliseconds: 250))
        .listen((_) => unawaited(_load()));
    // The net under the stream; quicker while an answer is due.
    _poll = Timer.periodic(const Duration(seconds: 3), (t) {
      if (_pending || (!LiveEvents.instance.connected && t.tick % 3 == 0)) unawaited(_load());
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _live?.cancel();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final ticket = _reads.begin();
    try {
      final t = await widget.api.thread(widget.agent.id);
      if (!mounted || !_reads.isCurrent(ticket)) return;
      setState(() {
        _entries = t.entries.where((e) => e.text.isNotEmpty || e.said.isNotEmpty || e.files.isNotEmpty).toList();
        _pending = t.pending;
        _error = null;
      });
      final newest = t.entries
          .map((e) => e.at)
          .nonNulls
          .fold<DateTime?>(null, (n, at) => n == null || at.isAfter(n) ? at : n);
      if (newest != null && (_readUpTo == null || newest.isAfter(_readUpTo!))) {
        _readUpTo = newest;
        await widget.api.markThreadRead(widget.agent.id, newest);
        if (mounted) widget.onRead();
      }
    } on ApiException catch (e) {
      if (mounted && _entries == null) setState(() => _error = _say(e));
    }
  }

  String _say(ApiException e) => switch (e.status) {
    0 => context.t('mobile.nichtErreichbar'),
    403 => context.t(e.message.contains('team surface') ? 'mobile.teamAusKurz' : 'chat.readOnly'),
    _ => e.message,
  };

  Future<void> _send({String? quick, ThreadEntry? to}) async {
    final text = quick ?? _text.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      if (to?.taskId case final task?) {
        await widget.api.reply(task, text);
      } else {
        await widget.api.send(widget.agent.id, text);
      }
      if (quick == null) _text.clear();
      await _load();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = _say(e));
    } finally {
      if (mounted) {
        setState(() => _sending = false);
        _focus.requestFocus();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final a = widget.agent;
    final all = _entries;
    final shown = all == null
        ? const <ThreadEntry>[]
        : all.sublist(all.length > CornerChat.lines ? all.length - CornerChat.lines : 0);
    final asks = ThreadEntry.openQuestions(all ?? const []);
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): widget.onClose},
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.surface0,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: c.hairline),
          boxShadow: [BoxShadow(color: c.shadow, blurRadius: 14, offset: const Offset(0, 3))],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 6, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            a.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.type.titleMedium,
                          ),
                          if (a.jobTitle.isNotEmpty)
                            Text(
                              a.jobTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: context.type.bodySmall?.copyWith(color: c.textMuted),
                            ),
                        ],
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('corner-open'),
                      tooltip: context.t('mobile.eckeOeffnen'),
                      icon: const Icon(Icons.open_in_full_rounded, size: 17),
                      onPressed: widget.onOpen,
                    ),
                    IconButton(
                      key: const ValueKey('corner-close'),
                      tooltip: context.t('modal.close'),
                      icon: const Icon(Icons.close_rounded, size: 19),
                      onPressed: widget.onClose,
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: c.hairline),
              Expanded(
                child: ListView(
                  reverse: true,
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                  children: [
                    if (_pending)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Face(slug: a.slug, state: FaceState.thinking, size: 30),
                      ),
                    for (final e in shown.reversed)
                      _Line(
                        entry: e,
                        suggest: asks.contains(e) || (e == shown.last && !e.fromPerson),
                        onSuggestion: _sending ? null : (s) => _send(quick: s, to: asks.contains(e) ? e : null),
                      ),
                  ],
                ),
              ),
              if (_error case final error?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
                  child: Text(error, style: context.type.bodySmall?.copyWith(color: c.textDanger)),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: CallbackShortcuts(
                        bindings: {const SingleActivator(LogicalKeyboardKey.enter): _send},
                        child: TextField(
                          key: const ValueKey('corner-text'),
                          controller: _text,
                          focusNode: _focus,
                          autofocus: true,
                          minLines: 1,
                          maxLines: 4,
                          textCapitalization: TextCapitalization.sentences,
                          style: context.type.bodyMedium?.copyWith(color: c.textPrimary),
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: context.t('chat.placeholder'),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    IconButton.filled(
                      key: const ValueKey('corner-send'),
                      tooltip: context.t('chat.send'),
                      onPressed: _sending ? null : _send,
                      icon: Icon(AppIcons.send.of(context), size: 18),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({required this.entry, required this.suggest, required this.onSuggestion});

  final ThreadEntry entry;
  final bool suggest;
  final ValueChanged<String>? onSuggestion;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final mine = entry.fromPerson;
    final text = entry.said.isNotEmpty ? entry.said : entry.text;
    final body = context.type.bodyMedium!;
    final Widget line;
    if (mine) {
      line = Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        decoration: BoxDecoration(color: c.fill, borderRadius: BorderRadius.circular(16)),
        child: Text(text, style: body.copyWith(color: c.textPrimary)),
      );
    } else {
      line = ChatText(text, color: entry.kind == 'error' ? c.textDanger : c.textPrimary, style: body);
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Align(
        alignment: mine ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: mine ? 260 : double.infinity),
          child: Column(
            crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
              if (text.isNotEmpty) line,
              for (final f in entry.files) Text(f.name, style: context.type.bodySmall?.copyWith(color: c.textMuted)),
              if (suggest && entry.suggestions.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final s in entry.suggestions)
                        FilledButton(
                          key: ValueKey('suggestion:$s'),
                          onPressed: onSuggestion == null ? null : () => onSuggestion!(s),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(36, 34),
                            padding: const EdgeInsets.symmetric(horizontal: 13),
                            backgroundColor: c.surface2,
                            foregroundColor: c.textPrimary,
                            shape: const StadiumBorder(),
                          ),
                          child: Text(s),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
