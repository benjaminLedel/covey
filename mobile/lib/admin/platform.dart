import 'package:flutter/material.dart';

import '../i18n.dart';
import 'kit.dart';

class PlatformPage extends StatelessWidget {
  const PlatformPage(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => AdminPage(title: context.t('nav.platform'), children: const []);
}
