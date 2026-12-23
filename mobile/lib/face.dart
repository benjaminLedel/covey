import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// An agent's face: a bird from the flock — the app's port of
/// web/src/components/Gesicht.tsx (#337, redrawn for #864).
///
/// Computed from the agent's slug, so the same agent has the same bird on
/// every device and in the browser; what somebody chose in the profile
/// ([BirdLook], #888) stands above it. The
/// hash, the eight plumages, the four builds and every path are the web's
/// numbers exactly; a test pins the hash against the web's own function, and
/// another the traits it yields. The bird shows the state the list otherwise
/// only carries as a word, and each state moves differently:
///
///   working  — breathes, looks around, blinks, hops now and then
///   waiting  — waves a wing: it is asking somebody
///   thinking — sways and looks up, three dots rise beside it
///   sleeping — eyes shut, breathes deeply, two z drift away
///   killed   — grey and still, with the no-entry sign
///
/// Still when the system asks for reduced motion; the z then stay, as on the
/// web, because there the motion itself was the information.
enum FaceState { working, waiting, thinking, sleeping, killed }

/// What the bird does in a call (#494), over [FaceState.working]:
///
///   listening — looks at the person; eyes and body grow with their voice
///   thinking  — looks up and aside, dots rising
///   speaking  — the beak opens on each word the synthesiser reaches
enum FaceTalk { listening, thinking, speaking }

/// The state the web's team shell derives from an agent (Team.tsx).
FaceState faceStateOf({required bool killed, required String status}) =>
    killed ? FaceState.killed : (status == 'sleeping' ? FaceState.sleeping : FaceState.working);

/// FNV-1a over the UTF-16 code units, with JavaScript's Math.imul and
/// Math.abs — the web's hash, bit for bit.
int faceHash(String text) {
  var h = 2166136261;
  for (final c in text.codeUnits) {
    h = (h ^ c).toSigned(32);
    h = (h * 16777619).toSigned(32);
  }
  return h.abs();
}

/// Eight plumages — main, shade, light. Fixed, not rolled from the hash: a
/// freely computed colour lands on neon yellow sooner or later. From
/// Gesicht.tsx; the same in light and dark.
const _plumages = [
  (Color(0xFFFFD862), Color(0xFFEBA22F), Color(0xFFFFF1AA)),
  (Color(0xFF87C6FF), Color(0xFF458DDD), Color(0xFFC4E6FF)),
  (Color(0xFFB2D889), Color(0xFF6FA565), Color(0xFFE3EFAF)),
  (Color(0xFFC5ADFA), Color(0xFF9279DC), Color(0xFFE2D4FF)),
  (Color(0xFFFF9978), Color(0xFFE36346), Color(0xFFFFD2AA)),
  (Color(0xFFFFB4C6), Color(0xFFE68297), Color(0xFFFFE4DC)),
  (Color(0xFF8EDACA), Color(0xFF55A29E), Color(0xFFCFF3E1)),
  (Color(0xFFFFB367), Color(0xFFDE8040), Color(0xFFFFE2BC)),
];

/// Four builds: body outline, tuft, breast feathers and the height the face
/// sits at. SVG path data, as the web writes it.
const _bodies = [
  'M10 58C10 35 25 15 51 15S90 37 90 60C90 80 74 89 49 89S10 79 10 58Z',
  'M14 59C14 40 27 9 50 9C74 9 87 41 87 61C87 81 72 89 49 89S14 79 14 59Z',
  'M7 62C7 38 24 22 49 22C73 22 93 41 93 63C93 82 75 89 50 89S7 80 7 62Z',
  'M16 65Q13 13 51 13C75 13 86 31 86 62Q86 89 51 89Q17 89 16 65Z',
];
const _tufts = [
  'M48 18Q41 1 36 7Q33 12 48 18M49 18Q53 2 58 7Q62 12 49 18',
  'M48 12Q42 1 37 4Q33 8 48 12',
  'M46 25Q32 17 36 12Q41 8 46 25M49 25Q45 7 53 9Q58 12 49 25',
  'M47 16Q51 2 58 5Q61 10 47 16',
];
const _breasts = [
  'M41 69l3 3m5-5 3 4m5-4 2 3m5-2 1 1M48 77l2 1m5-2 2 2',
  'M43 69q3 4 6 0m3-2q3 5 6 0m3 1q2 3 4 0',
  'M41 72l2-2m6 3 1-3m6 3 2-3m5 1 2-2',
  'M44 68l2 4m5-5 2 4m5-4 2 4',
];
const _eyeHeights = [43.0, 39.0, 49.0, 42.0];

/// SVG path data into a [Path]: the commands the bird uses (M L H V C S Q Z,
/// absolute and relative, with repeated arguments), nothing more.
@visibleForTesting
Path svgPath(String d) {
  final path = Path();
  final tokens = RegExp(r'[MmLlHhVvCcSsQqZz]|-?(?:\d*\.\d+|\d+)').allMatches(d).map((m) => m[0]!).toList();
  var i = 0;
  var x = 0.0, y = 0.0, startX = 0.0, startY = 0.0;
  // The last cubic control point, for S.
  double? cx, cy;
  var cmd = '';
  double n() => double.parse(tokens[i++]);
  bool isCmd(String t) => t.length == 1 && RegExp(r'[A-Za-z]').hasMatch(t);
  while (i < tokens.length) {
    if (isCmd(tokens[i])) cmd = tokens[i++];
    final rel = cmd == cmd.toLowerCase();
    final ox = rel ? x : 0.0, oy = rel ? y : 0.0;
    double? ncx, ncy;
    switch (cmd.toUpperCase()) {
      case 'M':
        x = ox + n();
        y = oy + n();
        startX = x;
        startY = y;
        path.moveTo(x, y);
        // Further pairs after a move are lines.
        cmd = rel ? 'l' : 'L';
      case 'L':
        x = ox + n();
        y = oy + n();
        path.lineTo(x, y);
      case 'H':
        x = ox + n();
        path.lineTo(x, y);
      case 'V':
        y = oy + n();
        path.lineTo(x, y);
      case 'C':
        final x1 = ox + n(), y1 = oy + n(), x2 = ox + n(), y2 = oy + n();
        x = ox + n();
        y = oy + n();
        path.cubicTo(x1, y1, x2, y2, x, y);
        ncx = x2;
        ncy = y2;
      case 'S':
        final x1 = cx == null ? x : 2 * x - cx, y1 = cy == null ? y : 2 * y - cy;
        final x2 = ox + n(), y2 = oy + n();
        x = ox + n();
        y = oy + n();
        path.cubicTo(x1, y1, x2, y2, x, y);
        ncx = x2;
        ncy = y2;
      case 'Q':
        final x1 = ox + n(), y1 = oy + n();
        x = ox + n();
        y = oy + n();
        path.quadraticBezierTo(x1, y1, x, y);
      case 'Z':
        path.close();
        x = startX;
        y = startY;
      default:
        throw FormatException('unsupported path command', d);
    }
    cx = ncx;
    cy = ncy;
  }
  return path;
}

/// The paths of one build, parsed once.
class _Build {
  _Build(int form)
    : body = svgPath(_bodies[form]),
      tuft = svgPath(_tufts[form]),
      breast = svgPath(_breasts[form]),
      eyeY = _eyeHeights[form];

  final Path body, tuft, breast;
  final double eyeY;

  static final all = [for (var i = 0; i < 4; i++) _Build(i)];
  static final legs = svgPath('M40 85l-1 10h-3m24-10 2 10h4');
  static final wing = svgPath('M28 54C23 48 10 55 6 68Q5 73 13 72Q23 70 28 54');
  static final tip = svgPath('M78 53Q89 49 95 69Q96 74 89 71Q79 67 78 53');
  static final lids = svgPath('M37 1q4 5 8 0m17 0q4 5 8 0');
  static final jaw = svgPath('M47 6Q54 -1 60 6L54 11Q53 12 47 6Z');
  static final beak = svgPath('M47 6Q54 -1 60 6Z');
  static final snore = [svgPath('M76 24h6l-6 7h6'), svgPath('M85 9h8l-8 9h8')];
}

/// What an agent's bird looks like, in the names the instance stores and a
/// bundle carries (internal/agents/look.go). A part that is null, or that this
/// version does not know, comes from the slug.
@immutable
class BirdLook {
  const BirdLook({this.plumage, this.build, this.facing});

  factory BirdLook.fromJson(Map<String, dynamic> j) => BirdLook(
    plumage: _known(plumages, j['plumage']),
    build: _known(builds, j['build']),
    facing: _known(facings, j['facing']),
  );

  /// Another bird than [not].
  factory BirdLook.random([BirdLook? not]) {
    final dice = math.Random();
    String one(List<String> of) => of[dice.nextInt(of.length)];
    return BirdLook(
      plumage: one([
        for (final p in plumages)
          if (p != not?.plumage) p,
      ]),
      build: one(builds),
      facing: one(facings),
    );
  }

  static String? _known(List<String> list, Object? v) => list.contains(v) ? v as String : null;

  static const plumages = ['yellow', 'blue', 'green', 'violet', 'coral', 'rose', 'teal', 'orange'];
  static const builds = ['round', 'egg', 'broad', 'tall'];
  static const facings = ['right', 'left'];

  final String? plumage, build, facing;

  bool get isEmpty => plumage == null && build == null && facing == null;

  Map<String, Object?> toJson() => {'plumage': ?plumage, 'build': ?build, 'facing': ?facing};

  BirdLook copyWith({String? plumage, String? build, String? facing}) =>
      BirdLook(plumage: plumage ?? this.plumage, build: build ?? this.build, facing: facing ?? this.facing);

  /// With what [slug] yields for the parts nobody chose.
  BirdLook resolved(String slug) {
    final h = faceHash(slug);
    return BirdLook(
      plumage: plumage ?? plumages[h % 8],
      build: build ?? builds[(h ~/ 8) % 4],
      facing: facing ?? facings[(h ~/ 32) % 2],
    );
  }

  Color get tone => _plumages[plumages.indexOf(plumage!)].$1;

  @override
  bool operator ==(Object other) =>
      other is BirdLook && other.plumage == plumage && other.build == build && other.facing == facing;

  @override
  int get hashCode => Object.hash(plumage, build, facing);
}

/// The looks that were chosen, by slug. Most places that draw a bird know no
/// more of the agent than its slug, so the looks are kept here and learnt from
/// every answer that carries an agent (models.dart).
final birdLooks = ValueNotifier<Map<String, BirdLook>>(const {});

void learnLook(String slug, Object? look) {
  final l = look is Map<String, dynamic> ? BirdLook.fromJson(look) : null;
  final known = birdLooks.value[slug];
  if (l == null || l.isEmpty) {
    if (known != null) birdLooks.value = {...birdLooks.value}..remove(slug);
  } else if (l != known) {
    birdLooks.value = {...birdLooks.value, slug: l};
  }
}

/// What the slug decides, and what was chosen above it. Each trait comes from a different place in the
/// hash, or two of them would move in step.
class _Features {
  _Features(String slug, [BirdLook? look])
    : this._(faceHash(slug), (look ?? birdLooks.value[slug] ?? const BirdLook()).resolved(slug));

  _Features._(int h, BirdLook l)
    : plumage = BirdLook.plumages.indexOf(l.plumage!),
      form = BirdLook.builds.indexOf(l.build!),
      mirrored = l.facing == 'left',
      // So that the flock does not blink in step.
      offset = (h % 9) * 0.6 + 0.5;

  final int plumage, form;
  final bool mirrored;
  final double offset;

  (Color, Color, Color) get tones => _plumages[plumage];
  _Build get build => _Build.all[form];
}

/// The traits of [slug]'s bird — plumage (0–7), build (0–3), mirrored — so a
/// test can hold them against the web's.
@visibleForTesting
({int plumage, int form, bool mirrored}) faceTraits(String slug) {
  final f = _Features(slug);
  return (plumage: f.plumage, form: f.form, mirrored: f.mirrored);
}

/// One clock for every face: a list of fifty faces repaints fifty painters,
/// it does not rebuild fifty widgets.
///
/// A timer and not a ticker (#914): a ticker asks for a frame at every refresh
/// of the display, 120 a second, for a bird that breathes in and out in three.
class _FaceClock extends ChangeNotifier {
  _FaceClock._();

  static final instance = _FaceClock._();

  static const _step = Duration(microseconds: 33333);
  Timer? _timer;
  double seconds = 0;
  int _users = 0;

  void attach() {
    if (_users++ > 0) return;
    _timer = Timer.periodic(_step, (_) {
      // Nobody sees it: a hidden window, a phone in a pocket.
      if (!SchedulerBinding.instance.framesEnabled) return;
      seconds += _step.inMicroseconds / 1e6;
      notifyListeners();
    });
  }

  void detach() {
    if (--_users > 0) return;
    _timer?.cancel();
    _timer = null;
  }
}

/// The main colour of [slug]'s plumage (the web's `federfarbe`), for what is
/// drawn around the bird or belongs to its agent — the rings of a call
/// (#494), the send button of its conversation. The plumage is the same in
/// both appearances; [dark] is kept for the callers that pass it.
Color faceTone(String slug, {bool dark = false}) => _Features(slug).tones.$1;

class Face extends StatefulWidget {
  const Face({
    super.key,
    required this.slug,
    this.state = FaceState.working,
    this.size = 26,
    this.talk,
    this.level = 0,
    this.mouth = 0,
    this.look,
  });

  final String slug;

  /// A look that is not the agent's stored one: while one is being chosen.
  final BirdLook? look;
  final FaceState state;
  final double size;

  /// In a call: what the bird is doing; null everywhere else.
  final FaceTalk? talk;

  /// The person's voice while [FaceTalk.listening], 0–1.
  final double level;

  /// How far the beak is open while [FaceTalk.speaking], 0–1.
  final double mouth;

  @override
  State<Face> createState() => _FaceState();
}

class _FaceState extends State<Face> {
  late _Features _f = _Features(widget.slug, widget.look);
  bool _attached = false;

  @override
  void initState() {
    super.initState();
    birdLooks.addListener(_relook);
  }

  void _relook() {
    if (mounted) setState(() => _f = _Features(widget.slug, widget.look));
  }

  @override
  void didUpdateWidget(Face old) {
    super.didUpdateWidget(old);
    if (old.slug != widget.slug || old.look != widget.look) _f = _Features(widget.slug, widget.look);
    if (old.state != widget.state) _sync();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  /// On the clock only while there is something to move.
  void _sync() {
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final wants = !still && widget.state != FaceState.killed;
    if (wants && !_attached) _FaceClock.instance.attach();
    if (!wants && _attached) _FaceClock.instance.detach();
    _attached = wants;
  }

  @override
  void dispose() {
    birdLooks.removeListener(_relook);
    if (_attached) _FaceClock.instance.detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget face = SizedBox.square(
      dimension: widget.size,
      child: CustomPaint(
        painter: _FacePainter(
          f: _f,
          state: widget.state,
          // The z and the dots stand beside the bird on the page's ground,
          // in the text's colour (the web's currentColor).
          ink: theme.colorScheme.onSurface,
          clock: _attached ? _FaceClock.instance : null,
          talk: widget.talk,
          level: widget.level,
          mouth: widget.mouth,
        ),
      ),
    );
    // Stopped: no colour left, and the sign everybody reads as "no entry" on
    // the corner (#414). The sign stays red; only the bird is greyed.
    if (widget.state == FaceState.killed) {
      face = Stack(
        clipBehavior: Clip.none,
        children: [
          Opacity(
            opacity: 0.6,
            child: ColorFiltered(colorFilter: const ColorFilter.matrix(_grey), child: face),
          ),
          Positioned.fill(
            child: CustomPaint(
              painter: _StopSign(ring: theme.colorScheme.surface, fill: theme.colorScheme.error),
            ),
          ),
        ],
      );
    }
    return face;
  }
}

const _grey = <double>[
  0.2126, 0.7152, 0.0722, 0, 0, //
  0.2126, 0.7152, 0.0722, 0, 0,
  0.2126, 0.7152, 0.0722, 0, 0,
  0, 0, 0, 1, 0,
];

/// A keyframe track: (fraction of the period, value), eased in and out
/// between neighbours — the CSS animations of gesicht.css.
double _track(double t, List<(double, double)> frames) {
  for (var i = 0; i < frames.length - 1; i++) {
    final (a, va) = frames[i];
    final (b, vb) = frames[i + 1];
    if (t >= a && t <= b) {
      if (b == a) return vb;
      final x = Curves.easeInOut.transform((t - a) / (b - a));
      return va + (vb - va) * x;
    }
  }
  return frames.last.$2;
}

/// Where in its period an animation stands. The bird's own offset is a head
/// start (the web's negative delay), so no bird waits before it moves.
double _phase(double seconds, double period, double offset) => ((seconds + offset) % period) / period;

/// There and back: 0 → 1 → 0 over two periods (CSS `alternate`).
double _alternate(double seconds, double period) {
  final p = (seconds % (2 * period)) / period;
  return Curves.easeInOut.transform(p <= 1 ? p : 2 - p);
}

const _hop = <(double, double)>[(0, 0), (0.84, 0), (0.87, 0), (0.91, -8), (0.95, 0), (0.975, -2.5), (1, 0)];
const _hopX = <(double, double)>[(0, 1), (0.84, 1), (0.87, 1.04), (0.91, 0.97), (0.95, 1.03), (0.975, 1), (1, 1)];
const _hopY = <(double, double)>[(0, 1), (0.84, 1), (0.87, 0.93), (0.91, 1.04), (0.95, 0.95), (0.975, 1), (1, 1)];
const _flutter = <(double, double)>[(0, 0), (0.84, 0), (0.88, -34), (0.91, 6), (0.94, -34), (0.97, 6), (1, 0)];
const _wave = <(double, double)>[
  (0, 0),
  (0.62, 0),
  (0.68, -94),
  (0.74, -58),
  (0.80, -94),
  (0.86, -58),
  (0.92, -94),
  (1, 0),
];
const _blink = <(double, double)>[
  (0, 1),
  (0.45, 1),
  (0.465, 0.08),
  (0.48, 1),
  (0.51, 1),
  (0.525, 0.08),
  (0.54, 1),
  (1, 1),
];
const _look = <(double, double)>[
  (0, 0),
  (0.28, 0),
  (0.34, 2.4),
  (0.50, 2.4),
  (0.58, -2.4),
  (0.74, -2.4),
  (0.82, 0),
  (1, 0),
];

const _deg = math.pi / 180;

class _FacePainter extends CustomPainter {
  _FacePainter({
    required this.f,
    required this.state,
    required this.ink,
    required this.clock,
    this.talk,
    this.level = 0,
    this.mouth = 0,
  }) : super(repaint: clock);

  final _Features f;
  final FaceState state;
  final Color ink;
  final _FaceClock? clock;
  final FaceTalk? talk;
  final double level;
  final double mouth;

  static const _eye = Color(0xFF211E1A);

  /// Rotates the canvas by [degrees] about ([x], [y]).
  static void _turn(Canvas canvas, double degrees, double x, double y) {
    if (degrees == 0) return;
    canvas.translate(x, y);
    canvas.rotate(degrees * _deg);
    canvas.translate(-x, -y);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final s = clock?.seconds;
    final b = f.build;
    final (main, shade, light) = f.tones;
    final sleeping = state == FaceState.sleeping;
    final closed = sleeping || state == FaceState.killed;
    final thinking = state == FaceState.thinking || talk == FaceTalk.thinking;
    final waiting = state == FaceState.waiting && talk == null;
    final working = state == FaceState.working && talk == null;

    canvas.save();
    canvas.scale(size.width / 100);

    // What moves, read off the clock; at rest when there is none.
    var hopY = 0.0, hopSx = 1.0, hopSy = 1.0;
    var breathX = 1.0, breathY = 1.0, lean = 0.0, lift = 0.0;
    var tuft = 0.0, tipTurn = 0.0, wingTurn = 0.0;
    var lookX = 0.0, lookY = 0.0, blink = 1.0, eyeScale = 1.0;
    if (s != null) {
      if (working || waiting) {
        final p = _phase(s, working ? 6.5 : 5, f.offset);
        hopY = _track(p, _hop);
        hopSx = _track(p, _hopX);
        hopSy = _track(p, _hopY);
        if (working) {
          tipTurn = _track(p, _flutter);
          wingTurn = -tipTurn;
        } else {
          tipTurn = _track(p, _wave);
        }
      }
      tuft = -5 + 11 * _track(_phase(s, sleeping ? 4.8 : 3.2, f.offset), const [(0, 0), (0.5, 1), (1, 0)]);
      if (thinking) {
        // It sways instead of breathing, and looks up.
        final a = _alternate(s, 3.6);
        lean = -5 + 10 * a;
        lookX = -1.5 + 3.5 * a;
        lookY = -1.5 - a;
      } else if (sleeping) {
        final v = _track(_phase(s, 4.8, f.offset), const [(0, 0), (0.45, 1), (0.55, 1), (1, 0)]);
        breathX = 1 + 0.035 * v;
        breathY = 1 - 0.055 * v;
      } else {
        final v = _track(_phase(s, 3.8, f.offset), const [(0, 0), (0.5, 1), (1, 0)]);
        breathX = 1 + 0.016 * v;
        breathY = 1 - 0.032 * v;
      }
      if (!closed) {
        blink = _track(_phase(s, 5.2, f.offset), _blink);
        if (!thinking) lookX = _track(_phase(s, 9, f.offset), _look);
      }
    } else if (thinking) {
      lookX = 1;
      lookY = -2;
    }
    // In a call the bird does what the conversation asks of it: at the
    // person while one of the two speaks, the body leaning into their voice.
    switch (talk) {
      case FaceTalk.listening:
        lookX = lookY = 0;
        eyeScale = 1 + 0.14 * level;
        breathX += 0.04 * level;
        breathY += 0.04 * level;
        lean = s == null ? 0 : -2 + 9 * _alternate(s, 2);
      case FaceTalk.speaking:
        lookX = lookY = 0;
        // It bobs with what it says, not with a clock.
        lift = -4 * mouth.clamp(0.0, 1.0);
      case FaceTalk.thinking:
      case null:
    }

    // The bird in a layer of its own orientation; what stands beside it (z,
    // dots) is not mirrored with it.
    canvas.save();
    if (f.mirrored) {
      canvas.translate(100, 0);
      canvas.scale(-1, 1);
    }
    // The hop: squash and stretch about the feet.
    canvas.translate(50, 95 + hopY);
    canvas.scale(hopSx, hopSy);
    canvas.translate(-50, -95);
    canvas.drawPath(
      _Build.legs,
      Paint()
        ..color = const Color(0xFF49372B)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.4
        ..strokeCap = StrokeCap.round,
    );
    // The plume: everything but the legs breathes about the ground.
    canvas.translate(50, 87 + lift);
    canvas.rotate(lean * _deg);
    canvas.scale(breathX, breathY);
    canvas.translate(-50, -87);

    final fill = Paint()..color = main;
    // The tuft sways about its own foot.
    final tb = b.tuft.getBounds();
    canvas.save();
    _turn(canvas, tuft, tb.center.dx, tb.bottom);
    canvas.drawPath(b.tuft, fill);
    canvas.restore();

    canvas.drawPath(b.body, fill);
    // The light from the upper left: a radial gradient in the body's own
    // box, as the SVG's objectBoundingBox units have it.
    final bb = b.body.getBounds();
    final box = Matrix4.identity()
      ..translateByDouble(bb.left, bb.top, 0, 1)
      ..scaleByDouble(bb.width, bb.height, 1, 1);
    canvas.drawPath(
      b.body,
      Paint()
        ..shader = ui.Gradient.radial(
          const Offset(0.37, 0.29),
          0.77,
          [light.withValues(alpha: 0.85 * 0.56), main.withValues(alpha: 0.56), shade.withValues(alpha: 0.56)],
          const [0, 0.39, 1],
          TileMode.clamp,
          box.storage,
        ),
    );

    final shadeFill = Paint()..color = shade;
    canvas.save();
    _turn(canvas, wingTurn, 27, 55);
    canvas.drawPath(_Build.wing, shadeFill);
    canvas.restore();
    canvas.save();
    _turn(canvas, tipTurn, 79, 55);
    canvas.drawPath(_Build.tip, shadeFill);
    canvas.restore();

    // The face, at the build's height; lower when the eyes are shut.
    canvas.save();
    canvas.translate(0, b.eyeY + (closed ? 6 : 0));
    if (closed) {
      canvas.drawPath(
        _Build.lids,
        Paint()
          ..color = const Color(0xFF26231D)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.7
          ..strokeCap = StrokeCap.round,
      );
    } else {
      final eye = Paint()..color = _eye;
      for (final x in const [41.0, 66.0]) {
        canvas.save();
        canvas.translate(x + lookX, lookY);
        canvas.scale(eyeScale, blink * eyeScale);
        canvas.drawOval(Rect.fromCenter(center: Offset.zero, width: 6.6, height: 11.2), eye);
        canvas.restore();
      }
    }
    // The beak: the lower half drops while it speaks.
    canvas.save();
    if (talk == FaceTalk.speaking) canvas.translate(0, 2.6 * mouth.clamp(0.0, 1.0));
    canvas.drawPath(_Build.jaw, Paint()..color = const Color(0xFFF98331));
    canvas.drawPath(
      _Build.jaw,
      Paint()
        ..color = const Color(0xFFCC5E25)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );
    canvas.restore();
    canvas.drawPath(_Build.beak, Paint()..color = const Color(0xFFFFA541));
    final cheek = Paint()..color = const Color(0xFFEF754A).withValues(alpha: 0.38);
    canvas.drawOval(Rect.fromCenter(center: const Offset(33, 8), width: 10, height: 5.2), cheek);
    canvas.drawOval(Rect.fromCenter(center: const Offset(73, 8), width: 10, height: 5.2), cheek);
    canvas.restore();

    canvas.drawPath(
      b.breast,
      Paint()
        ..color = light.withValues(alpha: 0.72)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.7
        ..strokeCap = StrokeCap.round,
    );
    canvas.restore();

    // Two z drift away, only while asleep.
    if (sleeping) {
      for (var i = 0; i < _Build.snore.length; i++) {
        var opacity = 0.75, tx = 0.0, ty = 0.0, sc = 1.0;
        if (s != null) {
          final p = _phase(s - i * 1.2, 4.8, f.offset);
          opacity = _track(p, const [(0, 0), (0.25, 0.75), (0.7, 0), (1, 0)]);
          final go = (p / 0.7).clamp(0.0, 1.0);
          tx = -4 + 9 * go;
          ty = 6 - 15 * go;
          sc = 0.7 + 0.4 * go;
        }
        if (opacity <= 0) continue;
        final z = _Build.snore[i];
        final c = z.getBounds().center;
        canvas.save();
        canvas.translate(c.dx + tx, c.dy + ty);
        canvas.scale(sc);
        canvas.translate(-c.dx, -c.dy);
        canvas.drawPath(
          z,
          Paint()
            ..color = ink.withValues(alpha: opacity)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
        canvas.restore();
      }
    }
    // Three dots rise while it thinks.
    if (thinking) {
      const dots = [(80.0, 21.0, 2.0), (86.0, 14.0, 3.0), (94.0, 7.0, 4.0)];
      for (var i = 0; i < dots.length; i++) {
        final (x, y, r) = dots[i];
        final v = s == null ? 1.0 : _track(((s - i * 0.25) % 1.8) / 1.8, const [(0, 0), (0.5, 1), (1, 0)]);
        canvas.drawCircle(Offset(x, y - 3 * v), r, Paint()..color = ink.withValues(alpha: 0.35 + 0.65 * v));
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_FacePainter old) =>
      old.f != f ||
      old.state != state ||
      old.ink != ink ||
      old.clock != clock ||
      old.talk != talk ||
      old.level != level ||
      old.mouth != mouth;
}

/// The stop sign on a stopped bird (#414): a red disc with a white bar, in
/// the bird's own 100-unit grid, bottom right — as Gesicht.tsx draws it.
class _StopSign extends CustomPainter {
  _StopSign({required this.ring, required this.fill});
  final Color ring, fill;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 100);
    const c = Offset(82, 82);
    canvas.drawCircle(c, 18, Paint()..color = ring);
    canvas.drawCircle(c, 14, Paint()..color = fill);
    canvas.drawRRect(
      RRect.fromRectAndRadius(const Rect.fromLTWH(72.5, 79, 19, 6), const Radius.circular(1.5)),
      Paint()..color = const Color(0xFFFFFFFF),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_StopSign old) => old.ring != ring || old.fill != fill;
}

/// The bird as a PNG (#420), for where no widget can stand — the picture of
/// a notification. The painter the screens use, held still, on a clear
/// ground; a stopped bird greyed with its stop sign, as in a list.
Future<Uint8List> facePng(
  String slug, {
  FaceState state = FaceState.working,
  double size = 256,
  bool dark = false,
}) async {
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  final area = Size.square(size);
  final painter = _FacePainter(
    f: _Features(slug),
    state: state,
    ink: dark ? const Color(0xFFF5F4F2) : const Color(0xFF1C1B1A),
    clock: null,
  );
  if (state == FaceState.killed) {
    canvas.saveLayer(
      Offset.zero & area,
      Paint()
        ..colorFilter = const ColorFilter.matrix(_grey)
        ..color = const Color.fromRGBO(0, 0, 0, 0.6),
    );
    painter.paint(canvas, area);
    canvas.restore();
    _StopSign(
      ring: dark ? const Color(0xFF1C1C1B) : const Color(0xFFFFFFFF),
      fill: dark ? const Color(0xFFFF6961) : const Color(0xFFC4001A),
    ).paint(canvas, area);
  } else {
    painter.paint(canvas, area);
  }
  final image = await rec.endRecording().toImage(size.round(), size.round());
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}
