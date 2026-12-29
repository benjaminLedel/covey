import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'api.dart';
import 'profile.dart';

/// A pairing, in either of the two shapes the web hands out
/// (web/src/components/MobilePairing.tsx):
///
/// - `https://<instance>/pair?code=coveypair_…` — the QR code (#333)
/// - `covey://pair?instance=<instance>&code=coveypair_…` — "Open in the app"
///
/// The first is an ordinary link, so on app.covey.work the phone's own camera
/// opens the app with it; the instance is the link's own origin. The second is
/// for the desktop app and for any host the app does not claim. Either way
/// the address goes through [parseInstance] like a typed one: a link does not
/// get to lift the HTTPS rule.
class PairingCode {
  PairingCode(this.instance, this.code);

  final Uri instance;
  final String code;

  /// Returns null for anything that is not a covey pairing code — a QR code
  /// on a poster, a URL, a Wi-Fi login. Throws [FormatException] when it is
  /// one but the address inside is not acceptable.
  static PairingCode? parse(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null) return null;
    final code = uri.queryParameters['code'] ?? '';
    if (!code.startsWith('coveypair_')) return null;
    if (uri.scheme == 'covey') {
      final instance = uri.queryParameters['instance'] ?? '';
      if (uri.host != 'pair' || instance.isEmpty) return null;
      return PairingCode(parseInstance(instance), code);
    }
    if ((uri.scheme == 'https' || uri.scheme == 'http') && uri.path.endsWith('/pair')) {
      // An instance may live under a path; everything before /pair is it.
      final base = uri.path.substring(0, uri.path.length - '/pair'.length);
      return PairingCode(parseInstance('${uri.scheme}://${uri.authority}$base'), code);
    }
    return null;
  }
}

/// The name the key will carry in the web's list — `Mobile app · <this>`.
/// What the phone calls itself, and the platform, so two phones of one
/// person can be told apart when one of them is lost.
String deviceName() {
  final os = Platform.isIOS ? 'iOS' : (Platform.isAndroid ? 'Android' : Platform.operatingSystem);
  final host = Platform.localHostname;
  return host.isEmpty || host == 'localhost' ? os : '$host ($os)';
}

/// What a pairing brings: the key of the seat the code was made from, and one
/// for each further organisation of the person (#895) — none from an instance
/// older than that.
typedef Paired = ({String key, List<Profile> others});

/// Exchanges the code for API keys. The one request the app makes without
/// a badge — the code is the badge, and it works once.
Future<Paired> redeemPairing(PairingCode p, {http.Client? client, String? device, String? verifier}) async {
  final c = client ?? http.Client();
  final http.Response res;
  try {
    res = await c
        .post(
          p.instance.replace(path: '${p.instance.path}/api/v1/auth/pair'),
          headers: {'Content-Type': 'application/json', 'Accept': 'application/json'},
          body: jsonEncode({'code': p.code, 'device': device ?? deviceName(), 'all_orgs': true, 'verifier': ?verifier}),
        )
        .timeout(const Duration(seconds: 20));
  } catch (e) {
    throw ApiException(0, e.toString());
  }
  if (res.statusCode != 201) {
    throw ApiException(res.statusCode, 'HTTP ${res.statusCode}');
  }
  final body = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
  final token = body['token'] as String? ?? '';
  if (!token.startsWith('covey_')) throw ApiException(res.statusCode, 'no key in the answer');
  return (
    key: token,
    others: [
      for (final o in (body['others'] as List? ?? const []).cast<Map<String, dynamic>>())
        if ((o['token'] as String? ?? '').startsWith('covey_'))
          Profile(
            instance: p.instance.toString(),
            key: o['token'] as String,
            orgId: o['org_id'] as String? ?? '',
            label: o['org_name'] as String? ?? '',
            personal: o['personal'] as bool? ?? false,
          ),
    ],
  );
}

/// Why a sign-in with a password did not work, where the status alone does not
/// say it.
enum SignInProblem { credentials, singleSignOn, tooMany, noOrganisation, notCovey, unreachable }

class SignInException implements Exception {
  const SignInException(this.problem);

  final SignInProblem problem;

  @override
  String toString() => 'sign-in: ${problem.name}';
}

/// Signs in with e-mail and password (#912) and returns with what a scanned
/// code brings: the password opens a session, the session makes a pairing
/// code, the code is redeemed, and the session is ended again. So the app
/// keeps a key that is listed and revocable, and neither the password nor a
/// session — and it needs nothing an instance does not already have.
Future<Paired> signInWithPassword(
  Uri instance,
  String email,
  String password, {
  http.Client? client,
  String? device,
}) async {
  final c = client ?? http.Client();
  Uri url(String path) => instance.replace(path: '${instance.path}/api/v1$path');
  Future<http.Response> post(String path, {String? session, Object? body}) async {
    try {
      return await c
          .post(
            url(path),
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              if (session != null) 'Cookie': 'covey_session=$session',
            },
            body: jsonEncode(body ?? const <String, Object?>{}),
          )
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      // Without the cause: nothing of this request belongs into a log.
      throw const SignInException(SignInProblem.unreachable);
    }
  }

  try {
    final login = await post('/auth/login', body: {'email': email.trim(), 'password': password});
    final session = RegExp(r'(?:^|[,\s])covey_session=([^;,\s]+)').firstMatch(login.headers['set-cookie'] ?? '')?[1];
    if (login.statusCode != 200 || session == null) {
      throw SignInException(switch (login.statusCode) {
        401 => SignInProblem.credentials,
        409 => SignInProblem.singleSignOn,
        429 => SignInProblem.tooMany,
        _ => SignInProblem.notCovey,
      });
    }
    try {
      final made = await post('/auth/pairings', session: session);
      if (made.statusCode == 409) throw const SignInException(SignInProblem.noOrganisation);
      if (made.statusCode != 201) throw const SignInException(SignInProblem.notCovey);
      final code = (jsonDecode(utf8.decode(made.bodyBytes)) as Map<String, dynamic>)['code'] as String;
      return await redeemPairing(PairingCode(instance, code), client: c, device: device);
    } finally {
      // Best effort: a session left behind ends by itself, and must not turn
      // a sign-in that worked into one that did not.
      try {
        await post('/auth/logout', session: session);
      } on SignInException catch (_) {}
    }
  } on ApiException catch (e) {
    throw SignInException(e.status == 0 ? SignInProblem.unreachable : SignInProblem.notCovey);
  } on FormatException {
    throw const SignInException(SignInProblem.notCovey);
  } on TypeError {
    throw const SignInException(SignInProblem.notCovey);
  } finally {
    if (client == null) c.close();
  }
}

/// The agent a thread link points at — `https://<instance>/team/<id>`, the
/// address of the web's team surface, or `covey://team/<id>`. Null for any
/// other link.
String? threadLinkAgent(Uri uri) {
  final segments = uri.scheme == 'covey' ? [uri.host, ...uri.pathSegments] : uri.pathSegments;
  final i = segments.indexOf('team');
  if (i < 0 || i + 1 >= segments.length) return null;
  final id = segments[i + 1];
  return RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(id) ? id : null;
}

/// The conversation a link points at (#440) — `https://<instance>/team/c/<id>`,
/// the web's address of a conversation, or `covey://team/c/<id>`. Null for
/// any other link.
String? conversationLink(Uri uri) {
  final segments = uri.scheme == 'covey' ? [uri.host, ...uri.pathSegments] : uri.pathSegments;
  final i = segments.indexOf('team');
  if (i < 0 || i + 2 >= segments.length || segments[i + 1] != 'c') return null;
  final id = segments[i + 2];
  return RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(id) ? id : null;
}
