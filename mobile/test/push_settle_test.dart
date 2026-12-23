import 'package:covey_mobile/host.dart';
import 'package:covey_mobile/push.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// What has been read elsewhere leaves the notification centre (#930): the app
// names it to the system's side, with the time the instance was asked at.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('what was read is named, with the time the instance was asked', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('covey/push'),
      (call) async {
        calls.add(call);
        return null;
      },
    );
    final asked = DateTime.fromMillisecondsSinceEpoch(1000);
    await PushNotices.instance.settle(const [], asked);
    expect(calls, isEmpty, reason: 'nothing read, nothing to take back');
    await PushNotices.instance.settle(['dora', 'conversation:7'], asked);
    if (!PushNotices.supported) return expect(calls, isEmpty);
    expect(calls.single.method, 'settle');
    expect(calls.single.arguments, {
      'read': ['dora', 'conversation:7'],
      'before': 1000,
    });
  }, skip: Host.isLinux ? 'no notifications there' : false);
}
