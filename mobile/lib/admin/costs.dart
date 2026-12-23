import 'package:flutter/material.dart';

import '../i18n.dart';
import 'kit.dart';

class CostsPage extends StatelessWidget {
  const CostsPage(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => AdminPage(title: context.t('nav.costs'), children: const []);
}
