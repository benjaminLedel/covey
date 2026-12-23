import 'package:flutter/material.dart';

import '../i18n.dart';
import 'kit.dart';

class AuditPage extends StatelessWidget {
  const AuditPage(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => AdminPage(title: context.t('nav.audit'), children: const []);
}
