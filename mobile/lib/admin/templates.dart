import 'package:flutter/material.dart';

import '../i18n.dart';
import 'kit.dart';

class TemplatesPage extends StatelessWidget {
  const TemplatesPage(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => AdminPage(title: context.t('nav.templates'), children: const []);
}
