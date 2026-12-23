import 'package:flutter/material.dart';

import '../i18n.dart';
import 'kit.dart';

class GuardrailsPage extends StatelessWidget {
  const GuardrailsPage(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => AdminPage(title: context.t('nav.guardrails'), children: const []);
}
