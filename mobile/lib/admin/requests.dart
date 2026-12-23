import 'package:flutter/material.dart';

import '../i18n.dart';
import 'kit.dart';

class RequestsPage extends StatelessWidget {
  const RequestsPage(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => AdminPage(title: context.t('nav.requests'), children: const []);
}
