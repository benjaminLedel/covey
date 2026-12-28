import 'dart:convert';
import 'dart:typed_data';

import 'api.dart';
import 'screens/agent_tools.dart' show withAccess;

/// One place the pointer went to; [n] counts up.
typedef BrowserMove = ({int n, double x, double y, bool click});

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
      y = (j['y'] as num?)?.toDouble(),
      trail = [
        for (final m in (j['trail'] as List? ?? const []).cast<Map<String, dynamic>>())
          (
            n: (m['n'] as num).toInt(),
            x: (m['x'] as num).toDouble(),
            y: (m['y'] as num).toDouble(),
            click: m['click'] as bool? ?? false,
          ),
      ];

  final String url, title;
  final double width, height;
  final bool back, forward;
  final double? x, y;

  /// The pointer's way in the last seconds.
  final List<BrowserMove> trail;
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
      mayAct = j['may_act'] as bool? ?? false,
      opening = j['opening'] as bool? ?? false,
      mayKeep = j['may_keep'] as bool? ?? false,
      asks = j['asks'] as String? ?? '';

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

  /// Asked for while the agent slept; its sandbox is starting.
  final bool opening;

  /// The person may let the agent stay signed in on the open page (#980).
  final bool mayKeep;

  /// What the agent waits for a person at its browser for (#959).
  final String asks;
}

/// The live browser of an agent (#887).
extension BrowserApi on CoveyApi {
  /// The picture at most [width] pixels wide; left out when it is still [have].
  /// The page takes the size of [window], the place it is shown in (#954).
  Future<LiveBrowser> liveBrowser(
    String agentId, {
    int width = 800,
    String have = '',
    ({int width, int height})? window,
  }) async => LiveBrowser.fromJson(
    await get(
          '/agents/$agentId/browser?width=$width&have=${Uri.encodeQueryComponent(have)}'
          '${window == null ? '' : '&w=${window.width}&h=${window.height}'}',
        )
        as Map<String, dynamic>,
  );

  /// Brings the browser of a sleeping agent up, without a task.
  Future<void> openBrowser(String agentId) => post('/agents/$agentId/browser/open', const {});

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
  /// With [done] the step the agent asked for is done, and its task goes on
  /// (#959). With [keep] the agent stays signed in on the open page (#980); the
  /// answer is why that did not work, or null.
  Future<String?> controlBrowser(String agentId, String mode, {bool done = false, bool keep = false}) async {
    final r = await post('/agents/$agentId/browser/control', {
      'mode': mode,
      if (done) 'done': true,
      if (keep) 'keep': true,
    });
    return r is Map ? r['not_kept'] as String? : null;
  }

  /// One act of the person on the page they have taken over.
  Future<void> browserInput(String agentId, Map<String, Object?> event) =>
      post('/agents/$agentId/browser/input', event);
}
