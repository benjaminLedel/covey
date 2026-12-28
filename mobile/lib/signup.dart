import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api.dart';

/// Whether an instance takes registrations (#1000), as it says itself: one
/// that is self-hosted usually does not, and then nothing is offered.
enum SignupMode { off, waitlist, open }

Future<SignupMode> signupMode(Uri instance, {http.Client? client}) async {
  final c = client ?? http.Client();
  try {
    final res = await c
        .get(_url(instance, '/public/signup-state'), headers: const {'Accept': 'application/json'})
        .timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) return SignupMode.off;
    final mode = (jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>)['mode'];
    return SignupMode.values.where((m) => m.name == mode).firstOrNull ?? SignupMode.off;
  } catch (_) {
    // No answer, or not covey's: closed is the safe reading.
    return SignupMode.off;
  } finally {
    if (client == null) c.close();
  }
}

/// Registers. Throws [ApiException] with the instance's own words; status 0
/// where nothing answered.
Future<void> signUp(
  Uri instance, {
  required String name,
  required String email,
  required String password,
  required String lang,
  String code = '',
  http.Client? client,
}) async {
  final c = client ?? http.Client();
  final http.Response res;
  try {
    res = await c
        .post(
          _url(instance, '/public/signup'),
          headers: const {'Content-Type': 'application/json', 'Accept': 'application/json'},
          body: jsonEncode({
            'code': code.trim(),
            'email': email.trim(),
            'display_name': name.trim(),
            'password': password,
            'lang': lang,
          }),
        )
        .timeout(const Duration(seconds: 40));
  } catch (_) {
    // Without the cause: nothing of this request belongs into a log.
    throw ApiException(0, '');
  } finally {
    if (client == null) c.close();
  }
  if (res.statusCode == 201) return;
  var words = '';
  try {
    words = (jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>)['error'] as String? ?? '';
  } catch (_) {}
  throw ApiException(res.statusCode, words);
}

Uri _url(Uri instance, String path) => instance.replace(path: '${instance.path}/api/v1$path');
