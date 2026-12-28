import 'dart:convert';

import 'api.dart';

/// Something an agent noticed by itself (#986).
typedef NoticeRef = ({String id, String about});

/// What an agent looks at by itself for the person signed in.
typedef AgentNotices = ({
  bool on,
  List<String> lookAt,
  List<String> begins,
  int quietFrom,
  int quietUntil,
  int perDay,
  bool mail,
  bool calendar,
  String error,
  List<NoticeRef> muted,
  List<({String about, bool begun, DateTime? at})> lately,
});

const noticeSources = ['mail', 'calendar', 'conversation', 'work'];
const noticeKinds = ['reply', 'appointment', 'unfinished', 'other'];

List<String> _strings(Object? v) => [...?(v as List?)?.whereType<String>()];

List<NoticeRef> noticeRefs(Object? v) => [
  if (v is List)
    for (final n in v.whereType<Map<String, dynamic>>())
      (id: n['id'] as String? ?? '', about: n['about'] as String? ?? ''),
];

/// The notices on a message of a conversation, which carries them as text.
List<NoticeRef> noticesIn(Map<String, String> meta) {
  try {
    return noticeRefs(jsonDecode(meta['notices'] ?? '[]'));
  } on FormatException {
    return const [];
  }
}

AgentNotices _notices(Object? answer) {
  final j = answer as Map<String, dynamic>;
  return (
    on: j['on'] as bool? ?? false,
    lookAt: _strings(j['look_at']),
    begins: _strings(j['begins']),
    quietFrom: j['quiet_from'] as int? ?? 20,
    quietUntil: j['quiet_until'] as int? ?? 8,
    perDay: j['per_day'] as int? ?? 3,
    mail: j['mail'] as bool? ?? false,
    calendar: j['calendar'] as bool? ?? false,
    error: j['error'] as String? ?? '',
    muted: noticeRefs(j['muted']),
    lately: [
      for (final n in (j['lately'] as List? ?? const []).whereType<Map<String, dynamic>>())
        (
          about: n['about'] as String? ?? '',
          begun: n['state'] == 'begun',
          at: DateTime.tryParse(n['created_at'] as String? ?? '')?.toLocal(),
        ),
    ],
  );
}

extension NoticesApi on CoveyApi {
  Future<AgentNotices> notices(String agentId) async => _notices(await get('/agents/$agentId/notices'));

  Future<AgentNotices> putNotices(
    String agentId, {
    required bool on,
    required Iterable<String> lookAt,
    required Iterable<String> begins,
    required int quietFrom,
    required int quietUntil,
    required int perDay,
  }) async => _notices(
    await put('/agents/$agentId/notices', {
      'on': on,
      'look_at': [...lookAt],
      'begins': [...begins],
      'quiet_from': quietFrom,
      'quiet_until': quietUntil,
      'per_day': perDay,
    }),
  );

  Future<void> muteNotice(String agentId, String id) => post('/agents/$agentId/notices/$id/mute', const {});

  Future<AgentNotices> unmuteNotice(String agentId, String id) async =>
      _notices(await delete('/agents/$agentId/notices/muted/$id'));
}
