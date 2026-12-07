// 날짜 표시·계산 도우미. 외부 패키지 없이 한국어 형식을 직접 만든다.

const List<String> kWeekdayNames = ['월', '화', '수', '목', '금', '토', '일'];

/// 시·분·초를 버리고 날짜만 남긴다.
DateTime dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// d에 n일을 더한 날짜(자정 기준).
DateTime addDays(DateTime d, int n) => DateTime(d.year, d.month, d.day + n);

/// 두 날짜 사이의 일수(b - a). 시각은 무시한다.
int daysBetween(DateTime a, DateTime b) {
  final ua = DateTime.utc(a.year, a.month, a.day);
  final ub = DateTime.utc(b.year, b.month, b.day);
  return ub.difference(ua).inDays;
}

String weekdayName(DateTime d) => kWeekdayNames[d.weekday - 1];

/// 11/18(수)
String fmtMd(DateTime d) => '${d.month}/${d.day}(${weekdayName(d)})';

/// 2026년 11월 18일 (수)
String fmtFull(DateTime d) => '${d.year}년 ${d.month}월 ${d.day}일 (${weekdayName(d)})';

/// 오후 3:05
String fmtTime(DateTime d) {
  final ampm = d.hour < 12 ? '오전' : '오후';
  var h = d.hour % 12;
  if (h == 0) h = 12;
  final m = d.minute.toString().padLeft(2, '0');
  return '$ampm $h:$m';
}

/// 11/18 14:05
String fmtStamp(DateTime d) =>
    '${d.month}/${d.day} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

/// D-day 표기: 오늘이면 D-DAY, 미래면 D-3, 지났으면 D+2
String ddayLabel(DateTime target, DateTime today) {
  final n = daysBetween(today, target);
  if (n == 0) return 'D-DAY';
  if (n > 0) return 'D-$n';
  return 'D+${-n}';
}

bool sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

/// 2026년 11월
String fmtYm(DateTime d) => '${d.year}년 ${d.month}월';

/// 2026-11-18
String fmtIso(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

final RegExp _reIso = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})$');

/// "2026-11-18" → 날짜. 형식이 다르거나 없는 날짜(2월 30일 등)면 null.
DateTime? parseIsoDate(String s) {
  final m = _reIso.firstMatch(s.trim());
  if (m == null) return null;
  final y = int.parse(m.group(1)!);
  final mo = int.parse(m.group(2)!);
  final d = int.parse(m.group(3)!);
  if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
  final dt = DateTime(y, mo, d);
  if (dt.month != mo || dt.day != d) return null;
  return dt;
}

/// 달력 한 달치 칸(6주 × 7일 = 42칸). 일요일부터 시작하며 앞뒤 달의 날짜로 빈칸을 채운다.
List<DateTime> monthGrid(DateTime month) {
  final first = DateTime(month.year, month.month, 1);
  final lead = first.weekday % 7; // 일=0, 월=1 … 토=6
  final start = addDays(first, -lead);
  return [for (var i = 0; i < 42; i++) addDays(start, i)];
}

/// 날짜를 하루 단위 열쇠로 바꾼다(20261118). 달력의 점 표시 등에서 Map의 키로 쓴다.
int dayKey(DateTime d) => d.year * 10000 + d.month * 100 + d.day;

/// 홈 화면 인사말의 둘째 줄. 시간대에 따라 바뀐다.
/// 아침(5~11시), 점심(11~15시), 그 밖(저녁·밤)
String greetingLine(DateTime now) {
  final h = now.hour;
  if (h >= 5 && h < 11) return '오늘도 좋은 하루 보내세요!';
  if (h >= 11 && h < 15) return '좋은 점심 되세요!';
  return '오늘 하루는 어땠나요?';
}

/// 홈 화면 인사말의 첫 줄. 이름이 없으면 이름 없이 인사한다.
String greetingHello(String name) {
  final n = name.trim();
  return n.isEmpty ? '안녕하세요' : '안녕하세요, $n님';
}

/// 노트 목록의 날짜 표기: 오늘이면 "오늘", 아니면 11/27
String fmtRecent(DateTime d, DateTime now) => sameDay(d, now) ? '오늘' : '${d.month}/${d.day}';
