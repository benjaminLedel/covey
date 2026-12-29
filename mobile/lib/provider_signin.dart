import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'admin/targets_bits.dart' show openBrowser;
import 'host.dart';
import 'pairing.dart';

/// The public providers the app knows, and what they are called.
const signInProviders = {'apple': 'Apple', 'google': 'Google'};

/// Why the instance did not sign somebody in, in its own word: a key under
/// `login.ssoError`.
class ProviderSignInException implements Exception {
  const ProviderSignInException(this.code);

  final String code;

  @override
  String toString() => 'sign-in: $code';
}

/// Signing in with Apple or Google (#1019). The instance does the signing in,
/// on pages of its own and the provider's; what comes back is a pairing code,
/// redeemed like a scanned one, so the app keeps a key and nothing else.
///
/// The code travels in a link, which another program on the device may catch.
/// It is therefore bound to a secret that never leaves the app before the code
/// is redeemed: the instance gets its SHA-256 at the start, as in PKCE.
///
/// The iPhone and the Mac show a window of the system for it
/// (mobile/darwin/SignInWindow.swift). Elsewhere it is the browser, and the
/// answer arrives as a link ([answer]).
abstract final class ProviderSignIn {
  static const _channel = MethodChannel('covey/signin');

  static bool get inWindow => Host.isIOS || Host.isMacOS;

  static ({Uri instance, Completer<String?> code})? _waiting;

  /// Null: the person changed their mind. Throws [ProviderSignInException],
  /// and ApiException where redeeming the code fails.
  static Future<Paired?> start(
    Uri instance,
    String provider, {
    String lang = 'en',
    http.Client? client,
    Future<void> Function(Uri)? browser,
  }) async {
    final random = Random.secure();
    String text(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
    final verifier = text([for (var i = 0; i < 32; i++) random.nextInt(256)]);
    final url = instance.replace(
      path: '${instance.path}/api/signin/$provider/start',
      queryParameters: {
        'app': text(sha256.convert(ascii.encode(verifier)).bytes),
        'lang': lang,
        if (inWindow) 'window': '1',
      },
    );
    final code = inWindow ? await _window(url) : await _browser(instance, url, browser ?? openBrowser);
    if (code == null) return null;
    return redeemPairing(PairingCode(instance, code), client: client, verifier: verifier);
  }

  static Future<String?> _window(Uri url) async {
    final String? back;
    try {
      back = await _channel.invokeMethod<String>('open', url.toString());
    } on PlatformException {
      throw const ProviderSignInException('signin_failed');
    } on MissingPluginException {
      throw const ProviderSignInException('signin_failed');
    }
    if (back == null) return null;
    final said = Uri.parse(back).queryParameters;
    if (said['error'] == 'cancelled') return null;
    final code = said['code'] ?? '';
    if (!code.startsWith('coveypair_')) throw ProviderSignInException(said['error'] ?? 'signin_failed');
    return code;
  }

  static Future<String?> _browser(Uri instance, Uri url, Future<void> Function(Uri) open) async {
    cancel();
    final code = Completer<String?>();
    final mine = _waiting = (instance: instance, code: code);
    try {
      await open(url);
      // As long as the instance lets a sign-in take.
      return await code.future.timeout(const Duration(minutes: 10), onTimeout: () => null);
    } finally {
      if (_waiting == mine) _waiting = null;
    }
  }

  /// Hands over the link the browser came back with. False: nobody waits for
  /// one of this instance.
  static bool answer(PairingCode pairing) {
    final w = _waiting;
    if (w == null || w.code.isCompleted || w.instance.authority != pairing.instance.authority) return false;
    w.code.complete(pairing.code);
    return true;
  }

  static void cancel() {
    final w = _waiting;
    if (w != null && !w.code.isCompleted) w.code.complete(null);
  }
}

/// The provider's own mark: Apple's in the colour of the text, Google's in its
/// four, as both ask for on a button of this kind.
class ProviderMark extends StatelessWidget {
  const ProviderMark(this.provider, {super.key});

  final String provider;

  @override
  Widget build(BuildContext context) => provider == 'apple'
      ? const Icon(Icons.apple, size: 22)
      : const CustomPaint(size: Size.square(18), painter: _GoogleMark());
}

class _GoogleMark extends CustomPainter {
  const _GoogleMark();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width * 0.2;
    final ring = Rect.fromCircle(center: size.center(Offset.zero), radius: (size.width - w) / 2);
    void arc(Color color, double from, double to) => canvas.drawArc(
      ring,
      from * pi / 180,
      (to - from) * pi / 180,
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = w,
    );
    arc(const Color(0xFFEA4335), 200, 318);
    arc(const Color(0xFFFBBC05), 152, 200);
    arc(const Color(0xFF34A853), 48, 152);
    arc(const Color(0xFF4285F4), 0, 48);
    canvas.drawRect(
      Rect.fromLTWH(size.width / 2, (size.height - w) / 2, size.width / 2, w),
      Paint()..color = const Color(0xFF4285F4),
    );
  }

  @override
  bool shouldRepaint(_GoogleMark old) => false;
}
