import 'package:flutter/material.dart';

import '../i18n.dart';
import 'kit.dart';

class SkillsPage extends StatelessWidget {
  const SkillsPage(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => AdminPage(title: context.t('nav.skills'), children: const []);
}
