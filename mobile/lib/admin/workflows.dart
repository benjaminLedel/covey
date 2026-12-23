import 'package:flutter/material.dart';

import '../i18n.dart';
import 'kit.dart';

class WorkflowsPage extends StatelessWidget {
  const WorkflowsPage(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => AdminPage(title: context.t('nav.workflows'), children: const []);
}
