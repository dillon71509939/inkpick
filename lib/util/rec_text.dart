// 녹음 기록을 다루는 계산들(화면·저장과 무관한 순수 함수라 테스트하기 쉽다).
import '../models/models.dart';
import '../models/rec.dart';
import '../parser/schedule_parser.dart';
import 'ink_rows.dart';

/// 1분 5초 → "1:05", 1시간 2분 3초 → "1:02:03"
String clock(int ms) {
  final total = (ms < 0 ? 0 : ms) ~/ 1000;
  final h = total ~/ 3600, m = (total % 3600) ~/ 60, s = total % 60;
  final ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$ss' : '$m:$ss';
}

/// 기본 제목: "녹음 12/22 14:05"
String defaultRecTitle(DateTime at) =>
    '녹음 ${at.month}/${at.day} ${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';

/// 변환된 글 전체(조각마다 한 줄). [withTime]이면 줄 앞에 시각을 붙인다.
String recPlainText(NoteRec rec, {bool withTime = false}) =>
    <String>[for (final g in rec.segs) withTime ? '[${clock(g.s)}] ${g.t}' : g.t].join('\n');

/// 재생 위치 [ms]에서 말하고 있는 조각의 번호. 말 사이의 쉬는 구간이면 바로 앞 조각. 없으면 -1.
int segAt(List<RecSeg> segs, int ms) {
  var found = -1;
  for (var i = 0; i < segs.length; i++) {
    if (segs[i].s <= ms) {
      found = i;
    } else {
      break;
    }
  }
  return found;
}

/// 이 획을 쓴 때가 녹음의 어디쯤인가(ms). 녹음 중에 쓴 획이 아니면 null.
int? strokeOffset(NoteRec rec, InkStroke stroke) {
  if (stroke.points.isEmpty) return null;
  final t = stroke.points.first.t - rec.at;
  if (t < -1500 || t > rec.dur + 1500) return null; // 시작·끝 근처의 작은 어긋남은 봐준다
  return t < 0 ? 0 : (t > rec.dur ? rec.dur : t);
}

/// 이 획을 쓰는 동안 돌고 있던 녹음과 그 안에서의 위치. 여러 개면 가장 최근 녹음.
(NoteRec, int)? recForStroke(Iterable<NoteRec> recs, InkStroke stroke) {
  (NoteRec, int)? best;
  for (final r in recs) {
    final at = strokeOffset(r, stroke);
    if (at == null) continue;
    if (best == null || r.at > best.$1.at) best = (r, at);
  }
  return best;
}

/// 종이 위의 한 점에서 가장 가까운 획([within] 안쪽에 있을 때만). 형광펜은 건너뛴다.
InkStroke? strokeNear(Iterable<InkStroke> strokes, double x, double y, {double within = 28}) {
  InkStroke? best;
  var bestD = within * within;
  for (final s in strokes) {
    if (s.isHighlighter) continue;
    if (x < s.minX - within || x > s.maxX + within || y < s.minY - within || y > s.maxY + within) continue;
    for (final p in s.points) {
      final dx = p.x - x, dy = p.y - y;
      final d = dx * dx + dy * dy;
      if (d < bestD) {
        bestD = d;
        best = s;
      }
    }
  }
  return best;
}

/// 재생 위치 [ms]까지 쓴 획인가(따라 듣기에서 "여기까지 썼다"를 표시할 때).
bool writtenBy(NoteRec rec, InkStroke stroke, int ms) => stroke.points.isNotEmpty && stroke.points.first.t - rec.at <= ms;

final RegExp _sentenceEnd = RegExp(r'(?<=[.?!。])\s+|\n+');

/// 말한 글에서 찾은 일정 하나.
class RecSchedule {
  final int seg; // 몇 번째 조각에서 나왔나
  final int at; // 그 조각의 시작(ms)
  final String text; // 그 문장
  final ParseResult result;
  const RecSchedule(this.seg, this.at, this.text, this.result);

  /// 같은 일정을 두 번 말했을 때 하나로 치기 위한 열쇠
  String get key => '${result.date?.toIso8601String()}|${result.type?.name}|${result.subject?.id ?? result.subjectHint ?? ''}';
}

/// 변환된 글에서 일정으로 보이는 문장을 찾는다. 날짜는 녹음한 날을 기준으로 계산한다
/// ("다음 주 수요일"은 녹음한 날의 다음 주다. 며칠 뒤에 글로 바꿔도 달라지지 않는다).
/// 말은 글씨보다 틀리기 쉬우므로 찾기만 하고, 등록은 사용자가 고른다.
List<RecSchedule> findRecSchedules(ScheduleParser parser, NoteRec rec) {
  final now = DateTime.fromMillisecondsSinceEpoch(rec.at);
  final out = <RecSchedule>[];
  final seen = <String>{};
  final previous = <ParseResult>[];
  for (var i = 0; i < rec.segs.length; i++) {
    for (final raw in rec.segs[i].t.split(_sentenceEnd)) {
      final sentence = raw.trim();
      if (sentence.length < 4) continue;
      final plain = parser.parse(sentence, now: now);
      final r = plain.inheritDate(previous);
      previous.insert(0, plain);
      if (previous.length > 8) previous.removeLast();
      if (!r.isSuggestible) continue;
      final item = RecSchedule(i, rec.segs[i].s, sentence, r);
      if (seen.add(item.key)) out.add(item);
    }
  }
  return out;
}

/// 녹음 파일 크기로 어림한 길이가 아니라, 변환 결과의 마지막 말이 끝난 때로 길이를 바로잡는다
/// (다른 곳에서 만든 파일을 올렸을 때 길이를 모르는 경우).
int durationFromSegs(List<RecSeg> segs, int fallback) {
  var end = fallback;
  for (final g in segs) {
    if (g.e > end) end = g.e;
  }
  return end;
}

// ------------------------------------------------------------ 찾기
/// 녹음들 가운데 검색어가 들어 있는 첫 글(제목, 요약의 한 줄, 말한 마디). 없으면 null.
String? recMatch(Iterable<NoteRec>? recs, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty || recs == null) return null;
  for (final r in recs) {
    if (r.title.toLowerCase().contains(q)) return r.title;
    for (final l in r.summary.split('\n')) {
      if (l.toLowerCase().contains(q)) return l.trim();
    }
    for (final g in r.segs) {
      if (g.t.toLowerCase().contains(q)) return g.t;
    }
  }
  return null;
}

// ------------------------------------------------------------ 노트에 넣기
/// 긴 글을 한 줄에 [width]자쯤 되게 나눈다. 띄어쓰기에서 끊고, 띄어쓰기가 없으면 글자 수로 끊는다.
/// "- "로 시작하는 항목이 넘어가면 다음 줄은 두 칸 들여 쓴다.
List<String> wrapForNote(String text, {int width = 30}) {
  final out = <String>[];
  for (final raw in text.split('\n')) {
    var rest = raw.trimRight();
    if (rest.trim().isEmpty) continue;
    final indent = rest.trimLeft().startsWith('- ') ? '  ' : '';
    var first = true;
    while (rest.length > width) {
      var cut = rest.lastIndexOf(' ', width);
      if (cut < width ~/ 2) cut = width; // 끊을 띄어쓰기가 너무 앞이면 글자 수로
      out.add((first ? '' : indent) + rest.substring(0, cut).trimRight());
      rest = rest.substring(cut).trimLeft();
      first = false;
    }
    if (rest.isNotEmpty) out.add((first ? '' : indent) + rest);
  }
  return out;
}

/// 글 줄들을 노트의 맨 아래에 키보드로 쓴 줄처럼 붙인다(있던 내용과 한 줄 띄운다). 붙인 줄 번호들을 돌려준다.
List<int> appendTextToNote(Note note, List<String> texts, {double x = 28}) {
  final rowH = note.rowHeight;
  var bottom = 0.0;
  final used = <int>{...note.lines.keys};
  for (final s in note.strokes) {
    if (s.points.isEmpty) continue;
    if (s.maxY > bottom) bottom = s.maxY;
    used.add(s.row ?? s.rowFor(rowH));
  }
  for (final l in note.lines.values) {
    final y = l.y;
    if (y != null && y + rowH > bottom) bottom = y + rowH;
  }
  for (final r in note.lines.keys) {
    if ((r + 1) * rowH > bottom) bottom = (r + 1) * rowH;
  }
  // 내용이 있으면 한 줄 띄우고, 빈 노트면 첫 줄부터
  var row = bottom <= 0 ? 1 : (bottom / rowH).ceil() + 1;
  final rows = <int>[];
  for (final t in texts) {
    if (t.trim().isEmpty) continue;
    final y = row * rowH + rowH * 0.18;
    final key = freeRowFor(y, rowH, used);
    used.add(key);
    note.lines[key] = NoteLine(t, manual: true, x: x, y: y);
    rows.add(key);
    row = key + 1;
  }
  return rows;
}
