import 'dart:convert';
import 'dart:typed_data';

import 'api.dart';
import 'screens/agent_tools.dart' show withAccess;

/// The page an agent has open in its browser. Lengths are CSS pixels of the
/// visible area; [x] and [y] are where the agent last pointed.
class BrowserPage {
  BrowserPage.fromJson(Map<String, dynamic> j)
    : url = j['url'] as String? ?? '',
      title = j['title'] as String? ?? '',
      width = (j['width'] as num?)?.toDouble() ?? 0,
      height = (j['height'] as num?)?.toDouble() ?? 0,
      back = j['back'] as bool? ?? false,
      forward = j['forward'] as bool? ?? false,
      x = (j['x'] as num?)?.toDouble(),
      y = (j['y'] as num?)?.toDouble();

  final String url, title;
  final double width, height;
  final bool back, forward;
  final double? x, y;
}

/// One thing the agent did on the page: what and where, never which text.
class BrowserStep {
  BrowserStep.fromJson(Map<String, dynamic> j)
    : action = j['action'] as String? ?? '',
      target = j['target'] as String? ?? '',
      failed = j['state'] == 'failed';

  final String action, target;
  final bool failed;
}

/// What an agent's browser shows right now, and who has it.
class LiveBrowser {
  LiveBrowser.fromJson(Map<String, dynamic> j)
    : state = j['state'] as String? ?? 'none',
      page = j['page'] is Map<String, dynamic> ? BrowserPage.fromJson(j['page'] as Map<String, dynamic>) : null,
      image = j['image'] is String ? base64Decode(j['image'] as String) : null,
      rev = j['rev'] as String? ?? '',
      steps = [for (final s in j['steps'] as List? ?? const []) BrowserStep.fromJson(s as Map<String, dynamic>)],
      at = DateTime.tryParse(j['at'] as String? ?? '')?.toLocal(),
      enabled = j['enabled'] as bool? ?? false,
      mode = j['mode'] as String? ?? 'agent',
      by = j['by'] as String? ?? '',
      mine = j['mine'] as bool? ?? false,
      mayAct = j['may_act'] as bool? ?? false;

  /// open, none, busy, asleep, unsupported, withheld or unequipped.
  final String state;

  /// The page as it is now, and not the last one there was (#929).
  bool get live => state == 'open' || state == 'busy';

  /// When the picture was taken, where it is the last one.
  final DateTime? at;

  /// With unequipped: the organisation has the browser switched on.
  final bool enabled;
  final BrowserPage? page;

  /// The picture; null when it is the one the caller already has.
  final Uint8List? image;
  final String rev;
  final List<BrowserStep> steps;

  /// agent, paused or taken; [by] is the person who holds it.
  final String mode, by;
  final bool mine, mayAct;
}

/// The live browser of an agent (#887).
extension BrowserApi on CoveyApi {
  /// The picture at most [width] pixels wide; left out when it is still [have].
  Future<LiveBrowser> liveBrowser(String agentId, {int width = 800, String have = ''}) async => LiveBrowser.fromJson(
    await get('/agents/$agentId/browser?width=$width&have=${Uri.encodeQueryComponent(have)}') as Map<String, dynamic>,
  );

  /// Gives an agent a browser: switched on for the organisation where it is
  /// not yet, and the agent's line in ACCESS.md.
  Future<void> giveBrowser(String agentId, {required bool enabled}) async {
    if (!enabled) await patch('/targets/browser', {'enabled': true});
    final config = await agentConfig(agentId);
    await saveAgentConfig(agentId, {
      ...config.files,
      'ACCESS.md': withAccess(config.file('ACCESS.md'), 'browser', const []),
    });
  }

  /// Hands the browser to the agent, pauses it, or takes it over.
  Future<void> controlBrowser(String agentId, String mode) => post('/agents/$agentId/browser/control', {'mode': mode});

  /// One act of the person on the page they have taken over.
  Future<void> browserInput(String agentId, Map<String, Object?> event) =>
      post('/agents/$agentId/browser/input', event);
}
