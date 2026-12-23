import 'package:flutter/material.dart';

import '../api.dart';
import '../chrome.dart';
import '../i18n.dart';
import '../models.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';

/// What every page of the administration (#884) is given.
typedef Admin = ({CoveyApi api, Me me});

extension AdminRights on Me {
  bool get isOrgAdmin => role == 'org_admin';

  /// The seats that decide about keys, systems and rules.
  bool get isSecurity => role == 'org_admin' || role == 'security';
}

/// One page of the administration: a bar with its name, and a column that
/// stays readable on a wide window and clear of a status bar at the side.
/// The children are the sheet's own parts — [SheetCard], [SheetRows],
/// [SheetHint] —, so an administration page and an agent's sheet read alike.
class AdminPage extends StatelessWidget {
  const AdminPage({
    super.key,
    required this.title,
    required this.children,
    this.intro,
    this.actions = const [],
    this.error,
    this.loading = false,
    this.onRefresh,
    this.width = 760,
  });

  final String title;

  /// One sentence on what the page is for, under the bar.
  final String? intro;
  final List<Widget> children;
  final List<Widget> actions;
  final String? error;
  final bool loading;
  final Future<void> Function()? onRefresh;

  /// The widest the column gets; a table may ask for more.
  final double width;

  @override
  Widget build(BuildContext context) {
    final list = ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: sheetPadding(context, top: 4),
      children: [
        if (intro != null) Padding(padding: const EdgeInsets.only(bottom: 10), child: SheetHint(intro!)),
        if (error != null) SheetError(error!),
        if (loading && error == null)
          Padding(padding: const EdgeInsets.only(top: 10), child: SheetHint(context.t('common.loading'))),
        ...children,
      ],
    );
    return Scaffold(
      backgroundColor: context.colors.surface0,
      appBar: ChromeAppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [...actions, const SizedBox(width: 8)],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Align(
          alignment: AlignmentDirectional.topStart,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: width),
            child: onRefresh == null ? list : RefreshIndicator(onRefresh: onRefresh!, child: list),
          ),
        ),
      ),
    );
  }
}

/// What the pages share: read once, say a failure in the server's words, and
/// read again after a change.
mixin AdminReads<T extends StatefulWidget> on State<T> {
  String? error;

  /// The first read is under way.
  bool loading = true;

  /// A change is under way: its buttons rest.
  bool busy = false;

  Future<void> read();

  @override
  void initState() {
    super.initState();
    reload();
  }

  Future<void> reload() async {
    try {
      await read();
      if (mounted) setState(() => error = null);
    } on ApiException catch (e) {
      if (mounted) setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  /// Does [act] and reads again. True when it went through.
  Future<bool> run(Future<void> Function() act) async {
    if (busy) return false;
    setState(() {
      busy = true;
      error = null;
    });
    var ok = false;
    try {
      await act();
      await read();
      ok = true;
    } on ApiException catch (e) {
      if (mounted) setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
    return ok;
  }
}

/// Opens [page] over the administration, with the way back in its bar.
Future<R?> openAdminPage<R>(BuildContext context, Widget page) =>
    Navigator.of(context).push<R>(MaterialPageRoute(builder: (_) => page));
