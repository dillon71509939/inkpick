// 일정 규칙 파서 — 팀이 직접 구현하는 핵심 로직. 순수 Dart.
//
// 입력: 인식된 한 줄 텍스트 ("담주 수 데구 과제")
// 출력: ParseResult (날짜·시간·행위·과목)
//
// 처리 순서: 행위 → 날짜(주차 → 절대 → 상대 일 → 상대 주 → 요일 → 일) → 시간 → 과목
import '../models/models.dart';
import '../util/dates.dart';

class ParseResult {
  final String raw;
  final DateTime today; // 해석 기준일(자정)
  final DateTime? date; // 찾은 날짜. hasTime이면 시각 포함
  final bool hasTime;
  final EventType? type;
  final Subject? subject; // 사전에서 찾은 과목
  final String? subjectHint; // 사전에 없지만 과목처럼 보이는 단어
  final String dateExpr; // 원문 날짜 표현 (해석 근거 표시용)
  final String typeExpr; // 원문 행위 표현
  final bool isRange; // "5주차부터 중간 범위"처럼 일정이 아니라 범위 안내인 줄
  final bool fromLlm; // 규칙 파서가 아니라 LLM이 찾아낸 일정(자동 등록하지 않고 물어본다)
  final int? timeMinutes; // 줄에 적힌 시각(자정부터 몇 분). 날짜를 못 찾았어도 시각은 여기에 남는다
  final bool fromTitle; // 날짜를 줄이 아니라 노트 제목에서 가져왔다(자동 등록하지 않고 물어본다)

  const ParseResult({
    required this.raw,
    required this.today,
    this.date,
    this.hasTime = false,
    this.type,
    this.subject,
    this.subjectHint,
    this.dateExpr = '',
    this.typeExpr = '',
    this.isRange = false,
    this.fromLlm = false,
    this.timeMinutes,
    this.fromTitle = false,
  });

  /// 제안 조건: 날짜와 행위가 모두 있고, 범위 안내가 아니고, 지난 날짜가 아닐 때만.
  bool get isSuggestible {
    final d = date;
    if (d == null || type == null || isRange) return false;
    return !dateOnly(d).isBefore(today);
  }

  /// 종류는 있는데 날짜가 없는 줄("자바 시험", "2시 시험").
  /// 종류 낱말만 있는 설명 문장("시험에 나옴")은 빼려고, 과목이나 시각이 같이 있을 때만 본다.
  bool get needsDate => !isRange && type != null && date == null && (subject != null || timeMinutes != null);

  /// 날짜는 있는데 종류가 없는 줄("금요일 3시 데구"). 지난 날짜는 빼고, 과목이나 시각이 같이 있을 때만 본다.
  bool get needsType {
    final d = date;
    if (isRange || d == null || type != null) return false;
    if (dateOnly(d).isBefore(today)) return false;
    return subject != null || hasTime;
  }

  /// 일정으로 보이지만 정보가 빠져서 자동 등록하지 못한 줄인가(사용자에게 확인을 받는다).
  bool get needsConfirm => needsDate || needsType;

  /// 빠진 항목 이름
  String get missingLabel => needsDate ? '날짜 없음' : (needsType ? '종류 없음' : '');

  /// 날짜 없이 시각만 적힌 줄이 앞줄의 날짜를 이어받게 한다.
  ///
  ///   다음주 목요일 일정          ← 날짜가 있는 줄
  ///   09시~12시 정규 자바 수업    ← 시각만 있음 → 다음 주 목요일 9시
  ///   12시~13시 보강 자바 수업    ← 시각만 있음 → 다음 주 목요일 12시
  ///
  /// [previous]는 이 줄보다 앞에 있는 줄들의 해석(가까운 줄이 먼저). 가까운 8줄 안에서만 찾는다.
  ParseResult inheritDate(Iterable<ParseResult> previous) {
    final minutes = timeMinutes;
    if (date != null || minutes == null || isRange) return this;
    var seen = 0;
    // 과목도 윗줄에서 이어받는다: "담주 월요일 인공지능개론" 아래의 "오전 9시30분 시험" → 인공지능개론 시험.
    // 날짜가 적힌 줄까지 올라가는 동안 가장 가까운 줄의 과목(또는 과목으로 보이는 이름)을 쓴다:
    //   모레 객체지향이 아닌 / 머신러닝 딥러닝 / 오후 8시 시험  → 머신러닝 시험
    // 이 줄에 과목이 따로 있으면 그것을 쓴다.
    final mine = subject != null || subjectHint != null;
    Subject? nearSubject;
    String? nearHint;
    for (final p in previous) {
      if (++seen > 8) break;
      if (p.isRange) continue;
      // 과목은 머리말 같은 줄에서만 이어받는다. 그 자체로 일정인 줄("10시 데구 기말 시험")의 과목은
      // 옆 일정의 것이므로 가져오지 않는다("13시 앱 발표"가 데이터구조 발표가 되지 않게).
      if (nearSubject == null && nearHint == null && p.type == null) {
        nearSubject = p.subject;
        nearHint = p.subject == null ? p.subjectHint : null;
      }
      final d = p.date;
      if (d == null) continue;
      return copyWith(
        date: DateTime(d.year, d.month, d.day, minutes ~/ 60, minutes % 60),
        hasTime: true,
        subject: mine ? null : nearSubject,
        subjectHint: mine ? null : nearHint,
      );
    }
    return this;
  }

  /// 일정 제목: "과목 + 종류". 과목 사전에 없는 낱말이라도 줄에 적힌 이름(subjectHint)이 있으면 제목에는 그대로 쓴다
  /// ("인공지능개론 시험"). 과목 폴더와 연결하는 것은 사전에 있는 과목일 때만 한다.
  String get title => titleFor(subject);

  /// [chosen] 과목으로 만든 제목. 과목이 없으면 줄에 적힌 이름을 쓴다.
  String titleFor(Subject? chosen, {bool useHint = true}) {
    final s = chosen?.name ?? (useHint ? subjectHint : null) ?? '';
    final t = type?.label ?? '';
    if (s.isEmpty) return t;
    if (t.isEmpty) return s;
    return '$s $t';
  }

  /// 같은 줄에서 같은 해석을 두 번 제안하지 않기 위한 열쇠.
  String get signature {
    final d = date;
    if (d == null || type == null) return '';
    return '${d.year}-${d.month}-${d.day}|${type!.name}';
  }

  ParseResult copyWith({
    DateTime? date,
    bool? hasTime,
    EventType? type,
    Subject? subject,
    String? subjectHint,
    String? dateExpr,
    bool? fromTitle,
  }) =>
      ParseResult(
        raw: raw,
        today: today,
        date: date ?? this.date,
        hasTime: hasTime ?? this.hasTime,
        type: type ?? this.type,
        subject: subject ?? this.subject,
        subjectHint: subjectHint ?? this.subjectHint,
        dateExpr: dateExpr ?? this.dateExpr,
        typeExpr: typeExpr,
        isRange: isRange,
        fromLlm: fromLlm,
        timeMinutes: timeMinutes,
        fromTitle: fromTitle ?? this.fromTitle,
      );

  /// 종류(시험, 과제 …)는 있는데 날짜가 없는 줄이 노트 제목의 날짜를 쓰게 한다.
  ///
  ///   제목: 12월 10일
  ///   자바 시험          ← 날짜 없음 → 12월 10일 자바 시험(물어보고 등록)
  ///
  /// [title]은 제목을 해석한 결과. 제목에 날짜가 없거나 지난 날짜면 그대로 둔다.
  ParseResult withTitleDate(ParseResult title) {
    final d = title.date;
    if (date != null || type == null || isRange || d == null || title.isRange) return this;
    if (dateOnly(d).isBefore(today)) return this;
    final minutes = timeMinutes;
    return copyWith(
      date: minutes == null ? dateOnly(d) : DateTime(d.year, d.month, d.day, minutes ~/ 60, minutes % 60),
      hasTime: minutes != null,
      dateExpr: '제목의 날짜 ${d.month}/${d.day}',
      fromTitle: true,
    );
  }

  @override
  String toString() =>
      'ParseResult(date=$date, hasTime=$hasTime, type=$type, subject=${subject?.name ?? subjectHint}, expr="$dateExpr", range=$isRange)';
}

class ScheduleParser {
  final Semester semester;
  final List<Subject> subjects;

  ScheduleParser({required this.semester, required this.subjects});

  // ---------------------------------------------------------------- 행위
  // 위에서부터 순서대로 검사한다(긴 표현이 먼저).
  static const List<(String, EventType)> _typeKeywords = [
    ('중간고사', EventType.exam),
    ('기말고사', EventType.exam),
    ('중간시험', EventType.exam),
    ('기말시험', EventType.exam),
    ('중간평가', EventType.exam),
    ('기말평가', EventType.exam),
    ('쪽지시험', EventType.quiz),
    ('퀴즈', EventType.quiz),
    ('레포트', EventType.submit),
    ('리포트', EventType.submit),
    ('보고서', EventType.submit),
    ('과제', EventType.submit),
    ('숙제', EventType.submit),
    ('제출', EventType.submit),
    ('마감', EventType.submit),
    ('시험', EventType.exam),
    ('휴강', EventType.cancel),
    ('보강', EventType.makeup),
    ('발표', EventType.presentation),
  ];

  // 한 글자(자모 1개)만 달라서 헷갈리지만 실제로는 다른 낱말들. 흐릿한 매칭에서 제외한다.
  static const Set<String> _fuzzyStop = {
    '과자', '과세', '화제', '가제', '실험', '보상', '보장', '보간', '휴간', '휴장',
    '발포', '발효', '세출', '제철', '키즈', '레포츠', '휴가', '숙지', '축제', '시점', '시범', '가감', '마담',
    '중간조사', '국제', '교제',
  };

  static const Map<String, int> _weekdayNo = {'월': 1, '화': 2, '수': 3, '목': 4, '금': 5, '토': 6, '일': 7};

  // 요일 한 글자는 뒤가 끝/공백/문장부호/'까지'·'에'일 때만 요일로 본다 ("수업"의 '수' 방지).
  static const String _wd = r'(월|화|수|목|금|토|일)(?:요일|욜|(?=\s|$|[,.)~]|까지|에\s|에$))';

  static final RegExp _reWeek = RegExp(r'(\d{1,2})\s*주\s*차(?:\s*' + _wd + r')?');
  static final RegExp _reAbs =
      RegExp(r'(?<![\d.])(?:(\d{4})\s*[./년]\s*)?(\d{1,2})\s*([/.]|월)\s*(\d{1,2})(?:\s*일)?(?!\d)');
  static final RegExp _reAfterDotDate = RegExp(r'^\s*(?:\.|\(|까지)');
  static final RegExp _reDaysLater = RegExp(r'(\d{1,3})\s*(일|주)\s*(?:뒤|후)(?![가-힣])');
  static final RegExp _reRelDay = RegExp(r'((?:내일|낼)\s*모[레래]|모레|글피|내일|(?<![가-힣])낼)'); // "모래"는 흔한 오타라 "내일모래"로 붙여 쓴 때만 모레로 읽는다
  static final RegExp _reToday = RegExp(r'오늘(?=\s*(?:까지|중|안에|밤|저녁|자정|오후|오전|\d))');
  static final RegExp _reRelWeek = RegExp(
      r'(다다음\s*주|다음\s*다음\s*주|다담주|담담주|다음\s*주|담주|차주|이번\s*주|금주)(?:\s*' + _wd + r')?');
  static final RegExp _reWeekday = RegExp(r'(월|화|수|목|금|토|일)(?:요일|욜)');
  static final RegExp _reDayOnly = RegExp(r'(?<![\d/.월])(\d{1,2})\s*일(?!\s*(?:뒤|후|전|동안|남|안에|이내))(?=\s|$|까지|에|날|[,.)(~])');
  static final RegExp _reTimeKo =
      RegExp(r'(오전|오후|아침|저녁|밤|낮)?\s*(\d{1,2})\s*시(?!간|험|작)(?:\s*(\d{1,2})\s*분|\s*(반))?');
  static final RegExp _reTimeColon = RegExp(r'(?<![\d/.:])(\d{1,2}):(\d{2})(?![\d:])');
  static final RegExp _reSpaces = RegExp(r'\s+');
  static final RegExp _reHangulOnly = RegExp(r'[^가-힣]');
  static final RegExp _reHasDigit = RegExp(r'\d');

  /// 인식 후보 여러 개 중 일정으로 읽히는 후보를 고른다(손글씨 오인식 흡수).
  /// 먼저 낱말이 정확히 맞는 후보를 찾고, 없으면 자모 1개 차이까지 허용해서 다시 찾는다.
  ParseResult parseBest(List<String> candidates, {DateTime? now}) {
    if (candidates.isEmpty) return parse('', now: now);
    final limit = candidates.length < 5 ? candidates.length : 5;
    for (var i = 0; i < limit; i++) {
      final r = _parse(candidates[i], now, false);
      if (r.isSuggestible) return r;
    }
    for (var i = 0; i < limit; i++) {
      final r = _parse(candidates[i], now, true);
      if (r.isSuggestible) return r;
    }
    return parse(candidates.first, now: now);
  }

  ParseResult parse(String raw, {DateTime? now}) => _parse(raw, now, true);

  ParseResult _parse(String raw, DateTime? now, bool allowFuzzy) {
    final today = dateOnly(now ?? DateTime.now());
    final text = raw.replaceAll(_reSpaces, ' ').trim();
    if (text.isEmpty) return ParseResult(raw: raw, today: today);

    final typeHit = _findType(text, allowFuzzy);
    final dateHit = _findDate(text, today);
    final timeHit = _findTime(text);
    // "중간 범위는 5주차부터"처럼 범위만 알리는 줄은 일정이 아니다.
    // 다만 시각이 같이 적혀 있으면("14시 필기시험(범위 1~10장)") 일정에 범위를 덧붙인 것이다.
    final isRange = text.contains('범위') && timeHit == null;

    DateTime? date = dateHit?.$1;
    var hasTime = false;
    if (date != null && timeHit != null) {
      date = DateTime(date.year, date.month, date.day, timeHit.$1, timeHit.$2);
      hasTime = true;
    }

    final subject = _findSubject(text);
    String? hint;
    if (subject == null) {
      hint = _guessSubjectHint(text, [dateHit?.$2 ?? '', timeHit?.$3 ?? '', typeHit?.$2 ?? '']);
    }

    return ParseResult(
      raw: raw,
      today: today,
      date: date,
      hasTime: hasTime,
      type: typeHit?.$1,
      subject: subject,
      subjectHint: hint,
      dateExpr: [dateHit?.$2 ?? '', timeHit?.$3 ?? ''].where((s) => s.isNotEmpty).join(' '),
      typeExpr: typeHit?.$2 ?? '',
      isRange: isRange,
      timeMinutes: timeHit == null ? null : timeHit.$1 * 60 + timeHit.$2,
    );
  }

  // ---------------------------------------------------------------- 행위 찾기
  (EventType, String)? _findType(String text, bool allowFuzzy) {
    // 1) 그대로 들어 있는가
    for (final (k, t) in _typeKeywords) {
      if (text.contains(k)) return (t, k);
    }
    final tokens = text.split(' ');
    // 2) '중간', '기말'은 낱말 하나로 따로 쓰였을 때만 시험으로 본다 ("중간에" 방지)
    for (final tok in tokens) {
      final h = tok.replaceAll(_reHangulOnly, '');
      if (h == '중간' || h == '기말') return (EventType.exam, h);
    }
    // 3) 흐릿한 매칭: 음절 수가 같고 자모 1개만 다르면 같은 낱말로 본다 (과재→과제, 휴깅→휴강)
    if (!allowFuzzy) return null;
    for (final tok in tokens) {
      final full = tok.replaceAll(_reHangulOnly, '');
      // 조사가 붙은 꼴("과재를")도 한 번 더 본다
      final forms = <String>[full];
      for (final p in _particles) {
        if (full.length > p.length + 1 && full.endsWith(p)) {
          forms.add(full.substring(0, full.length - p.length));
          break;
        }
      }
      for (final h in forms) {
        if (h.length < 2 || _fuzzyStop.contains(h)) continue;
        for (final (k, t) in _typeKeywords) {
          if (k.length != h.length) continue;
          if (jamoDistance(h, k) == 1) return (t, h);
        }
      }
    }
    return null;
  }

  // ---------------------------------------------------------------- 날짜 찾기
  /// 반환: (날짜, 원문 표현)
  (DateTime, String)? _findDate(String text, DateTime today) {
    // A. 학사 주차: "5주차", "7주차 월요일"
    final week = _reWeek.firstMatch(text);
    if (week != null) {
      final n = int.parse(week.group(1)!);
      if (n >= 1 && n <= 30) {
        final wd = week.group(2) == null ? null : _weekdayNo[week.group(2)!];
        return (weekToDate(n, semester.startDate, weekday: wd), week.group(0)!.trim());
      }
    }

    // B. 절대 날짜: "10/28", "10월 28일", "10.28", "2026.11.20"
    for (final m in _reAbs.allMatches(text)) {
      final month = int.parse(m.group(2)!);
      final day = int.parse(m.group(4)!);
      if (month < 1 || month > 12 || day < 1 || day > 31) continue;
      if (m.group(3) == '.' && m.group(1) == null) {
        // "2.3" 같은 소수와 헷갈리지 않도록, 점 표기는 연도가 있거나
        // 뒤에 '일'·'.'·'('·'까지'가 올 때만 날짜로 본다 ("11. 20.", "11.20(금)", "11.20까지")
        final rest = text.substring(m.end);
        if (!m.group(0)!.endsWith('일') && !_reAfterDotDate.hasMatch(rest)) continue;
      }
      var year = m.group(1) == null ? today.year : int.parse(m.group(1)!);
      var dt = DateTime(year, month, day);
      if (dt.month != month) continue; // 2월 30일 같은 없는 날짜
      if (m.group(1) == null && daysBetween(dt, today) > 60) {
        // 연도 없이 두 달 넘게 지난 날짜면 내년으로 본다 (12월에 쓴 "1/5")
        year += 1;
        dt = DateTime(year, month, day);
      }
      return (dt, m.group(0)!.trim());
    }

    // C0. "3일 뒤", "2주 후"
    final later = _reDaysLater.firstMatch(text);
    if (later != null) {
      final n = int.parse(later.group(1)!);
      final days = later.group(2) == '주' ? n * 7 : n;
      if (days >= 1 && days <= 365) return (addDays(today, days), later.group(0)!.trim());
    }

    // C. 내일·모레·글피, 그리고 "오늘까지"
    final rel = _reRelDay.firstMatch(text);
    if (rel != null) {
      final word = rel.group(1)!.replaceAll(' ', '');
      int off;
      switch (word) {
        case '내일모레':
        case '내일모래':
        case '낼모레':
        case '낼모래':
        case '모레':
          off = 2;
          break;
        case '글피':
          off = 3;
          break;
        default:
          off = 1; // 내일, 낼
      }
      return (addDays(today, off), rel.group(0)!);
    }
    final tod = _reToday.firstMatch(text);
    if (tod != null) return (today, '오늘');

    // D. 이번 주·다음 주·다다음 주 (+요일)
    final rw = _reRelWeek.firstMatch(text);
    if (rw != null) {
      final w = rw.group(1)!.replaceAll(' ', '');
      int weekOffset;
      switch (w) {
        case '이번주':
        case '금주':
          weekOffset = 0;
          break;
        case '다다음주':
        case '다음다음주':
        case '다담주':
        case '담담주':
          weekOffset = 2;
          break;
        default:
          weekOffset = 1; // 다음주, 담주, 차주
      }
      final monday = addDays(today, -(today.weekday - 1) + 7 * weekOffset);
      final wd = rw.group(2) == null ? null : _weekdayNo[rw.group(2)!];
      DateTime dt;
      if (wd != null) {
        dt = addDays(monday, wd - 1);
      } else if (weekOffset == 0) {
        // "이번 주까지"처럼 요일이 없으면 이번 주 금요일(이미 지났으면 오늘)로 본다
        dt = addDays(monday, 4);
        if (dt.isBefore(today)) dt = today;
      } else {
        dt = monday;
      }
      return (dt, rw.group(0)!.trim());
    }

    // E. 요일만: "금요일" → 다가오는 금요일(오늘 포함)
    final wdm = _reWeekday.firstMatch(text);
    if (wdm != null) {
      final wd = _weekdayNo[wdm.group(1)!]!;
      var diff = wd - today.weekday;
      if (diff < 0) diff += 7;
      return (addDays(today, diff), wdm.group(0)!);
    }

    // F. "28일" 단독 → 이번 달(지났으면 다음 달)
    final dm = _reDayOnly.firstMatch(text);
    if (dm != null) {
      final day = int.parse(dm.group(1)!);
      if (day >= 1 && day <= 31) {
        var dt = DateTime(today.year, today.month, day);
        if (dt.month != today.month || dt.isBefore(today)) {
          dt = DateTime(today.year, today.month + 1, day);
        }
        if (dt.day == day) return (dt, dm.group(0)!.trim());
      }
    }
    return null;
  }

  /// 'N주차' → 날짜. 학기 시작일이 속한 주의 월요일을 1주차 월요일로 본다.
  static DateTime weekToDate(int week, DateTime semesterStart, {int? weekday}) {
    final s = dateOnly(semesterStart);
    final monday = addDays(s, -(s.weekday - 1));
    final base = addDays(monday, 7 * (week - 1));
    return weekday == null ? base : addDays(base, weekday - 1);
  }

  // ---------------------------------------------------------------- 시간 찾기
  /// 반환: (시, 분, 원문 표현)
  (int, int, String)? _findTime(String text) {
    final c = _reTimeColon.firstMatch(text);
    if (c != null) {
      final h = int.parse(c.group(1)!);
      final m = int.parse(c.group(2)!);
      if (h <= 23 && m <= 59) return (h, m, c.group(0)!);
    }
    final k = _reTimeKo.firstMatch(text);
    if (k != null) {
      var h = int.parse(k.group(2)!);
      var m = 0;
      if (k.group(3) != null) m = int.parse(k.group(3)!);
      if (k.group(4) != null) m = 30;
      final mark = k.group(1);
      if (h > 23 || m > 59) return null;
      if ((mark == '밤' || mark == '오전') && h == 12) {
        h = 0; // 밤 12시, 오전 12시 = 0시
      } else if (mark == '오후' || mark == '저녁' || mark == '밤' || mark == '낮') {
        if (h < 12) h += 12;
      } else if (mark == null && h >= 1 && h <= 7) {
        h += 12; // 표시가 없으면 1~7시는 오후로 본다 (수업 시간대)
      }
      if (h > 23) return null;
      return (h, m, k.group(0)!.trim());
    }
    return null;
  }

  // ---------------------------------------------------------------- 과목 찾기
  Subject? _findSubject(String text) {
    // 긴 이름·약어부터 맞춰 본다 (데이터구조 > 데구)
    final entries = <(String, Subject)>[];
    for (final s in subjects) {
      if (s.name.trim().isNotEmpty) entries.add((s.name.trim(), s));
      for (final a in s.aliases) {
        if (a.trim().isNotEmpty) entries.add((a.trim(), s));
      }
    }
    entries.sort((a, b) => b.$1.length.compareTo(a.$1.length));
    for (final (k, s) in entries) {
      if (text.contains(k)) return s;
    }
    return null;
  }

  static const Set<String> _fillers = {
    '까지', '부터', '제출', '범위', '있음', '없음', '공지', '안내', '수업', '시간', '교수님', '이번', '다음', '오늘', '내일',
    '실시', '준비', '예정', '진행', '참고', '필수', '완료', '확인', '변경', '장소', '강의실',
    '시작', '종료', '마감', '일정', '오전', '오후', '아침', '저녁', '점심', '정규', '온라인', '대면', '중요', '주의', '기한',
    '이다', '아닌', '아니라', '아니고', '아님', '말고', '그리고', '또는', '관련', '대한', '우리', '이제', '진짜', '정말', '너무', '근데', '그냥', '모레', '글피', '내일모레', '내일모래', '낼모레', '낼모래',
    '월요일', '화요일', '수요일', '목요일', '금요일', '토요일', '일요일', '월욜', '화욜', '수욜', '목욜', '금욜', '토욜', '일욜', '주말', '평일',
  };
  static const List<String> _verbEndings = ['니다', '세요', '어요', '아요', '해요', '했음', '바람', '이다', '한다', '된다', '있다', '없다', '이야', '거야', '같다', '이래', '이네'];
  // 바로 뒤에 이 말이 오면 그 낱말은 "이 과목이 아니다"라는 뜻이다("객체지향이 아닌 …")
  static const List<String> _negations = ['아닌', '아니라', '아니고', '아님', '말고', '빼고', '제외'];
  static const List<String> _particles = ['까지', '부터', '에서', '은', '는', '이', '가', '을', '를', '의', '에', '도', '과', '와'];

  /// 사전에 없는 과목 후보: 날짜·시간·행위 표현을 지우고 남은 첫 낱말.
  String? _guessSubjectHint(String text, List<String> used) {
    var rest = text;
    for (final u in used) {
      if (u.isNotEmpty) rest = rest.replaceAll(u, ' ');
    }
    for (final (k, _) in _typeKeywords) {
      // 종류 낱말과 거기 붙은 꼬리("시험이다", "시험시작", "과제임")까지 지운다. 앞에 붙은 말("자바시험")은 남는다
      rest = rest.replaceAll(RegExp('${RegExp.escape(k)}[가-힣]*'), ' ');
    }
    final tokens = rest.split(_reSpaces);
    for (var i = 0; i < tokens.length; i++) {
      var tok = tokens[i];
      // "객체지향이 아닌 머신러닝": 아니라고 한 낱말은 과목이 아니다
      final next = i + 1 < tokens.length ? tokens[i + 1] : '';
      if (_negations.any((String n) => next.startsWith(n))) continue;
      tok = tok.replaceAll(RegExp(r'[^0-9A-Za-z가-힣]'), '');
      if (tok.length < 2 || _reHasDigit.hasMatch(tok) || _fillers.contains(tok)) continue;
      var looksLikeVerb = false;
      for (final e in _verbEndings) {
        if (tok.endsWith(e)) looksLikeVerb = true;
      }
      if (looksLikeVerb) continue;
      for (final p in _particles) {
        if (tok.length > p.length + 1 && tok.endsWith(p)) {
          tok = tok.substring(0, tok.length - p.length);
          break;
        }
      }
      if (tok.length >= 2 && !_fillers.contains(tok)) return tok;
    }
    return null;
  }

  // ---------------------------------------------------------------- 자모 편집 거리
  /// 한글 음절을 초성·중성·종성으로 풀어 놓은 숫자 목록.
  static List<int> toJamo(String s) {
    final out = <int>[];
    for (final c in s.codeUnits) {
      if (c >= 0xAC00 && c <= 0xD7A3) {
        final n = c - 0xAC00;
        out.add(n ~/ 588); // 초성 0~18
        out.add(100 + (n % 588) ~/ 28); // 중성 100~120
        final jong = n % 28;
        if (jong != 0) out.add(200 + jong); // 종성 201~227
      } else {
        out.add(1000 + c);
      }
    }
    return out;
  }

  /// 두 낱말을 자모 단위로 비교한 편집 거리(삽입·삭제·교체 횟수의 최솟값).
  static int jamoDistance(String a, String b) {
    final x = toJamo(a);
    final y = toJamo(b);
    var prev = List<int>.generate(y.length + 1, (j) => j);
    for (var i = 1; i <= x.length; i++) {
      final cur = List<int>.filled(y.length + 1, 0);
      cur[0] = i;
      for (var j = 1; j <= y.length; j++) {
        final cost = x[i - 1] == y[j - 1] ? 0 : 1;
        var best = prev[j] + 1; // 삭제
        if (cur[j - 1] + 1 < best) best = cur[j - 1] + 1; // 삽입
        if (prev[j - 1] + cost < best) best = prev[j - 1] + cost; // 교체
        cur[j] = best;
      }
      prev = cur;
    }
    return prev[y.length];
  }
}
