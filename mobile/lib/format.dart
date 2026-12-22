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
