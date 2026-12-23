/// The web's workflow model (web/src/pages/workflows/model.ts): blocks and
/// links on a canvas, built from the steps the API sends and written back as
/// the text the engine parses. The text is the one definition, so what this
/// file writes has to be what the web writes.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Offset;

const blockTypes = ['trigger', 'agent', 'ai', 'condition', 'action', 'approval', 'wait', 'notify', 'end'];
const workflowModes = ['off', 'watch', 'steer'];

const nodeWidth = 220.0;
const headHeight = 58.0;
const rowHeight = 24.0;

const exitOut = 'out';
const exitElse = 'else';
const exitLimit = 'limit';
const exitTimeout = 'timeout';

class WfBlock {
  WfBlock({required this.id, required this.type, this.title = '', Map<String, Object>? cfg}) : cfg = cfg ?? {};

  final String id;
  final String type;
  String title;

  /// String, int, bool or `List<String>`.
  final Map<String, Object> cfg;

  String str(String k) => '${cfg[k] ?? ''}';
  bool flag(String k) => cfg[k] == true;
  int number(String k) => int.tryParse('${cfg[k] ?? ''}') ?? 0;
  List<String> list(String k) => switch (cfg[k]) {
    final List<Object?> l => [for (final x in l) '$x'],
    _ => const [],
  };
}

class WfLink {
  WfLink(this.from, this.port, this.to);

  final String from;
  final String port;
  final String to;
}

class WfDoc {
  WfDoc({
    required this.name,
    this.scope = '',
    this.owner = '',
    this.mode = 'off',
    Map<String, List<String>>? roles,
    List<String>? order,
    Map<String, WfBlock>? blocks,
    List<WfLink>? links,
    Map<String, Offset>? positions,
    this.source = '',
  }) : roles = roles ?? {},
       order = order ?? [],
       blocks = blocks ?? {},
       links = links ?? [],
       positions = positions ?? {};

  String name;
  String scope;
  String owner;
  String mode;
  Map<String, List<String>> roles;
  List<String> order;
  Map<String, WfBlock> blocks;
  List<WfLink> links;
  Map<String, Offset> positions;

  /// The text as the instance holds it; what it says that this model does
  /// not know is carried into what is written.
  final String source;

  /// The blocks in the order the text lists them, then the new ones.
  List<String> get ids => [...order.where(blocks.containsKey), ...blocks.keys.where((id) => !order.contains(id))];
}

/// The exits a block has, from its settings.
List<String> outsOf(WfBlock b) {
  switch (b.type) {
    case 'end':
      return const [];
    case 'condition':
      return [...b.list('values'), if (b.number('rounds') > 0) exitLimit];
    case 'approval':
      return [...b.list('options'), if (b.str('wait').isNotEmpty) exitTimeout];
    case 'wait':
      return b.str('max').isNotEmpty && b.str('until').isNotEmpty ? const [exitOut, exitTimeout] : const [exitOut];
    default:
      return const [exitOut];
  }
}

double heightOf(WfBlock b) {
  final o = outsOf(b);
  return o.length > 1 ? headHeight + o.length * rowHeight : headHeight;
}

/// Where an exit's handle sits, from the block's top edge.
double outY(WfBlock b, String key) {
  final o = outsOf(b);
  if (o.length <= 1) return headHeight / 2;
  return headHeight + o.indexOf(key) * rowHeight + rowHeight / 2;
}

String durationText(Object? seconds) {
  final s = math.max(0, (seconds is num ? seconds : 0).round());
  if (s == 0) return '';
  if (s % 86400 == 0) return '${s ~/ 86400}d';
  if (s % 3600 == 0) return '${s ~/ 3600}h';
  if (s % 60 == 0) return '${s ~/ 60}m';
  return '${s}s';
}

int durationSeconds(String text) {
  final m = RegExp(r'^(\d+)([dhms])$').firstMatch(text.trim());
  if (m == null) return 0;
  return int.parse(m[1]!) * const {'d': 86400, 'h': 3600, 'm': 60, 's': 1}[m[2]]!;
}

String _s(Object? v) => v == null ? '' : '$v';
List<String> _l(Object? v) => v is List ? [for (final x in v) '$x'] : <String>[];
Map<String, Object?> _m(Object? v) => v is Map ? v.cast<String, Object?>() : const {};

WfBlock _blockOf(Map<String, Object?> s) {
  final next = _m(s['next']);
  final type = _s(s['kind']);
  final Map<String, Object> cfg = switch (type) {
    'trigger' => {
      'as': _s(s['as']),
      'every': durationText(s['every']),
      'daily': _s(s['daily']),
      'onlyIf': _s(s['only_if']),
      'webhook': _s(s['webhook']),
      'token': s['token'] == true,
    },
    'agent' => {
      'role': _s(s['role']),
      'pick': s['pick'] == null ? 'load' : _s(s['pick']),
      'sticky': s['sticky'] == true,
      'cap': (s['max_parallel'] as num? ?? 0) > 0 ? _s(s['max_parallel']) : '',
      'notSame': _s(s['not_same_as']),
      'optional': s['optional'] == true,
      'task': _s(s['task']),
      'output': _l(s['result']),
      'ask': _s(s['questions_to']),
      'limit': durationText(s['limit']),
    },
    'ai' => {'task': _s(s['task']), 'output': _l(s['result'])},
    'condition' => {
      'field': _s(s['on']),
      'rounds': (s['max_rounds'] as num? ?? 0).toInt(),
      'values': [
        for (final k in next.keys)
          if (k != exitLimit) k,
      ],
    },
    'action' => {
      'as': _s(s['as']),
      'system': _s(s['system']),
      'do': _s(s['do']),
      'params': paramLines(_m(s['params'])),
    },
    'approval' => {
      'who': _s(s['who']),
      'ask': _s(s['ask']),
      'wait': durationText(s['wait']),
      'options': _l(s['options']),
    },
    'wait' => {'until': _s(s['until']), 'max': durationText(s['max'])},
    'notify' => {'to': _s(s['to']), 'via': _s(s['via']), 'text': _s(s['text'])},
    _ => {},
  };
  return WfBlock(id: _s(s['id']), type: type, title: _s(s['title']), cfg: cfg);
}

/// The model of one workflow as GET /workflows/{slug} answers it.
WfDoc fromWorkflow(Map<String, Object?> w) {
  final steps = [for (final s in (w['steps'] as List? ?? const [])) _m(s)];
  final order = [for (final s in steps) _s(s['id'])];
  final blocks = <String, WfBlock>{};
  final links = <WfLink>[];
  for (final s in steps) {
    final id = _s(s['id']);
    blocks[id] = _blockOf(s);
    for (final e in _m(s['next']).entries) {
      links.add(WfLink(id, e.key, _s(e.value)));
    }
  }
  final source = _s(w['source']);
  final saved = layoutOf(source);
  final auto = autoLayout(blocks, links, order);
  return WfDoc(
    name: _s(w['name']),
    scope: _s(w['scope']),
    owner: _s(w['owner']),
    mode: w['mode'] == null ? 'off' : _s(w['mode']),
    roles: {for (final e in _m(w['roles']).entries) e.key: _l(e.value)},
    order: order,
    blocks: blocks,
    links: links,
    positions: {for (final id in order) id: saved[id] ?? auto[id]!},
    source: source,
  );
}

List<String> paramLines(Map<String, Object?> params) => [
  for (final k in params.keys.toList()..sort()) '$k: ${params[k]}',
];

Map<String, String> paramsOf(List<String> lines) {
  final out = <String, String>{};
  for (final line in lines) {
    final at = line.indexOf(':');
    if (at <= 0) continue;
    final k = line.substring(0, at).trim();
    if (k.isNotEmpty) out[k] = line.substring(at + 1).trim();
  }
  return out;
}

/// The canvas keeps its positions in the text, under `layout:`, which the
/// engine does not read.
Map<String, Offset> layoutOf(String source) {
  final out = <String, Offset>{};
  final at = RegExp(r'^layout:[ \t]*$', multiLine: true).firstMatch(source);
  if (at == null) return out;
  final entry = RegExp(r'^\s+([A-Za-z0-9_-]+):\s*\[\s*(-?\d+)\s*,\s*(-?\d+)\s*\]');
  for (final line in source.substring(at.start).split('\n').skip(1)) {
    if (!line.startsWith(RegExp(r'\s')) && line.trim().isNotEmpty) break;
    final m = entry.firstMatch(line);
    if (m != null) out[m[1]!] = Offset(double.parse(m[2]!), double.parse(m[3]!));
  }
  return out;
}

/// Left to right by distance from the trigger; steps at the same distance
/// stacked.
Map<String, Offset> autoLayout(Map<String, WfBlock> blocks, List<WfLink> links, List<String> order) {
  String? start = order.isEmpty ? null : order.first;
  for (final id in order) {
    if (blocks[id]?.type == 'trigger') {
      start = id;
      break;
    }
  }
  final depth = <String, int>{?start: 0};
  final queue = [?start];
  while (queue.isNotEmpty) {
    final id = queue.removeAt(0);
    for (final l in links) {
      if (l.from == id && blocks.containsKey(l.to) && !depth.containsKey(l.to)) {
        depth[l.to] = depth[id]! + 1;
        queue.add(l.to);
      }
    }
  }
  var deepest = depth.values.fold(0, math.max);
  for (final id in order) {
    depth.putIfAbsent(id, () => ++deepest);
  }
  final row = <int, int>{};
  final out = <String, Offset>{};
  for (final id in order) {
    final d = depth[id]!;
    final r = row[d] ?? 0;
    row[d] = r + 1;
    out[id] = Offset(40.0 + d * 290, 80.0 + r * 170);
  }
  return out;
}

final _bare = RegExp(r'^[A-Za-z0-9_.-]+$');
String _q(String v) => jsonEncode(v);
String _words(List<String> xs) => '[${xs.map((x) => _bare.hasMatch(x) ? x : _q(x)).join(', ')}]';

/// The keys of a step this model writes, by type: what else a step says is
/// kept as it stands.
const _common = {'type', 'title', 'next'};
const _written = <String, Set<String>>{
  'trigger': {'as', 'every', 'daily', 'only_if', 'webhook', 'token'},
  'agent': {
    'role',
    'pick',
    'sticky',
    'max_parallel',
    'not_same_as',
    'optional',
    'task',
    'result',
    'questions_to',
    'limit',
  },
  'ai': {'task', 'prompt', 'result'},
  'condition': {'on', 'max_rounds'},
  'action': {'as', 'system', 'do', 'params'},
  'approval': {'who', 'ask', 'wait'},
  'wait': {'until', 'max'},
  'notify': {'to', 'via', 'text'},
  'end': {},
};

/// One key of a YAML mapping and the lines that belong to it, verbatim.
typedef _Chunk = ({String key, int indent, List<String> lines});

int _indentOf(String line) => line.length - line.trimLeft().length;

/// The mapping in [lines] whose keys stand at [indent].
List<_Chunk> _chunks(List<String> lines, int indent) {
  final out = <_Chunk>[];
  final head = RegExp('^ {$indent}("(?:[^"\\\\]|\\\\.)*"|\'[^\']*\'|[^\\s#\\-"\'][^:]*?)\\s*:(\\s|\$)');
  for (final line in lines) {
    final m = head.firstMatch(line);
    if (m != null) {
      var key = m[1]!;
      if (key.length > 1 && (key.startsWith('"') || key.startsWith("'"))) key = key.substring(1, key.length - 1);
      out.add((key: key, indent: indent, lines: [line]));
    } else if (out.isNotEmpty) {
      out.last.lines.add(line);
    }
  }
  for (final c in out) {
    while (c.lines.length > 1 && (c.lines.last.trim().isEmpty || c.lines.last.trimLeft().startsWith('#'))) {
      c.lines.removeLast();
    }
  }
  return out;
}

int? _childIndent(List<String> lines) {
  for (final l in lines) {
    if (l.trim().isNotEmpty && !l.trimLeft().startsWith('#')) return _indentOf(l);
  }
  return null;
}

/// What the text says beyond what is written here: whole top-level keys, and
/// keys of single steps.
({List<String> top, Map<String, List<String>> steps}) _unknown(String source, Map<String, WfBlock> blocks) {
  const known = {'workflow', 'scope', 'owner', 'mode', 'roles', 'steps', 'layout'};
  final top = <String>[];
  final steps = <String, List<String>>{};
  for (final c in _chunks(const LineSplitter().convert(source), 0)) {
    if (!known.contains(c.key)) {
      top.addAll(c.lines);
      continue;
    }
    if (c.key != 'steps') continue;
    final body = c.lines.sublist(1);
    final stepIndent = _childIndent(body);
    if (stepIndent == null || stepIndent == 0) continue;
    for (final step in _chunks(body, stepIndent)) {
      final b = blocks[step.key];
      if (b == null) continue;
      final fields = step.lines.sublist(1);
      final at = _childIndent(fields);
      if (at == null || at <= stepIndent) continue;
      for (final f in _chunks(fields, at)) {
        if (_common.contains(f.key) || (_written[b.type]?.contains(f.key) ?? false)) continue;
        steps.putIfAbsent(step.key, () => []).addAll([
          for (final l in f.lines) l.trim().isEmpty ? '' : '${' ' * (4 + _indentOf(l) - at)}${l.trimLeft()}',
        ]);
      }
    }
  }
  return (top: top, steps: steps);
}

/// The definition as the engine parses it. Keys are the file format's and stay
/// English; strings are written double-quoted, which YAML reads as written.
String toSource(WfDoc doc) {
  final extra = _unknown(doc.source, doc.blocks);
  final lines = <String>['workflow: ${_q(doc.name)}'];
  if (doc.scope.isNotEmpty) lines.add('scope: ${_q(doc.scope)}');
  if (doc.owner.isNotEmpty) lines.add('owner: ${_q(doc.owner)}');
  lines.addAll(['mode: ${doc.mode}', '']);
  if (extra.top.isNotEmpty) lines.addAll([...extra.top, '']);
  if (doc.roles.isNotEmpty) {
    lines.add('roles:');
    for (final e in doc.roles.entries) {
      lines.add('  ${_q(e.key)}: ${_words(e.value)}');
    }
    lines.add('');
  }
  lines.add('steps:');
  final ids = doc.ids;
  for (final id in ids) {
    final b = doc.blocks[id]!;
    lines.addAll(['  $id:', '    type: ${b.type}']);
    if (b.title.isNotEmpty) lines.add('    title: ${_q(b.title)}');
    void field(String name, Object? v) {
      if (v == null || v == '' || v == false || v == 0 || (v is List && v.isEmpty)) return;
      if (v is List) {
        lines.add('    $name: ${_words([for (final x in v) '$x'])}');
      } else if (v is String) {
        lines.add('    $name: ${_q(v)}');
      } else {
        lines.add('    $name: $v');
      }
    }

    final c = b.cfg;
    switch (b.type) {
      case 'trigger':
        field('as', c['as']);
        field('every', c['every']);
        field('daily', c['daily']);
        field('only_if', c['onlyIf']);
        field('webhook', c['webhook']);
        field('token', c['token']);
      case 'agent':
        field('role', c['role']);
        if (b.str('pick').isNotEmpty && b.str('pick') != 'load') field('pick', c['pick']);
        field('sticky', c['sticky']);
        if (b.str('cap').isNotEmpty) field('max_parallel', b.number('cap'));
        field('not_same_as', c['notSame']);
        field('optional', c['optional']);
        field('task', c['task']);
        field('result', b.list('output'));
        field('questions_to', c['ask']);
        field('limit', c['limit']);
      case 'ai':
        field('task', c['task']);
        field('result', b.list('output'));
      case 'condition':
        field('on', c['field']);
        field('max_rounds', b.number('rounds'));
      case 'action':
        field('as', c['as']);
        field('system', c['system']);
        field('do', c['do']);
        final params = paramsOf(b.list('params'));
        if (params.isNotEmpty) {
          lines.add('    params:');
          for (final k in params.keys.toList()..sort()) {
            lines.add('      ${_q(k)}: ${_q(params[k]!)}');
          }
        }
      case 'approval':
        field('who', c['who']);
        field('ask', c['ask']);
        field('wait', c['wait']);
      case 'wait':
        field('until', c['until']);
        field('max', c['max']);
      case 'notify':
        field('to', c['to']);
        field('via', c['via']);
        field('text', c['text']);
    }
    lines.addAll(extra.steps[id] ?? const []);
    final outs = outsOf(b);
    final exits = <(String, String)>[];
    for (final o in outs) {
      for (final l in doc.links) {
        if (l.from == id && l.port == o) {
          if (l.to.isNotEmpty) exits.add((o, l.to));
          break;
        }
      }
    }
    if (outs.length == 1 && outs.first == exitOut && exits.length == 1) {
      lines.add('    next: ${exits.first.$2}');
    } else if (exits.isNotEmpty) {
      lines.add('    next:');
      for (final (k, to) in exits) {
        lines.add('      ${_q(k)}: $to');
      }
    }
  }
  lines.addAll(['', 'layout:']);
  for (final id in ids) {
    final p = doc.positions[id];
    if (p != null) lines.add('  $id: [${p.dx.round()}, ${p.dy.round()}]');
  }
  return '${lines.join('\n')}\n';
}

/// A block as the rail adds it.
WfBlock blankBlock(String type, String id, String title) => WfBlock(
  id: id,
  type: type,
  title: title,
  cfg: switch (type) {
    'agent' => {
      'role': '',
      'pick': 'load',
      'sticky': true,
      'cap': '',
      'notSame': '',
      'optional': false,
      'task': '',
      'output': <String>[],
      'ask': '',
      'limit': '',
    },
    'ai' => {'task': '', 'output': <String>[]},
    'condition' => {'field': '', 'rounds': 0, 'values': <String>[]},
    'action' => {'as': '', 'system': '', 'do': '', 'params': <String>[]},
    'approval' => {'who': '', 'ask': '', 'wait': '', 'options': <String>[]},
    'wait' => {'until': '', 'max': ''},
    'notify' => {'to': '', 'via': 'chat', 'text': ''},
    'trigger' => {'as': '', 'every': '', 'daily': '', 'onlyIf': '', 'webhook': '', 'token': false},
    _ => <String, Object>{},
  },
);

/// The runs that are still under way.
bool isOpenRun(Map<String, Object?> r) => r['state'] != 'done' && r['state'] != 'failed';

/// A run's path from its log: the blocks it touched, the links it walked, how
/// often it came back to each, and where it stands.
({Set<String> blocks, Set<String> links, Map<String, int> count, String? current}) runPath(Map<String, Object?>? r) {
  final blocks = <String>{};
  final links = <String>{};
  final count = <String, int>{};
  String? prev;
  for (final e in (r?['log'] as List? ?? const [])) {
    final step = _s(_m(e)['step']);
    if (prev != step) {
      count[step] = (count[step] ?? 0) + 1;
      if (prev != null) links.add('$prev>$step');
    }
    blocks.add(step);
    prev = step;
  }
  return (blocks: blocks, links: links, count: count, current: r != null && isOpenRun(r) ? _s(r['step']) : null);
}

/// The example a new organisation can start from, as the web writes it.
WfDoc exampleWorkflow(String lang) {
  final de = lang.startsWith('de');
  String say(String d, String e) => de ? d : e;
  final eng = say('Entwicklung', 'Engineering');
  WfBlock b(String id, String type, String title, Map<String, Object> cfg) =>
      WfBlock(id: id, type: type, title: title, cfg: cfg);
  final blocks = {
    't': b('t', 'trigger', say('Ticket zugewiesen', 'Ticket assigned'), {}),
    'b': b('b', 'agent', say('Umsetzen', 'Build'), {
      'role': eng,
      'pick': 'load',
      'sticky': true,
      'cap': '2',
      'notSame': '',
      'optional': false,
      'task': say(
        'Setz {{case.title}} um. Frühere Mängel: {{a.defects}}',
        'Implement {{case.title}}. Earlier defects: {{a.defects}}',
      ),
      'output': ['mr'],
      'ask': '',
      'limit': '4h',
    }),
    'r': b('r', 'agent', say('Code prüfen', 'Review code'), {
      'role': 'Code-Review',
      'pick': 'load',
      'sticky': false,
      'cap': '',
      'notSame': 'b',
      'optional': true,
      'task': say('Prüf {{b.mr}}.', 'Review {{b.mr}}.'),
      'output': ['verdict'],
      'ask': '',
      'limit': '2h',
    }),
    'a': b('a', 'agent', say('Abnahme', 'Acceptance'), {
      'role': 'Test',
      'pick': 'load',
      'sticky': true,
      'cap': '3',
      'notSame': 'b',
      'optional': false,
      'task': say(
        'Teste {{b.mr}} gegen {{case.title}}. Melde result: accepted oder defects.',
        'Test {{b.mr}} against {{case.title}}. Report result: accepted or defects.',
      ),
      'output': ['result', 'defects'],
      'ask': '',
      'limit': '4h',
    }),
    'c': b('c', 'condition', say('Abgenommen?', 'Accepted?'), {
      'field': 'a.result',
      'rounds': 3,
      'values': ['accepted', 'defects'],
    }),
    'h': b('h', 'approval', say('Wie weiter?', 'What next?'), {
      'who': 'admin',
      'ask': say(
        'Drei Runden ohne Abnahme bei {{case.no}}. Zuletzt bemängelt: {{a.defects}}',
        'Three rounds without acceptance on {{case.no}}. Last defects: {{a.defects}}',
      ),
      'wait': '',
      'options': ['retry', 'stop'],
    }),
    'w': b('w', 'wait', say('Kundentest', 'Customer test'), {'until': 'label:customer-ok', 'max': '14d'}),
    'e': b('e', 'end', say('Fertig', 'Done'), {}),
  };
  final links = [
    WfLink('t', exitOut, 'b'),
    WfLink('b', exitOut, 'r'),
    WfLink('r', exitOut, 'a'),
    WfLink('a', exitOut, 'c'),
    WfLink('c', 'accepted', 'w'),
    WfLink('c', 'defects', 'b'),
    WfLink('c', exitLimit, 'h'),
    WfLink('h', 'retry', 'b'),
    WfLink('h', 'stop', 'e'),
    WfLink('w', exitOut, 'e'),
    WfLink('w', exitTimeout, 'e'),
  ];
  const order = ['t', 'b', 'r', 'a', 'c', 'h', 'w', 'e'];
  return WfDoc(
    name: say('Kundenticket', 'Customer ticket'),
    owner: 'admin',
    mode: 'watch',
    roles: {eng: [], 'Code-Review': [], 'Test': []},
    order: [...order],
    blocks: blocks,
    links: links,
    positions: autoLayout(blocks, links, order),
  );
}

/// The address name of a new workflow.
String slugOf(String name) {
  var s = name.toLowerCase();
  // The accents NFKD would split off, for the languages covey speaks.
  const plain = {
    'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'ą': 'a', 'ç': 'c', 'ć': 'c', 'è': 'e', 'é': 'e', //
    'ê': 'e', 'ë': 'e', 'ę': 'e', 'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ñ': 'n', 'ń': 'n', 'ò': 'o', 'ó': 'o',
    'ô': 'o', 'õ': 'o', 'ö': 'o', 'ś': 's', 'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ý': 'y', 'ż': 'z', 'ź': 'z',
    'ß': 'ss',
  };
  s = s.split('').map((c) => plain[c] ?? c).join();
  s = s.replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
  return s.length > 60 ? s.substring(0, 60) : s;
}
