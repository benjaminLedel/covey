import 'package:intl/intl.dart';

/// A span of time in the largest two units that still say something, as the
/// web writes it (web/src/format.ts): `40 s`, `12 min`, `3 h 20 min`, `2 d`.
String fmtDelta(Duration d) {
  final s = d.inSeconds < 0 ? 0 : d.inSeconds;
  if (s < 60) return '$s s';
  final m = (s / 60).round();
  if (m < 60) return '$m min';
  final h = m ~/ 60;
  if (h < 24) return m % 60 != 0 ? '$h h ${m % 60} min' : '$h h';
  final days = h ~/ 24;
  return h % 24 != 0 ? '$days d ${h % 24} h' : '$days d';
}

/// An amount in USD with as many decimals as it still carries: a single run
/// often costs fractions of a cent, and two digits would read 0.00 everywhere.
String fmtUsd(double v, String language) {
  final digits = v >= 1000
      ? 0
      : v >= 1
      ? 2
      : 4;
  return '${NumberFormat.decimalPatternDigits(locale: language, decimalDigits: digits).format(v)} \$';
}

/// A size to the coarsest unit that still describes it, as the web writes it:
/// `812 B`, `14 kB`, `3.1 MB`.
String fmtBytes(int n) {
  if (n < 1024) return '$n B';
  const units = ['kB', 'MB', 'GB', 'TB'];
  var v = n / 1024;
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v < 10 ? 1 : 0)} ${units[i]}';
}
