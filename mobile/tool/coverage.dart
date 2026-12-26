// What the tests reach, per file, the most unreached lines first (#963):
//
//   flutter test --coverage && dart tool/coverage.dart [part of a path]
//
// A file no test loads is missing from lcov.info, so it is looked for under
// lib/ and listed by itself. With a part of a path, the unreached lines of
// the files that match are named. Nothing under lib/ is generated; the
// catalogues are assets and not counted.
import 'dart:io';

void main(List<String> args) {
  final report = File('coverage/lcov.info');
  if (!report.existsSync()) {
    stderr.writeln('coverage/lcov.info is missing: run flutter test --coverage first');
    exit(1);
  }
  final files = <String, ({int found, List<int> missed})>{};
  var path = '';
  var found = 0;
  var missed = <int>[];
  for (final line in report.readAsLinesSync()) {
    if (line.startsWith('SF:')) {
      (path, found, missed) = (line.substring(3), 0, []);
    } else if (line.startsWith('DA:')) {
      final [at, hits, ...] = line.substring(3).split(',');
      found++;
      if (hits == '0') missed.add(int.parse(at));
    } else if (line == 'end_of_record') {
      files[path] = (found: found, missed: missed);
    }
  }

  String percent(int missed, int found) =>
      found == 0 ? '-' : '${(100 * (found - missed) / found).toStringAsFixed(1)} %';

  if (args.isNotEmpty) {
    for (final MapEntry(:key, :value) in files.entries.where((e) => e.key.contains(args.first))) {
      stdout.writeln('$key  ${percent(value.missed.length, value.found)}\n  ${_ranges(value.missed).join(' ')}');
    }
    return;
  }

  final sorted = files.entries.toList()..sort((a, b) => b.value.missed.length.compareTo(a.value.missed.length));
  for (final MapEntry(:key, :value) in sorted) {
    stdout.writeln(
      '${'${value.missed.length}'.padLeft(5)} of ${'${value.found}'.padLeft(4)} unreached  '
      '${percent(value.missed.length, value.found).padLeft(7)}  $key',
    );
  }
  final never = [
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
      if (f.path.endsWith('.dart') && !files.containsKey(f.path)) f.path,
  ]..sort();
  stdout.writeln('\nnever loaded (${never.length}):');
  for (final f in never) {
    stdout.writeln('  $f  (${File(f).readAsLinesSync().length} lines)');
  }
  final all = files.values.fold(0, (n, f) => n + f.found);
  final gone = files.values.fold(0, (n, f) => n + f.missed.length);
  stdout.writeln('\n${all - gone} of $all lines reached, ${percent(gone, all)}, in ${files.length} files');
}

/// 3, 4, 5, 9 as 3-5 and 9.
List<String> _ranges(List<int> lines) {
  final out = <String>[];
  for (var i = 0; i < lines.length; i++) {
    final from = lines[i];
    while (i + 1 < lines.length && lines[i + 1] == lines[i] + 1) {
      i++;
    }
    out.add(from == lines[i] ? '$from' : '$from-${lines[i]}');
  }
  return out;
}
