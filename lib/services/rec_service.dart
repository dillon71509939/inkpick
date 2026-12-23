// 녹음하고, 녹음을 글로 바꾸고, 다시 듣는 일을 맡는다.
//
// 흐름: 녹음(기기에 m4a로 저장) → 로그인돼 있고 인터넷이 되면 서버로 올려 변환을 맡김 →
//       서버가 끝났다고 알리면(또는 5초마다 물어서) 결과를 받아 기록에 적음 → 동기화로 웹·다른 기기에도 보임.
// 녹음 파일은 이 기기에만 남는다. 서버는 변환하는 동안만 쓰고 저장하지 않는다.
// 필기 화면을 닫아도 녹음과 변환이 이어지도록 앱 전체에서 하나만 둔다.
import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:record/record.dart';
import 'package:sqflite/sqflite.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../db/app_database.dart';
import '../models/models.dart';
import '../models/rec.dart';
import '../util/rec_text.dart';
import 'sync_service.dart';

/// 지금 하고 있는 녹음.
class RecLive {
  final String id;
  final String noteUid;
  final int at; // 시작한 시각(ms)
  final String path;
  const RecLive(this.id, this.noteUid, this.at, this.path);
}

/// 지금 듣고 있는 녹음.
class RecPlayback {
  final String id;
  final String noteUid;
  final int pos; // 재생 위치(ms)
  final int dur;
  final bool playing;
  final double rate;
  const RecPlayback({required this.id, required this.noteUid, this.pos = 0, this.dur = 0, this.playing = false, this.rate = 1});

  RecPlayback copy({int? pos, int? dur, bool? playing, double? rate}) => RecPlayback(
        id: id,
        noteUid: noteUid,
        pos: pos ?? this.pos,
        dur: dur ?? this.dur,
        playing: playing ?? this.playing,
        rate: rate ?? this.rate,
      );
}

class RecService {
  RecService._();
  static final RecService instance = RecService._();

  /// 한 번에 녹음할 수 있는 가장 긴 시간(서버가 받는 길이와 같다). 넘으면 저절로 멈춘다.
  static const Duration maxLength = Duration(minutes: 180);

  final AppDatabase _db = AppDatabase.instance;
  final SyncService _sync = SyncService.instance;

  AudioRecorder? _recorder;
  AudioPlayer? _player;
  Timer? _tick;
  Timer? _poll;
  bool _polling = false;
  bool _ready = false;
  final Set<String> _busy = <String>{}; // 지금 올리고 있는 녹음

  /// 녹음 중이면 그 녹음, 아니면 null.
  final ValueNotifier<RecLive?> live = ValueNotifier<RecLive?>(null);

  /// 녹음한 시간(ms). 화면의 시계가 이것을 본다.
  final ValueNotifier<int> elapsed = ValueNotifier<int>(0);

  /// 듣고 있는 녹음(없으면 null).
  final ValueNotifier<RecPlayback?> playback = ValueNotifier<RecPlayback?>(null);

  /// 녹음 기록이 바뀔 때마다 1씩 오른다(목록이 다시 읽는다).
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  bool get recording => live.value != null;

  /// 앱을 켤 때 한 번: 하다 만 변환을 이어 가고, 주인 없는 녹음 파일을 치운다.
  Future<void> init() async {
    if (_ready) return;
    _ready = true;
    _sync.sttDone.addListener(_checkJobs);
    _sync.recRevision.addListener(() => revision.value++);
    try {
      final all = await _db.allRecs();
      for (final r in all) {
        // 올리던 중에 앱이 꺼졌으면 처음부터 다시 맡길 수 있게 되돌린다
        if (r.status == RecStatus.sending) {
          r.status = RecStatus.idle;
          await _db.putRec(r, notify: false);
        }
      }
      if (all.any((NoteRec r) => r.status == RecStatus.working)) _startPolling();
      await _sweepFiles();
    } catch (e) {
      debugPrint('녹음 준비 실패: $e');
    }
  }

  Future<String> _audioDir() async {
    final dir = Directory('${await getDatabasesPath()}/audio');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir.path;
  }

  /// 기록에 없는 녹음 파일을 지운다(노트를 지웠거나, 녹음하다 앱이 꺼진 경우).
  Future<void> _sweepFiles() async {
    final known = await _db.recPaths();
    final dir = Directory(await _audioDir());
    await for (final f in dir.list()) {
      if (f is File && !known.contains(f.path) && f.path != live.value?.path) {
        try {
          await f.delete();
        } catch (_) {
          // 다음에 다시 치운다
        }
      }
    }
  }

  // ------------------------------------------------------------ 녹음
  /// 녹음하는 동안에는 화면이 저절로 꺼지지 않게 한다(화면이 꺼지면 안드로이드가 마이크를 막아 녹음이 끊긴다).
  void _keepAwake(bool on) {
    (on ? WakelockPlus.enable() : WakelockPlus.disable()).catchError((Object e) {
      debugPrint('화면 켜 두기 실패: $e');
    });
  }

  /// 녹음을 시작한다. 안 되면 이유를 돌려준다(되면 null).
  Future<String?> start(String noteUid) async {
    if (recording) return '이미 녹음하고 있습니다.';
    await stopPlayback();
    final recorder = _recorder ??= AudioRecorder();
    try {
      if (!await recorder.hasPermission()) return '마이크 권한이 필요합니다. 설정 > 앱 > 잉크픽 > 권한에서 마이크를 허용해 주세요.';
      final id = newUid();
      final path = '${await _audioDir()}/$id.m4a';
      // 말소리에 맞춘 설정: 16kHz 한 채널. 한 시간에 15MB쯤이라 올리기에 부담이 적다
      await recorder.start(
        const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 32000, sampleRate: 16000, numChannels: 1),
        path: path,
      );
      final at = DateTime.now().millisecondsSinceEpoch;
      live.value = RecLive(id, noteUid, at, path);
      elapsed.value = 0;
      _keepAwake(true);
      _tick?.cancel();
      _tick = Timer.periodic(const Duration(milliseconds: 500), (Timer _) {
        final l = live.value;
        if (l == null) return;
        elapsed.value = DateTime.now().millisecondsSinceEpoch - l.at;
        if (elapsed.value >= maxLength.inMilliseconds) stop();
      });
      return null;
    } catch (e) {
      debugPrint('녹음 시작 실패: $e');
      return '녹음을 시작하지 못했습니다.';
    }
  }

  /// 녹음을 끝내고 기록으로 남긴다. 로그인돼 있으면 바로 글로 바꾸기를 맡긴다.
  Future<NoteRec?> stop({bool transcribeNow = true}) async {
    final l = live.value;
    if (l == null) return null;
    live.value = null;
    _tick?.cancel();
    _keepAwake(false);
    final dur = DateTime.now().millisecondsSinceEpoch - l.at;
    try {
      await _recorder?.stop();
    } catch (e) {
      debugPrint('녹음 끝내기 실패: $e');
    }
    final file = File(l.path);
    if (dur < 1000 || !await file.exists() || await file.length() < 512) {
      // 너무 짧으면 남기지 않는다
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {
      // 안 돼도 이어서 쓸 수 있다
    }
      return null;
    }
    final rec = NoteRec(
      id: l.id,
      noteUid: l.noteUid,
      at: l.at,
      dur: dur,
      title: defaultRecTitle(DateTime.fromMillisecondsSinceEpoch(l.at)),
      path: l.path,
    );
    await _db.putRec(rec);
    revision.value++;
    if (transcribeNow && _sync.signedIn) unawaited(transcribe(rec));
    return rec;
  }

  /// 녹음을 버린다(기록으로 남기지 않는다).
  Future<void> cancel() async {
    final l = live.value;
    if (l == null) return;
    live.value = null;
    _tick?.cancel();
    _keepAwake(false);
    try {
      await _recorder?.stop();
      final f = File(l.path);
      if (await f.exists()) await f.delete();
    } catch (_) {
      // 안 돼도 이어서 쓸 수 있다
    }
  }

  // ------------------------------------------------------------ 글로 바꾸기
  /// 녹음을 서버로 올려 변환을 맡긴다. 결과는 나중에 [revision]으로 알린다. 못 맡기면 이유를 돌려준다.
  Future<String?> transcribe(NoteRec rec, {List<String> keywords = const <String>[]}) async {
    final path = rec.path;
    if (path == null || !await File(path).exists()) return '이 기기에 녹음 파일이 없습니다. 녹음한 기기에서 바꿀 수 있습니다.';
    if (!_sync.signedIn) return '로그인하면 녹음을 글로 바꿀 수 있습니다.';
    if (!_busy.add(rec.id)) return null;
    rec
      ..status = RecStatus.sending
      ..error = null;
    await _db.putRec(rec, notify: false);
    revision.value++;
    try {
      final seconds = (rec.dur / 1000).ceil();
      rec.jobId = await _sync.sttSubmit(File(path), seconds: seconds, keywords: keywords);
      rec.status = RecStatus.working;
      await _db.putRec(rec, notify: false);
      revision.value++;
      _startPolling();
      return null;
    } catch (e) {
      rec
        ..status = RecStatus.error
        ..error = e is SyncHttpException ? e.message : '서버에 닿지 못했습니다. 인터넷을 확인하고 다시 눌러 주세요.';
      await _db.putRec(rec, notify: false);
      revision.value++;
      return rec.error;
    } finally {
      _busy.remove(rec.id);
    }
  }

  void _startPolling() {
    _poll ??= Timer.periodic(const Duration(seconds: 5), (Timer _) => _checkJobs());
  }

  /// 맡겨 둔 변환들이 끝났는지 서버에 묻는다.
  Future<void> _checkJobs() async {
    if (_polling) return;
    _polling = true;
    try {
      final working = [
        for (final r in await _db.allRecs())
          if (r.status == RecStatus.working && r.jobId != null) r
      ];
      if (working.isEmpty) {
        _poll?.cancel();
        _poll = null;
        return;
      }
      if (!_sync.signedIn) return;
      for (final rec in working) {
        Map<String, dynamic> res;
        try {
          res = await _sync.sttResult(rec.jobId!);
        } on SyncHttpException catch (e) {
          if (e.status != 404) continue; // 잠깐 안 되는 것이면 다음에 다시 묻는다
          res = <String, dynamic>{'status': 'error', 'error': '변환 기록이 서버에 없습니다. 다시 눌러 주세요.'};
        } catch (_) {
          continue;
        }
        final status = res['status'];
        if (status == 'done') {
          final segs = <RecSeg>[];
          for (final j in (res['segments'] as List? ?? const <Object?>[])) {
            final g = RecSeg.fromJson(j);
            if (g != null) segs.add(g);
          }
          // 그 사이에 다른 기기에서 제목을 고쳤을 수 있으니 지금 기록을 다시 읽어 글만 채운다
          final now = await _db.rec(rec.id) ?? rec;
          now
            ..segs = segs
            ..dur = durationFromSegs(segs, now.dur)
            ..status = segs.isEmpty ? RecStatus.error : RecStatus.done
            ..error = segs.isEmpty ? '말소리를 찾지 못했습니다.' : null
            ..jobId = null;
          await _db.putRec(now); // 기기에서 바뀐 것으로 알려 동기화로 올린다
          revision.value++;
        } else if (status == 'error') {
          final now = await _db.rec(rec.id) ?? rec;
          now
            ..status = RecStatus.error
            ..error = (res['error'] as String?) ?? '글로 바꾸지 못했습니다.'
            ..jobId = null;
          await _db.putRec(now, notify: false);
          revision.value++;
        }
      }
    } catch (e) {
      debugPrint('변환 결과 확인 실패: $e');
    } finally {
      _polling = false;
    }
  }

  // ------------------------------------------------------------ 기록 고치기·지우기
  /// 제목이나 요약을 고친 기록을 저장한다(동기화로 올라간다).
  Future<void> save(NoteRec rec) async {
    await _db.putRec(rec);
    revision.value++;
  }

  /// 기록을 지운다. [audioOnly]면 녹음 파일만 지우고 글은 남긴다.
  Future<void> delete(NoteRec rec, {bool audioOnly = false}) async {
    if (playback.value?.id == rec.id) await stopPlayback();
    final path = rec.path;
    if (audioOnly) {
      rec.path = null;
      await _db.putRec(rec, notify: false);
    } else {
      await _db.deleteRecs(id: rec.id);
    }
    if (path != null) {
      try {
        await File(path).delete();
      } catch (_) {
      // 안 돼도 이어서 쓸 수 있다
    }
    }
    revision.value++;
  }

  // ------------------------------------------------------------ 다시 듣기
  AudioPlayer _ensurePlayer() {
    final existing = _player;
    if (existing != null) return existing;
    final p = AudioPlayer();
    p.onPositionChanged.listen((Duration d) {
      final cur = playback.value;
      if (cur != null) playback.value = cur.copy(pos: d.inMilliseconds);
    });
    p.onDurationChanged.listen((Duration d) {
      final cur = playback.value;
      if (cur != null && d.inMilliseconds > 0) playback.value = cur.copy(dur: d.inMilliseconds);
    });
    p.onPlayerStateChanged.listen((PlayerState s) {
      final cur = playback.value;
      if (cur != null) playback.value = cur.copy(playing: s == PlayerState.playing);
    });
    p.onPlayerComplete.listen((void _) {
      final cur = playback.value;
      if (cur != null) playback.value = cur.copy(playing: false, pos: 0);
    });
    return _player = p;
  }

  /// 녹음을 [atMs]부터 듣는다. 안 되면 이유를 돌려준다.
  Future<String?> play(NoteRec rec, {int? atMs}) async {
    if (recording) return '녹음하는 동안에는 들을 수 없습니다.';
    final path = rec.path;
    if (path == null || !await File(path).exists()) return '이 기기에 녹음 파일이 없습니다. 글만 볼 수 있습니다.';
    try {
      final p = _ensurePlayer();
      final cur = playback.value;
      if (cur == null || cur.id != rec.id) {
        await p.stop();
        playback.value = RecPlayback(id: rec.id, noteUid: rec.noteUid, dur: rec.dur, rate: cur?.rate ?? 1);
        await p.setSource(DeviceFileSource(path));
        await p.setPlaybackRate(cur?.rate ?? 1);
      }
      if (atMs != null) await p.seek(Duration(milliseconds: atMs < 0 ? 0 : atMs));
      await p.resume();
      return null;
    } catch (e) {
      debugPrint('재생 실패: $e');
      playback.value = null;
      return '녹음을 재생하지 못했습니다.';
    }
  }

  Future<void> pause() async {
    try {
      await _player?.pause();
    } catch (_) {
      // 안 돼도 이어서 쓸 수 있다
    }
  }

  Future<void> seek(int ms) async {
    final cur = playback.value;
    if (cur == null) return;
    final to = ms < 0 ? 0 : (cur.dur > 0 && ms > cur.dur ? cur.dur : ms);
    try {
      await _player?.seek(Duration(milliseconds: to));
      playback.value = (playback.value ?? cur).copy(pos: to);
    } catch (_) {
      // 안 돼도 이어서 쓸 수 있다
    }
  }

  /// 빠르기를 바꾼다(1 → 1.25 → 1.5 → 2 → 0.75 → 1).
  Future<void> nextRate() async {
    final cur = playback.value;
    if (cur == null) return;
    const rates = <double>[1, 1.25, 1.5, 2, 0.75];
    final next = rates[(rates.indexOf(cur.rate) + 1) % rates.length];
    try {
      await _player?.setPlaybackRate(next);
      playback.value = (playback.value ?? cur).copy(rate: next);
    } catch (_) {
      // 안 돼도 이어서 쓸 수 있다
    }
  }

  Future<void> stopPlayback() async {
    try {
      await _player?.stop();
    } catch (_) {
      // 안 돼도 이어서 쓸 수 있다
    }
    playback.value = null;
  }
}
