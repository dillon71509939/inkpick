// 동기화: 이 기기의 DB와 서버를 맞춘다. 로그인했을 때만 돈다.
//
// 한 번 도는 순서 (_run)
//   1) 올리기: 기기의 노트·폴더를 레코드로 바꾸고, 지난번과 달라진 것만 서버로 보낸다.
//   2) 받기:   서버에서 "N번 뒤에 바뀐 것"을 받아 DB에 반영한다.
//   올리기를 먼저 하므로, 같은 것을 양쪽에서 고쳤으면 이 기기의 것이 나중에 도착해 남는다.
//
// 언제 도나
//   · 노트를 저장할 때마다(2초 모아서)       ← AppDatabase.onLocalChange
//   · 서버가 "바뀌었다"고 알릴 때(WebSocket)  ← 웹이나 다른 기기에서 고쳤을 때
//   · 앱을 켰을 때, 설정에서 "지금 동기화"를 눌렀을 때
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';

import '../db/app_database.dart';
import '../models/models.dart';
import '../sync/sync_config.dart';
import '../sync/sync_records.dart';

/// 화면에 보여 줄 동기화 상태
class SyncStatus {
  final bool signedIn;
  final String email;
  final bool busy;
  final DateTime? lastSync;
  final String? error; // 마지막 시도가 실패했으면 그 이유

  const SyncStatus({this.signedIn = false, this.email = '', this.busy = false, this.lastSync, this.error});

  SyncStatus copyWith({bool? busy, DateTime? lastSync, String? error, bool clearError = false}) => SyncStatus(
        signedIn: signedIn,
        email: email,
        busy: busy ?? this.busy,
        lastSync: lastSync ?? this.lastSync,
        error: clearError ? null : (error ?? this.error),
      );
}

/// 서버가 거절했을 때(상태 번호와 서버가 준 말)
class SyncHttpException implements Exception {
  final int status;
  final String message;
  SyncHttpException(this.status, this.message);
  @override
  String toString() => message;
}

class SyncService {
  SyncService._();
  static final SyncService instance = SyncService._();

  final AppDatabase _db = AppDatabase.instance;
  final ValueNotifier<SyncStatus> status = ValueNotifier<SyncStatus>(const SyncStatus());

  /// 서버에서 받은 것으로 DB가 바뀔 때마다 1씩 오른다. 노트 목록과 홈이 이것을 보고 다시 읽는다.
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  String _token = '';
  String _device = '';
  int _since = 0;
  bool _running = false;
  bool _again = false; // 도는 중에 또 요청이 왔다
  Timer? _debounce;
  WebSocket? _socket;
  Timer? _reconnect;
  int _retry = 0;
  bool _googleReady = false;

  /// 필기 화면에 열려 있는 노트(uid → 화면이 들고 있는 바로 그 노트, 바뀌었을 때 부를 함수).
  /// 서버에서 온 변경을 DB에만 적으면 화면이 예전 내용으로 덮어써 버리므로, 화면의 노트에 직접 반영한다.
  final Map<String, ({Note note, void Function() onChange})> _open = <String, ({Note note, void Function() onChange})>{};

  // ------------------------------------------------------------ 시작과 로그인
  /// 앱을 켤 때 한 번 부른다.
  Future<void> init() async {
    _token = (await _db.getSetting('sync_token')) ?? '';
    _since = int.tryParse((await _db.getSetting('sync_since')) ?? '') ?? 0;
    var device = await _db.getSetting('sync_device');
    if (device == null || device.isEmpty) {
      device = 'app-${newUid().substring(0, 8)}';
      await _db.setSetting('sync_device', device);
    }
    _device = device;
    _db.onLocalChange = poke;
    if (_token.isNotEmpty) {
      status.value = SyncStatus(signedIn: true, email: (await _db.getSetting('sync_email')) ?? '');
      poke(Duration.zero);
      _connect();
    }
  }

  bool get signedIn => _token.isNotEmpty;

  /// 구글 계정으로 로그인한다. 잘되면 null, 아니면 보여 줄 말.
  Future<String?> signInWithGoogle() async {
    try {
      final google = GoogleSignIn.instance;
      if (!_googleReady) {
        await google.initialize(serverClientId: kGoogleServerClientId);
        _googleReady = true;
      }
      final account = await google.authenticate();
      final idToken = account.authentication.idToken;
      if (idToken == null) return '구글에서 로그인 확인서를 받지 못했습니다.';
      final res = await _request('POST', '/api/auth/google', body: <String, dynamic>{'idToken': idToken}, auth: false);
      final user = Map<String, dynamic>.from(res['user'] as Map);
      final email = (user['email'] as String?) ?? '';
      // 다른 계정으로 바꿔 들어왔으면 처음부터 다시 맞춘다
      if (email != (await _db.getSetting('sync_email'))) {
        await _db.clearShadow();
        _since = 0;
        await _db.setSetting('sync_since', '0');
      }
      _token = res['token'] as String;
      await _db.setSetting('sync_token', _token);
      await _db.setSetting('sync_email', email);
      status.value = SyncStatus(signedIn: true, email: email);
      poke(Duration.zero);
      _connect();
      return null;
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) return '로그인을 취소했습니다.';
      debugPrint('구글 로그인 실패: ${e.code} ${e.description}');
      return '구글 로그인에 실패했습니다. (${e.code.name})';
    } on SyncHttpException catch (e) {
      return e.message;
    } catch (e) {
      debugPrint('로그인 실패: $e');
      return '서버에 연결하지 못했습니다. 인터넷 연결을 확인해 주세요.';
    }
  }

  /// 로그아웃. 기기의 노트는 그대로 둔다.
  Future<void> signOut() async {
    _token = '';
    _debounce?.cancel();
    _reconnect?.cancel();
    await _socket?.close();
    _socket = null;
    await _db.setSetting('sync_token', '');
    status.value = const SyncStatus();
    try {
      if (_googleReady) await GoogleSignIn.instance.signOut();
    } catch (_) {
      // 구글 쪽 로그아웃이 실패해도 이 앱에서는 이미 로그아웃됐다
    }
  }

  // ------------------------------------------------------------ 필기 화면과의 약속
  void attach(Note note, void Function() onChange) => _open[note.uid] = (note: note, onChange: onChange);

  void detach(Note note) => _open.remove(note.uid);

  // ------------------------------------------------------------ 돌리기
  /// "맞출 것이 생겼다". 잠깐 모았다가 한 번에 돈다.
  void poke([Duration delay = const Duration(seconds: 2)]) {
    if (!signedIn) return;
    _debounce?.cancel();
    _debounce = Timer(delay, () => unawaited(sync()));
  }

  /// 지금 한 번 맞춘다. 이미 도는 중이면 끝난 뒤 한 번 더 돈다.
  Future<void> sync() async {
    if (!signedIn) return;
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    status.value = status.value.copyWith(busy: true);
    try {
      await _run();
      status.value = status.value.copyWith(busy: false, lastSync: DateTime.now(), clearError: true);
    } on SyncHttpException catch (e) {
      if (e.status == 401) {
        await signOut(); // 로그인이 만료됐다
        status.value = const SyncStatus(error: '로그인이 만료됐습니다. 다시 로그인해 주세요.');
      } else {
        status.value = status.value.copyWith(busy: false, error: e.message);
      }
    } catch (e) {
      debugPrint('동기화 실패: $e');
      status.value = status.value.copyWith(busy: false, error: '서버에 연결하지 못했습니다.');
    } finally {
      _running = false;
      if (_again) {
        _again = false;
        poke(const Duration(milliseconds: 300));
      }
    }
  }

  Future<void> _run() async {
    // ---- 1) 올리기
    final subjects = await _db.subjects();
    final uidOfFolder = <int, String>{
      for (final s in subjects)
        if (s.id != null) s.id!: s.uid
    };
    final local = <SyncRecord>[
      for (final s in subjects) folderRecord(s),
      for (final n in await _db.allNotes()) ...noteRecords(n, n.subjectId == null ? null : uidOfFolder[n.subjectId]),
    ];
    final changes = changesToPush(local, await _db.shadow());
    for (var i = 0; i < changes.length; i += 400) {
      final batch = changes.sublist(i, i + 400 > changes.length ? changes.length : i + 400);
      await _request('POST', '/api/sync', body: <String, dynamic>{
        'device': _device,
        'records': <Map<String, dynamic>>[for (final r in batch) r.toJson()],
      });
      // 서버가 받았다고 한 것만 그림자에 적는다(중간에 끊기면 다음에 나머지를 다시 올린다)
      await _db.updateShadow(
        set: [
          for (final r in batch)
            if (!r.deleted) (kind: r.kind, id: r.id, noteUid: r.noteId, hash: r.hash)
        ],
        remove: [
          for (final r in batch)
            if (r.deleted) r.key
        ],
      );
    }

    // ---- 2) 받기
    while (true) {
      final res = await _request('GET', '/api/sync?since=$_since&limit=1000');
      final records = <SyncRecord>[
        for (final j in (res['records'] as List? ?? const <Object?>[])) SyncRecord.fromJson(Map<String, dynamic>.from(j as Map))
      ];
      await _apply(records);
      for (final r in records) {
        if (r.seq > _since) _since = r.seq;
      }
      await _db.setSetting('sync_since', '$_since');
      if (res['more'] != true) break;
    }
  }

  /// 서버에서 받은 레코드들을 DB(와 열려 있는 노트)에 반영한다.
  Future<void> _apply(List<SyncRecord> records) async {
    if (records.isEmpty) return;
    var dirty = false; // DB가 실제로 바뀌었는가
    final shadow = await _db.shadow();
    final set = <({String kind, String id, String? noteUid, String hash})>[];
    final remove = <String>[];
    void remember(SyncRecord r) {
      if (r.deleted) {
        remove.add(r.key);
      } else {
        set.add((kind: r.kind, id: r.id, noteUid: r.noteId, hash: r.hash));
      }
    }

    // 이미 같은 내용이면 건너뛴다(내가 방금 올린 것이 되돌아온 경우가 대부분이다)
    bool same(SyncRecord r) => !r.deleted && shadow[r.key]?.hash == r.hash;

    // ---- 폴더 먼저(노트가 폴더를 가리키므로)
    var subjects = await _db.subjects();
    for (final r in records.where((SyncRecord r) => r.kind == 'folder')) {
      if (same(r)) continue;
      Subject? mine;
      for (final s in subjects) {
        if (s.uid == r.id) mine = s;
      }
      if (r.deleted) {
        final id = mine?.id;
        if (id != null) await _db.deleteFromSync(subjectId: id);
        dirty = dirty || id != null;
      } else {
        final name = (r.data['name'] as String?) ?? '';
        if (mine == null) {
          // 두 기기에서 같은 이름의 폴더를 따로 만들었으면 하나로 합친다
          for (final s in subjects) {
            if (s.name == name) mine = s;
          }
          if (mine != null) remove.add('folder/${mine.uid}');
        }
        final target = mine ?? Subject(name: name);
        target
          ..uid = r.id
          ..name = name
          ..aliases = <String>[for (final a in (r.data['aliases'] as List? ?? const <Object?>[])) a as String]
          ..color = (r.data['color'] as num?)?.toInt() ?? target.color;
        await _db.saveSubjectFromSync(target);
        dirty = true;
      }
      remember(r);
      subjects = await _db.subjects();
    }
    final folderId = <String, int>{
      for (final s in subjects)
        if (s.id != null) s.uid: s.id!
    };

    // ---- 노트별로 모아서
    final byNote = <String, List<SyncRecord>>{};
    for (final r in records) {
      if (r.kind == 'folder') continue;
      final uid = r.kind == 'note' ? r.id : r.noteId;
      if (uid == null) continue;
      byNote.putIfAbsent(uid, () => <SyncRecord>[]).add(r);
    }
    for (final entry in byNote.entries) {
      final uid = entry.key;
      final open = _open[uid];
      final existing = open?.note ?? await _db.noteByUid(uid);

      // 노트가 완전히 지워졌다
      if (entry.value.any((SyncRecord r) => r.kind == 'note' && r.deleted)) {
        final id = existing?.id;
        if (id != null && open == null) await _db.deleteFromSync(noteId: id);
        dirty = dirty || id != null;
        for (final e in shadow.entries) {
          if (e.key == 'note/$uid' || e.value.noteUid == uid) remove.add(e.key);
        }
        continue;
      }

      final note = existing ?? Note(uid: uid);
      var changed = false;
      for (final r in entry.value) {
        if (same(r)) continue;
        if (applyToNote(note, r, (String f) => folderId[f])) changed = true;
        remember(r);
      }
      if (changed) {
        await _db.saveFromSync(note);
        dirty = true;
        open?.onChange(); // 필기 화면이 열려 있으면 바로 다시 그리게 한다
      }
    }
    await _db.updateShadow(set: set, remove: remove);
    if (dirty) revision.value++;
  }

  // ------------------------------------------------------------ 서버와 말하기
  Future<Map<String, dynamic>> _request(String method, String path, {Map<String, dynamic>? body, bool auth = true}) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.openUrl(method, Uri.parse('$kSyncServer$path'));
      req.headers.contentType = ContentType.json;
      if (auth) req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
      if (body != null) req.add(utf8.encode(jsonEncode(body)));
      final res = await req.close().timeout(const Duration(seconds: 40));
      final text = await res.transform(utf8.decoder).join();
      Map<String, dynamic> json;
      try {
        json = Map<String, dynamic>.from(jsonDecode(text) as Map);
      } catch (_) {
        json = <String, dynamic>{};
      }
      if (res.statusCode != 200) {
        throw SyncHttpException(res.statusCode, (json['error'] as String?) ?? '서버 오류입니다. (${res.statusCode})');
      }
      return json;
    } finally {
      client.close();
    }
  }

  /// 서버가 먼저 말할 수 있는 통로. "바뀌었다"는 알림이 오면 받으러 간다.
  Future<void> _connect() async {
    _reconnect?.cancel();
    if (!signedIn || _socket != null) return;
    try {
      final res = await _request('POST', '/api/ws-ticket');
      // 서버가 로그인을 연장해 줬으면 새 토큰으로 바꿔 둔다(쓰는 동안에는 30일이 지나도 로그인이 풀리지 않는다)
      final fresh = res['token'];
      if (fresh is String && fresh.isNotEmpty) {
        _token = fresh;
        await _db.setSetting('sync_token', fresh);
      }
      final url = '${kSyncServer.replaceFirst('http', 'ws')}/ws?ticket=${res['ticket']}';
      final socket = await WebSocket.connect(url).timeout(const Duration(seconds: 15));
      socket.pingInterval = const Duration(seconds: 25);
      _socket = socket;
      _retry = 0;
      socket.listen(
        (Object? message) {
          try {
            final m = Map<String, dynamic>.from(jsonDecode(message as String) as Map);
            final latest = (m['latest'] as num?)?.toInt() ?? 0;
            if (latest > _since && m['device'] != _device) poke(const Duration(milliseconds: 200));
          } catch (_) {
            // 알 수 없는 말은 넘긴다
          }
        },
        onDone: _lost,
        onError: (Object _) => _lost(),
        cancelOnError: true,
      );
    } catch (_) {
      _lost();
    }
  }

  /// 연결이 끊겼다: 간격을 늘려 가며 다시 붙는다(최대 1분).
  void _lost() {
    _socket = null;
    if (!signedIn) return;
    final wait = Duration(seconds: _retry >= 6 ? 60 : (1 << _retry));
    _retry++;
    _reconnect?.cancel();
    _reconnect = Timer(wait, () {
      unawaited(_connect());
      poke(Duration.zero); // 끊겨 있던 동안 빠진 것을 받는다
    });
  }
}
