import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'api.dart';
import 'diagnostics.dart';
import 'host.dart';
import 'prefs.dart';
import 'profile.dart';

/// A folder of this computer an agent works with.
class SharedFolder {
  const SharedFolder({
    required this.id,
    required this.agentId,
    required this.agentName,
    required this.name,
    required this.path,
    required this.readOnly,
    required this.onComputer,
    this.removed = false,
  });

  factory SharedFolder.fromJson(Map<String, dynamic> j) => SharedFolder(
    id: j['id'] as String,
    agentId: j['agent_id'] as String,
    agentName: j['agent_name'] as String? ?? '',
    name: j['name'] as String,
    path: j['path'] as String,
    readOnly: j['read_only'] as bool? ?? true,
    onComputer: j['on_computer'] as bool? ?? false,
    removed: j['removed'] as bool? ?? false,
  );

  final String id;
  final String agentId;
  final String agentName;

  /// What the folder is called for the agent: `~/shared/<name>`.
  final String name;
  final String path;
  final bool readOnly;

  /// The folder stays here and the agent works in it; otherwise a copy at
  /// covey is kept in step.
  final bool onComputer;

  /// Not shared any more; the copy still has to be taken back.
  final bool removed;

  SharedFolder change({bool? readOnly, bool? onComputer, bool? removed}) => SharedFolder(
    id: id,
    agentId: agentId,
    agentName: agentName,
    name: name,
    path: path,
    readOnly: readOnly ?? this.readOnly,
    onComputer: onComputer ?? this.onComputer,
    removed: removed ?? this.removed,
  );

  Map<String, Object> toJson() => {
    'id': id,
    'agent_id': agentId,
    'agent_name': agentName,
    'name': name,
    'path': path,
    'read_only': readOnly,
    'on_computer': onComputer,
    'removed': removed,
  };
}

/// How it stands with one folder, or with the computer itself.
class HelperReport {
  const HelperReport(
    this.state, {
    this.error = '',
    this.way = '',
    this.done = 0,
    this.total = 0,
    this.files = 0,
    this.bytes = 0,
    this.at,
    this.skipped = 0,
    this.conflicts = const [],
  });

  factory HelperReport.fromJson(Map<String, dynamic> j, {DateTime? at}) => HelperReport(
    j['state'] as String? ?? '',
    error: j['error'] as String? ?? '',
    way: j['way'] as String? ?? '',
    done: j['done'] as int? ?? 0,
    total: j['total'] as int? ?? 0,
    files: j['files'] as int? ?? 0,
    bytes: j['bytes'] as int? ?? 0,
    at: at,
    skipped: j['skipped'] as int? ?? 0,
    conflicts: [for (final c in j['conflicts'] as List? ?? const []) '$c'],
  );

  final String state;
  final String error;

  /// How agents run here: `docker`, or `system` in the sandbox of macOS (#922).
  final String way;
  final int done;
  final int total;

  /// What the folder holds, once it is in step.
  final int files;
  final int bytes;

  /// When this was heard: in step, that is when the last change was carried,
  /// since the helper says nothing while nothing changes.
  final DateTime? at;
  final int skipped;
  final List<String> conflicts;
}

/// The helper program as the app sees it: lines in, lines out.
abstract class Helper {
  Stream<String> get lines;
  Future<void> get ended;
  void send(String line);

  /// Ends it by closing its input; it then stops what it started.
  void close();
}

class _HelperProcess implements Helper {
  _HelperProcess(this._p) {
    _p.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((l) => diag('computer', l));
    // A write to a helper that has just ended is not the app's failure.
    _p.stdin.done.ignore();
  }

  final Process _p;

  @override
  late final Stream<String> lines = _p.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter());
  @override
  Future<void> get ended => _p.exitCode;
  @override
  void send(String line) => _p.stdin.writeln(line);
  @override
  void close() => _p.stdin.close().ignore();
}

/// Why a folder cannot be shared.
enum FolderRefusal { place, taken }

/// This computer as covey uses it (#885): the folders its owner shares with
/// agents, and the agents that work here. The work is done by a helper inside
/// the app's bundle; this keeps what is wanted, tells the helper, and says how
/// it is going.
///
/// What is shared is kept on this computer only, per seat. The computer's own
/// token lies in the keychain with the connections.
class ThisComputer extends ChangeNotifier {
  ThisComputer._();

  static ThisComputer instance = ThisComputer._();

  @visibleForTesting
  factory ThisComputer.forTest(Future<Helper?> Function() start, Directory dir) => ThisComputer._()
    .._start = start
    .._dir = dir;

  Future<Helper?> Function() _start = _startHelper;
  Directory? _dir;

  ProfileStore? _store;
  CoveyApi? _api;
  String _seat = '';
  int _turn = 0;
  Timer? _again;

  /// Another try at a move the server did not take.
  Timer? _later;

  Helper? _helper;
  bool _starting = false;

  String _id = '';
  String _orgId = '';
  String _token = '';
  String name = '';
  Set<String> _agents = {};

  /// Agents that leave for covey once their folders are there.
  Set<String> _moving = {};
  List<SharedFolder> _folders = [];
  Map<String, HelperReport> _reports = {};
  HelperReport computer = const HelperReport('off');

  /// What agents may take of this computer at most; empty: no limit.
  String memory = '';
  String cpus = '';

  /// Docker is used where it runs; false: never.
  bool docker = true;

  /// Whether the organisation lets people use their own computers.
  bool allowed = false;

  /// Whether this seat may allow it.
  bool mayAllow = false;

  /// The folders are read and the instance has answered.
  bool ready = false;

  /// Whether this is an app that can share folders at all: the Mac app
  /// outside the App Store, whose sandbox lets it start nothing.
  static bool get able => debugAble ?? (Host.isMacOS && !Host.appStore);
  @visibleForTesting
  static bool? debugAble;
  @visibleForTesting
  static String? debugHome;

  static String get _helperPath => '${File(Platform.resolvedExecutable).parent.parent.path}/Helpers/covey-runner';

  static Future<Helper?> _startHelper() async {
    if (!File(_helperPath).existsSync()) {
      diag('computer', 'this build carries no helper');
      return null;
    }
    return _HelperProcess(await Process.start(_helperPath, ['desktop']));
  }

  int get agentCount => _agents.length;
  bool carries(String agentId) => _agents.contains(agentId);
  bool moves(String agentId) => _moving.contains(agentId);

  /// Every folder shared from this computer.
  List<SharedFolder> get folders => List.unmodifiable(_folders);

  List<SharedFolder> of(String agentId) => [
    for (final f in _folders)
      if (f.agentId == agentId) f,
  ];

  HelperReport? report(String shareId) => _reports[shareId];

  /// Follows the connection the app is on; null: none. The others rest: the
  /// key at hand is the one of the organisation on screen.
  Future<void> attach(CoveyApi? api, ProfileStore store) async {
    if (!able) return;
    final turn = ++_turn;
    _again?.cancel();
    _later?.cancel();
    _stop();
    _api = api;
    _store = store;
    _seat = _id = _orgId = _token = name = memory = cpus = '';
    docker = true;
    _agents = {};
    _moving = {};
    _folders = [];
    _reports = {};
    computer = const HelperReport('off');
    allowed = mayAllow = ready = false;
    notifyListeners();
    if (api == null) return;
    try {
      final me = await api.me();
      final seat = sha256.convert(utf8.encode('${api.base}|${me.orgId}|${me.id}')).toString().substring(0, 16);
      final raw = await Prefs.instance.read('computer.$seat');
      final mine = await api.myComputers();
      if (turn != _turn) return;
      _seat = seat;
      allowed = mine.allowed;
      mayAllow = me.role == 'org_admin';
      if (raw != null) _restore(jsonDecode(raw) as Map<String, dynamic>);
      if (_id.isNotEmpty) await _checkIn(api, mine.ids);
      if (turn != _turn) return;
      ready = true;
      notifyListeners();
      await _tell();
    } on Exception catch (e) {
      // No network yet, or the instance is starting.
      diag('computer', 'not ready: $e');
      if (turn == _turn) _again = Timer(const Duration(seconds: 30), () => attach(api, store));
    }
  }

  void _restore(Map<String, dynamic> j) {
    _id = j['id'] as String? ?? '';
    _orgId = j['org_id'] as String? ?? '';
    name = j['name'] as String? ?? '';
    memory = j['memory'] as String? ?? '';
    cpus = j['cpus'] as String? ?? '';
    docker = j['docker'] as bool? ?? true;
    _agents = {for (final a in j['agents'] as List? ?? const []) '$a'};
    _moving = {for (final a in j['moving'] as List? ?? const []) '$a'};
    _folders = [
      for (final f in j['folders'] as List? ?? const []) SharedFolder.fromJson((f as Map).cast<String, dynamic>()),
    ];
  }

  /// Agents may have been taken off this computer elsewhere, and the
  /// computer itself; and its token may be gone from the keychain.
  Future<void> _checkIn(CoveyApi api, Set<String> known) async {
    final here = <String>{};
    for (final a in _agents) {
      try {
        final h = await api.agentHost(a);
        if (h != null && h.mine && h.id == _id) here.add(a);
      } on ApiException catch (e) {
        // The agent is gone, or not this person's any more.
        if (e.status != 403 && e.status != 404) rethrow;
      }
    }
    _agents = here;
    _moving = _moving.intersection(here);
    try {
      _token = await _store?.lesen('computer.$_seat') ?? '';
    } catch (e) {
      diag('computer', 'the token could not be read: $e');
    }
    if (_token.isNotEmpty && known.contains(_id)) return;
    final old = _id;
    _id = _token = '';
    if (here.isNotEmpty && allowed) {
      await _register(api);
      for (final a in here) {
        await api.setAgentHost(a, _id);
      }
      if (known.contains(old)) await api.removeComputer(old);
    }
    await _save();
  }

  Future<void> _register(CoveyApi api) async {
    final host = Platform.localHostname.replaceFirst(RegExp(r'\.local$'), '');
    final c = await api.addComputer(host.isEmpty ? 'Mac' : host);
    _id = c.id;
    _orgId = c.orgId;
    _token = c.token;
    name = c.name;
    try {
      await _store?.schreiben('computer.$_seat', _token);
    } catch (e) {
      // Good for this session; the next start registers anew.
      diag('computer', 'the token could not be saved: $e');
    }
  }

  Future<void> _save() => Prefs.instance.write(
    'computer.$_seat',
    jsonEncode({
      'id': _id,
      'org_id': _orgId,
      'name': name,
      'memory': memory,
      'cpus': cpus,
      'docker': docker,
      'agents': _agents.toList(),
      'moving': _moving.toList(),
      'folders': [for (final f in _folders) f.toJson()],
    }),
  );

  Future<void> _changed() async {
    notifyListeners();
    await _save();
    await _tell();
  }

  /// Tells the helper what is wanted, and starts or ends it with the work.
  Future<void> _tell() async {
    final api = _api;
    if (api == null || !ready) return;
    if (_folders.isEmpty && _agents.isEmpty) {
      _stop();
      computer = const HelperReport('off');
      notifyListeners();
      return;
    }
    if (_helper == null) {
      if (_starting) return;
      _starting = true;
      final turn = _turn;
      Helper? h;
      try {
        h = await _start();
      } on Exception catch (e) {
        diag('computer', 'the helper did not start: $e');
      } finally {
        _starting = false;
      }
      if (turn != _turn) {
        h?.close();
        unawaited(_tell());
        return;
      }
      if (h == null) return;
      _helper = h;
      h.lines.listen(_hear);
      unawaited(
        h.ended.then((_) {
          if (_helper != h) return;
          _helper = null;
          _again?.cancel();
          _again = Timer(const Duration(seconds: 15), _tell);
        }),
      );
    }
    final base = _dir ?? await getApplicationSupportDirectory();
    _helper?.send(
      jsonEncode({
        'url': '${api.base}',
        'token': api.key,
        'state_dir': '${base.path}/computer/$_seat',
        'shares': [for (final f in _folders) f.toJson()],
        if (_agents.isNotEmpty && _token.isNotEmpty)
          'computer': {
            'id': _id,
            'org_id': _orgId,
            'token': _token,
            'agents': _agents.toList(),
            'memory': memory,
            'cpus': cpus,
            'no_docker': !docker,
          },
      }),
    );
  }

  void _stop() {
    final h = _helper;
    _helper = null;
    h?.close();
  }

  void _hear(String line) {
    final Map<String, dynamic> j;
    try {
      j = jsonDecode(line) as Map<String, dynamic>;
    } on FormatException {
      return;
    }
    final r = HelperReport.fromJson(j, at: DateTime.now());
    if (j['type'] == 'computer') {
      computer = r;
    } else {
      final id = j['id'] as String? ?? '';
      _reports[id] = r;
      if (r.state == 'removed') {
        _folders.removeWhere((f) => f.id == id && f.removed);
        unawaited(_changed());
      }
      unawaited(_finishMoves());
    }
    notifyListeners();
  }

  /// The name as the agent sees it: what a folder may be called there, and
  /// no second one of the same name.
  @visibleForTesting
  static String nameFor(String path, Iterable<String> taken) {
    var base = path.split('/').lastWhere((p) => p.isNotEmpty, orElse: () => '');
    base = base.replaceAll(RegExp(r'[^\p{L}\p{N} ._()-]', unicode: true), '-');
    base = base.replaceFirst(RegExp(r'^[^\p{L}\p{N}]+', unicode: true), '').trim();
    if (base.isEmpty) base = 'Folder';
    if (base.runes.length > 70) base = String.fromCharCodes(base.runes.take(70)).trim();
    final used = {for (final t in taken) t.toLowerCase()};
    var name = base;
    for (var n = 2; used.contains(name.toLowerCase()); n++) {
      name = '$base $n';
    }
    return name;
  }

  /// Whether [path] is a folder one shares: not the whole disk, the home or
  /// what programs and keys lie in.
  @visibleForTesting
  static bool shareable(String path, String home) {
    if (path == '/' || home.isEmpty || path == home || home.startsWith('$path/')) return false;
    if (path.startsWith('$home/')) {
      final first = path.substring(home.length + 1).split('/').first;
      return !first.startsWith('.') && first.toLowerCase() != 'library';
    }
    return path.startsWith('/Volumes/') && path.split('/').length > 2 || path.startsWith('/Users/Shared/');
  }

  /// The folder as it really lies on the disk, or why it is none to share.
  Future<({String path, FolderRefusal? refusal})> look(String agentId, String picked) async {
    final path = await Directory(picked).resolveSymbolicLinks();
    final home = await Directory(debugHome ?? Platform.environment['HOME'] ?? '/').resolveSymbolicLinks();
    if (!shareable(path, home)) return (path: path, refusal: FolderRefusal.place);
    final twice = of(
      agentId,
    ).any((f) => f.path == path || f.path.startsWith('$path/') || path.startsWith('${f.path}/'));
    return (path: path, refusal: twice ? FolderRefusal.taken : null);
  }

  Future<void> share({
    required String agentId,
    required String agentName,
    required String path,
    required bool readOnly,
    required bool onComputer,
  }) async {
    if (onComputer) await bring(agentId);
    _folders.add(
      SharedFolder(
        id: _newId(),
        agentId: agentId,
        agentName: agentName,
        name: nameFor(path, of(agentId).map((f) => f.name)),
        path: path,
        readOnly: readOnly,
        onComputer: onComputer,
      ),
    );
    await _changed();
    // Said once more now that the folder is known here: an idle agent is
    // started anew and then has it.
    if (onComputer) await _api?.setAgentHost(agentId, _id);
  }

  /// Whether the agent may write in the folder.
  Future<void> mayWrite(SharedFolder f, bool write) async {
    final i = _folders.indexWhere((x) => x.id == f.id);
    if (i < 0) return;
    _folders[i] = f.change(readOnly: !write);
    await _changed();
    // As with a new folder: an idle agent is started anew and then knows.
    if (f.onComputer) await _api?.setAgentHost(f.agentId, _id);
  }

  /// Ends the sharing. A copy at covey is taken back; the folder stays as it
  /// is. An agent that was here for its folders alone goes back, unless
  /// [stay].
  Future<void> unshare(SharedFolder f, {bool stay = false}) async {
    final i = _folders.indexWhere((x) => x.id == f.id);
    if (i < 0) return;
    final last = f.onComputer && !of(f.agentId).any((x) => x.id != f.id && x.onComputer);
    if (last && !stay && carries(f.agentId)) await _release(f.agentId);
    if (f.onComputer) {
      _folders.removeAt(i);
    } else {
      _folders[i] = f.change(removed: true);
      _reports.remove(f.id);
    }
    await _changed();
  }

  /// Lets the people of this organisation use their own computers.
  Future<void> allow() async {
    await _api!.put('/org/access', {'personal_computers': true});
    allowed = true;
    notifyListeners();
  }

  /// Makes this computer the place the agent works on.
  Future<void> bring(String agentId) async {
    final api = _api!;
    if (_token.isEmpty) await _register(api);
    await api.setAgentHost(agentId, _id);
    _moving.remove(agentId);
    _agents.add(agentId);
    await _changed();
  }

  Future<void> _release(String agentId) async {
    await _api!.setAgentHost(agentId, null);
    _agents.remove(agentId);
    _moving.remove(agentId);
  }

  /// Moves the agent to covey: at once, leaving the folders of this computer
  /// behind, or — with [sync] — once they are there.
  Future<void> send(String agentId, {required bool sync}) async {
    final local = of(agentId).where((f) => f.onComputer).toList();
    if (!sync || local.isEmpty) {
      await _release(agentId);
      _folders.removeWhere((f) => f.agentId == agentId && f.onComputer);
      await _changed();
      return;
    }
    for (final f in local) {
      _folders[_folders.indexWhere((x) => x.id == f.id)] = f.change(onComputer: false);
      _reports.remove(f.id);
    }
    _moving.add(agentId);
    await _changed();
  }

  Future<void> _finishMoves() async {
    for (final a in _moving.toList()) {
      final folders = of(a).where((f) => !f.removed);
      if (folders.any((f) => f.onComputer || _reports[f.id]?.state != 'ok')) continue;
      _moving.remove(a);
      try {
        await _release(a);
        await _changed();
      } on ApiException catch (e) {
        // Tried again with the next word from the helper, or the next start.
        diag('computer', 'the agent did not move: ${e.message}');
        _moving.add(a);
        _later?.cancel();
        _later = Timer(const Duration(seconds: 15), () => unawaited(_finishMoves()));
      }
    }
  }

  Future<void> limit({String? memory, String? cpus, bool? docker}) async {
    this.memory = memory ?? this.memory;
    this.cpus = cpus ?? this.cpus;
    this.docker = docker ?? this.docker;
    await _changed();
  }

  static String _newId() {
    final b = sha256.convert(utf8.encode('${DateTime.now().microsecondsSinceEpoch}|${identityHashCode(Object())}'));
    final h = b.toString();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-4${h.substring(13, 16)}-8${h.substring(17, 20)}-${h.substring(20, 32)}';
  }

  @visibleForTesting
  void halt() {
    _turn++;
    _again?.cancel();
    _later?.cancel();
    _stop();
  }
}

/// How many files a folder holds and how large they are; counted up to just
/// past what covey keeps in step.
Future<({int files, int bytes})> measureFolder(String path) => compute(_measure, path);

const maxSyncFiles = 20000;
const maxSyncBytes = 10 * 1024 * 1024 * 1024;

({int files, int bytes}) _measure(String root) {
  var files = 0, bytes = 0;
  final dirs = [Directory(root)];
  while (dirs.isNotEmpty) {
    try {
      for (final e in dirs.removeLast().listSync(followLinks: false)) {
        if (e is Directory) dirs.add(e);
        if (e is File) {
          files++;
          bytes += e.statSync().size;
          if (files > maxSyncFiles * 5) return (files: files, bytes: bytes);
        }
      }
    } on FileSystemException {
      // Not readable for this person either.
    }
  }
  return (files: files, bytes: bytes);
}
