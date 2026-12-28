import 'package:flutter/material.dart';

import '../api.dart';
import '../i18n.dart';
import '../signup.dart';
import '../theme.dart';

/// Registering at an instance that takes registrations (#1000). It ends with
/// the mail: the link in it confirms the address, and then one signs in.
/// Returns the address, for the sign-in form.
class SignUpScreen extends StatefulWidget {
  const SignUpScreen({super.key, required this.instance, required this.mode, this.send = signUp});

  final Uri instance;
  final SignupMode mode;

  /// Swapped in tests.
  final Future<void> Function(
    Uri instance, {
    required String name,
    required String email,
    required String password,
    required String lang,
    String code,
  })
  send;

  @override
  State<SignUpScreen> createState() => _SignUpScreenState();
}

class _SignUpScreenState extends State<SignUpScreen> {
  static const _least = 8;

  final _code = TextEditingController();
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  bool _done = false;
  String? _error;

  @override
  void dispose() {
    for (final f in [_code, _name, _email, _password]) {
      f.dispose();
    }
    super.dispose();
  }

  bool get _coded => widget.mode == SignupMode.waitlist;

  bool get _ready =>
      _name.text.trim().isNotEmpty &&
      _email.text.contains('@') &&
      _password.text.length >= _least &&
      (!_coded || _code.text.trim().isNotEmpty);

  Future<void> _send() async {
    if (_busy || !_ready) return;
    final strings = Strings.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    try {
      await widget.send(
        widget.instance,
        name: _name.text,
        email: _email.text,
        password: _password.text,
        lang: strings.language,
        code: _code.text,
      );
    } on ApiException catch (e) {
      error = e.status == 0
          ? strings.t('mobile.nichtErreichbar')
          : e.message.isEmpty
          ? strings.t('public.signup.error')
          : e.message;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
      _done = error == null;
      if (_done) _password.clear();
    });
  }

  Widget _field(
    String key,
    TextEditingController text,
    String label, {
    List<String> hints = const [],
    TextInputType? type,
    bool secret = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextField(
      key: ValueKey('signup-$key'),
      controller: text,
      keyboardType: type,
      obscureText: secret,
      autocorrect: false,
      enableSuggestions: !secret,
      autofillHints: hints,
      textInputAction: secret ? TextInputAction.go : TextInputAction.next,
      decoration: InputDecoration(labelText: context.t(label)),
      onChanged: (_) => setState(() {}),
      onSubmitted: secret ? (_) => _send() : null,
    ),
  );

  Widget _button(String label, VoidCallback? onPressed) => FilledButton(
    onPressed: onPressed,
    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52), shape: const StadiumBorder()),
    child: Text(label),
  );

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: _done
                    ? [
                        Text(context.t('public.signup.done.title'), style: context.type.headlineMedium),
                        const SizedBox(height: 8),
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            context.t('public.signup.done.text', args: {'email': _email.text.trim()}),
                            style: context.type.bodyLarge,
                          ),
                        ),
                        const SizedBox(height: 24),
                        _button(context.t('public.signup.signIn'), () => Navigator.of(context).pop(_email.text.trim())),
                      ]
                    : [
                        Text(context.t('public.signup.title'), style: context.type.headlineMedium),
                        const SizedBox(height: 4),
                        // Where the account comes into being.
                        Text(widget.instance.host, style: context.type.bodyMedium?.copyWith(color: c.textMuted)),
                        const SizedBox(height: 20),
                        if (_coded) _field('code', _code, 'public.signup.code'),
                        AutofillGroup(
                          child: Column(
                            children: [
                              _field('name', _name, 'public.signup.name', hints: const [AutofillHints.name]),
                              _field(
                                'email',
                                _email,
                                'public.signup.email',
                                hints: const [AutofillHints.username, AutofillHints.email],
                                type: TextInputType.emailAddress,
                              ),
                              _field(
                                'password',
                                _password,
                                'public.signup.password',
                                hints: const [AutofillHints.newPassword],
                                secret: true,
                              ),
                            ],
                          ),
                        ),
                        Text(
                          context.t('public.signup.passwordHint', args: {'min': _least}),
                          style: context.type.bodySmall?.copyWith(color: c.textMuted),
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 12),
                          Semantics(
                            liveRegion: true,
                            child: Text(_error!, style: context.type.bodyMedium?.copyWith(color: c.textDanger)),
                          ),
                        ],
                        const SizedBox(height: 18),
                        _button(
                          context.t(_busy ? 'public.signup.submitting' : 'public.signup.submit'),
                          _busy || !_ready ? null : _send,
                        ),
                      ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
