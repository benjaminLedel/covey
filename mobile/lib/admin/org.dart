import 'package:flutter/material.dart';

import '../i18n.dart';
import 'kit.dart';

class OrgPage extends StatelessWidget {
  const OrgPage(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => AdminPage(title: context.t('nav.org'), children: const []);
}
