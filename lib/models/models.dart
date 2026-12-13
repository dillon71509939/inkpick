// 잉크픽 데이터 모델. 순수 Dart(Flutter 의존 없음)라서 파서·테스트에서 그대로 쓴다.
import 'dart:convert';
import 'dart:typed_data';
import 'dart:math';

final Random _random = Random.secure();

/// 기기끼리 겹치지 않는 고유 id(32자리 16진수). 노트·획·폴더가 서버와 다른 기기에서도 같은 것으로 알아보이게 한다.
String newUid() {
  final b = StringBuffer();
  for (var i = 0; i < 16; i++) {
    b.write(_random.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return b.toString();
}

/// 글자열의 지문(FNV-1a, 두 번 돌려 16자리). 내용이 같으면 언제 어디서 계산해도 같은 값이 나온다.
String fingerprint(String text) {
  var a = 0x811c9dc5;
  var c = 0x01000193 ^ 0x5bd1e995;
  for (final u in text.codeUnits) {
    a = ((a ^ u) * 0x01000193) & 0xFFFFFFFF;
    c = ((c ^ (u + 0x9e)) * 0x01000193) & 0xFFFFFFFF;
  }
  return a.toRadixString(16).padLeft(8, '0') + c.toRadixString(16).padLeft(8, '0');
}

/// 펜이 지나간 점 하나. t는 1970년 기준 밀리초(ML Kit이 획의 속도·순서를 쓰기 때문에 필요).
class InkPoint {
  final double x;
  final double y;
  final int t;
  const InkPoint(this.x, this.y, this.t);
}

/// 노트에 붙인 그림 하나(웹에서 붙여넣은 화면 캡처 등). 종이 위의 자리와 크기, 그림 데이터를 가진다.
class NoteImage {
  final String id;
  final double x;
  final double y;
  final double w;
  final double h;

  /// `data:image/jpeg;base64,…` 꼴의 그림 데이터
  final String src;

  NoteImage({required this.id, required this.x, required this.y, required this.w, required this.h, required this.src});

  /// 서버에서 받은 레코드로 만든다. 그림이 아니거나 모양이 잘못됐으면 null.
  static NoteImage? fromData(String id, Map<String, dynamic> d) {
    final x = d['x'], y = d['y'], w = d['w'], h = d['h'], src = d['src'];
    if (x is! num || y is! num || w is! num || h is! num || src is! String) return null;
    if (w <= 0 || h <= 0 || !RegExp(r'^data:image/(png|jpeg|webp);base64,').hasMatch(src)) return null;
    return NoteImage(id: id, x: x.toDouble(), y: y.toDouble(), w: w.toDouble(), h: h.toDouble(), src: src);
  }

  /// 화면에 그릴 때 쓰는 그림 바이트. 처음 물어볼 때 한 번만 푼다. 풀 수 없으면 빈 목록.
  late final Uint8List bytes = _decode();

  Uint8List _decode() {
    try {
      return base64Decode(src.substring(src.indexOf(',') + 1));
    } catch (_) {
      return Uint8List(0);
    }
  }
}

/// 펜이 닿았다 떨어질 때까지의 한 획.
class InkStroke {
  final List<InkPoint> points;
  final int color; // ARGB
  final double width;

  /// 이 획이 속한 줄. 필기할 때 정해서 저장한다(받침이 아랫줄로 내려가도 같은 줄로 묶기 위해).
  /// null이면 [rowFor]로 계산한다(예전 버전에서 저장한 노트).
  int? row;

  /// 이 획의 고유 id. 동기화할 때 "어느 획이 생겼고 지워졌나"를 이것으로 구분한다.
  final String id;

  InkStroke(this.points, {this.color = 0xFF1A1A1A, this.width = 3.0, this.row, String? id}) : id = id ?? newUid();

  /// 형광펜으로 그은 획인가. 형광펜은 색이 반투명하다(ARGB의 A가 255보다 작다).
  /// 형광펜 획은 글씨로 인식하지 않고, 그릴 때는 펜 글씨 아래에 깐다.
  bool get isHighlighter => ((color >> 24) & 0xFF) < 0xFF;

  // 획이 차지한 범위. 획은 한 번 만들어지면 바뀌지 않으므로 처음 물어볼 때 한 번만 계산한다.
  late final double minY = points.fold<double>(double.infinity, (m, p) => p.y < m ? p.y : m);
  late final double maxY = points.fold<double>(double.negativeInfinity, (m, p) => p.y > m ? p.y : m);
  late final double minX = points.fold<double>(double.infinity, (m, p) => p.x < m ? p.x : m);
  late final double maxX = points.fold<double>(double.negativeInfinity, (m, p) => p.x > m ? p.x : m);

  /// 저장용: {"c":색, "w":굵기, "p":[[x,y,t], ...]}
  /// 저장 크기를 줄이려고 좌표는 소수 첫째 자리까지, 시각은 첫 점 기준 경과(ms)로 적는다.
  Map<String, dynamic> toJson() => {'i': id, ...toData()};

  /// 동기화용 내용(id는 뺀다. id는 레코드의 이름으로 따로 간다).
  Map<String, dynamic> toData() {
    final t0 = points.isEmpty ? 0 : points.first.t;
    return {
      'c': color,
      'w': width,
      't0': t0,
      if (row != null) 'r': row,
      'p': [
        for (final p in points) [(p.x * 10).round() / 10, (p.y * 10).round() / 10, p.t - t0]
      ],
    };
  }

  factory InkStroke.fromJson(Map<String, dynamic> j) {
    final raw = (j['p'] as List?) ?? const [];
    final t0 = (j['t0'] as num?)?.toInt() ?? 0;
    final pts = <InkPoint>[];
    for (final e in raw) {
      final l = e as List;
      pts.add(InkPoint((l[0] as num).toDouble(), (l[1] as num).toDouble(), t0 + (l[2] as num).toInt()));
    }
    return InkStroke(
      pts,
      // 예전 버전에서 저장한 획에는 id가 없다. 내용에서 만들어 내면 다시 읽어도 같은 id가 된다
      id: (j['i'] as String?) ?? 's${fingerprint(jsonEncode(<Object?>[j['c'], j['w'], j['t0'], raw]))}',
      color: (j['c'] as num?)?.toInt() ?? 0xFF1A1A1A,
      width: (j['w'] as num?)?.toDouble() ?? 3.0,
      row: (j['r'] as num?)?.toInt(),
    );
  }

  /// 이 획이 속한 줄 번호. 점이 가장 많이 놓인 줄(밑줄 칸)을 고른다.
  int rowFor(double rowHeight) {
    final counts = <int, int>{};
    for (final p in points) {
      var r = (p.y / rowHeight).floor();
      if (r < 0) r = 0;
      counts[r] = (counts[r] ?? 0) + 1;
    }
    var best = 0;
    var bestCount = -1;
    counts.forEach((row, count) {
      if (count > bestCount || (count == bestCount && row < best)) {
        best = row;
        bestCount = count;
      }
    });
    return best;
  }
}

/// 한 줄의 변환 텍스트. manual=true면 사용자가 직접 고친 것(획이 바뀌기 전까지 유지).
/// raw는 LLM 교정을 거치기 전 ML Kit 인식 결과(교정을 안 거쳤으면 null).
class NoteLine {
  String text;
  bool manual;
  String? raw;

  /// 필기 화면에서 키보드로 쓴 줄이면 그 글이 놓인 자리(캔버스 좌표). 손글씨에서 나온 줄은 null.
  double? x;
  double? y;

  NoteLine(this.text, {this.manual = false, this.raw, this.x, this.y});

  /// 필기 화면에 글자로 놓인 줄인가(키보드로 쓴 줄)
  bool get typed => x != null && y != null;

  /// LLM이 인식 결과를 실제로 고쳤는가
  bool get corrected => raw != null && raw != text;
}

class Note {
  int? id; // 이 기기의 DB에서 쓰는 번호
  String uid; // 기기와 서버가 같이 쓰는 고유 id
  String title;
  List<InkStroke> strokes;
  Map<int, NoteLine> lines; // 줄 번호 → 변환 텍스트
  int? subjectId;
  double rowHeight;
  String paper; // 종이 모양: 'lined'(줄), 'grid'(모눈), 'plain'(무지)
  String doc; // LLM이 정리한 문서(없으면 빈 문자열). "# 제목", "## 소제목", "- 항목" 형식
  String summary; // LLM이 쓴 한 줄 요약(없으면 빈 문자열). 목록에서 제목 아래에 보인다
  bool favorite; // 즐겨찾기
  DateTime? deletedAt; // 휴지통에 넣은 때. null이면 지우지 않은 노트
  DateTime createdAt;
  DateTime updatedAt;

  Note({
    this.id,
    String? uid,
    this.title = '',
    this.doc = '',
    this.summary = '',
    this.favorite = false,
    this.deletedAt,
    List<InkStroke>? strokes,
    Map<int, NoteLine>? lines,
    this.subjectId,
    this.rowHeight = 64,
    this.paper = 'lined',
    DateTime? createdAt,
    DateTime? updatedAt,
  })  : uid = uid ?? newUid(),
        strokes = strokes ?? <InkStroke>[],
        lines = lines ?? <int, NoteLine>{},
        createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now();

  List<int> get sortedRows => lines.keys.toList()..sort();

  /// 줄 순서대로 이어 붙인 전체 텍스트.
  String get text {
    final out = <String>[];
    for (final r in sortedRows) {
      final t = lines[r]!.text.trim();
      if (t.isNotEmpty) out.add(t);
    }
    return out.join('\n');
  }

  bool get isBlank => strokes.isEmpty && text.isEmpty;

  /// 목록에서 제목 아래에 보일 한 줄: 요약이 있으면 요약, 없으면 변환 텍스트 앞부분
  String get subtitle {
    final s = summary.trim();
    if (s.isNotEmpty) return s;
    return text.replaceAll('\n', ' · ');
  }

  Map<String, dynamic> toRow() => {
        'id': id,
        'uid': uid,
        'title': title,
        'strokes': jsonEncode([for (final s in strokes) s.toJson()]),
        'lines': jsonEncode({
          for (final e in lines.entries)
            '${e.key}': {
              't': e.value.text,
              'm': e.value.manual ? 1 : 0,
              if (e.value.raw != null) 'r': e.value.raw,
              if (e.value.typed) 'x': (e.value.x! * 10).round() / 10,
              if (e.value.typed) 'y': (e.value.y! * 10).round() / 10,
            }
        }),
        'text': text,
        'subject_id': subjectId,
        'row_height': rowHeight,
        'paper': paper,
        'doc': doc,
        'summary': summary,
        'fav': favorite ? 1 : 0,
        'deleted_at': deletedAt?.millisecondsSinceEpoch,
        'created_at': createdAt.millisecondsSinceEpoch,
        'updated_at': updatedAt.millisecondsSinceEpoch,
      };

  factory Note.fromRow(Map<String, dynamic> r) {
    final strokes = <InkStroke>[];
    final rawStrokes = jsonDecode((r['strokes'] as String?) ?? '[]') as List;
    for (final s in rawStrokes) {
      strokes.add(InkStroke.fromJson(Map<String, dynamic>.from(s as Map)));
    }
    final lines = <int, NoteLine>{};
    final rawLines = jsonDecode((r['lines'] as String?) ?? '{}') as Map;
    rawLines.forEach((k, v) {
      final m = v as Map;
      lines[int.parse(k as String)] =
          NoteLine(
        (m['t'] as String?) ?? '',
        manual: m['m'] == 1,
        raw: m['r'] as String?,
        x: (m['x'] as num?)?.toDouble(),
        y: (m['y'] as num?)?.toDouble(),
      );
    });
    return Note(
      id: r['id'] as int?,
      uid: r['uid'] as String?,
      title: (r['title'] as String?) ?? '',
      strokes: strokes,
      lines: lines,
      subjectId: r['subject_id'] as int?,
      rowHeight: (r['row_height'] as num?)?.toDouble() ?? 64,
      paper: (r['paper'] as String?) ?? 'lined',
      doc: (r['doc'] as String?) ?? '',
      summary: (r['summary'] as String?) ?? '',
      favorite: r['fav'] == 1,
      deletedAt: r['deleted_at'] == null ? null : DateTime.fromMillisecondsSinceEpoch((r['deleted_at'] as num).toInt()),
      createdAt: DateTime.fromMillisecondsSinceEpoch((r['created_at'] as num).toInt()),
      updatedAt: DateTime.fromMillisecondsSinceEpoch((r['updated_at'] as num).toInt()),
    );
  }
}

class Subject {
  int? id;
  String uid; // 기기와 서버가 같이 쓰는 고유 id
  String name;
  List<String> aliases;
  int color; // ARGB
  Subject({this.id, String? uid, required this.name, List<String>? aliases, this.color = 0xFF2E75B6})
      : uid = uid ?? newUid(),
        aliases = aliases ?? <String>[];

  Map<String, dynamic> toRow() =>
      {'id': id, 'uid': uid, 'name': name, 'aliases': jsonEncode(aliases), 'color': color};

  factory Subject.fromRow(Map<String, dynamic> r) => Subject(
        id: r['id'] as int?,
        uid: r['uid'] as String?,
        name: r['name'] as String,
        aliases: [
          for (final a in jsonDecode((r['aliases'] as String?) ?? '[]') as List) a as String
        ],
        color: (r['color'] as num?)?.toInt() ?? 0xFF2E75B6,
      );
}

/// 시간표의 한 칸: 어느 요일 몇 시부터 몇 시까지 어느 과목(폴더)의 수업인가
class ClassSlot {
  int? id;
  int subjectId;
  int weekday; // 1=월 … 7=일 (DateTime.weekday와 같다)
  int startMinutes; // 자정부터 몇 분
  int endMinutes;
  String room; // 강의실(없으면 빈 문자열)

  ClassSlot({
    this.id,
    required this.subjectId,
    required this.weekday,
    required this.startMinutes,
    required this.endMinutes,
    this.room = '',
  });

  Map<String, dynamic> toRow() => {
        'id': id,
        'subject_id': subjectId,
        'weekday': weekday,
        'start_min': startMinutes,
        'end_min': endMinutes,
        'room': room,
      };

  factory ClassSlot.fromRow(Map<String, dynamic> r) => ClassSlot(
        id: r['id'] as int?,
        subjectId: (r['subject_id'] as num).toInt(),
        weekday: (r['weekday'] as num).toInt(),
        startMinutes: (r['start_min'] as num).toInt(),
        endMinutes: (r['end_min'] as num).toInt(),
        room: (r['room'] as String?) ?? '',
      );
}

class Semester {
  final DateTime startDate; // 1주차에 속한 아무 날
  const Semester({required this.startDate});
}

enum EventType { submit, exam, quiz, cancel, makeup, presentation, review, other }

extension EventTypeLabel on EventType {
  String get label {
    switch (this) {
      case EventType.submit:
        return '과제 제출';
      case EventType.exam:
        return '시험';
      case EventType.quiz:
        return '퀴즈';
      case EventType.cancel:
        return '휴강';
      case EventType.makeup:
        return '보강';
      case EventType.presentation:
        return '발표';
      case EventType.review:
        return '복습';
      case EventType.other:
        return '일정';
    }
  }
}

class ScheduleEvent {
  int? id;
  int? noteId;
  int? subjectId;
  EventType type;
  DateTime date; // hasTime=false면 시각은 의미 없음(0시)
  bool hasTime;
  String title;
  String sourceLine;
  int? sourceRow; // 이 일정이 나온 노트의 줄 번호(직접 추가한 일정은 null)
  bool done; // 완료 표시
  String? calendarEventId;

  ScheduleEvent({
    this.id,
    this.noteId,
    this.subjectId,
    required this.type,
    required this.date,
    this.hasTime = false,
    required this.title,
    this.sourceLine = '',
    this.sourceRow,
    this.done = false,
    this.calendarEventId,
  });

  Map<String, dynamic> toRow() => {
        'id': id,
        'note_id': noteId,
        'subject_id': subjectId,
        'type': type.name,
        'date': date.millisecondsSinceEpoch,
        'has_time': hasTime ? 1 : 0,
        'title': title,
        'source_line': sourceLine,
        'source_row': sourceRow,
        'done': done ? 1 : 0,
        'calendar_event_id': calendarEventId,
      };

  factory ScheduleEvent.fromRow(Map<String, dynamic> r) {
    var type = EventType.other;
    for (final t in EventType.values) {
      if (t.name == r['type']) type = t;
    }
    return ScheduleEvent(
      id: r['id'] as int?,
      noteId: r['note_id'] as int?,
      subjectId: r['subject_id'] as int?,
      type: type,
      date: DateTime.fromMillisecondsSinceEpoch((r['date'] as num).toInt()),
      hasTime: r['has_time'] == 1,
      title: (r['title'] as String?) ?? '',
      sourceLine: (r['source_line'] as String?) ?? '',
      sourceRow: (r['source_row'] as num?)?.toInt(),
      done: r['done'] == 1,
      calendarEventId: r['calendar_event_id'] as String?,
    );
  }
}
