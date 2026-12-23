import 'package:flutter/material.dart';

import '../i18n.dart';
import 'kit.dart';

class VoicesPage extends StatelessWidget {
  const VoicesPage(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => AdminPage(title: context.t('nav.voices'), children: const []);
}
