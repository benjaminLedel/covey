import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../api.dart';
import '../format.dart';
import '../i18n.dart';
import '../models.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'costs_common.dart';
import 'kit.dart';

/// Cost and tokens, for the organisation or one agent (web/src/pages/Costs.tsx).
class CostsPage extends StatefulWidget {
  const CostsPage(this.admin, {super.key});

  final Admin admin;

  @override
  State<CostsPage> createState() => _CostsPageState();
}

enum CostRange { day, week, month, quarter }

enum CostBucket { hour, day, week, month }

enum CostMetric { cost, tokens }

const _days = {CostRange.day: 1, CostRange.week: 7, CostRange.month: 30, CostRange.quarter: 90};
const _bucketOf = {
  CostRange.day: CostBucket.hour,
  CostRange.week: CostBucket.day,
  CostRange.month: CostBucket.day,
  CostRange.quarter: CostBucket.week,
};

int _totalInput(Map<String, dynamic> t) =>
    jsonInt(t['input_tokens']) + jsonInt(t['cache_read_tokens']) + jsonInt(t['cache_creation_tokens']);

double _usd(Object? v) => v is num ? v.toDouble() : 0;

class _CostsPageState extends State<CostsPage> with AdminReads, AdminPolls {
  CostRange _range = CostRange.month;
  CostBucket _bucket = CostBucket.day;
  CostMetric _metric = CostMetric.cost;

  /// Empty: the whole organisation.
  String _scope = '';
  int _asked = 0;

  List<Agent> _agents = const [];
  Map<String, dynamic> _org = const {};
  List<Map<String, dynamic>> _series = const [];
  List<Map<String, dynamic>> _runs = const [];
  Map<String, dynamic>? _indicators;
  bool _restricted = false;

  CoveyApi get _api => widget.admin.api;

  @override
  Duration get every => const Duration(seconds: 30);

  @override
  Future<void> read() async {
    final asked = ++_asked;
    final scope = _scope;
    final days = _days[_range]!;
    final q = 'days=$days&bucket=${_bucket.name}';
    final agents = await _api.agents();
    var org = const <String, dynamic>{};
    var series = const <Map<String, dynamic>>[];
    if (scope.isEmpty) {
      org = jsonMap(await _api.get('/cost/org?$q'));
      series = jsonList(org['series']);
    } else {
      series = jsonList(await _api.get('/agents/$scope/cost/series?$q'));
    }
    final base = scope.isEmpty ? '/cost' : '/agents/$scope/cost';
    final runs = jsonList(await _api.get('$base/runs?days=$days&limit=25'));
    // One agent's indicators follow its work record: a role without it gets
    // a 403, which is not the same as having none.
    Map<String, dynamic>? indicators;
    var restricted = false;
    try {
      indicators = jsonMap(await _api.get('$base/indicators?days=$days'));
    } on ApiException catch (e) {
      if (e.status != 403) rethrow;
      restricted = true;
    }
    // An answer for a choice that was left meanwhile is dropped.
    if (asked != _asked || !mounted) return;
    setState(() {
      _agents = agents;
      _org = org;
      _series = series;
      _runs = runs;
      _indicators = indicators;
      _restricted = restricted;
    });
  }

  void _choose(VoidCallback change) {
    setState(() {
      change();
      loading = true;
      _org = const {};
      _series = const [];
      _runs = const [];
      _indicators = null;
    });
    reload();
  }

  Map<String, int> get _mix {
    const keys = ['input_tokens', 'output_tokens', 'cache_read_tokens', 'cache_creation_tokens'];
    final rows = _scope.isEmpty ? [_org] : _series;
    return {for (final k in keys) k: rows.fold(0, (a, r) => a + jsonInt(r[k]))};
  }

  @override
  Widget build(BuildContext context) {
    final lang = Strings.of(context).language;
    final rows = _scope.isEmpty ? [_org] : _series;
    final usd = rows.fold(0.0, (a, r) => a + _usd(r['total_usd']));
    final entries = rows.fold(0, (a, r) => a + jsonInt(r['entries']));
    final mix = _mix;
    final input = _totalInput(mix);
    final cached = mix['cache_read_tokens']! + mix['cache_creation_tokens']!;
    final output = mix['output_tokens']!;

    return AdminPage(
      title: context.t('costs.title'),
      intro: context.t('costs.subtitle'),
      width: 960,
      error: error,
      loading: loading,
      onRefresh: reload,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: PickButton(
              menuKey: 'cost-scope',
              label: context.t('costs.scopeOrg'),
              value: _scope,
              options: [('', context.t('costs.wholeOrg')), for (final a in _agents) (a.id, agentName(a))],
              onPick: (v) => _choose(() => _scope = v),
            ),
          ),
        ),
        CapsuleTabs<CostRange>(
          name: 'cost-range',
          small: true,
          selected: _range,
          onSelect: (r) => _choose(() {
            _range = r;
            _bucket = _bucketOf[r]!;
          }),
          tabs: [
            (CostRange.day, context.t('costs.range24h')),
            for (final r in [CostRange.week, CostRange.month, CostRange.quarter])
              (r, context.t('costs.rangeDays', count: _days[r])),
          ],
        ),
        CapsuleTabs<CostBucket>(
          name: 'cost-bucket',
          small: true,
          selected: _bucket,
          onSelect: (b) => _choose(() => _bucket = b),
          tabs: [
            (CostBucket.hour, context.t('costs.bHour')),
            (CostBucket.day, context.t('costs.bDay')),
            (CostBucket.week, context.t('costs.bWeek')),
            (CostBucket.month, context.t('costs.bMonth')),
          ],
        ),
        if (!loading) ...[
          _Figures([
            (context.t('costs.totalCost'), fmtUsd(usd, lang), context.t('costs.runsN', count: entries)),
            (
              context.t('costs.inputTokens'),
              fmtCount(input, lang),
              context.t('costs.cachedShare', args: {'pct': input > 0 ? (cached / input * 100).round() : 0}),
            ),
            (context.t('costs.outputTokens'), fmtCount(output, lang), fmtExact(output, lang)),
            (context.t('costs.totalTokens'), fmtCount(input + output, lang), null),
          ]),
          SheetCard(
            title: context.t(_metric == CostMetric.cost ? 'costs.chartCost' : 'costs.chartTokens'),
            children: [
              CapsuleTabs<CostMetric>(
                name: 'cost-metric',
                small: true,
                selected: _metric,
                onSelect: (m) => setState(() => _metric = m),
                tabs: [(CostMetric.cost, context.t('costs.mCost')), (CostMetric.tokens, context.t('costs.mTokens'))],
              ),
              _CostChart(data: _series, metric: _metric, bucket: _bucket),
            ],
          ),
          SheetCard(
            title: context.t('costs.indicators.title'),
            children: [
              SheetHint(context.t('costs.indicators.hint')),
              const SizedBox(height: 6),
              if (_restricted)
                SheetHint(context.t('costs.indicators.restricted'))
              else
                _Prices(_indicators ?? const {}),
            ],
          ),
          SheetCard(
            title: context.t('costs.mix.title'),
            children: [SheetHint(context.t('costs.mix.hint')), const SizedBox(height: 10), _Mix(mix)],
          ),
          SheetCard(
            title: context.t('costs.runs.title'),
            children: [SheetHint(context.t('costs.runs.hint')), _expensive(context, lang)],
          ),
          if (_scope.isEmpty) ...[
            _breakdown(context, context.t('costs.byAgent'), [
              for (final a in jsonList(_org['agents']))
                _Share(
                  a['display_name'] as String? ?? '',
                  _usd(a['total_usd']),
                  onTap: () => openAgent(
                    context,
                    widget.admin,
                    id: a['agent_id'] as String? ?? '',
                    name: a['display_name'] as String? ?? '',
                    slug: a['slug'] as String? ?? '',
                  ),
                ),
            ]),
            _breakdown(context, context.t('costs.byModel'), [
              for (final m in jsonList(_org['models'])) _Share(m['model'] as String? ?? '', _usd(m['total_usd'])),
            ]),
            if (jsonList(_org['credentials']).isNotEmpty)
              _breakdown(context, context.t('costs.byCredential'), [
                for (final c in jsonList(_org['credentials']))
                  _Share(
                    (c['label'] as String? ?? '').isEmpty
                        ? '${c['secret_key'] ?? ''} #${c['slot'] ?? ''}'
                        : c['label'] as String,
                    _usd(c['total_usd']),
                  ),
              ], hint: context.t('costs.credentialHint')),
          ],
        ],
      ],
    );
  }

  Widget _expensive(BuildContext context, String lang) {
    if (_runs.isEmpty) return Quiet(context.t('costs.empty'));
    final c = context.colors;
    return SheetRows([
      for (final r in _runs)
        SheetLine(
          title: r['title'] as String? ?? '',
          small:
              '${r['slug'] ?? ''} · ${r['origin'] ?? ''} · ${r['state'] ?? ''} · ${fmtWhen(r['started_at'], lang)}\n'
              '${context.t('costs.runs.cached')}: '
              '${fmtCount(jsonInt(r['cache_read_tokens']) + jsonInt(r['cache_creation_tokens']), lang)}',
          onTap: () => openAgent(
            context,
            widget.admin,
            id: r['agent_id'] as String? ?? '',
            name: r['slug'] as String? ?? '',
            slug: r['slug'] as String? ?? '',
          ),
          trailing: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(fmtUsd(_usd(r['total_usd']), lang), style: context.type.labelLarge),
              if (jsonInt(r['actions']) == 0)
                Tooltip(
                  message: context.t('costs.runs.idleHint'),
                  child: Text(
                    context.t('costs.runs.idle'),
                    style: context.type.labelSmall?.copyWith(color: c.textWait),
                  ),
                )
              else
                Text('${context.t('costs.runs.actions')}: ${jsonInt(r['actions'])}', style: context.type.labelSmall),
            ],
          ),
        ),
    ]);
  }

  Widget _breakdown(BuildContext context, String title, List<_Share> shares, {String? hint}) {
    final max = shares.fold(1.0, (m, s) => math.max(m, s.usd));
    final lang = Strings.of(context).language;
    return SheetCard(
      title: title,
      children: [
        if (shares.isEmpty) Quiet(context.t('costs.empty')),
        for (final s in shares)
          MergeSemantics(
            child: InkWell(
              onTap: s.onTap,
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: s.onTap == null ? 0 : 44),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        children: [
                          Expanded(child: Text(s.label, maxLines: 1, overflow: TextOverflow.ellipsis)),
                          const SizedBox(width: 8),
                          Text(fmtUsd(s.usd, lang), style: context.type.labelLarge),
                        ],
                      ),
                      const SizedBox(height: 4),
                      _Bar(s.usd / max),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (hint != null) SheetHint(hint),
      ],
    );
  }
}

class _Share {
  const _Share(this.label, this.usd, {this.onTap});

  final String label;
  final double usd;
  final VoidCallback? onTap;
}

class _Bar extends StatelessWidget {
  const _Bar(this.part);

  final double part;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(4),
    child: LinearProgressIndicator(
      value: part.clamp(0, 1),
      minHeight: 8,
      backgroundColor: context.colors.fill,
      color: context.colors.textAccent,
    ),
  );
}

/// The four figures, two abreast on a phone.
class _Figures extends StatelessWidget {
  const _Figures(this.figures);

  final List<(String, String, String?)> figures;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: LayoutBuilder(
      builder: (context, box) {
        final across = box.maxWidth >= 640 ? 4 : 2;
        final width = (box.maxWidth - (across - 1) * 8) / across;
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (label, value, sub) in figures)
              SizedBox(
                width: width,
                child: MergeSemantics(
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: context.colors.surface2, borderRadius: BorderRadius.circular(18)),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(label, style: context.type.bodySmall),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(value, style: context.type.headlineSmall),
                        ),
                        if (sub != null) Text(sub, style: context.type.labelSmall),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    ),
  );
}

String _period(Object? iso, CostBucket bucket, String lang) {
  final at = DateTime.tryParse('${iso ?? ''}')?.toLocal();
  if (at == null) return '';
  return switch (bucket) {
    CostBucket.hour => '${DateFormat.Md(lang).format(at)} ${DateFormat.Hm(lang).format(at)}',
    CostBucket.month => DateFormat.yMMM(lang).format(at),
    _ => DateFormat.Md(lang).format(at),
  };
}

/// Bars over time. A tap or a pointer on a slot writes its values above the
/// chart; every slot is also a label for a screen reader.
class _CostChart extends StatefulWidget {
  const _CostChart({required this.data, required this.metric, required this.bucket});

  final List<Map<String, dynamic>> data;
  final CostMetric metric;
  final CostBucket bucket;

  @override
  State<_CostChart> createState() => _CostChartState();
}

class _CostChartState extends State<_CostChart> {
  static const _height = 240.0, _left = 52.0, _bottom = 24.0;
  int? _at;

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final lang = Strings.of(context).language;
    final c = context.colors;
    if (data.isEmpty) return Quiet(context.t('costs.empty'));
    final cost = widget.metric == CostMetric.cost;

    double value(Map<String, dynamic> b) =>
        cost ? _usd(b['total_usd']) : (_totalInput(b) + jsonInt(b['output_tokens'])).toDouble();
    final top = data.fold(1e-9, (m, b) => math.max(m, value(b)));
    // A round upper bound for the axis.
    final mag = math.pow(10, (math.log(top) / math.ln10).floor()).toDouble();
    final norm = top / mag;
    final max =
        (norm <= 1
            ? 1
            : norm <= 2
            ? 2
            : norm <= 5
            ? 5
            : 10) *
        mag;

    String said(Map<String, dynamic> b) {
      final head = _period(b['period'], widget.bucket, lang);
      if (cost) {
        return '$head: ${fmtUsd(_usd(b['total_usd']), lang)} · ${context.t('costs.runsN', count: jsonInt(b['entries']))}';
      }
      final cached = jsonInt(b['cache_read_tokens']) + jsonInt(b['cache_creation_tokens']);
      return '$head: ${context.t('costs.input')} ${fmtExact(_totalInput(b), lang)} '
          '(${context.t('costs.ofWhichCached')} ${fmtExact(cached, lang)}) · '
          '${context.t('costs.output')} ${fmtExact(jsonInt(b['output_tokens']), lang)}';
    }

    final at = _at != null && _at! < data.length ? _at! : data.length - 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 36),
          child: Text(said(data[at]), key: const ValueKey('cost-readout'), style: context.type.labelMedium),
        ),
        if (!cost)
          Wrap(
            spacing: 12,
            children: [
              StatusDot(context.t('costs.input'), color: c.textMuted),
              StatusDot(context.t('costs.output'), color: c.textPrimary),
            ],
          ),
        const SizedBox(height: 6),
        LayoutBuilder(
          builder: (context, box) {
            final slot = ((box.maxWidth - _left) / data.length).clamp(24.0, 72.0);
            final width = _left + slot * data.length;
            final every = math.max(1, (64 / slot).ceil());
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: width,
                height: _height,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: CustomPaint(
                        painter: _ChartPainter(
                          data: data,
                          cost: cost,
                          max: max.toDouble(),
                          slot: slot,
                          selected: at,
                          colors: c,
                          text: context.type.labelSmall!,
                          direction: Directionality.of(context),
                          yLabel: (v) => cost
                              ? NumberFormat.decimalPatternDigits(
                                  locale: lang,
                                  decimalDigits: v >= 1 || v == 0 ? 0 : 2,
                                ).format(v)
                              : fmtCount(v, lang),
                          xLabel: (i) => i % every == 0 ? _period(data[i]['period'], widget.bucket, lang) : null,
                        ),
                      ),
                    ),
                    for (var i = 0; i < data.length; i++)
                      Positioned(
                        left: _left + i * slot,
                        width: slot,
                        top: 0,
                        bottom: 0,
                        child: Semantics(
                          label: said(data[i]),
                          button: true,
                          selected: i == at,
                          child: MouseRegion(
                            onEnter: (_) => setState(() => _at = i),
                            child: GestureDetector(
                              key: ValueKey('cost-slot:$i'),
                              behavior: HitTestBehavior.opaque,
                              onTap: () => setState(() => _at = i),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter({
    required this.data,
    required this.cost,
    required this.max,
    required this.slot,
    required this.selected,
    required this.colors,
    required this.text,
    required this.direction,
    required this.yLabel,
    required this.xLabel,
  });

  final List<Map<String, dynamic>> data;
  final bool cost;
  final double max, slot;
  final int selected;
  final CoveyColors colors;
  final TextStyle text;
  final TextDirection direction;
  final String Function(double) yLabel;
  final String? Function(int) xLabel;

  @override
  void paint(Canvas canvas, Size size) {
    const left = _CostChartState._left, pad = 8.0;
    final plot = size.height - pad - _CostChartState._bottom;
    final base = pad + plot;
    void write(String s, Offset at, {required double anchor}) {
      final p = TextPainter(
        text: TextSpan(text: s, style: text),
        textDirection: direction,
      )..layout();
      p.paint(canvas, Offset(at.dx - p.width * anchor, at.dy - p.height / 2));
      p.dispose();
    }

    final grid = Paint()
      ..color = colors.hairline
      ..strokeWidth = 1;
    for (final f in const [0.0, 0.25, 0.5, 0.75, 1.0]) {
      final y = base - f * plot;
      canvas.drawLine(Offset(left, y), Offset(size.width, y), grid);
      write(yLabel(f * max), Offset(left - 6, y), anchor: 1);
    }
    final bar = math.min(38.0, slot * 0.62);
    void rect(double x, double top, double height, Color color) {
      if (height <= 0) return;
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x, top, bar, height), const Radius.circular(3)),
        Paint()..color = color,
      );
    }

    for (var i = 0; i < data.length; i++) {
      final b = data[i];
      final x = left + i * slot + (slot - bar) / 2;
      final fade = i == selected ? 1.0 : 0.7;
      if (cost) {
        final v = _usd(b['total_usd']);
        final h = v > 0 ? math.max(2.0, v / max * plot) : 0.0;
        rect(x, base - h, h, colors.textAccent.withValues(alpha: fade));
      } else {
        final input = _totalInput(b) / max * plot;
        final output = jsonInt(b['output_tokens']) / max * plot;
        rect(x, base - input, input, colors.textMuted.withValues(alpha: fade * 0.8));
        rect(x, base - input - output, output, colors.textPrimary.withValues(alpha: fade));
      }
      final label = xLabel(i);
      if (label != null) write(label, Offset(left + i * slot + slot / 2, base + 14), anchor: 0.5);
    }
  }

  @override
  bool shouldRepaint(_ChartPainter old) =>
      old.data != data || old.cost != cost || old.selected != selected || old.slot != slot || old.colors != colors;
}

class _Mix extends StatelessWidget {
  const _Mix(this.tokens);

  final Map<String, int> tokens;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final lang = Strings.of(context).language;
    final parts = [
      (context.t('costs.mix.cacheRead'), tokens['cache_read_tokens']!, c.textPrimary),
      (context.t('costs.mix.cacheWrite'), tokens['cache_creation_tokens']!, c.textPrimary.withValues(alpha: 0.62)),
      (context.t('costs.mix.inputFresh'), tokens['input_tokens']!, c.textMuted.withValues(alpha: 0.6)),
      (context.t('costs.mix.output'), tokens['output_tokens']!, c.textPrimary.withValues(alpha: 0.18)),
    ];
    final sum = parts.fold(0, (a, p) => a + p.$2);
    if (sum == 0) return Quiet(context.t('costs.empty'));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(5),
          child: SizedBox(
            height: 10,
            child: Row(
              children: [
                for (final (_, v, color) in parts)
                  if (v > 0)
                    Expanded(
                      flex: math.max(1, (v / sum * 1000).round()),
                      child: ColoredBox(color: color),
                    ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        for (final (label, v, color) in parts)
          MergeSemantics(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Container(width: 9, height: 9, color: color),
                  const SizedBox(width: 8),
                  Expanded(child: Text(label)),
                  Text('${fmtCount(v, lang)} · ${(v / sum * 100).round()}%', style: context.type.bodySmall),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// The price list: what came out, and what a unit of it cost.
class _Prices extends StatelessWidget {
  const _Prices(this.report);

  final Map<String, dynamic> report;

  /// The change against the period before; only where the direction is
  /// unambiguous does it carry a colour.
  Widget? _delta(BuildContext context, Object? now, Object? prev, {bool lessIsGood = false}) {
    if (now is! num || prev is! num || prev <= 0) return null;
    final pct = ((now - prev) / prev * 100).round();
    if (pct == 0) return null;
    final c = context.colors;
    final color = !lessIsGood
        ? c.textMuted
        : pct < 0
        ? c.textSuccess
        : c.textWait;
    return Text('${pct > 0 ? '▲' : '▼'} ${pct.abs()} %', style: context.type.labelSmall?.copyWith(color: color));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final lang = Strings.of(context).language;
    final rows = jsonList(report['indicators']);
    final failed = jsonInt(report['failed']);
    if (rows.isEmpty && failed == 0) return Quiet(context.t('costs.indicators.none'));
    final max = rows.fold(1, (m, r) => math.max(m, jsonInt(r['count'])));
    final quality = jsonMap(report['quality']);
    final decided = jsonInt(quality['decided']);
    final response = quality['response_seconds'];
    Widget line(String label, String value, {String? hint, Color? color}) => MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(
          children: [
            Expanded(
              child: Tooltip(
                message: hint ?? '',
                child: Text(label, style: context.type.bodySmall),
              ),
            ),
            Text(value, style: context.type.labelLarge?.copyWith(color: color)),
          ],
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final r in rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: MergeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(r['title'] as String? ?? ''),
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('${jsonInt(r['count'])}', style: context.type.labelLarge),
                      ?_delta(context, r['count'], r['prev_count']),
                      if (r['unit_usd'] is num) ...[
                        Text(
                          context.t('costs.indicators.perUnit', args: {'price': fmtUsd(_usd(r['unit_usd']), lang)}),
                          style: context.type.bodySmall,
                        ),
                        ?_delta(context, r['unit_usd'], r['prev_unit_usd'], lessIsGood: true),
                      ] else if (jsonInt(r['count']) == 0)
                        Tooltip(
                          message: context.t('costs.indicators.countsNothingHint'),
                          child: Text(
                            context.t('costs.indicators.countsNothing'),
                            style: context.type.bodySmall?.copyWith(color: c.textWait),
                          ),
                        )
                      else
                        Tooltip(
                          message: context.t('costs.indicators.tooFewHint'),
                          child: Text(context.t('costs.indicators.tooFew'), style: context.type.bodySmall),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(child: _Bar(jsonInt(r['count']) / max)),
                      if (r['series'] case final List series when series.length > 1) ...[
                        const SizedBox(width: 8),
                        ExcludeSemantics(
                          child: CustomPaint(
                            size: const Size(54, 14),
                            painter: _Spark([for (final v in series) _usd(v)], c.textAccent),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (jsonInt(r['count']) > 0 && jsonInt(r['returned']) > 0)
                    Tooltip(
                      message: context.t('costs.indicators.returnedHint'),
                      child: Text(
                        context.t(
                          'costs.indicators.returned',
                          args: {'pct': (jsonInt(r['returned']) / jsonInt(r['count']) * 100).round()},
                        ),
                        style: context.type.bodySmall,
                      ),
                    ),
                ],
              ),
            ),
          ),
        if (failed > 0) line(context.t('costs.indicators.failed'), '$failed', color: c.textWait),
        if (decided > 0)
          line(
            context.t('costs.indicators.denied'),
            '${(jsonInt(quality['denied']) / decided * 100).round()} % ($decided)',
            hint: context.t('costs.indicators.deniedHint'),
          ),
        if (response is num)
          line(
            context.t('costs.indicators.response'),
            fmtDelta(Duration(seconds: response.round())),
            hint: context.t('costs.indicators.responseHint'),
          ),
        const SizedBox(height: 8),
        SheetHint(context.t('costs.indicators.notSummable')),
      ],
    );
  }
}

/// The shape of a trend, without axes or numbers.
class _Spark extends CustomPainter {
  _Spark(this.data, this.color);

  final List<double> data;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final max = data.fold(0.0, math.max);
    if (max <= 0) return;
    final path = Path();
    for (var i = 0; i < data.length; i++) {
      final x = i * size.width / (data.length - 1);
      final y = size.height - 1 - data[i] / max * (size.height - 2);
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.25,
    );
  }

  @override
  bool shouldRepaint(_Spark old) => old.data != data || old.color != color;
}
