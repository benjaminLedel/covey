import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The person's time zone, as the server reads it (#956, #957): with the name
/// of the zone "every day at nine" stays nine o'clock when the clocks change.
/// The offset alone, which Dart knows, would not.
abstract final class PersonZone {
  static const _channel = MethodChannel('covey/push');
  static String? _name;

  static String get header => _name == null ? 'offset:${DateTime.now().timeZoneOffset.inMinutes}' : 'tz:$_name';

  /// Asks the system now and whenever the app comes back to the front: the
  /// person may have travelled.
  static void watch() {
    read();
    AppLifecycleListener(onResume: read);
  }

  static Future<void> read() async {
    try {
      final name = await _channel.invokeMethod<String>('timeZone');
      // "GMT+01:00" is no zone of the database, and not one the server knows.
      if (name != null && (name.contains('/') || name == 'UTC')) _name = name;
    } on Exception {
      // The offset stands.
    }
  }
}
