/// From the chart the API delivers to the tree that is drawn
/// (web/src/components/orgchart/model.ts and layout.ts). Departments are
/// flat, and a reporting line counts only inside a department.
library;

import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

typedef OrgJson = Map<String, Object?>;

OrgJson orgMap(Object? v) => v is Map ? v.cast<String, Object?>() : <String, Object?>{};
List<OrgJson> orgList(Object? v) => v is List ? [for (final x in v) orgMap(x)] : <OrgJson>[];

class OrgMember {
  OrgMember(this.json, {required this.agent});

  final OrgJson json;
  final bool agent;

  String get id => '${json['id'] ?? ''}';
  String get kind => agent ? 'agent' : 'human';
  String get name => '${json['display_name'] ?? ''}';
  String get jobTitle => '${json['job_title'] ?? ''}';
  String? get departmentId => _ref(json['department_id']);
  String? get bossId => _ref(json[agent ? 'supervisor_id' : 'manager_id']);

  static String? _ref(Object? v) => v == null || v == '' ? null : '$v';
}

const unassignedNode = 'unassigned';
const orgRootNode = 'org';
const departmentTones = ['#6b7a99', '#7a8f6f', '#b08a4a', '#9a6f8a', '#5f8f8f'];

/// Branches with this many nodes below start closed.
const autoCollapseAt = 8;

/// Everyone reporting to [id], transitively, within [pool].
Set<String> descendantsOf(List<OrgMember> pool, String id) {
  final out = <String>{};
  void walk(String parent) {
    for (final m in pool) {
      if (m.bossId == parent && out.add(m.id)) walk(m.id);
    }
  }

  walk(id);
  return out;
}

class OrgNode {
  OrgNode({
    required this.id,
    required this.kind,
    this.member,
    this.department,
    this.departmentId,
    this.total = 0,
    this.open = true,
    this.lead = false,
    this.children = const [],
  });

  /// `org`, `dept`, `unassigned` or `member`.
  final String kind;
  final String id;
  final OrgMember? member;
  final OrgJson? department;
  final String? departmentId;

  /// Members of a department, or members reporting to this one.
  final int total;
  final bool open, lead;
  final List<OrgNode> children;
}

class OrgModel {
  OrgModel(this.root, this.members);

  final OrgNode root;
  final List<OrgMember> members;
}

List<OrgMember> allMembers(OrgJson chart) => [
  for (final h in orgList(chart['humans'])) OrgMember(h, agent: false),
  for (final a in orgList(chart['agents'])) OrgMember(a, agent: true),
];

Set<String> leadIds(OrgJson department) => {for (final l in orgList(department['leads'])) '${l['id']}'};

OrgModel buildOrg(OrgJson chart, bool Function(String id, int size) isOpen) {
  final members = allMembers(chart);
  List<OrgMember> inDept(String? id) => [
    for (final m in members)
      if (m.departmentId == id) m,
  ];

  List<OrgNode> branch(List<OrgMember> pool, String? parent, Set<String> leads, Set<String> seen, String? deptId) {
    final ids = {for (final m in pool) m.id};
    final kids = [
      for (final m in pool)
        if (!seen.contains(m.id) && (parent == null ? !(ids.contains(m.bossId)) : m.bossId == parent)) m,
    ];
    // Leads head the department.
    final ordered = parent == null
        ? [...kids.where((m) => leads.contains(m.id)), ...kids.where((m) => !leads.contains(m.id))]
        : kids;
    return [
      for (final m in ordered)
        () {
          final below = descendantsOf(pool, m.id).length;
          final open = below == 0 || isOpen(m.id, below);
          return OrgNode(
            id: 'm:${m.id}',
            kind: 'member',
            member: m,
            departmentId: deptId,
            lead: leads.contains(m.id),
            total: below,
            open: open,
            children: open ? branch(pool, m.id, leads, {...seen, m.id}, deptId) : const [],
          );
        }(),
    ];
  }

  final departments = orgList(chart['departments']);
  final children = <OrgNode>[
    for (final d in departments)
      () {
        final id = '${d['id']}';
        final pool = inDept(id);
        final open = isOpen(id, pool.length);
        return OrgNode(
          id: 'dept:$id',
          kind: 'dept',
          department: d,
          departmentId: id,
          total: pool.length,
          open: open,
          children: open ? branch(pool, null, leadIds(d), {}, id) : const [],
        );
      }(),
  ];
  final loose = inDept(null);
  if (loose.isNotEmpty) {
    final open = isOpen(unassignedNode, loose.length);
    children.add(
      OrgNode(
        id: unassignedNode,
        kind: 'unassigned',
        total: loose.length,
        open: open,
        children: open ? branch(loose, null, {}, {}, null) : const [],
      ),
    );
  }
  return OrgModel(OrgNode(id: orgRootNode, kind: 'org', children: children), members);
}

/* ---------- layout ---------- */

Size sizeOf(OrgNode n) => switch (n.kind) {
  'org' => const Size(272, 62),
  'member' => const Size(248, 64),
  _ => const Size(248, 70),
};

const _gapX = 18.0, _gapY = 44.0, _indent = 26.0, _stackGap = 8.0;

class OrgLayout {
  final nodes = <(OrgNode, Rect)>[];

  /// Connector segments.
  final lines = <(Offset, Offset)>[];
  Size size = Size.zero;
}

class _Sub {
  _Sub(this.node, this.w, this.h, this.stacked, this.kids);

  final OrgNode node;
  final double w, h;
  final bool stacked;
  final List<_Sub> kids;
}

_Sub _measure(OrgNode n) {
  final own = sizeOf(n);
  final kids = [for (final c in n.children) _measure(c)];
  if (kids.isEmpty) return _Sub(n, own.width, own.height, false, kids);
  // Leaves under one head are a list: a dozen as a row are two screens wide.
  if (n.kind != 'org' && kids.length >= 2 && kids.every((k) => k.kids.isEmpty)) {
    return _Sub(
      n,
      math.max(own.width, _indent + kids.map((k) => k.w).reduce(math.max)),
      kids.fold(own.height, (h, k) => h + _stackGap + k.h),
      true,
      kids,
    );
  }
  final row = kids.fold(0.0, (w, k) => w + k.w) + _gapX * (kids.length - 1);
  return _Sub(n, math.max(own.width, row), own.height + _gapY + kids.map((k) => k.h).reduce(math.max), false, kids);
}

void _place(_Sub s, double left, double top, OrgLayout out) {
  final own = sizeOf(s.node);
  final x = s.stacked ? left : left + (s.w - own.width) / 2;
  final rect = Rect.fromLTWH(x, top, own.width, own.height);
  out.nodes.add((s.node, rect));
  if (s.kids.isEmpty) return;
  if (s.stacked) {
    final spine = x + _indent / 2;
    var y = rect.bottom;
    var last = y;
    for (final k in s.kids) {
      y += _stackGap;
      final size = sizeOf(k.node);
      out.nodes.add((k.node, Rect.fromLTWH(left + _indent, y, size.width, size.height)));
      last = y + size.height / 2;
      out.lines.add((Offset(spine, last), Offset(left + _indent, last)));
      y += size.height;
    }
    out.lines.add((Offset(spine, rect.bottom), Offset(spine, last)));
    return;
  }
  final row = s.kids.fold(0.0, (w, k) => w + k.w) + _gapX * (s.kids.length - 1);
  var cursor = left + (s.w - row) / 2;
  final childTop = rect.bottom + _gapY;
  final bus = rect.bottom + _gapY / 2;
  final centres = <double>[];
  for (final k in s.kids) {
    _place(k, cursor, childTop, out);
    centres.add(k.stacked ? cursor + sizeOf(k.node).width / 2 : cursor + k.w / 2);
    cursor += k.w + _gapX;
  }
  final px = x + own.width / 2;
  out.lines.add((Offset(px, rect.bottom), Offset(px, bus)));
  out.lines.add((Offset(math.min(px, centres.first), bus), Offset(math.max(px, centres.last), bus)));
  for (final c in centres) {
    out.lines.add((Offset(c, bus), Offset(c, childTop)));
  }
}

OrgLayout layoutOrg(OrgNode root) {
  final sub = _measure(root);
  final out = OrgLayout()..size = Size(sub.w, sub.h);
  _place(sub, 0, 0, out);
  return out;
}
