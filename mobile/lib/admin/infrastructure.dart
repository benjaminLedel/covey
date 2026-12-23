import 'package:flutter/material.dart';

import '../i18n.dart';
import 'kit.dart';

class InfrastructurePage extends StatelessWidget {
  const InfrastructurePage(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => AdminPage(title: context.t('nav.infrastructure'), children: const []);
}
