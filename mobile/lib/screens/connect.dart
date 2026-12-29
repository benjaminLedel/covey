import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../admin/targets_bits.dart' show openBrowser;
import '../api.dart';
import '../flock.dart';
import '../i18n.dart';
import '../icons.dart';
import '../pairing.dart';
import '../profile.dart';
import '../provider_signin.dart';
import '../theme.dart';
import 'scan.dart';
import 'sign_up.dart';
import '../signup.dart';
import '../host.dart';

/// The first screen: signing in (#912).
///
/// E-mail and password, for app.covey.work, where most people's covey is
/// (#331), or for an address of one's own. The app keeps neither: it signs in,
/// takes the key a scanned code would have brought, and signs out again
/// ([signInWithPassword]). Beside it stand the QR code the web shows under
/// Profile & Settings (#330), and an API key for whoever has one at hand.
class ConnectScreen extends StatefulWidget {
  // Not const: without an explicit [desktop] the platform is asked.
  ConnectScreen({
    super.key,
    required this.onConnected,
    this.onOthers,
    this.makeApi = CoveyApi.new,
    this.scan,
    this.redeem = redeemPairing,
    this.signIn = signInWithPassword,
    this.askOffer = instanceOffer,
    this.signInWith = ProviderSignIn.start,
    bool? desktop,
  }) : desktop = desktop ?? isDesktop;

  /// Whether this is the desktop app; the platform decides, a test may say.
  final bool desktop;

  final Future<void> Function(Uri instance, String key) onConnected;

  /// Told before [onConnected] of the person's further organisations a
  /// pairing brought along (#895).
  final Future<void> Function(List<Profile> others)? onOthers;

  /// Swapped in tests, so the screen can be driven without a network or a
  /// camera.
  final CoveyApi Function(Uri base, String key) makeApi;
  final Future<PairingCode?> Function(BuildContext context)? scan;
  final Future<Paired> Function(PairingCode code) redeem;
  final Future<Paired> Function(Uri instance, String email, String password) signIn;

  /// Whether the instance takes registrations (#1000), and which providers it
  /// signs people in with (#1019).
  final Future<Offer> Function(Uri instance) askOffer;
  final Future<Paired?> Function(Uri instance, String provider, {String lang}) signInWith;

  static const defaultInstance = 'app.covey.work';

  /// A desktop has no camera worth pointing at its own screen (#334): it pairs
  /// through "Open in the app" on the web's pairing card instead.
  static bool get isDesktop => Host.isMacOS || Host.isWindows || Host.isLinux;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  final _address = TextEditingController(text: ConnectScreen.defaultInstance);
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _key = TextEditingController();
  String? _error;
  // Which way in the error belongs to: it stands at the button that caused it,
  // or a person at the bottom of the form never sees it.
  bool _errorFromForm = false;
  bool _busy = false;
  // The address stands open once somebody has asked for it.
  bool _ownAddress = false;
  // An API key instead of a password.
  bool _withKey = false;
  // Where the browser helps on: single sign-on, or an account without an
  // organisation.
  Uri? _browser;
  // What the instance in the address field offers, and which one that was;
  // nothing is offered before it has answered.
  Uri? _asked;
  Offer _offer = nothingOffered;
  // A sign-in goes on in the browser, and this screen waits for it.
  bool _waiting = false;
  Timer? _ask;

  @override
  void initState() {
    super.initState();
    _address.addListener(_addressChanged);
    unawaited(_askOffer());
  }

  void _addressChanged() {
    if (_asked != null) setState(() => _asked = null);
    _ask?.cancel();
    _ask = Timer(const Duration(milliseconds: 700), _askOffer);
  }

  Future<void> _askOffer() async {
    final typed = _address.text;
    final Uri base;
    try {
      base = parseInstance(typed);
    } on FormatException {
      return;
    }
    final offer = await widget.askOffer(base);
    if (!mounted || _address.text != typed) return;
    setState(() {
      _offer = offer;
      _asked = base;
    });
  }

  Future<void> _signUp(Uri instance) async {
    final email = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => SignUpScreen(instance: instance, mode: _offer.mode),
      ),
    );
    if (email != null && mounted) setState(() => _email.text = email);
  }

  @override
  void dispose() {
    if (_waiting) ProviderSignIn.cancel();
    _ask?.cancel();
    _address.dispose();
    _email.dispose();
    _password.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<PairingCode?> _openScanner(BuildContext context) =>
      Navigator.of(context).push<PairingCode>(MaterialPageRoute(builder: (_) => const ScanScreen()));

  Future<void> _pair() async {
    final t = Strings.of(context).t;
    final code = await (widget.scan ?? _openScanner)(context);
    if (code == null || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _browser = null;
    });
    String? error;
    Paired? paired;
    try {
      paired = await widget.redeem(code);
    } on ApiException catch (e) {
      error = e.status == 401 ? t('mobile.koppelnFehler') : (e.status == 0 ? t('mobile.nichtErreichbar') : e.message);
    }
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _busy = false;
        _error = error;
        _errorFromForm = false;
      });
      return;
    }
    await widget.onOthers?.call(paired!.others);
    await widget.onConnected(code.instance, paired!.key);
  }

  /// The address in the field, or null after saying what is wrong with it.
  Uri? _instance() {
    try {
      return parseInstance(_address.text);
    } on FormatException {
      setState(() {
        _error = Strings.of(context).t('mobile.nurHttps');
        _errorFromForm = true;
        _ownAddress = true;
      });
      return null;
    }
  }

  Future<void> _signIn() async {
    final t = Strings.of(context).t;
    final base = _instance();
    if (base == null || _email.text.trim().isEmpty || _password.text.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
      _browser = null;
    });
    final Paired paired;
    try {
      paired = await widget.signIn(base, _email.text, _password.text);
    } on SignInException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _errorFromForm = true;
        _error = switch (e.problem) {
          SignInProblem.credentials => t('login.error'),
          // On to the browser, where the company's sign-in is; its pairing
          // card brings the person back here.
          SignInProblem.singleSignOn => '${t('login.ssoRequired')} ${t('mobile.desktopHinweis')}',
          SignInProblem.tooMany => t('mobile.zuVieleVersuche'),
          SignInProblem.noOrganisation => t('mobile.ohneOrganisation'),
          SignInProblem.notCovey => t('mobile.keinCovey'),
          SignInProblem.unreachable => t('mobile.nichtErreichbar'),
        };
        if (e.problem == SignInProblem.singleSignOn || e.problem == SignInProblem.noOrganisation) _browser = base;
      });
      return;
    }
    if (!mounted) return;
    TextInput.finishAutofillContext();
    _password.clear();
    await widget.onOthers?.call(paired.others);
    await widget.onConnected(base, paired.key);
  }

  Future<void> _signInWith(Uri base, String provider) async {
    final t = Strings.of(context).t;
    setState(() {
      _busy = true;
      _waiting = !ProviderSignIn.inWindow;
      _error = null;
      _browser = null;
    });
    String? error;
    Paired? paired;
    try {
      paired = await widget.signInWith(base, provider, lang: Strings.of(context).language);
    } on ProviderSignInException catch (e) {
      final key = 'login.ssoError.${e.code}';
      error = t(key);
      if (error == key) error = t('login.ssoError.signin_failed');
    } on ApiException catch (e) {
      error = t(e.status == 0 ? 'mobile.nichtErreichbar' : 'login.ssoError.signin_failed');
    }
    if (!mounted) return;
    if (paired == null) {
      setState(() {
        _busy = _waiting = false;
        _error = error;
        _errorFromForm = false;
      });
      return;
    }
    _waiting = false;
    await widget.onOthers?.call(paired.others);
    await widget.onConnected(base, paired.key);
  }

  Future<void> _connect() async {
    final t = Strings.of(context).t;
    final base = _instance();
    if (base == null) return;
    final key = _key.text.trim();
    setState(() {
      _busy = true;
      _error = null;
    });
    final api = widget.makeApi(base, key);
    String? error;
    if (!await api.reachable()) {
      error = t('mobile.nichtErreichbar');
    } else {
      try {
        await api.me();
        await api.version();
      } on ApiException catch (e) {
        error = e.status == 401 || e.status == 403 ? t('mobile.schluesselAbgelehnt') : t('mobile.keinCovey');
      } on FormatException {
        error = t('mobile.keinCovey');
      }
    }
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _busy = false;
        _error = error;
        _errorFromForm = true;
      });
      return;
    }
    await widget.onConnected(base, key);
  }

  void _switchTo({required bool key}) => setState(() {
    _withKey = key;
    _error = null;
    _browser = null;
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final error = _error == null
        ? null
        : Semantics(
            liveRegion: true,
            child: Text(_error!, style: context.type.bodyMedium?.copyWith(color: c.textDanger)),
          );
    final go = _withKey ? _connect : _signIn;
    // On a low screen, a phone on its side, the birds would push the fields
    // under the edge.
    final low = MediaQuery.sizeOf(context).height < 560;
    return Scaffold(
      body: SafeArea(
        child: Stack(
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 40, 24, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!low) const Center(child: GreetingFlock()),
                      const SizedBox(height: 14),
                      Text(context.t('login.welcome'), textAlign: TextAlign.center, style: context.type.headlineMedium),
                      const SizedBox(height: 8),
                      Text(
                        context.t('login.lead'),
                        textAlign: TextAlign.center,
                        style: context.type.bodyLarge?.copyWith(color: c.textMuted),
                      ),
                      const SizedBox(height: 24),
                      if (_ownAddress || _withKey) ...[
                        TextField(
                          key: const ValueKey('signin-address'),
                          controller: _address,
                          keyboardType: TextInputType.url,
                          autocorrect: false,
                          textInputAction: TextInputAction.next,
                          decoration: InputDecoration(labelText: context.t('mobile.adresse')),
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (_withKey) ...[
                        TextField(
                          key: const ValueKey('signin-key'),
                          controller: _key,
                          obscureText: true,
                          autocorrect: false,
                          enableSuggestions: false,
                          decoration: InputDecoration(labelText: context.t('mobile.schluessel'), hintText: 'covey_…'),
                          onSubmitted: (_) => _busy ? null : _connect(),
                        ),
                        const SizedBox(height: 8),
                        Text(context.t('mobile.schluesselHinweis'), style: context.type.bodySmall),
                      ] else
                        AutofillGroup(
                          child: Column(
                            children: [
                              TextField(
                                key: const ValueKey('signin-email'),
                                controller: _email,
                                keyboardType: TextInputType.emailAddress,
                                autocorrect: false,
                                enableSuggestions: false,
                                autofillHints: const [AutofillHints.username, AutofillHints.email],
                                textInputAction: TextInputAction.next,
                                decoration: InputDecoration(labelText: context.t('login.email')),
                              ),
                              const SizedBox(height: 12),
                              TextField(
                                key: const ValueKey('signin-password'),
                                controller: _password,
                                obscureText: true,
                                autocorrect: false,
                                enableSuggestions: false,
                                autofillHints: const [AutofillHints.password],
                                textInputAction: TextInputAction.go,
                                decoration: InputDecoration(labelText: context.t('login.password')),
                                onSubmitted: (_) => _busy ? null : _signIn(),
                              ),
                            ],
                          ),
                        ),
                      if (error != null && _errorFromForm) ...[const SizedBox(height: 12), error],
                      if (_browser case final base?) ...[
                        const SizedBox(height: 8),
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: TextButton(
                            onPressed: () => openBrowser(base),
                            child: Text(context.t('mobile.targetsOpenBrowser')),
                          ),
                        ),
                      ],
                      const SizedBox(height: 18),
                      FilledButton(
                        onPressed: _busy ? null : go,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(52),
                          shape: const StadiumBorder(),
                        ),
                        child: Text(
                          _busy
                              ? context.t('login.submitting')
                              : context.t(_withKey ? 'mobile.verbinden' : 'login.submit'),
                        ),
                      ),
                      if (_asked case final base? when !_withKey)
                        for (final p in _offer.providers) ...[
                          const SizedBox(height: 10),
                          OutlinedButton.icon(
                            key: ValueKey('signin-with-$p'),
                            onPressed: _busy ? null : () => _signInWith(base, p),
                            icon: ProviderMark(p),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size.fromHeight(52),
                              shape: const StadiumBorder(),
                            ),
                            label: Text(context.t('signin.with', args: {'provider': signInProviders[p]!})),
                          ),
                        ],
                      if (_waiting) ...[
                        const SizedBox(height: 12),
                        Semantics(
                          liveRegion: true,
                          child: Text(context.t('signin.browser'), textAlign: TextAlign.center),
                        ),
                        TextButton(
                          key: const ValueKey('signin-cancel'),
                          onPressed: ProviderSignIn.cancel,
                          child: Text(context.t('modal.cancel')),
                        ),
                      ],
                      if (!widget.desktop) ...[
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          onPressed: _busy ? null : _pair,
                          icon: Icon(AppIcons.scan.of(context)),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size.fromHeight(52),
                            shape: const StadiumBorder(),
                          ),
                          label: Text(context.t('mobile.scannen')),
                        ),
                      ],
                      if (error != null && !_errorFromForm) ...[const SizedBox(height: 12), error],
                      const SizedBox(height: 10),
                      if (_asked case final base? when !_withKey && _offer.mode != SignupMode.off)
                        TextButton(
                          key: const ValueKey('signin-signup'),
                          onPressed: _busy ? null : () => _signUp(base),
                          child: Text('${context.t('public.signup.noAccount')} ${context.t('public.signup.title')}'),
                        ),
                      if (!_withKey) ...[
                        TextButton(
                          onPressed: () async {
                            final base = _instance();
                            if (base != null) await openBrowser(base.replace(path: '${base.path}/reset'));
                          },
                          child: Text(context.t('public.reset.forgot')),
                        ),
                        if (!_ownAddress)
                          TextButton(
                            onPressed: () => setState(() => _ownAddress = true),
                            child: Text(context.t('mobile.eigeneAdresse')),
                          ),
                      ],
                      TextButton(
                        onPressed: _busy ? null : () => _switchTo(key: !_withKey),
                        child: Text(context.t(_withKey ? 'mobile.mitPasswort' : 'mobile.mitSchluessel')),
                      ),
                      if (widget.desktop) ...[
                        const SizedBox(height: 12),
                        Text(
                          context.t('mobile.desktopHinweis'),
                          textAlign: TextAlign.center,
                          style: context.type.bodySmall?.copyWith(color: c.textMuted),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            // Opened over the app to add an organisation: a way back.
            if (Navigator.canPop(context))
              PositionedDirectional(top: widget.desktop ? 36 : 4, start: 8, child: const BackButton()),
          ],
        ),
      ),
    );
  }
}
