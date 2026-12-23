import 'package:flutter/material.dart';

import '../i18n.dart';
import 'kit.dart';

class SecretsPage extends StatelessWidget {
  const SecretsPage(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => AdminPage(title: context.t('nav.secrets'), children: const []);
}
