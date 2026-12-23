import 'package:flutter/material.dart';

import '../i18n.dart';
import 'kit.dart';

class EgressPage extends StatelessWidget {
  const EgressPage(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => AdminPage(title: context.t('nav.egress'), children: const []);
}
