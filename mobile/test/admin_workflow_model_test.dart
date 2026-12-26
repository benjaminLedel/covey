import 'package:covey_mobile/admin/workflows_model.dart';
import 'package:flutter_test/flutter_test.dart';

// A workflow read from the instance and written again: a field lost on the
// way is a step that behaves differently after somebody only moved a block.

WfDoc _doc(List<Map<String, Object?>> steps, {String source = ''}) =>
    fromWorkflow({'name': 'Ticket', 'mode': 'on', 'owner': 'ada', 'steps': steps, 'source': source});

/// The lines written for the step [id], without its indentation.
List<String> _written(WfDoc doc, String id) {
  final lines = toSource(doc).split('\n');
  final at = lines.indexOf('  $id:');
  return [for (final l in lines.skip(at + 1).takeWhile((l) => l.startsWith('    '))) l.substring(4)];
}

void main() {
  test('an agent step keeps its rules', () {
    final doc = _doc([
      {
        'id': 'b',
        'kind': 'agent',
        'title': 'Build',
        'role': 'Engineering',
        'pick': 'round',
        'sticky': true,
        'max_parallel': 2,
        'not_same_as': 'r',
        'optional': true,
        'task': 'Say "yes"\nor no',
        'result': ['mr', 'note'],
        'questions_to': 'ada',
        'limit': 14400,
        'next': {'out': 'e'},
      },
      {'id': 'e', 'kind': 'end', 'title': 'Done'},
    ]);
    expect(_written(doc, 'b'), [
      'type: agent',
      'title: "Build"',
      'role: "Engineering"',
      'pick: "round"',
      'sticky: true',
      'max_parallel: 2',
      'not_same_as: "r"',
      'optional: true',
      r'task: "Say \"yes\"\nor no"',
      'result: [mr, note]',
      'questions_to: "ada"',
      'limit: "4h"',
      'next: e',
    ]);
  });

  test('an approval keeps who decides, how long it waits and where each answer leads', () {
    final doc = _doc([
      {
        'id': 'h',
        'kind': 'approval',
        'title': 'Send?',
        'who': 'ada',
        'ask': 'Send {{b.mr}}?',
        'wait': 86400,
        'options': ['send', 'stop'],
        'next': {'send': 's', 'stop': 'e', 'timeout': 'e'},
      },
      {
        'id': 's',
        'kind': 'action',
        'title': 'Send',
        'as': 'bea',
        'system': 'zammad',
        'do': 'ticket_reply',
        'params': {'id': '7', 'body': 'a: b'},
        'next': {'out': 'e'},
      },
      {'id': 'e', 'kind': 'end', 'title': 'Done'},
    ]);
    expect(outsOf(doc.blocks['h']!), ['send', 'stop', exitTimeout]);
    expect(_written(doc, 'h'), [
      'type: approval',
      'title: "Send?"',
      'who: "ada"',
      'ask: "Send {{b.mr}}?"',
      'wait: "1d"',
      'next:',
      '  "send": s',
      '  "stop": e',
      '  "$exitTimeout": e',
    ]);
    expect(_written(doc, 's'), [
      'type: action',
      'title: "Send"',
      'as: "bea"',
      'system: "zammad"',
      'do: "ticket_reply"',
      'params:',
      '  "body": "a: b"',
      '  "id": "7"',
      'next: e',
    ]);
  });

  test('a condition keeps its limit, a trigger its schedule, a wait its end, a message its text', () {
    final doc = _doc([
      {
        'id': 't',
        'kind': 'trigger',
        'title': 'Every hour',
        'as': 'bea',
        'every': 3600,
        'only_if': 'open > 0',
        'token': true,
        'next': {'out': 'c'},
      },
      {
        'id': 'c',
        'kind': 'condition',
        'title': 'Ok?',
        'on': 'b.result',
        'max_rounds': 3,
        'next': {'yes': 'w', 'limit': 'n'},
      },
      {
        'id': 'w',
        'kind': 'wait',
        'title': 'Customer',
        'until': 'label:ok',
        'max': 1209600,
        'next': {'out': 'n', 'timeout': 'n'},
      },
      {
        'id': 'n',
        'kind': 'notify',
        'title': 'Tell',
        'to': 'ada',
        'via': 'chat',
        'text': 'Done',
        'next': {'out': 'e'},
      },
      {'id': 'e', 'kind': 'end', 'title': 'Done'},
    ]);
    expect(_written(doc, 't'), containsAll(['every: "1h"', 'only_if: "open > 0"', 'token: true', 'next: c']));
    expect(_written(doc, 'c'), containsAllInOrder(['on: "b.result"', 'max_rounds: 3', 'next:', '  "yes": w']));
    expect(_written(doc, 'c').last, '  "$exitLimit": n');
    expect(_written(doc, 'w'), containsAllInOrder(['until: "label:ok"', 'max: "14d"', 'next:']));
    expect(_written(doc, 'n'), containsAllInOrder(['to: "ada"', 'via: "chat"', 'text: "Done"', 'next: e']));
  });

  test('a duration is written in the largest unit that holds it exactly, and read back', () {
    for (final (s, text) in [(86400, '1d'), (5400, '90m'), (61, '61s'), (0, '')]) {
      expect(durationText(s), text);
      expect(durationSeconds(text), s);
    }
    expect(durationSeconds('soon'), 0);
  });

  test('a step nobody connected is still laid out, and a link to nowhere breaks nothing', () {
    final doc = _doc([
      {
        'id': 't',
        'kind': 'trigger',
        'next': {'out': 'gone'},
      },
      {'id': 'x', 'kind': 'end'},
    ]);
    expect(doc.positions.keys, {'t', 'x'});
    expect(doc.positions['t'], isNot(doc.positions['x']));
  });

  test('a run\'s path counts how often it came back, and a finished one stands nowhere', () {
    Map<String, Object?> run(String state) => {
      'state': state,
      'step': 'c',
      'log': [
        for (final s in ['b', 'c', 'b', 'b', 'c']) {'step': s},
      ],
    };
    final path = runPath(run('waiting'));
    expect(path.count, {'b': 2, 'c': 2});
    expect(path.links, {'b>c', 'c>b'});
    expect(path.current, 'c');
    expect(runPath(run('done')).current, isNull);
    expect(runPath(null).blocks, isEmpty);
  });

  test('the example to start from is written whole, in both languages', () {
    for (final lang in ['de', 'en']) {
      final doc = exampleWorkflow(lang);
      expect(doc.mode, 'watch', reason: 'it must not start to work by itself');
      for (final l in doc.links) {
        expect(doc.blocks.keys, containsAll([l.from, l.to]));
        expect(outsOf(doc.blocks[l.from]!), contains(l.port));
      }
      expect(toSource(doc), contains('steps:\n  t:\n'));
    }
  });
}
