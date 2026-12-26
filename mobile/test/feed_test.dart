import 'package:covey_mobile/feed.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/models.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

// An agent's recording as a story (#873): what guards the agent, and what
// went wrong. Whoever checks an agent reads these lines and not the events.

late Strings _de;
var _id = 0;

RecordingEvent _event(String kind, Map<String, Object?> payload, {DateTime? at}) =>
    RecordingEvent(id: ++_id, kind: kind, payload: payload, at: at ?? DateTime(2026, 3, 2, 9, _id % 60));

/// The feed without its day.
List<FeedItem> _feed(List<RecordingEvent> events) => [
  for (final it in buildFeed(events, _de))
    if (it is! FeedDay) it,
];

FeedLine _line(String kind, Map<String, Object?> payload) => _feed([_event(kind, payload)]).single as FeedLine;

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await initializeDateFormatting();
    _de = await Strings.load(const Locale('de'));
  });

  test('an access handed out says for what and how long, a refused one why', () {
    final given = _line('credential', {'system': 'zammad', 'granted': true, 'ttl_secs': 600});
    expect((given.text, given.tone), ('Zugang zu zammad kurzlebig ausgestellt, gültig 10 min', FeedTone.ok));
    final refused = _line('credential', {'system': 'zammad', 'granted': false, 'reason': 'kein Zugang'});
    expect((refused.text, refused.tone), ('Zugang zu zammad verweigert — kein Zugang', FeedTone.danger));
    expect(_line('credential', {'system': 'zammad'}).tone, FeedTone.danger, reason: 'not said to be granted');
  });

  test('an approval is told apart: asked for, refused, given, allowed by itself', () {
    final seen = [
      for (final d in ['pending', 'denied', 'approved', 'auto-allow'])
        _line('approval', {'action': 'zammad.reply', 'decision': d}),
    ];
    expect(
      [for (final l in seen) (l.text, l.tone)],
      [
        ('Freigabe angefragt: zammad.reply — wartet auf Entscheidung', FeedTone.warn),
        ('Freigabe verweigert: zammad.reply', FeedTone.danger),
        ('Freigabe erteilt: zammad.reply', FeedTone.ok),
        ('Freigabe automatisch erlaubt: zammad.reply', FeedTone.ok),
      ],
    );
  });

  test('a guard rail names the rule, what it stopped and the pattern', () {
    final l = _line('guardrail', {'rule': 'tool_denied', 'action': 'Bash', 'pattern': 'rm *'});
    expect((l.text, l.tone), ('Guard-Rail tool_denied ausgelöst: Bash (Muster „rm *“)', FeedTone.danger));
  });

  test('a service that was not allowed stands beside the ones that run', () {
    final items = _feed([
      _event('service', {
        'status': 'started',
        'services': [
          {'name': 'db', 'image': 'postgres:16'},
        ],
        'refused': [
          {'name': 'cache', 'image': 'redis:7'},
        ],
      }),
    ]).cast<FeedLine>();
    expect(
      [for (final l in items) l.text],
      ['Nicht erlaubt und deshalb nicht gestartet: cache = redis:7', 'Dienste hochgefahren: db = postgres:16'],
    );
    final refused = _line('service', {'status': 'failed', 'error': 'no such image'});
    expect((refused.text, refused.tone), ('Arbeitsplatz abgelehnt — no such image', FeedTone.danger));
  });

  test('a file changed by a person carries the name, an unknown one says so', () {
    expect(_line('file', {'op': 'delete', 'path': 'a.txt', 'actor': 'Ada'}).text, startsWith('Ada hat „a.txt'));
    expect(_line('file', {'op': 'write', 'path': 'a.txt'}).text, startsWith('Jemand hat „a.txt'));
  });

  test('how a task ended: done, failed with the reason, waiting, stopped', () {
    FeedLine at(Map<String, Object?> p) => _line('lifecycle', p);
    expect(at({'status': 'task_failed', 'error': 'Kein Speicher'}).text, 'Aufgabe fehlgeschlagen — Kein Speicher');
    expect(at({'status': 'task_failed'}).text, 'Aufgabe fehlgeschlagen');
    expect(at({'status': 'task_failed'}).tone, FeedTone.danger);
    expect(at({'status': 'task_done'}).tone, FeedTone.ok);
    expect(at({'status': 'killed'}).tone, FeedTone.danger);
    expect(at({'status': 'task_blocked'}).tone, FeedTone.warn);
  });

  test('an agent that waits says for what', () {
    final parked =
        _feed([
              _event('lifecycle', {
                'status': 'blocked',
                'question': 'Welcher Betrag?',
                'correlation_key': 'ticket:7',
              }, at: DateTime(2026, 3, 2, 9, 5)),
            ]).single
            as FeedParked;
    expect(parked.text, 'Welcher Betrag? Wacht auf bei „ticket:7“. Geparkt seit 09:05.');
  });

  test('a run that failed is no success, even without a word about it', () {
    final failed =
        _feed([
              _event('runtime', {'type': 'result', 'is_error': true}),
            ]).single
            as FeedResult;
    expect((failed.ok, failed.text), (false, 'Lauf fehlgeschlagen'));
    final ended =
        _feed([
              _event('runtime', {
                'type': 'result',
                'result': 'Fertig.',
                'num_turns': 3,
                'total_cost_usd': 0.25,
                'usage': {'input_tokens': 1200, 'output_tokens': 80},
              }),
            ]).single
            as FeedResult;
    expect((ended.ok, ended.text), (true, 'Fertig.'));
    expect(ended.meta, allOf(contains('3 Turns'), contains('0,25'), contains('1200 → 80 Tokens')));
  });

  test('an action in a target system keeps its answer, and a refused one is a failure', () {
    final turn =
        _feed([
              _event('action', {'action': 'zammad.reply', 'ok': false, 'result': 'HTTP 422', 'screenshot': 's1'}),
            ]).single
            as FeedTurn;
    final call = turn.rows.single as ToolCall;
    expect((call.name, call.failed, call.result, call.pending), ('Zielsystem · zammad.reply', true, 'HTTP 422', false));
    expect(call.screenshot, 's1');
  });

  test('a long call shows how long it has been running, until it is through', () {
    Map<String, Object?> progress(int s) => {
      'type': 'tool_progress',
      'parent_tool_use_id': 'c1',
      'elapsed_time_seconds': s,
    };
    final call = {
      'type': 'assistant',
      'message': {
        'content': [
          {
            'type': 'tool_use',
            'id': 'c1',
            'name': 'Bash',
            'input': {'command': 'make'},
          },
        ],
      },
    };
    final running = _feed([_event('runtime', call), _event('runtime', progress(90))]).single as FeedTurn;
    expect((running.rows.single as ToolCall).elapsedSeconds, 90);
    expect((running.rows.single as ToolCall).pending, isTrue);
  });

  test('what the app does not know is shown and not dropped', () {
    expect(_line('novelty', {'a': 1}).text, '{"a":1}');
    expect(_line('runtime', {'type': 'surprise'}).text, 'Runtime-Ereignis: surprise');
    expect(_line('lifecycle', {'status': 'dreaming_of'}).text, 'Status → dreaming_of');
    expect(
      _feed([
        _event('runtime', {'type': 'usage'}),
      ]),
      isEmpty,
      reason: 'counters are no story',
    );
  });

  test('a new day begins its own part, the newest day first', () {
    final items = buildFeed([
      _event('lifecycle', {'status': 'task_done'}, at: DateTime(2026, 3, 1, 23, 59)),
      _event('lifecycle', {'status': 'killed'}, at: DateTime(2026, 3, 2, 0, 1)),
    ], _de);
    expect(
      [for (final i in items) i is FeedDay ? i.time : (i as FeedLine).text],
      ['2. März 2026', isNotEmpty, '1. März 2026', 'Aufgabe abgeschlossen'],
    );
  });
}
