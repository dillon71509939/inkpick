// 폴더(과목)와 시간표에 관한 규칙. 순수 Dart(화면과 DB를 모른다).
//   · 노트의 글을 보고 어느 폴더에 넣을지 고른다(자동 분류)
//   · 시간표에서 지금 수업, 오늘 수업을 찾는다
//   · 검색어가 들어 있는 줄을 찾는다(검색 결과에 보여 줄 한 줄)
import '../models/models.dart';

/// 글에서 [word]가 몇 번 나오는지 센다.
int _count(String text, String word) {
  if (word.isEmpty) return 0;
  var n = 0;
  var from = 0;
  while (true) {
    final i = text.indexOf(word, from);
    if (i < 0) return n;
    n++;
    from = i + word.length;
  }
}

/// 노트의 제목과 글에 가장 많이 나온 과목을 고른다. 하나도 안 나오면 null.
/// 제목에 나온 것은 3번 나온 것으로 친다. 두 과목이 똑같이 나오면 고르지 않는다(틀리게 넣느니 안 넣는다).
Subject? suggestSubject({required String title, required String text, required List<Subject> subjects}) {
  Subject? best;
  var bestScore = 0;
  var tie = false;
  for (final s in subjects) {
    if (s.id == null) continue;
    var score = 0;
    final words = <String>{s.name, ...s.aliases};
    for (final w in words) {
      if (w.trim().length < 2) continue;
      score += _count(title, w) * 3 + _count(text, w);
    }
    if (score > bestScore) {
      best = s;
      bestScore = score;
      tie = false;
    } else if (score == bestScore && score > 0) {
      tie = true;
    }
  }
  return (bestScore > 0 && !tie) ? best : null;
}

/// [now]에 하고 있는 수업. 시작 10분 전부터 끝날 때까지를 그 수업 시간으로 본다.
ClassSlot? currentClass(List<ClassSlot> slots, DateTime now) {
  final minutes = now.hour * 60 + now.minute;
  ClassSlot? found;
  for (final s in slots) {
    if (s.weekday != now.weekday) continue;
    if (minutes >= s.startMinutes - 10 && minutes < s.endMinutes) {
      // 쉬는 시간에 두 수업이 겹치면 이제 시작하는 수업을 고른다
      if (found == null || s.startMinutes > found.startMinutes) found = s;
    }
  }
  return found;
}

/// [day]의 수업을 시작 시각 순서로.
List<ClassSlot> classesOn(List<ClassSlot> slots, DateTime day) {
  final out = <ClassSlot>[
    for (final s in slots)
      if (s.weekday == day.weekday) s
  ];
  out.sort((ClassSlot a, ClassSlot b) => a.startMinutes.compareTo(b.startMinutes));
  return out;
}

/// 다른 수업과 시간이 겹치는가([slot] 자신은 빼고 본다).
bool overlapsOther(List<ClassSlot> slots, ClassSlot slot) {
  for (final s in slots) {
    if (identical(s, slot) || (s.id != null && s.id == slot.id)) continue;
    if (s.weekday != slot.weekday) continue;
    if (slot.startMinutes < s.endMinutes && s.startMinutes < slot.endMinutes) return true;
  }
  return false;
}

/// "9:00"처럼 분을 시각으로.
String fmtMinutes(int minutes) => '${minutes ~/ 60}:${(minutes % 60).toString().padLeft(2, '0')}';

/// 검색어가 들어 있는 첫 줄을 돌려준다. 제목에만 있거나 없으면 null.
String? matchLine(Note note, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return null;
  for (final r in note.sortedRows) {
    final t = note.lines[r]!.text.trim();
    if (t.toLowerCase().contains(q)) return t;
  }
  for (final l in note.doc.split('\n')) {
    final t = l.trim();
    if (t.toLowerCase().contains(q)) return t;
  }
  return null;
}

/// 노트가 검색어에 맞는가(제목, 글, 요약, 정리본). 대소문자는 가리지 않는다.
bool noteMatches(Note note, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  return note.title.toLowerCase().contains(q) ||
      note.text.toLowerCase().contains(q) ||
      note.summary.toLowerCase().contains(q) ||
      note.doc.toLowerCase().contains(q);
}

/// [text]를 검색어가 있는 조각과 없는 조각으로 나눈다: (조각, 검색어인가). 화면에서 검색어만 칠할 때 쓴다.
List<(String, bool)> splitByQuery(String text, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return <(String, bool)>[(text, false)];
  final lower = text.toLowerCase();
  final out = <(String, bool)>[];
  var from = 0;
  while (true) {
    final i = lower.indexOf(q, from);
    if (i < 0) break;
    if (i > from) out.add((text.substring(from, i), false));
    out.add((text.substring(i, i + q.length), true));
    from = i + q.length;
  }
  if (from < text.length) out.add((text.substring(from), false));
  return out;
}

/// 필기 통계 한 줄에 쓸 숫자: (이번 주에 쓴 노트 수, 연속으로 쓴 날 수).
/// 연속 기록은 오늘(오늘 안 썼으면 어제)부터 거꾸로 센다.
(int, int) writingStats(List<Note> notes, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final monday = today.subtract(Duration(days: today.weekday - 1));
  var week = 0;
  final days = <int>{};
  for (final n in notes) {
    final d = DateTime(n.createdAt.year, n.createdAt.month, n.createdAt.day);
    if (!d.isBefore(monday)) week++;
    days.add(d.year * 10000 + d.month * 100 + d.day);
  }
  int key(DateTime d) => d.year * 10000 + d.month * 100 + d.day;
  var cursor = days.contains(key(today)) ? today : DateTime(today.year, today.month, today.day - 1);
  var streak = 0;
  while (days.contains(key(cursor))) {
    streak++;
    cursor = DateTime(cursor.year, cursor.month, cursor.day - 1);
  }
  return (week, streak);
}
