import 'dart:math';

import 'agent_work.dart';

// What the memory tab works out from an agent's wiki (#873), ported from
// web/src/pages/agent/wiki.tsx, Dreams.tsx and WikiGraph.tsx.

/// The order of the page types; the unclassified pages are a remainder, not a
/// beginning.
const wikiTypes = ['kunde', 'projekt', 'system', 'person', 'problem', 'thema', ''];

/// A line of the page's text, without its marks.
String wikiPreview(String text) {
  final plain = text
      .replaceAllMapped(RegExp(r'\[\[([^\]]+)\]\]'), (m) => m[1]!)
      .replaceAll(RegExp(r'^\s*[-+]\s+', multiLine: true), '')
      .replaceAll(RegExp(r'[*#>`]'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return plain.length > 120 ? plain.substring(0, 120) : plain;
}

/// The sentence in which a page links to [slug]: a backlink without it has to
/// be opened to see why it is one.
String linkContext(String body, String slug) {
  final m = RegExp('[^.\\n]*\\[\\[${RegExp.escape(slug)}\\]\\][^.\\n]*').firstMatch(body);
  if (m == null) return '';
  final s = m[0]!
      .replaceAllMapped(RegExp(r'\[\[([^\]]+)\]\]'), (l) => l[1]!)
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceFirst(RegExp(r'^\s*[-*]\s+'), '')
      .trim();
  return s.length > 150 ? '${s.substring(0, 149)}…' : s;
}

/// What a log line says beyond the name of its page. It usually reads
/// `<what>: <title>`, and then the same would stand there twice. The prefixes
/// are the server's own words.
String logDetail(String summary, String page) {
  var s = summary.trim();
  for (final p in const ['neue Seite: ', 'ergänzt: ', 'gelöscht: ', 'bearbeitet: ']) {
    if (s.startsWith(p)) {
      s = s.substring(p.length).trim();
      break;
    }
  }
  final a = s.toLowerCase();
  final b = page.trim().toLowerCase();
  if (a.isEmpty || b.isEmpty) return s;
  return a.endsWith(b) || a.startsWith(b) || b.startsWith(a) ? '' : s;
}

/// How central each page is. Links to it count double: a page others point to
/// is a hub, one that links out a lot is merely talkative.
Map<String, int> wikiDegrees(List<WikiPage> pages) {
  final d = {for (final p in pages) p.slug: 0};
  for (final p in pages) {
    for (final l in p.links) {
      if (l == p.slug || !d.containsKey(l)) continue;
      d[l] = d[l]! + 2;
      d[p.slug] = d[p.slug]! + 1;
    }
  }
  return d;
}

/// A page's place in the graph, in the unit square.
typedef WikiNode = ({WikiPage page, Point<double> at, int links});

/// The graph of [pages]: they push each other apart, links pull them
/// together. The same pages give the same picture. Squares with the number of
/// pages, which is a few hundred at most.
({List<WikiNode> nodes, List<(int, int)> edges}) wikiGraph(List<WikiPage> pages, {double aspect = 1}) {
  final n = pages.length;
  if (n == 0) return (nodes: const [], edges: const []);
  final index = {for (var i = 0; i < n; i++) pages[i].slug: i};
  final edges = <(int, int)>[];
  final degree = List.filled(n, 0);
  for (var i = 0; i < n; i++) {
    for (final l in pages[i].links.toSet()) {
      final j = index[l];
      if (j == null || j == i) continue;
      edges.add((i, j));
      degree[i]++;
      degree[j]++;
    }
  }
  const h = 400.0;
  final w = h * aspect;
  final x = [for (var i = 0; i < n; i++) w / 2 + cos(i / n * 2 * pi) * w * 0.3];
  final y = [for (var i = 0; i < n; i++) h / 2 + sin(i / n * 2 * pi) * h * 0.3];
  final vx = List.filled(n, 0.0);
  final vy = List.filled(n, 0.0);
  final k = sqrt(w * h / n) * 0.62;
  final rounds = n > 150 ? 120 : 240;
  for (var it = 0; it < rounds; it++) {
    for (var i = 0; i < n; i++) {
      for (var j = i + 1; j < n; j++) {
        var dx = x[i] - x[j];
        var dy = y[i] - y[j];
        var d2 = dx * dx + dy * dy;
        if (d2 < 0.01) {
          dx = (i - j) * 0.1 + 0.05;
          dy = 0.05;
          d2 = dx * dx + dy * dy;
        }
        final d = sqrt(d2);
        final f = k * k / d2;
        vx[i] += dx / d * f;
        vy[i] += dy / d * f;
        vx[j] -= dx / d * f;
        vy[j] -= dy / d * f;
      }
    }
    for (final (a, b) in edges) {
      final dx = x[b] - x[a];
      final dy = y[b] - y[a];
      final d = max(sqrt(dx * dx + dy * dy), 0.01);
      final f = d * d / k / 14;
      vx[a] += dx / d * f;
      vy[a] += dy / d * f;
      vx[b] -= dx / d * f;
      vy[b] -= dy / d * f;
    }
    for (var i = 0; i < n; i++) {
      vx[i] += (w / 2 - x[i]) * 0.006;
      vy[i] += (h / 2 - y[i]) * 0.006;
      x[i] = (x[i] + vx[i].clamp(-14, 14)).clamp(18, w - 18);
      y[i] = (y[i] + vy[i].clamp(-14, 14)).clamp(18, h - 18);
      vx[i] *= 0.82;
      vy[i] *= 0.82;
    }
  }
  return (
    nodes: [for (var i = 0; i < n; i++) (page: pages[i], at: Point(x[i] / w, y[i] / h), links: degree[i])],
    edges: edges,
  );
}
