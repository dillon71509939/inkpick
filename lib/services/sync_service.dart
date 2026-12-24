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
import '../models/rec.dart';
import 'llm_service.dart';
import 'secret_store.dart';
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

/// 남이 나와 공유한 노트의 정보
class SharedNote {
  final String role; // 'edit' | 'view'
  final String ownerName;
  final String ownerEmail;
  const SharedNote({required this.role, required this.ownerName, required this.ownerEmail});

  bool get canEdit => role != 'view';
  String get owner => ownerName.isNotEmpty ? ownerName : ownerEmail;

  Map<String, dynamic> toJson() => <String, dynamic>{'role': role, 'name': ownerName, 'email': ownerEmail};
  factory SharedNote.fromJson(Map<String, dynamic> j) => SharedNote(
        role: (j['role'] as String?) ?? 'edit',
        ownerName: (j['name'] as String?) ?? '',
        ownerEmail: (j['email'] as String?) ?? '',
      );
}

/// 이메일로 받고 아직 답하지 않은 초대. 수락하기 전에는 노트의 제목만 안다.
class Invite {
  final String noteId;
  final String title;
  final String role; // 'edit' | 'view'
  final String ownerName;
  final String ownerEmail;
  const Invite({required this.noteId, required this.title, required this.role, required this.ownerName, required this.ownerEmail});

  String get owner => ownerName.isNotEmpty ? ownerName : ownerEmail;

  factory Invite.fromJson(Map<String, dynamic> j) {
    final owner = Map<String, dynamic>.from((j['owner'] as Map?) ?? const <String, dynamic>{});
    return Invite(
      noteId: (j['noteId'] as String?) ?? '',
      title: (j['title'] as String?) ?? '',
      role: (j['role'] as String?) ?? 'edit',
      ownerName: (owner['name'] as String?) ?? '',
      ownerEmail: (owner['email'] as String?) ?? '',
    );
  }
}

/// 같은 노트를 지금 보고 있는 다른 사람(다른 기기)
class Peer {
  final int id; // 연결 번호(한 사람이 기기 둘로 보면 둘로 온다)
  final String name;
  final String email;
  final double? x; // 종이 위의 커서 자리. 없으면 null
  final double? y;
  final bool typing;
  const Peer({required this.id, required this.name, required this.email, this.x, this.y, this.typing = false});

  String get label => name.isNotEmpty ? name : email;
}

/// 노트의 공유 설정(공유 창에 보여 준다)
class ShareInfo {
  final String role; // 내 권한: 'owner' | 'edit' | 'view'
  final String ownerName;
  final String ownerEmail;
  final bool linkOn;
  final String linkRole;
  final String linkToken; // 주인에게만 온다
  final List<({String email, String name, String role, bool joined, bool pending})> members;
  const ShareInfo({
    required this.role,
    required this.ownerName,
    required this.ownerEmail,
    required this.linkOn,
    required this.linkRole,
    required this.linkToken,
    required this.members,
  });

  bool get isOwner => role == 'owner';
  String get linkUrl => linkToken.isEmpty ? '' : '$kSyncServer/?join=$linkToken';

  factory ShareInfo.fromJson(Map<String, dynamic> j) {
    final owner = Map<String, dynamic>.from((j['owner'] as Map?) ?? const <String, dynamic>{});
    final link = Map<String, dynamic>.from((j['link'] as Map?) ?? const <String, dynamic>{});
    return ShareInfo(
      role: (j['role'] as String?) ?? 'view',
      ownerName: (owner['name'] as String?) ?? '',
      ownerEmail: (owner['email'] as String?) ?? '',
      linkOn: link['on'] == true,
      linkRole: (link['role'] as String?) ?? 'edit',
      linkToken: (link['token'] as String?) ?? '',
      members: [
        for (final m in (j['members'] as List? ?? const <Object?>[]))
          (
            email: ((m as Map)['email'] as String?) ?? '',
            name: (m['name'] as String?) ?? '',
            role: (m['role'] as String?) ?? 'edit',
            joined: m['joined'] == true,
            pending: m['pending'] == true, // 초대했지만 아직 수락하지 않았다
          )
      ],
    );
  }
}

/// 초대 링크나 그 안의 글자에서 토큰만 꺼낸다. "https://…/?join=abc" → "abc", "abc" → "abc"
String joinTokenOf(String input) {
  final text = input.trim();
  final at = text.indexOf('join=');
  final token = at < 0 ? text : text.substring(at + 5);
  final end = token.indexOf(RegExp(r'[&#\s]'));
  return end < 0 ? token : token.substring(0, end);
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

  /// 남이 나와 공유한 노트(uid → 권한과 주인), 내가 공유한 노트의 uid. 서버가 받을 때마다 통째로 알려 준다.
  Map<String, SharedNote> _sharedWithMe = <String, SharedNote>{};
  Set<String> _sharedByMe = <String>{};

  /// 받고 아직 답하지 않은 초대들(노트 목록 위에 보여 준다)
  final ValueNotifier<List<Invite>> invites = ValueNotifier<List<Invite>>(const <Invite>[]);

  /// 공유 상태가 바뀔 때마다 1씩 오른다(목록의 "공유" 표시, 필기 화면의 권한이 이것을 본다).
  final ValueNotifier<int> sharesRevision = ValueNotifier<int>(0);

  /// 열려 있는 노트를 같이 보고 있는 사람들
  final ValueNotifier<List<Peer>> peers = ValueNotifier<List<Peer>>(const <Peer>[]);
  final Map<int, Peer> _peers = <int, Peer>{};
  String? _presenceNote; // 내가 지금 보고 있다고 알린 노트

  /// 키보드로 쓴 줄을 고칠 때, 고치기 전에 보던 글(레코드 id → 글). 올릴 때 같이 보내면
  /// 그 사이 다른 사람이 같은 줄을 고쳤어도 서버가 둘을 합친다. 올린 뒤에는 지운다.
  final Map<String, String> _lineBase = <String, String>{};

  /// 공유가 끝났는데 화면에 열려 있어서 아직 못 지운 노트. 닫히면 지운다. 그동안은 올리지 않는다.
  final Set<String> _orphaned = <String>{};

  /// 필기 화면에 열려 있는 노트(uid → 화면이 들고 있는 바로 그 노트, 바뀌었을 때 부를 함수).
  /// 서버에서 온 변경을 DB에만 적으면 화면이 예전 내용으로 덮어써 버리므로, 화면의 노트에 직접 반영한다.
  final Map<String, ({Note note, void Function() onChange})> _open = <String, ({Note note, void Function() onChange})>{};

  // ------------------------------------------------------------ 시작과 로그인
  /// 앱을 켤 때 한 번 부른다.
  Future<void> init() async {
    _token = await SecretStore.read('sync_token');
    _since = int.tryParse((await _db.getSetting('sync_since')) ?? '') ?? 0;
    var device = await _db.getSetting('sync_device');
    if (device == null || device.isEmpty) {
      device = 'app-${newUid().substring(0, 8)}';
      await _db.setSetting('sync_device', device);
    }
    _device = device;
    _db.onLocalChange = poke;
    _loadShares(await _db.getSetting('sync_shares'));
    LlmService.serverCall = _llmCall;
    serverLlm.value = _token.isNotEmpty && (await _db.getSetting('server_llm')) == '1';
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
        _sharedWithMe = <String, SharedNote>{};
        _sharedByMe = <String>{};
        await _db.setSetting('sync_shares', '');
        await _db.clearShadow();
        _since = 0;
        await _db.setSetting('sync_since', '0');
      }
      _token = res['token'] as String;
      await SecretStore.write('sync_token', _token);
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
    _peers.clear();
    peers.value = const <Peer>[];
    invites.value = const <Invite>[];
    await SecretStore.write('sync_token', '');
    serverLlm.value = false;
    status.value = const SyncStatus();
    try {
      if (_googleReady) await GoogleSignIn.instance.signOut();
    } catch (_) {
      // 구글 쪽 로그아웃이 실패해도 이 앱에서는 이미 로그아웃됐다
    }
  }

  /// 계정을 지운다: 서버에 있는 내 노트·공유·사용 기록이 모두 지워지고 되돌릴 수 없다.
  /// 이 기기에 있는 노트는 그대로 남는다(로그인하지 않은 상태로 돌아간다).
  Future<void> deleteAccount() async {
    final email = status.value.email;
    await _request('DELETE', '/api/me', body: <String, dynamic>{'confirm': email});
    await signOut();
  }

  // ------------------------------------------------------------ AI 대신 불러 주기
  /// 로그인한 계정으로 서버의 AI를 쓸 수 있는가(서버에 키가 있고 로그인돼 있음).
  final ValueNotifier<bool> serverLlm = ValueNotifier<bool>(false);

  /// 서버에 AI가 켜져 있는지 물어 기억해 둔다(로그인하거나 다시 연결될 때마다).
  Future<void> refreshServerLlm() async {
    if (!signedIn) return;
    try {
      final info = await _request('GET', '/api/llm');
      final on = info['enabled'] == true;
      await _db.setSetting('server_llm', on ? '1' : '0');
      serverLlm.value = on;
    } catch (_) {
      // 못 물어봤으면 지난 값을 그대로 쓴다
    }
  }

  Future<String> _llmCall(String task, String text) async {
    if (!signedIn) throw const LlmServerException('로그인이 필요합니다');
    try {
      final res = await _request('POST', '/api/llm', body: <String, dynamic>{'task': task, 'text': text}, timeout: const Duration(seconds: 70));
      final out = res['text'];
      if (out is! String || out.isEmpty) throw const LlmServerException('응답에 내용이 없습니다');
      return out;
    } on SyncHttpException catch (e) {
      throw LlmServerException(e.message);
    }
  }

  // ------------------------------------------------------------ 녹음을 글로
  /// 녹음 기록이 서버에서 온 것으로 바뀔 때마다 1씩 오른다(녹음 화면이 다시 읽는다).
  final ValueNotifier<int> recRevision = ValueNotifier<int>(0);

  /// 서버가 "변환이 끝났다"고 알려 온 작업 번호. 녹음 서비스가 듣고 결과를 받으러 간다.
  final ValueNotifier<String> sttDone = ValueNotifier<String>('');

  /// 변환을 쓸 수 있는지와 이번 달에 쓴 시간. 로그인하지 않았으면 null.
  Future<Map<String, dynamic>?> sttInfo() async {
    if (!signedIn) return null;
    return _request('GET', '/api/stt');
  }

  /// 녹음 파일을 서버로 올려 변환을 맡긴다. 돌려주는 것은 작업 번호.
  /// 파일은 통째로 읽지 않고 흘려 보낸다(한 시간짜리 녹음은 수십 MB다).
  Future<String> sttSubmit(File file, {required int seconds, List<String> keywords = const <String>[]}) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final kw = keywords.where((String k) => k.trim().isNotEmpty).take(50).join(',');
      final uri = Uri.parse('$kSyncServer/api/stt').replace(queryParameters: <String, String>{'seconds': '$seconds', if (kw.isNotEmpty) 'kw': kw});
      final req = await client.postUrl(uri);
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
      req.headers.set(HttpHeaders.contentTypeHeader, 'audio/mp4');
      req.contentLength = await file.length();
      await req.addStream(file.openRead());
      final res = await req.close().timeout(const Duration(minutes: 10));
      final text = await res.transform(utf8.decoder).join();
      Map<String, dynamic> json;
      try {
        json = Map<String, dynamic>.from(jsonDecode(text) as Map);
      } catch (_) {
        json = <String, dynamic>{};
      }
      if (res.statusCode != 200 || json['id'] is! String) {
        throw SyncHttpException(res.statusCode, (json['error'] as String?) ?? '녹음을 올리지 못했습니다. (${res.statusCode})');
      }
      return json['id'] as String;
    } finally {
      client.close();
    }
  }

  /// 변환 작업이 어떻게 됐는지 묻는다: {status: working | done | error, segments?, error?}
  Future<Map<String, dynamic>> sttResult(String jobId) => _request('GET', '/api/stt/$jobId');

  // ------------------------------------------------------------ 필기 화면과의 약속
  /// 노트의 그림이 바뀐 횟수. 필기 화면이 "그림을 다시 읽어야 하나"를 이것으로 안다.
  final Map<String, int> _imageVersion = <String, int>{};
  int imageVersion(String noteUid) => _imageVersion[noteUid] ?? 0;

  void attach(Note note, void Function() onChange) {
    _open[note.uid] = (note: note, onChange: onChange);
    _setPresence(note.uid);
  }

  void detach(Note note) {
    _open.remove(note.uid);
    if (_presenceNote == note.uid) _setPresence(null);
    // 공유가 끝난 노트였으면 이제 기기에서 치운다
    if (_orphaned.contains(note.uid)) unawaited(_dropLocal(note.uid));
  }

  // ------------------------------------------------------------ 공유
  /// 남이 나와 공유한 노트면 그 정보, 내 노트면 null
  SharedNote? sharedWithMe(String uid) => _sharedWithMe[uid];

  /// 공유 중인 노트인가(내가 공유했거나 공유받았거나)
  bool isShared(String uid) => _sharedWithMe.containsKey(uid) || _sharedByMe.contains(uid);

  /// 공유가 끝나서 곧 치워질 노트인가(화면에 열려 있는 동안만 참)
  bool isOrphaned(String uid) => _orphaned.contains(uid);

  /// 키보드로 쓴 줄을 고치기 전의 글을 알려 둔다(필기 화면이 입력 칸을 닫을 때 부른다).
  void rememberLineBase(String noteUid, int row, String before) {
    _lineBase.putIfAbsent(lineRecordId(noteUid, row), () => before);
  }

  Future<ShareInfo> shareInfo(String uid) async => ShareInfo.fromJson(await _request('GET', '/api/notes/$uid/share'));

  /// 초대 링크를 켜거나 끄고 권한을 정한다. [renew]면 새 링크를 만든다.
  Future<ShareInfo> setLink(String uid, {required bool on, String? role, bool renew = false}) async {
    final info = ShareInfo.fromJson(await _request('POST', '/api/notes/$uid/share', body: <String, dynamic>{
      'on': on,
      if (role != null) 'role': role,
      if (renew) 'renew': true,
    }));
    poke(Duration.zero);
    return info;
  }

  /// 이메일로 초대하거나, 이미 있는 사람의 권한을 바꾼다.
  Future<ShareInfo> invite(String uid, String email, String role) async {
    final info = ShareInfo.fromJson(
      await _request('POST', '/api/notes/$uid/members', body: <String, dynamic>{'email': email, 'role': role}),
    );
    poke(Duration.zero);
    return info;
  }

  /// 내보낸다(주인). 돌려주는 값은 바뀐 공유 설정.
  Future<ShareInfo> removeMember(String uid, String email) async {
    final info = ShareInfo.fromJson(await _request('DELETE', '/api/notes/$uid/members', body: <String, dynamic>{'email': email}));
    poke(Duration.zero);
    return info;
  }

  /// 공유받은 노트에서 나간다. 기기에서도 치운다.
  Future<void> leave(String uid) async {
    await _request('DELETE', '/api/notes/$uid/members', body: <String, dynamic>{'email': status.value.email});
    _sharedWithMe.remove(uid);
    await _saveShares();
    if (_open.containsKey(uid)) {
      _orphaned.add(uid);
    } else {
      await _dropLocal(uid);
    }
    sharesRevision.value++;
  }

  /// 받은 초대를 수락하거나 거절한다. 잘되면 null, 아니면 보여 줄 말.
  Future<String?> answerInvite(String noteId, {required bool accept}) async {
    try {
      await _request('POST', '/api/invites/$noteId/${accept ? 'accept' : 'decline'}');
      invites.value = <Invite>[
        for (final i in invites.value)
          if (i.noteId != noteId) i
      ];
      await sync(); // 수락했으면 노트를 받아 온다
      return null;
    } on SyncHttpException catch (e) {
      poke(Duration.zero); // 주인이 그 사이 취소했으면 목록에서 사라진다
      return e.message;
    } catch (_) {
      return '서버에 연결하지 못했습니다.';
    }
  }

  /// 초대 링크(또는 그 안의 글자)로 노트에 들어간다. 잘되면 null, 아니면 보여 줄 말.
  Future<String?> join(String link) async {
    final token = joinTokenOf(link);
    if (token.length < 16) return '초대 링크를 확인해 주세요.';
    try {
      await _request('POST', '/api/join', body: <String, dynamic>{'token': token});
      await sync();
      return null;
    } on SyncHttpException catch (e) {
      return e.message;
    } catch (_) {
      return '서버에 연결하지 못했습니다.';
    }
  }

  void _loadShares(String? saved) {
    if (saved == null || saved.isEmpty) return;
    try {
      final j = Map<String, dynamic>.from(jsonDecode(saved) as Map);
      _sharedWithMe = <String, SharedNote>{
        for (final e in Map<String, dynamic>.from(j['withMe'] as Map).entries)
          e.key: SharedNote.fromJson(Map<String, dynamic>.from(e.value as Map))
      };
      _sharedByMe = <String>{for (final v in (j['byMe'] as List? ?? const <Object?>[])) v as String};
    } catch (_) {
      // 저장해 둔 값이 깨졌으면 다음 동기화 때 서버에서 다시 받는다
    }
  }

  Future<void> _saveShares() => _db.setSetting(
        'sync_shares',
        jsonEncode(<String, dynamic>{
          'withMe': <String, dynamic>{for (final e in _sharedWithMe.entries) e.key: e.value.toJson()},
          'byMe': _sharedByMe.toList(),
        }),
      );

  /// 서버가 알려 준 공유 상태를 반영한다. 더는 공유받지 않는 노트는 기기에서 치운다.
  Future<void> _applyShares(Map<String, dynamic> shares) async {
    final withMe = <String, SharedNote>{};
    for (final v in (shares['withMe'] as List? ?? const <Object?>[])) {
      final m = Map<String, dynamic>.from(v as Map);
      final owner = Map<String, dynamic>.from((m['owner'] as Map?) ?? const <String, dynamic>{});
      withMe[m['noteId'] as String] = SharedNote(
        role: (m['role'] as String?) ?? 'edit',
        ownerName: (owner['name'] as String?) ?? '',
        ownerEmail: (owner['email'] as String?) ?? '',
      );
    }
    final byMe = <String>{for (final v in (shares['byMe'] as List? ?? const <Object?>[])) (v as Map)['noteId'] as String};
    invites.value = <Invite>[
      for (final v in (shares['invites'] as List? ?? const <Object?>[])) Invite.fromJson(Map<String, dynamic>.from(v as Map))
    ];
    final gone = <String>[for (final uid in _sharedWithMe.keys) if (!withMe.containsKey(uid)) uid];
    final changed = gone.isNotEmpty ||
        withMe.length != _sharedWithMe.length ||
        byMe.length != _sharedByMe.length ||
        !byMe.containsAll(_sharedByMe) ||
        withMe.entries.any((e) => _sharedWithMe[e.key]?.role != e.value.role);
    _sharedWithMe = withMe;
    _sharedByMe = byMe;
    for (final uid in gone) {
      final open = _open[uid];
      if (open != null) {
        _orphaned.add(uid); // 열려 있으면 닫힐 때 치운다
        open.onChange();
      } else {
        await _dropLocal(uid);
      }
    }
    if (changed) {
      await _saveShares();
      sharesRevision.value++;
      if (gone.isNotEmpty) revision.value++;
    }
  }

  /// 공유가 끝난 노트를 기기에서 지운다. 서버에는 아무것도 보내지 않는다(주인의 노트는 그대로다).
  Future<void> _dropLocal(String uid) async {
    _orphaned.remove(uid);
    final note = await _db.noteByUid(uid);
    final id = note?.id;
    if (id != null) await _db.deleteFromSync(noteId: id);
    final shadow = await _db.shadow();
    await _db.updateShadow(
      set: const [],
      remove: [
        for (final e in shadow.entries)
          if (e.key == 'note/$uid' || e.value.noteUid == uid) e.key
      ],
    );
    revision.value++;
  }

  // ------------------------------------------------------------ 같이 보는 사람
  void _send(Map<String, dynamic> message) {
    try {
      _socket?.add(jsonEncode(message));
    } catch (_) {
      // 끊긴 연결이면 다시 붙을 때 알린다
    }
  }

  void _setPresence(String? uid) {
    _presenceNote = uid;
    _peers.clear();
    peers.value = const <Peer>[];
    _send(<String, dynamic>{'type': 'presence', 'note': uid});
  }

  /// 내 펜(커서)이 종이의 어디에 있는지 같이 보는 사람들에게 알린다.
  void sendCursor(String uid, double x, double y, {bool typing = false}) {
    if (_presenceNote != uid) return;
    _send(<String, dynamic>{'type': 'presence', 'note': uid, 'x': x, 'y': y, 'typing': typing});
  }

  void _onPresence(Map<String, dynamic> m) {
    final id = (m['id'] as num?)?.toInt();
    if (id == null) return;
    if (m['gone'] == true || m['note'] != _presenceNote) {
      _peers.remove(id);
    } else {
      final user = Map<String, dynamic>.from((m['user'] as Map?) ?? const <String, dynamic>{});
      _peers[id] = Peer(
        id: id,
        name: (user['name'] as String?) ?? '',
        email: (user['email'] as String?) ?? '',
        x: (m['x'] as num?)?.toDouble(),
        y: (m['y'] as num?)?.toDouble(),
        typing: m['typing'] == true,
      );
    }
    peers.value = _peers.values.toList();
  }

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
      for (final r in await _db.allRecs()) recRecord(r),
    ];
    final shadow = await _db.shadow();
    var changes = changesToPush(local, shadow);
    // 공유받은 노트를 이 기기에서 지웠으면: 서버에 "지웠다"를 보내지 않고(주인의 노트가 지워지면 안 된다) 그 노트에서 나간다
    final leaving = <String>{
      for (final uid in _sharedWithMe.keys)
        if (shadow.containsKey('note/$uid') && changes.any((SyncRecord r) => r.kind == 'note' && r.id == uid && r.deleted)) uid
    };
    for (final uid in leaving) {
      try {
        await _request('DELETE', '/api/notes/$uid/members', body: <String, dynamic>{'email': status.value.email});
      } on SyncHttpException catch (_) {
        // 이미 내보내졌거나 노트가 없어졌다: 어느 쪽이든 기기에서는 치운다
      }
      _sharedWithMe.remove(uid);
      await _dropLocal(uid);
    }
    if (leaving.isNotEmpty) {
      await _saveShares();
      sharesRevision.value++;
    }
    // 올리지 않는 것: 방금 나간 노트, 공유가 끝난 노트, 보기만 할 수 있는 노트
    bool skip(SyncRecord r) {
      final uid = r.kind == 'note' ? r.id : r.noteId;
      if (uid == null) return false;
      return leaving.contains(uid) || _orphaned.contains(uid) || _sharedWithMe[uid]?.canEdit == false;
    }

    changes = <SyncRecord>[
      for (final r in changes)
        if (!skip(r)) r
    ];
    for (var i = 0; i < changes.length; i += 400) {
      final batch = changes.sublist(i, i + 400 > changes.length ? changes.length : i + 400);
      await _request('POST', '/api/sync', body: <String, dynamic>{
        'device': _device,
        'caps': const <String>['image', 'rec'], // 이 앱이 아는 종류(서버는 안다고 밝힌 종류만 주고받는다)
        'records': <Map<String, dynamic>>[
          for (final r in batch)
            <String, dynamic>{
              ...r.toJson(),
              // 고치기 전에 보던 글을 같이 보낸다: 그 사이 다른 사람이 같은 줄을 고쳤으면 서버가 합친다
              if (r.kind == 'line' && !r.deleted && _lineBase.containsKey(r.id)) 'base': _lineBase[r.id],
            }
        ],
      });
      for (final r in batch) {
        _lineBase.remove(r.id);
      }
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
      final res = await _request('GET', '/api/sync?since=$_since&limit=1000&caps=image,rec');
      final records = <SyncRecord>[
        for (final j in (res['records'] as List? ?? const <Object?>[])) SyncRecord.fromJson(Map<String, dynamic>.from(j as Map))
      ];
      await _apply(records);
      for (final r in records) {
        if (r.seq > _since) _since = r.seq;
      }
      await _db.setSetting('sync_since', '$_since');
      final shares = res['shares'];
      if (shares is Map) await _applyShares(Map<String, dynamic>.from(shares));
      if (res['more'] != true) break;
    }
  }

  /// 서버에서 받은 레코드들을 DB(와 열려 있는 노트)에 반영한다.
  Future<void> _apply(List<SyncRecord> all) async {
    if (all.isEmpty) return;
    // ---- 그림은 따로 받는다: 보여 주기만 하고 이 기기에서 고치지 않으므로, "올릴 것"을 가리는 그림자에는 적지 않는다
    // (그림자에 적으면 "기기에 없는 레코드 = 지운 것"으로 보고 서버의 그림을 지워 버린다)
    final imageNotes = <String>{};
    for (final r in all) {
      if (r.kind != 'image') continue;
      final uid = r.noteId;
      if (r.deleted) {
        await _db.deleteImages(id: r.id);
      } else {
        final im = NoteImage.fromData(r.id, r.data);
        if (im != null && uid != null) await _db.putImage(uid, im);
      }
      if (uid != null) imageNotes.add(uid);
    }
    for (final uid in imageNotes) {
      _imageVersion[uid] = (_imageVersion[uid] ?? 0) + 1;
      _open[uid]?.onChange(); // 열려 있는 필기 화면이 그림을 다시 읽게 한다
    }
    // ---- 녹음 기록: 글로 바뀐 결과와 제목·요약을 받는다. 이 기기의 녹음 파일과 진행 상태는 그대로 둔다
    final recNotes = <String>{};
    final recSet = <({String kind, String id, String? noteUid, String hash})>[];
    final recRemove = <String>[];
    for (final r in all) {
      if (r.kind != 'rec') continue;
      final uid = r.noteId;
      if (r.deleted) {
        for (final path in await _db.deleteRecs(id: r.id, notify: false)) {
          try {
            await File(path).delete();
          } catch (_) {
            // 이미 없으면 그만이다
          }
        }
        recRemove.add(r.key);
      } else if (uid != null) {
        final incoming = NoteRec.fromData(r.id, uid, r.data);
        if (incoming == null) continue;
        final mine = await _db.rec(r.id);
        if (mine != null) {
          mine.takeShared(incoming);
          await _db.putRec(mine, notify: false);
        } else {
          await _db.putRec(incoming, notify: false);
        }
        recSet.add((kind: r.kind, id: r.id, noteUid: uid, hash: r.hash));
      }
      if (uid != null) recNotes.add(uid);
    }
    if (recSet.isNotEmpty || recRemove.isNotEmpty) {
      await _db.updateShadow(set: recSet, remove: recRemove);
      recRevision.value++;
    }
    final records = [
      for (final r in all)
        if (r.kind != 'image' && r.kind != 'rec') r
    ];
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
        await _db.deleteImages(noteUid: uid);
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
  Future<Map<String, dynamic>> _request(String method, String path,
      {Map<String, dynamic>? body, bool auth = true, Duration timeout = const Duration(seconds: 40)}) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.openUrl(method, Uri.parse('$kSyncServer$path'));
      req.headers.contentType = ContentType.json;
      if (auth) req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
      if (body != null) req.add(utf8.encode(jsonEncode(body)));
      final res = await req.close().timeout(timeout);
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
        await SecretStore.write('sync_token', fresh);
      }
      unawaited(refreshServerLlm());
      final url = '${kSyncServer.replaceFirst('http', 'ws')}/ws?ticket=${res['ticket']}';
      final socket = await WebSocket.connect(url).timeout(const Duration(seconds: 15));
      socket.pingInterval = const Duration(seconds: 25);
      _socket = socket;
      _retry = 0;
      // 다시 붙었으면 지금 보고 있는 노트를 다시 알린다
      if (_presenceNote != null) _send(<String, dynamic>{'type': 'presence', 'note': _presenceNote});
      socket.listen(
        (Object? message) {
          try {
            final m = Map<String, dynamic>.from(jsonDecode(message as String) as Map);
            if (m['type'] == 'presence') {
              _onPresence(m);
              return;
            }
            if (m['type'] == 'stt') {
              sttDone.value = '${m['id']}'; // 맡긴 녹음 변환이 끝났다
              return;
            }
            if (m['type'] == 'shares') {
              poke(const Duration(milliseconds: 200)); // 초대받았거나, 내보내졌거나, 누가 들어왔다
              return;
            }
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
    _peers.clear();
    peers.value = const <Peer>[];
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
