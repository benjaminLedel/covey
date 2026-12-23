import 'package:flutter/material.dart';

import '../i18n.dart';
import 'kit.dart';

class MembersPage extends StatelessWidget {
  const MembersPage(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => AdminPage(title: context.t('nav.members'), children: const []);
}
