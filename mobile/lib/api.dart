import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'diagnostics.dart';

import 'models.dart';
import 'zone.dart';

/// An answer of the instance that was not a success. [status] is 0 when no
/// answer arrived at all.
class ApiException implements Exception {
  ApiException(this.status, this.message);

  final int status;
  final String message;

  @override
  String toString() => message;
}

/// Loopback, the private IPv4 ranges and mDNS names: the machines a
/// developer's phone can reach on the desk.
bool isLocalHost(String host) {
  if (host == 'localhost' || host.endsWith('.local')) return true;
  final p = host.split('.').map(int.tryParse).toList();
  if (p.length != 4 || p.contains(null)) return false;
  final (a, b) = (p[0]!, p[1]!);
  return a == 127 || a == 10 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168);
}

/// Checks and normalises the address a person typed. HTTPS only (spec/27);
/// the one exception is a developer build (debug or profile — a profile
/// build is what starts on a phone without a debugger attached) talking to
/// the developer's own machine
/// — loopback, or a private network address, which is how a phone reaches
/// `make run` on the Mac beside it (#345). Release builds never accept http.
Uri parseInstance(String input) {
  var s = input.trim();
  if (!s.contains('://')) s = 'https://$s';
  final uri = Uri.tryParse(s);
  if (uri == null || uri.host.isEmpty) throw const FormatException('address');
  if (uri.scheme != 'https' && !(!kReleaseMode && uri.scheme == 'http' && isLocalHost(uri.host))) {
    throw const FormatException('https');
  }
  // Built anew rather than with Uri.replace: there a null query means "keep
  // it", and a pasted address with ?… or #… would carry that into every call.
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: uri.path.replaceAll(RegExp(r'/+$'), ''),
  );
}

/// The instance, spoken to with an API key as the bearer.
///
/// The key is the interim spec/27 names — not the design. The device badge
/// (decision 1) replaces it, and nothing outside this class may know which of
/// the two it is.
class CoveyApi {
  CoveyApi(this.base, this._key, {http.Client? client}) : _http = client ?? http.Client();

  final Uri base;
  final String _key;
  final http.Client _http;

  /// A name for this connection that does not give the key away (#418):
  /// the app keeps what it has seen per connection, outside the keychain.
  String get fingerprint => sha256.convert(utf8.encode('$base|$_key')).toString().substring(0, 16);

  /// For the helper that keeps folders in step (#885), which acts with this
  /// connection's rights. Handed over its standard input, never logged.
  String get key => _key;

  static const _timeout = Duration(seconds: 20);

  /// The API address for [path], which may carry a query. The query has to
  /// be split off: handed to Uri.replace as part of the path, its `?` is
  /// encoded as `%3F` and the instance answers 404.
  Uri _url(String path) {
    final rel = Uri.parse(path);
    return base.replace(
      path: '${base.path}/api/v1${rel.path}',
      queryParameters: rel.hasQuery ? rel.queryParameters : null,
    );
  }

  Map<String, String> get _headers => {
    'Authorization': 'Bearer $_key',
    'Accept': 'application/json',
    // For what the person asks for at a time (#956).
    'X-Covey-Zone': PersonZone.header,
  };

  /// Opens the instance's event stream (#419): server-sent events for this
  /// key's organisation, held open by the server. No timeout — it is meant
  /// to stay; the caller closes it by cancelling the subscription.
  ///
  /// [types] narrows the stream to those event types (#535); none means all.
  /// A run publishes one `recording` event per step, and a client that does
  /// not read them should not have its buffer at the instance filled by them.
  /// The instance's event stream (#419), of [types] alone, with a keepalive
  /// every [keepalive] (#447) — an instance that does not know the parameter
  /// keeps its own twenty seconds.
  Future<http.StreamedResponse> events({Iterable<String> types = const [], Duration? keepalive}) => _http.send(
    http.Request(
      'GET',
      _url(
        Uri(
          path: '/events',
          queryParameters: {
            if (types.isNotEmpty) 'types': types.join(','),
            if (keepalive != null) 'keepalive': '${keepalive.inSeconds}',
          },
        ).toString(),
      ),
    )..headers.addAll({'Authorization': 'Bearer $_key', 'Accept': 'text/event-stream', 'Cache-Control': 'no-cache'}),
  );

  /// An upload of a message's files (#586) may carry 10 MiB from a phone on
  /// a slow network; twenty seconds would cut it off half way.
  static const _uploadTimeout = Duration(minutes: 3);

  Future<dynamic> _send(Future<http.Response> Function() call, {Duration timeout = _timeout}) async {
    final http.Response res;
    final watch = Stopwatch()..start();
    try {
      res = await call().timeout(timeout);
    } catch (e) {
      diag('api', 'failed after ${watch.elapsedMilliseconds} ms: $e');
      throw ApiException(0, e.toString());
    }
    // Method, path and status — not the query, which can carry a search.
    diag('api', '${res.request?.method} ${res.request?.url.path} ${res.statusCode} ${watch.elapsedMilliseconds} ms');
    // Not every answer is JSON: a route the instance does not know, or a
    // proxy in front of it, answers in plain text. That is an HTTP error with
    // a sentence, not a parse error.
    final text = utf8.decode(res.bodyBytes, allowMalformed: true);
    Object? body;
    try {
      body = text.isEmpty ? null : jsonDecode(text);
    } on FormatException {
      if (res.statusCode < 400) throw ApiException(res.statusCode, 'not JSON: ${text.trim()}');
      body = text.trim();
    }
    if (res.statusCode >= 400) {
      if (body is String && body.isNotEmpty) throw ApiException(res.statusCode, 'HTTP ${res.statusCode}: $body');
      final msg = body is Map && body['error'] is String ? body['error'] as String : 'HTTP ${res.statusCode}';
      throw ApiException(res.statusCode, msg);
    }
    return body;
  }

  Future<dynamic> get(String path) => _send(() => _http.get(_url(path), headers: _headers));

  /// What a conditional read last got, per path (#447): its ETag and body.
  /// Bounded, oldest out first — a delta read's path names the message it
  /// reads after, so the paths change as a conversation goes on.
  final _cached = <String, ({String etag, Object? body})>{};
  static const _cacheSize = 64;

  /// A read that sends the ETag of the last answer to [path] back. An
  /// unchanged answer is 304 without a body, and the body kept from before
  /// is returned: a list polled every minute moves nothing when nothing
  /// changed.
  Future<dynamic> getCached(String path) async {
    final before = _cached[path];
    final http.Response res;
    try {
      res = await _http.get(_url(path), headers: {..._headers, 'If-None-Match': ?before?.etag}).timeout(_timeout);
    } catch (e) {
      diag('api', 'failed: $e');
      throw ApiException(0, e.toString());
    }
    if (res.statusCode == 304 && before != null) return before.body;
    final body = await _send(() async => res);
    final etag = res.headers['etag'];
    _cached.remove(path);
    if (etag != null && etag.isNotEmpty) {
      _cached[path] = (etag: etag, body: body);
      if (_cached.length > _cacheSize) _cached.remove(_cached.keys.first);
    }
    return body;
  }

  Future<dynamic> patch(String path, Map<String, Object?> body) => _send(
    () => _http.patch(_url(path), headers: {..._headers, 'Content-Type': 'application/json'}, body: jsonEncode(body)),
  );

  Future<dynamic> delete(String path) => _send(() => _http.delete(_url(path), headers: _headers));

  Future<dynamic> put(String path, Map<String, Object?> body, {Duration timeout = _timeout}) => _send(
    () => _http.put(_url(path), headers: {..._headers, 'Content-Type': 'application/json'}, body: jsonEncode(body)),
    timeout: timeout,
  );

  /// [bytes] as the body itself, as a route takes an archive.
  Future<dynamic> postBytes(String path, Uint8List bytes, String type) => _send(
    () => _http.post(_url(path), headers: {..._headers, 'Content-Type': type}, body: bytes),
    timeout: _uploadTimeout,
  );

  Future<dynamic> post(String path, Map<String, Object?> body) => _send(
    () => _http.post(_url(path), headers: {..._headers, 'Content-Type': 'application/json'}, body: jsonEncode(body)),
  );

  /// Whether anything answers at the address at all. The only thing an
  /// instance says without a badge, and "ok" does not yet say it is a covey —
  /// /auth/me does that, behind the key.
  Future<bool> reachable() async {
    try {
      final res = await _http.get(base.replace(path: '${base.path}/healthz')).timeout(_timeout);
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<Me> me() async => Me.fromJson(await get('/auth/me') as Map<String, dynamic>);

  /// Keeps the level of detail with the account (#931).
  /// [chat] is what the conversations show on the technical level (#960).
  Future<void> setLevel(String level, {String? chat}) => put('/auth/me/level', {'level': level, 'chat': ?chat});

  /// The organisations the person belongs to (#417). A key may read them; it
  /// cannot switch itself to another (switch-org is for sessions only).
  Future<List<Membership>> memberships() async => [
    for (final m in (await get('/auth/memberships') as List? ?? const []))
      Membership.fromJson(m as Map<String, dynamic>),
  ];

  /// Whether the instance has the page that connects the app to every
  /// organisation at once (#897).
  Future<bool> connectsApp() async => (await get('/version') as Map<String, dynamic>)['connect_app'] == true;

  /// Where the source of this instance is; empty where it does not say.
  Future<String> source() async => (await get('/version') as Map<String, dynamic>)['source'] as String? ?? '';

  Future<String> version() async {
    final v = await get('/version') as Map<String, dynamic>;
    return v['version'] as String? ?? '';
  }

  Future<List<Agent>> agents() async => [
    for (final a in (await get('/agents') as List? ?? const [])) Agent.fromJson(a as Map<String, dynamic>),
  ];

  Future<List<Department>> departments() async => [
    for (final d in (await get('/departments') as List? ?? const [])) Department.fromJson(d as Map<String, dynamic>),
  ];

  Future<InboxPage> waiting() async =>
      InboxPage.fromJson(await get('/inbox?status=open&sort=urgent&limit=100') as Map<String, dynamic>);

  // --- Decisions (#622): the routes the web's cards call, the same checks. ---

  /// What waits for a decision about one agent: its open approvals and open
  /// points, oldest first, as the web's conversation shows them.
  Future<InboxPage> waitingFor(String agentId) async =>
      InboxPage.fromJson(await get('/inbox?agent=$agentId&status=open&sort=oldest&limit=50') as Map<String, dynamic>);

  /// Approves or denies an approval; [text] is the corrected prose an
  /// approval may carry instead of the agent's (spec/24).
  Future<void> decideApproval(String id, bool approve, {String? text}) =>
      post('/approvals/$id/decide', {'approve': approve, 'text': ?text});

  /// Accepts or rejects an open point or a configuration proposal. A 409
  /// says the configuration changed since the draft, or that it is decided.
  Future<void> decideImprovement(String id, bool accept, {String note = ''}) =>
      post('/improvements/$id/decide', {'accept': accept, 'note': note});

  /// The workflow approvals put to this person (#564). An instance without
  /// workflows (404, 503) has none.
  Future<List<WorkflowDecision>> workflowDecisions() async {
    final Object? out;
    try {
      out = await get('/workflows/mine');
    } on ApiException catch (e) {
      if (e.status == 404 || e.status == 503) return const [];
      rethrow;
    }
    return [
      for (final w in (out as List? ?? const []))
        if (w is Map<String, dynamic>) WorkflowDecision.fromJson(w),
    ];
  }

  Future<void> decideWorkflow(String slug, String run, String option) =>
      post('/workflows/${Uri.encodeComponent(slug)}/runs/${Uri.encodeComponent(run)}/decide', {'option': option});

  // --- Applications (#792): drafts waiting to be hired. ---

  /// The organisation's applications, oldest first. Only a seat that may
  /// hire reads them; the server's 403 says so to any other.
  Future<List<Application>> applications() async => [
    for (final a in (await get('/applications') as List? ?? const []))
      if (a is Map<String, dynamic>) Application.fromJson(a),
  ];

  /// Hires the drafts through the single route's path; a draft whose
  /// accesses would not work is refused. Every id gets its own outcome.
  Future<List<ApplicationResult>> hireApplications(List<String> ids) async =>
      _results(await post('/applications/hire', {'ids': ids}));

  /// Rejects drafts as the web's Reject does: they are discarded.
  Future<List<ApplicationResult>> rejectApplications(List<String> ids) async =>
      _results(await post('/applications/reject', {'ids': ids}));

  List<ApplicationResult> _results(Object? out) => [
    if (out is Map<String, dynamic>)
      for (final r in (out['results'] as List? ?? const []))
        if (r is Map<String, dynamic>) ApplicationResult.fromJson(r),
  ];

  Future<Thread> thread(String agentId) async =>
      Thread.fromJson(await get('/agents/$agentId/thread') as Map<String, dynamic>);

  /// The lines of the conversation with an agent that hold [q], oldest first.
  /// It looks further back than the thread itself.
  Future<List<ThreadEntry>> searchThread(String agentId, String q) async => Thread.fromJson(
    await get('/agents/$agentId/thread?q=${Uri.encodeQueryComponent(q)}') as Map<String, dynamic>,
  ).entries;

  /// Per agent, what the person has not read yet (#378). An instance older
  /// than that answers 404, and the list simply shows no badges.
  Future<Map<String, ThreadState>> threads() async {
    final out = await get('/me/threads') as Map<String, dynamic>;
    return {
      for (final t in (out['threads'] as List? ?? const []))
        (t as Map<String, dynamic>)['agent_id'] as String: ThreadState.fromJson(t),
    };
  }

  // --- Conversations (#440): direct with an agent or a colleague, groups. ---

  /// The person's conversations, newest first — or null when the instance
  /// is older than conversations (404) and the app keeps to the per-agent
  /// threads.
  ///
  /// [delta] asks only for what changed since the last read (#447):
  /// `?since=` with the cursor that read handed back answers the
  /// conversations that moved and those the person left, and they are
  /// merged into what was read. After an event that is one or two rows
  /// instead of the whole list. Without a read to start from, or when the
  /// instance refuses the cursor, the whole list is read — with its ETag, so
  /// an unchanged one costs a 304.
  ///
  /// Reads run one after the other: two merges at once could put an older
  /// row back over a newer one.
  Future<List<Conversation>?> conversations({bool delta = false}) {
    final next = _conversationReads.then((_) => _readConversations(delta));
    _conversationReads = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  /// The list as last read, by id, and that read's cursor.
  Map<String, Map<String, dynamic>>? _conversationRows;
  String? _conversationCursor;
  Future<void> _conversationReads = Future.value();

  Future<List<Conversation>?> _readConversations(bool delta) async {
    final rows = _conversationRows;
    final cursor = _conversationCursor;
    if (delta && rows != null && cursor != null) {
      try {
        final out =
            await get(Uri(path: '/conversations', queryParameters: {'since': cursor}).toString())
                as Map<String, dynamic>;
        // An instance without delta reads ignores `since` and sends the whole
        // list, without a cursor: that is taken as the whole list.
        if (out['cursor'] is! String) return _takeConversations(out);
        for (final c in (out['conversations'] as List? ?? const [])) {
          final row = c as Map<String, dynamic>;
          rows[row['id'] as String? ?? ''] = row;
        }
        for (final id in (out['left'] as List? ?? const [])) {
          rows.remove(id);
        }
        _conversationCursor = out['cursor'] as String;
        return _conversationList(rows.values);
      } on ApiException catch (e) {
        if (e.status == 404) {
          _conversationRows = null;
          _conversationCursor = null;
          return null;
        }
        // 400: the instance does not take the cursor; read the whole list.
        if (e.status != 400) rethrow;
      }
    }
    final Object? out;
    try {
      out = await getCached('/conversations');
    } on ApiException catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
    return _takeConversations(out as Map<String, dynamic>);
  }

  List<Conversation> _takeConversations(Map<String, dynamic> out) {
    final rows = {
      for (final c in (out['conversations'] as List? ?? const []))
        (c as Map<String, dynamic>)['id'] as String? ?? '': c,
    };
    _conversationRows = rows;
    _conversationCursor = out['cursor'] as String?;
    return _conversationList(rows.values);
  }

  /// Newest first, as the instance sorts them.
  static List<Conversation> _conversationList(Iterable<Map<String, dynamic>> rows) =>
      [for (final r in rows) Conversation.fromJson(r)]..sort((a, b) => b.latest.compareTo(a.latest));

  Future<Conversation> conversation(String id) async =>
      Conversation.fromJson(await get('/conversations/$id') as Map<String, dynamic>);

  /// A page of messages, oldest first: the newest page, the one before
  /// [before], or only what came after the message [after] (#447). The
  /// delta read carries the ETag, so an open conversation that did not move
  /// costs a 304.
  Future<ConversationPage> conversationMessages(String id, {String? after, ConversationMessage? before}) async {
    final String path;
    if (after != null) {
      path = '/conversations/$id/messages?after=$after';
    } else if (before != null && before.createdAt != null) {
      path =
          '/conversations/$id/messages?before=${Uri.encodeQueryComponent(before.createdAt!.toUtc().toIso8601String())}'
          '&before_id=${before.id}';
    } else {
      path = '/conversations/$id/messages';
    }
    return ConversationPage.fromJson(await getCached(path) as Map<String, dynamic>);
  }

  /// Writes in a conversation. What an agent makes of it the next read shows.
  /// [via] `call`: the line was said in a call (#494), and the conversation
  /// keeps that mark.
  ///
  /// With [files] the message goes as a form (#586), and the files travel
  /// with it.
  Future<ConversationMessage> postConversationMessage(
    String id,
    String text, {
    String? via,
    List<Attachment> files = const [],
  }) async {
    final out =
        (files.isNotEmpty
                ? await _postForm('/conversations/$id/messages', text, files)
                : await post('/conversations/$id/messages', {
                    'text': text,
                    if (via != null) 'meta': {'via': via},
                  }))
            as Map<String, dynamic>;
    return ConversationMessage.fromJson(out['message'] as Map<String, dynamic>);
  }

  /// A message with files (#586): one multipart request with `text` and a
  /// `file` part per file, on the route that takes the message as JSON
  /// otherwise. The server holds the files to [chatMaxFiles] and
  /// [chatMaxBytes]; the composer checks them before sending.
  Future<dynamic> _postForm(String path, String text, List<Attachment> files) async {
    final req = http.MultipartRequest('POST', _url(path))..headers.addAll(_headers);
    if (text.isNotEmpty) req.fields['text'] = text;
    for (final f in files) {
      final length = f.length ?? (await f.open().fold<int>(0, (n, chunk) => n + chunk.length));
      req.files.add(http.MultipartFile('file', f.open(), length, filename: f.name));
    }
    return _send(() async => http.Response.fromStream(await _http.send(req)), timeout: _uploadTimeout);
  }

  /// What [path] answers with, as bytes — fetched with the key, which is why
  /// a picture cannot simply hand the image widget a URL.
  Future<Uint8List> bytes(String path, {Duration timeout = _timeout}) async {
    final http.Response res;
    try {
      res = await _http.get(_url(path), headers: _headers).timeout(timeout);
    } catch (e) {
      throw ApiException(0, e.toString());
    }
    diag('api', 'GET ${res.request?.url.path} ${res.statusCode}');
    if (res.statusCode != 200) throw ApiException(res.statusCode, 'HTTP ${res.statusCode}');
    return res.bodyBytes;
  }

  /// Files a transfer may take its time for: an attachment, a file of an
  /// agent's workplace.
  Future<Uint8List> largeBytes(String path) => bytes(path, timeout: _uploadTimeout);

  /// Uploads [files] as the parts `file` of one multipart request.
  Future<dynamic> upload(String path, List<Attachment> files) => _postForm(path, '', files);

  /// A file a chat message carries (#586). [download] asks for it as an
  /// attachment whatever its type.
  Future<Uint8List> chatAttachment(String id, {bool download = false}) =>
      largeBytes(download ? '/chat/attachments/$id?download=1' : '/chat/attachments/$id');

  /// The conversation has been read up to [at], the newest message shown.
  Future<void> markConversationRead(String id, DateTime at) =>
      post('/conversations/$id/read', {'at': at.toUtc().toIso8601String()});

  /// Hands one message to whoever answers for the place (#1033); [block], for
  /// a person's message, blocks them in the same step.
  Future<void> reportMessage(
    String conversation,
    String message, {
    required String reason,
    String note = '',
    bool block = false,
  }) => post('/conversations/$conversation/messages/$message/report', {'reason': reason, 'note': note, 'block': block});

  /// The people the person has blocked (#1033); null where the instance is
  /// older than that, and then nothing can be reported either.
  Future<Set<String>?> blocks() async {
    try {
      final out = await get('/blocks');
      return out is Map && out['blocked'] is List ? {for (final id in out['blocked'] as List) '$id'} : null;
    } on ApiException catch (_) {
      return null;
    }
  }

  Future<void> setBlocked(String human, bool blocked) =>
      blocked ? put('/blocks/$human', const {}) : delete('/blocks/$human');

  /// The direct conversation with [member]: the one that exists, or a new one.
  Future<Conversation> openDirect(MemberRef member) async => Conversation.fromJson(
    await post('/conversations', {'kind': 'direct', 'member': member.toJson()}) as Map<String, dynamic>,
  );

  Future<Conversation> createGroup(String title, List<MemberRef> members) async => Conversation.fromJson(
    await post('/conversations', {
          'kind': 'group',
          'title': title,
          'members': [for (final m in members) m.toJson()],
        })
        as Map<String, dynamic>,
  );

  /// The agents the person may write to directly under the organisation's
  /// reach (#440).
  Future<Set<String>> reachableAgents() async {
    final out = await get('/me/reachable-agents') as Map<String, dynamic>;
    return {for (final a in (out['agents'] as List? ?? const [])) '$a'};
  }

  Future<OrgChart> orgChart() async => OrgChart.fromJson(await get('/org/chart') as Map<String, dynamic>);

  /// Registers this device for push notifications (#379).
  Future<void> registerPushDevice({
    required String token,
    required String platform,
    required String environment,
    required String lang,
    String sound = 'bot',
    bool withdraws = false,
  }) => post('/me/push/devices', {
    'token': token,
    'platform': platform,
    'environment': environment,
    'lang': lang,
    'sound': sound,
    'withdraws': withdraws,
  });

  Future<void> unregisterPushDevice(String token) => delete('/me/push/devices/${Uri.encodeComponent(token)}');

  /// The thread has been read up to [at], the newest entry shown.
  Future<void> markThreadRead(String agentId, DateTime at) =>
      post('/agents/$agentId/thread/read', {'at': at.toUtc().toIso8601String()});

  /// Hands work over. What becomes of it — a task, or an answer when the
  /// organisation runs the triage — the thread shows on its next read.
  ///
  /// With [files] the message goes as a form (#586): the server keeps the
  /// files at the message and puts them into the agent's home.
  Future<void> send(String agentId, String text, {List<Attachment> files = const []}) => files.isEmpty
      ? post('/agents/$agentId/messages', {'text': text})
      : _postForm('/agents/$agentId/messages', text, files);

  /// Answers a parked question. Returns whether it woke the agent — false is
  /// not an error: nobody was waiting, and the text stays on the task as a
  /// note (spec/27) — and the message the answer became in the conversation
  /// the question went to (#620), null where it went into none.
  Future<({bool woken, ConversationMessage? message})> reply(String taskId, String text) async {
    final r = await post('/tasks/$taskId/reply', {'text': text}) as Map<String, dynamic>;
    final m = r['message'];
    return (
      woken: r['woken'] as bool? ?? false,
      message: m is Map<String, dynamic> ? ConversationMessage.fromJson(m) : null,
    );
  }

  // --- The agent beside the conversation (#869). ---

  Future<AgentDetail> agent(String id) async => AgentDetail.fromJson(await get('/agents/$id') as Map<String, dynamic>);

  /// The files that configure the agent, as the version in force.
  Future<AgentConfig> agentConfig(String id) async =>
      AgentConfig.fromJson(await get('/agents/$id/config') as Map<String, dynamic>);

  /// Saves the agent's files as a new version. [files] is the whole set: a
  /// file left out would be dropped, so a change is merged into what was read.
  Future<AgentConfig> saveAgentConfig(String id, Map<String, String> files) async =>
      AgentConfig.fromJson(await put('/agents/$id/config', {'files': files}) as Map<String, dynamic>);

  Future<List<AgentSystem>> agentSystems(String id) async => [
    for (final s in (await get('/agents/$id/systems') as List? ?? const []))
      if (s is Map<String, dynamic>) AgentSystem.fromJson(s),
  ];

  /// What a system offers and whether the organisation's keys for it are
  /// stored: the scopes an access can carry, and the keys to hand out with it.
  Future<({List<String> scopes, List<String> storedKeys})> targetSetup(String system) async {
    final m = await get('/targets/${Uri.encodeComponent(system)}/setup') as Map<String, dynamic>;
    return (
      scopes: [
        for (final s in (m['scopes'] as List? ?? const []))
          if (s is String) s,
      ],
      storedKeys: [
        for (final c in (m['credentials'] as List? ?? const []))
          if (c is Map<String, dynamic> && c['stored'] == true && c['key'] is String) c['key'] as String,
      ],
    );
  }

  /// Hands a stored key of the organisation to an agent (#654).
  Future<void> assignSecret(String key, String agentId) =>
      put('/secrets/${Uri.encodeComponent(key)}/agents/$agentId', const <String, Object?>{});

  Future<List<Heartbeat>> agentHeartbeats(String id) async => [
    for (final h in (await get('/agents/$id/heartbeats') as List? ?? const []))
      if (h is Map<String, dynamic>) Heartbeat.fromJson(h),
  ];

  Future<List<Guardrail>> guardrails() async => [
    for (final g in (await get('/guardrails') as List? ?? const []))
      if (g is Map<String, dynamic>) Guardrail.fromJson(g),
  ];

  /// Where the agent runs, or last ran; null where no runner is named.
  Future<({String runner, bool live})?> agentPlacement(String id) async {
    final out = await get('/agents/$id/placement');
    if (out is! Map<String, dynamic>) return null;
    final runner = out['runner_name'] as String? ?? '';
    return runner.isEmpty ? null : (runner: runner, live: out['live'] as bool? ?? false);
  }

  /// This person's computers (#885), and whether the organisation allows any.
  Future<({bool allowed, Set<String> ids})> myComputers() async {
    final out = await get('/me/computers') as Map<String, dynamic>;
    return (
      allowed: out['allowed'] as bool? ?? false,
      ids: {for (final c in out['computers'] as List? ?? const []) (c as Map)['id'] as String},
    );
  }

  /// Registers this computer; the token is in this answer only.
  Future<({String id, String orgId, String name, String token})> addComputer(String name) async {
    final out = await post('/me/computers', {'name': name}) as Map<String, dynamic>;
    return (
      id: out['id'] as String,
      orgId: out['org_id'] as String,
      name: out['name'] as String,
      token: out['token'] as String,
    );
  }

  Future<void> removeComputer(String id) => delete('/me/computers/$id');

  /// The computer the agent works on, or null: the organisation's own.
  Future<AgentHost?> agentHost(String id) async => _host(await get('/agents/$id/host'));

  Future<AgentHost?> setAgentHost(String id, String? computer) async =>
      // The answer comes once the agent's files are secured (#937).
      _host(await put('/agents/$id/host', {'computer_id': computer}, timeout: _uploadTimeout));

  static AgentHost? _host(Object? out) {
    final c = out is Map<String, dynamic> ? out['computer'] : null;
    if (c is! Map<String, dynamic>) return null;
    return (
      id: c['id'] as String,
      name: c['name'] as String? ?? '',
      connected: c['connected'] as bool? ?? false,
      mine: (out as Map<String, dynamic>)['mine'] as bool? ?? false,
    );
  }

  /// What the agent has cost so far, in USD.
  Future<double> agentCost(String id) async {
    final out = await get('/agents/$id/cost') as Map<String, dynamic>;
    return (out['total_usd'] as num?)?.toDouble() ?? 0;
  }

  Future<List<AgentTask>> agentBacklog(String id) async => [
    for (final t in (await get('/agents/$id/backlog') as List? ?? const []))
      if (t is Map<String, dynamic>) AgentTask.fromJson(t),
  ];

  /// The tasks of every agent whose work this seat sees (#886): the open
  /// ones, or the finished ones, newest first.
  Future<List<AgentTask>> allTasks({bool finished = false}) async => [
    for (final t in (await get(finished ? '/tasks?state=finished' : '/tasks') as List? ?? const []))
      if (t is Map<String, dynamic>) AgentTask.fromJson(t),
  ];

  /// Gives the agent a task by its title alone, as the web's tasks tab does.
  Future<void> createTask(String agentId, String title) => post('/agents/$agentId/tasks', {'title': title, 'body': ''});

  /// `wake`, `kill` or `resume`.
  Future<void> agentAction(String id, String action) => post('/agents/$id/$action', const {});

  /// What is being worked on across the organisation right now.
  Future<List<RunningTask>> running() async => [
    for (final r in (await get('/org/running') as List? ?? const []))
      if (r is Map<String, dynamic>) RunningTask.fromJson(r),
  ];

  /// The newest events of the agent's recording, or one task's. Null where
  /// the answer is not a list — the caller then shows no steps.
  Future<List<RecordingEvent>?> recording(String agentId, {String? taskId}) async {
    final out = await get(
      taskId == null
          ? '/agents/$agentId/recording'
          : '/agents/$agentId/recording?task_id=${Uri.encodeQueryComponent(taskId)}',
    );
    if (out == null) return const [];
    if (out is! List) return null;
    return [
      for (final e in out)
        if (e is Map<String, dynamic>) RecordingEvent.fromJson(e),
    ];
  }

  // --- The notetaker (#336): the seat's own notes. ---

  Future<NotesPage> notes({String q = ''}) async => NotesPage.fromJson(
    await get(q.trim().isEmpty ? '/me/notes' : '/me/notes?q=${Uri.encodeQueryComponent(q.trim())}')
        as Map<String, dynamic>,
  );

  Future<Note> createNote({
    required String kind,
    required String body,
    String title = '',
    int durationSeconds = 0,
  }) async => Note.fromJson(
    await post('/me/notes', {'kind': kind, 'title': title, 'body': body, 'duration_seconds': durationSeconds})
        as Map<String, dynamic>,
  );

  /// Changes a note; null leaves a field as it is. [due] as `YYYY-MM-DD`,
  /// empty to clear (#373).
  Future<Note> updateNote(
    String id, {
    String? title,
    String? body,
    String? icon,
    String? cover,
    String? status,
    String? due,
    List<String>? tags,
  }) async => Note.fromJson(
    await patch('/me/notes/$id', {
          'title': ?title,
          'body': ?body,
          'icon': ?icon,
          'cover': ?cover,
          'status': ?status,
          'due': ?due,
          'tags': ?tags,
        })
        as Map<String, dynamic>,
  );

  Future<void> deleteNote(String id) => delete('/me/notes/$id');

  /// A summary and the action items — one model turn on the instance.
  Future<Note> summarizeNote(String id) async =>
      Note.fromJson(await post('/me/notes/$id/summarize', const {}) as Map<String, dynamic>);

  /// Uploads a picture for the seat's notes (#344) and returns the reference
  /// a note's Markdown carries: `covey-media://<id>`.
  Future<String> uploadNoteMedia(Attachment f) async {
    final req = http.MultipartRequest('POST', _url('/me/notes/media'))..headers.addAll(_headers);
    final length = f.length ?? (await f.open().fold<int>(0, (n, chunk) => n + chunk.length));
    req.files.add(http.MultipartFile('file', f.open(), length, filename: f.name));
    final out = await _send(() async => http.Response.fromStream(await _http.send(req))) as Map<String, dynamic>;
    return out['ref'] as String;
  }

  /// A picture of the seat's notes, as bytes — fetched with the key, which is
  /// why the note cannot simply hand the image widget a URL.
  Future<Uint8List> noteMedia(String id) => bytes('/me/notes/media/$id');

  /// Sets the seat's profile photo (#377) and returns its id. The server
  /// makes a square JPEG of it and keeps nothing else of the file.
  Future<String> setPhoto(Uint8List bytes) async {
    final req = http.MultipartRequest('PUT', _url('/me/photo'))
      ..headers.addAll(_headers)
      ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: 'photo.png'));
    final out = await _send(() async => http.Response.fromStream(await _http.send(req))) as Map<String, dynamic>;
    return out['photo_id'] as String;
  }

  Future<void> deletePhoto() => delete('/me/photo');

  /// A person's profile photo, as bytes — fetched with the key.
  Future<Uint8List> humanPhoto(String humanId, String photoId) => bytes('/humans/$humanId/photo?v=$photoId');

  /// The speech model this instance offers (#348): name, digest, size, and
  /// whether it can be fetched yet. `enabled: false` means speech is off here.
  /// [name] asks about one of the offered models (#351) — and makes the
  /// instance fetch it when it does not have it yet.
  Future<SpeechModelInfo> speechModel({String? name}) async => SpeechModelInfo.fromJson(
    await get(name == null ? '/speech/model' : '/speech/model?name=${Uri.encodeQueryComponent(name)}')
        as Map<String, dynamic>,
  );

  /// The activity log (#363): sessions the Mac recorded, the caller's own.
  Future<void> addActivity(List<Map<String, Object?>> sessions) => post('/me/activity', {'sessions': sessions});

  /// One day's sessions; [day] is YYYY-MM-DD in the IANA zone [tz].
  Future<int> activityCount(String day, String tz) async {
    final out = await get('/me/activity?day=$day&tz=${Uri.encodeQueryComponent(tz)}') as Map<String, dynamic>;
    return (out['sessions'] as List<dynamic>).length;
  }

  /// Deletes one day, or with no [day] the whole log.
  Future<void> deleteActivity({String? day, String? tz}) =>
      delete(day == null ? '/me/activity' : '/me/activity?day=$day&tz=${Uri.encodeQueryComponent(tz ?? 'UTC')}');

  /// Writes the review of a day as a note and returns it.
  Future<Note> activityReview(String day, String zone, {required String lang, required String title}) async =>
      Note.fromJson(
        await post('/me/activity/review?day=$day&$zone', {'lang': lang, 'title': title}) as Map<String, dynamic>,
      );

  /// The person's zone as the activity routes take it: the IANA name where
  /// it is known, else the offset from UTC (#368).
  static String zoneQuery({String? tz}) => tz != null && tz.isNotEmpty
      ? 'tz=${Uri.encodeQueryComponent(tz)}'
      : 'offset=${DateTime.now().timeZoneOffset.inMinutes}';

  /// The days with activity, newest first, with their review note (#368).
  Future<List<ActivityDay>> activityDays(String zone) async {
    final out = await get('/me/activity/days?$zone') as Map<String, dynamic>;
    return [
      for (final d in out['days'] as List<dynamic>)
        ActivityDay(
          day: (d as Map<String, dynamic>)['day'] as String,
          sessions: (d['sessions'] as num).toInt(),
          review: d['review'] as String?,
          stale: d['stale'] == true,
        ),
    ];
  }

  /// The seat's latest agent suggestions (#370), or null before the first.
  Future<AgentSuggestions?> suggestions() async {
    final out = await get('/me/activity/suggestions') as Map<String, dynamic>;
    return out['suggestions'] == null ? null : AgentSuggestions.fromJson(out);
  }

  /// Computes the agent suggestions from the last two weeks, anew.
  Future<AgentSuggestions> suggest(String zone, {required String lang}) async => AgentSuggestions.fromJson(
    await post('/me/activity/suggestions?$zone&lang=${Uri.encodeQueryComponent(lang)}', const {})
        as Map<String, dynamic>,
  );

  /// A job posting to the hiring flow (spec/20): the HR agent drafts the
  /// new agent from it. Needs a role that may manage agents.
  Future<void> hiringBrief(String description, {required String lang}) =>
      post('/hiring/brief?lang=${Uri.encodeQueryComponent(lang)}', {'description': description});

  Future<Note> note(String id) async => Note.fromJson(await get('/me/notes/$id') as Map<String, dynamic>);

  /// Dictated text as the person meant to write it (#355): filler words
  /// out, self-corrections applied, punctuation set. [app] names the
  /// application the text is for, so the form can fit it.
  ///
  /// [context] says where the text goes (#362): `window`, `field`, `before`
  /// and `after` the insertion point.
  ///
  /// [turn] marks a turn said in a call (#511): it is only corrected, in its
  /// language, and comes back as recognised when the clean-up rewrote it.
  Future<String> cleanDictation(String text, {String? app, Map<String, String>? context, bool turn = false}) async {
    final out =
        await post('/me/dictation/clean', {'text': text, 'app': ?app, 'context': ?context, if (turn) 'turn': true})
            as Map<String, dynamic>;
    return out['text'] as String;
  }

  /// [text] spoken by the organisation's voice provider as a stream (#497):
  /// the audio's content type (`audio/mpeg`) and its bytes as they arrive —
  /// the first sentence plays while the rest is still being synthesised.
  /// The spoken form of the reply to [message] in [conversation], sentence
  /// by sentence as the instance writes it (#529), and its end (#533):
  /// GET /conversations/{id}/messages/{message}/spoken, NDJSON. Empty when
  /// the instance streams none — an instance from before it, a turn not said
  /// in a call — or the stream cannot be read: the reply comes as a message
  /// either way.
  Stream<SpokenPiece> spokenReply(String conversation, String message) async* {
    final req = http.Request('GET', _url('/conversations/$conversation/messages/$message/spoken'))
      ..headers.addAll({..._headers, 'Accept': 'application/x-ndjson'});
    final http.StreamedResponse res;
    try {
      res = await _http.send(req).timeout(_timeout);
    } catch (e) {
      diag('api', 'spoken reply not reached: $e');
      return;
    }
    if (res.statusCode != 200) {
      await res.stream.drain<void>();
      return;
    }
    try {
      await for (final line in res.stream.transform(utf8.decoder).transform(const LineSplitter())) {
        if (line.trim().isEmpty) continue;
        final v = jsonDecode(line);
        if (v is! Map) continue;
        if (v['done'] == true) return;
        if (v['end'] == true) yield const SpokenPiece.end();
        final text = v['text'];
        if (text is String && text.trim().isNotEmpty) yield SpokenPiece(text);
      }
    } catch (e) {
      diag('api', 'spoken reply broke off: $e');
    }
  }

  Future<(String, Stream<List<int>>)> synthesizeSpeechStream(
    String text, {
    String voice = '',
    double speed = 0,
    String language = '',
    String instructions = '',
    String agent = '',
  }) async {
    final req = http.Request('POST', _url('/speech/synthesize'))
      ..headers.addAll({..._headers, 'Content-Type': 'application/json', 'Accept': 'audio/mpeg'})
      ..body = jsonEncode({
        'text': text,
        'stream': true,
        if (voice.isNotEmpty) 'voice': voice,
        if (speed > 0 && speed != 1) 'speed': speed,
        if (language.isNotEmpty) 'language': language,
        if (instructions.isNotEmpty) 'instructions': instructions,
        // The agent it is spoken for: the instance files it in its recording.
        if (agent.isNotEmpty) 'agent': agent,
      });
    final watch = Stopwatch()..start();
    final http.StreamedResponse res;
    try {
      res = await _http.send(req).timeout(_timeout);
    } catch (e) {
      throw ApiException(0, e.toString());
    }
    diag('api', 'POST /speech/synthesize ${res.statusCode} ${watch.elapsedMilliseconds} ms');
    if (res.statusCode != 200) {
      final text = await res.stream.bytesToString().catchError((_) => '');
      var msg = 'HTTP ${res.statusCode}';
      try {
        final body = jsonDecode(text);
        if (body is Map && body['error'] is String) msg = body['error'] as String;
      } on FormatException {
        // The status says enough.
      }
      throw ApiException(res.statusCode, msg);
    }
    return (res.headers['content-type'] ?? '', res.stream);
  }

  /// One turn of a call recognised at the organisation's voice provider
  /// (#516): [wav] is the turn as 16 kHz mono PCM16, [language] the call's
  /// (BCP 47), [agent] the agent the call is with, for its recording.
  /// Throws [ApiException]; 409 when the organisation does not allow it.
  Future<String> transcribeSpeech(Uint8List wav, {String language = '', String agent = ''}) async {
    final q = [
      if (language.isNotEmpty) 'language=${Uri.encodeQueryComponent(language)}',
      if (agent.isNotEmpty) 'agent=${Uri.encodeQueryComponent(agent)}',
    ];
    final out =
        await _send(
              () => _http.post(
                _url(q.isEmpty ? '/speech/transcribe' : '/speech/transcribe?${q.join('&')}'),
                headers: {..._headers, 'Content-Type': 'audio/wav'},
                body: wav,
              ),
            )
            as Map<String, dynamic>;
    return out['text'] as String? ?? '';
  }

  /// The model file, from byte [from] on — a download cut off by a lost
  /// connection resumes rather than starting the 150 MB again. No timeout on
  /// the body: it takes as long as the network takes.
  Future<http.StreamedResponse> speechModelFile({String? name, String? file, int from = 0}) async {
    final q = [
      if (name != null) 'name=${Uri.encodeQueryComponent(name)}',
      if (file != null) 'file=${Uri.encodeQueryComponent(file)}',
    ];
    final path = q.isEmpty ? '/speech/model/file' : '/speech/model/file?${q.join('&')}';
    final req = http.Request('GET', _url(path))
      ..headers.addAll({..._headers, 'Accept': 'application/octet-stream', if (from > 0) 'Range': 'bytes=$from-'});
    final http.StreamedResponse res;
    try {
      res = await _http.send(req).timeout(_timeout);
    } catch (e) {
      throw ApiException(0, e.toString());
    }
    if (res.statusCode != 200 && res.statusCode != 206) {
      final text = await res.stream.bytesToString().catchError((_) => '');
      String msg = 'HTTP ${res.statusCode}';
      try {
        final body = jsonDecode(text);
        if (body is Map && body['error'] is String) msg = body['error'] as String;
      } on FormatException {
        // Not JSON: the status says enough.
      }
      throw ApiException(res.statusCode, msg);
    }
    return res;
  }
}

/// What `GET /speech/model` answers (#348, #351): one model's state at the
/// top level, and every model the instance offers under [models].
class SpeechModelInfo {
  const SpeechModelInfo({
    required this.enabled,
    this.name = '',
    this.sha256 = '',
    this.size = 0,
    this.ready = false,
    this.fetching = false,
    this.received = 0,
    this.error,
    this.defaultName = '',
    this.models = const [],
    this.engine = 'parakeet',
    this.credit,
    this.files = const [],
    this.clean = false,
    this.synthesize = false,
    this.transcribe = false,
  });

  factory SpeechModelInfo.fromJson(Map<String, dynamic> j) => SpeechModelInfo(
    enabled: j['enabled'] != false,
    name: j['name'] as String? ?? '',
    sha256: j['sha256'] as String? ?? '',
    size: (j['size'] as num?)?.toInt() ?? 0,
    ready: j['ready'] == true,
    fetching: j['fetching'] == true,
    received: (j['received'] as num?)?.toInt() ?? 0,
    error: j['error'] as String?,
    defaultName: j['default'] as String? ?? j['name'] as String? ?? '',
    models: [
      for (final m in (j['models'] as List<dynamic>? ?? const [])) SpeechModelInfo.fromJson(m as Map<String, dynamic>),
    ],
    clean: j['clean'] == true,
    synthesize: j['synthesize'] == true,
    transcribe: j['transcribe'] == true,
    engine: j['engine'] as String? ?? 'parakeet',
    credit: j['credit'] as String?,
    files: [
      for (final f in (j['files'] as List<dynamic>? ?? const []))
        SpeechModelFile(
          name: (f as Map<String, dynamic>)['name'] as String,
          sha256: f['sha256'] as String,
          size: (f['size'] as num).toInt(),
        ),
    ],
  );

  final bool enabled;
  final String name;
  final String sha256;
  final int size;
  final bool ready;

  /// The instance is downloading this model right now; [received] bytes so far.
  final bool fetching;
  final int received;
  final String? error;

  /// The instance's default model.
  final String defaultName;
  final List<SpeechModelInfo> models;

  /// Which model family it is: `parakeet` or `sensevoice`, both run by
  /// sherpa-onnx (#366).
  final String engine;

  /// The attribution the model's licence asks for.
  final String? credit;

  /// The model's files, each pinned by digest.
  final List<SpeechModelFile> files;

  /// Whether the instance can clean dictated text up (#355).
  final bool clean;

  /// Whether the organisation has a voice provider (#497) that calls speak
  /// through ([CoveyApi.synthesizeSpeechStream]).
  final bool synthesize;

  /// Whether the organisation lets a call's turns be recognised at its
  /// voice provider (#498, #516) — [CoveyApi.transcribeSpeech].
  final bool transcribe;
}

/// One file of a speech model.
class SpeechModelFile {
  const SpeechModelFile({required this.name, required this.sha256, required this.size});

  final String name;
  final String sha256;
  final int size;
}

/// One day of the activity log (#368).
class ActivityDay {
  const ActivityDay({required this.day, required this.sessions, this.review, this.stale = false});

  /// YYYY-MM-DD in the person's zone.
  final String day;
  final int sessions;

  /// The id of the day's review note, if it has one.
  final String? review;

  /// The day has activity after what its review covers (#369). The instance
  /// writes recent reviews again by itself; this says it has not yet.
  final bool stale;
}

/// Agent suggestions from the activity log (#370).
class AgentSuggestions {
  const AgentSuggestions({required this.days, required this.sessions, required this.items, required this.createdAt});

  factory AgentSuggestions.fromJson(Map<String, dynamic> j) => AgentSuggestions(
    days: (j['days'] as num?)?.toInt() ?? 0,
    sessions: (j['sessions'] as num?)?.toInt() ?? 0,
    createdAt: DateTime.tryParse(j['created_at'] as String? ?? '')?.toLocal() ?? DateTime.now(),
    items: [
      for (final x in (j['suggestions'] as List<dynamic>? ?? const []))
        AgentSuggestion.fromJson(x as Map<String, dynamic>),
    ],
  );

  final int days;
  final int sessions;
  final List<AgentSuggestion> items;
  final DateTime createdAt;
}

class AgentSuggestion {
  const AgentSuggestion({
    required this.title,
    this.description = '',
    this.pattern = '',
    this.minutesPerWeek = 0,
    this.systems = const [],
    this.agent = '',
    required this.brief,
    this.evidence = const [],
  });

  factory AgentSuggestion.fromJson(Map<String, dynamic> j) => AgentSuggestion(
    title: j['title'] as String? ?? '',
    description: j['description'] as String? ?? '',
    pattern: j['pattern'] as String? ?? '',
    minutesPerWeek: (j['minutes_per_week'] as num?)?.toInt() ?? 0,
    systems: [for (final s in (j['systems'] as List<dynamic>? ?? const [])) '$s'],
    agent: j['agent'] as String? ?? '',
    brief: j['brief'] as String? ?? '',
    evidence: [for (final s in (j['evidence'] as List<dynamic>? ?? const [])) '$s'],
  );

  final String title;
  final String description;
  final String pattern;
  final int minutesPerWeek;
  final List<String> systems;
  final String agent;
  final String brief;
  final List<String> evidence;
}

/// A piece of a streamed spoken reply (#529): a sentence, or the end of the
/// spoken form (#533).
class SpokenPiece {
  const SpokenPiece(this.text) : end = false;
  const SpokenPiece.end() : text = '', end = true;
  final String text;
  final bool end;
}
