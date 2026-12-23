// 녹음 하나와 그것을 글로 바꾼 결과.
//
// 녹음 파일은 이 기기에만 있고(서버로는 변환할 때 한 번 지나갈 뿐 저장되지 않는다),
// 글로 바뀐 결과(조각들)와 제목·요약은 노트와 함께 동기화되어 웹과 다른 기기에서도 보인다.
import 'models.dart';

/// 변환된 글의 한 조각: 녹음의 어디서 어디까지(ms) 무슨 말을 했는가.
class RecSeg {
  final int s; // 시작(녹음 처음부터의 ms)
  final int e; // 끝
  final String t; // 글
  final int? sp; // 말한 사람 번호(구분했을 때만)
  const RecSeg(this.s, this.e, this.t, {this.sp});

  Map<String, dynamic> toJson() => <String, dynamic>{'s': s, 'e': e, 't': t, if (sp != null) 'sp': sp};

  static RecSeg? fromJson(Object? j) {
    if (j is! Map) return null;
    final s = j['s'], e = j['e'], t = j['t'], sp = j['sp'];
    if (s is! num || e is! num || t is! String || t.trim().isEmpty) return null;
    return RecSeg(s.round(), e.round() < s.round() ? s.round() : e.round(), t.trim(), sp: sp is num ? sp.round() : null);
  }
}

/// 녹음이 지금 어떤 상태인가(이 기기에서만 쓰는 값. 동기화하지 않는다).
///  - idle:    녹음만 있고 아직 글로 바꾸지 않았다(인터넷이 없었거나, 사용자가 나중에 하려고 둠)
///  - sending: 서버로 올리는 중
///  - working: 서버가 바꾸는 중(작업 번호 [NoteRec.jobId]로 결과를 물어본다)
///  - done:    글이 있다
///  - error:   실패([NoteRec.error]에 이유)
enum RecStatus { idle, sending, working, done, error }

class NoteRec {
  final String id;
  final String noteUid;
  final int at; // 녹음을 시작한 시각(1970년 기준 ms). 필기 획의 시각과 맞춰 볼 때 쓴다
  int dur; // 길이(ms)
  String title;
  List<RecSeg> segs;
  String summary;

  // ---- 이 기기에만 있는 것
  String? path; // 녹음 파일(다른 기기에서 받은 기록이면 null)
  RecStatus status;
  String? jobId;
  String? error;

  NoteRec({
    String? id,
    required this.noteUid,
    required this.at,
    this.dur = 0,
    this.title = '',
    List<RecSeg>? segs,
    this.summary = '',
    this.path,
    this.status = RecStatus.idle,
    this.jobId,
    this.error,
  })  : id = id ?? newUid(),
        segs = segs ?? <RecSeg>[];

  bool get hasAudio => path != null && path!.isNotEmpty;
  bool get hasText => segs.isNotEmpty;

  /// 동기화로 주고받는 내용(이 기기에만 있는 값은 뺀다).
  Map<String, dynamic> toData() => <String, dynamic>{
        'at': at,
        'dur': dur,
        'title': title,
        'summary': summary,
        'segs': <Map<String, dynamic>>[for (final g in segs) g.toJson()],
      };

  /// 서버에서 받은 내용으로 만든다. 모양이 틀리면 null.
  static NoteRec? fromData(String id, String noteUid, Map<String, dynamic> d) {
    final at = d['at'], dur = d['dur'];
    if (at is! num || dur is! num) return null;
    final segs = <RecSeg>[];
    for (final j in (d['segs'] as List? ?? const <Object?>[])) {
      final g = RecSeg.fromJson(j);
      if (g != null) segs.add(g);
    }
    return NoteRec(
      id: id,
      noteUid: noteUid,
      at: at.round(),
      dur: dur.round(),
      title: (d['title'] as String?) ?? '',
      summary: (d['summary'] as String?) ?? '',
      segs: segs,
      status: segs.isEmpty ? RecStatus.idle : RecStatus.done,
    );
  }

  /// 서버에서 온 내용을 이 기록에 덮는다(녹음 파일과 상태는 이 기기의 것을 지킨다).
  void takeShared(NoteRec other) {
    dur = other.dur;
    title = other.title;
    summary = other.summary;
    if (other.segs.isNotEmpty || segs.isEmpty) segs = other.segs;
    if (segs.isNotEmpty && status != RecStatus.sending && status != RecStatus.working) status = RecStatus.done;
  }
}
