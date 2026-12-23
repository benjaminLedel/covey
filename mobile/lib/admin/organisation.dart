import 'package:flutter/material.dart';

import '../i18n.dart';
import 'kit.dart';

class OrganisationPage extends StatelessWidget {
  const OrganisationPage(this.admin, {super.key});

  final Admin admin;

  @override
  Widget build(BuildContext context) => AdminPage(title: context.t('nav.administration'), children: const []);
}
