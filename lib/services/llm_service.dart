// LLM 서비스 (Google Gemini API). 세 가지 일을 맡는다.
//
//   1) 교정      : ML Kit이 낸 인식 후보(글자 "모양"만 본 결과)를 문맥에 맞는 문장으로 고친다.
//   2) 일정 찾기 : 교정한 문장이 날짜가 정해진 일정인지 판단해 날짜·시각·종류·과목을 뽑는다.
//   3) 문서 정리 : 노트 전체를 제목·소제목·항목으로 정리한다.
//
// 1)과 2)는 한 번의 요청으로 같이 처리한다(여러 줄을 묶어 보낸다 → 요청 횟수와 지연을 줄인다).
// 실패하면 빈 결과를 돌려주고, 호출한 쪽은 ML Kit 결과와 규칙 파서만으로 계속 동작한다.
// 프롬프트 작성과 응답 해석은 네트워크와 분리된 순수 함수라서 단위 테스트로 검증한다.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/models.dart';
import '../util/dates.dart';

/// 분석을 요청할 한 줄: 줄 번호와 ML Kit 후보들(가능성 높은 순).
class LlmLine {
  final int row;
  final List<String> candidates;
  const LlmLine(this.row, this.candidates);
}

/// LLM이 찾은 일정(검증을 통과한 것만 만들어진다).
class LlmSchedule {
  final DateTime date; // hasTime이면 시각 포함
  final bool hasTime;
  final EventType type;
  final String? subjectName;
  const LlmSchedule({required this.date, this.hasTime = false, required this.type, this.subjectName});
}

/// 한 줄의 분석 결과. text가 null이면 교정 결과를 쓸 수 없다는 뜻(ML Kit 결과를 그대로 쓴다).
class LlmLineResult {
  final String? text;
  final LlmSchedule? schedule;
  const LlmLineResult({this.text, this.schedule});
}

/// 정리된 문서
class LlmDoc {
  final String title;
  final String body; // "# 제목", "## 소제목", "- 항목" 형식
  final String summary; // 노트 내용을 한 문장으로 줄인 것(없으면 빈 문자열)
  const LlmDoc(this.title, this.body, {this.summary = ''});
}

class LlmService {
  LlmService._();
  static final LlmService instance = LlmService._();

  /// 빌드할 때 넣은 키(--dart-define=GEMINI_API_KEY=...). 없으면 빈 문자열.
  static const String builtInKey = String.fromEnvironment('GEMINI_API_KEY');

  static const String defaultModel = 'gemini-2.5-flash-lite';

  /// 설정한 모델이 없어졌을 때(404) 차례로 시도할 모델
  static const List<String> fallbackModels = <String>['gemini-3.1-flash-lite', 'gemini-2.5-flash-lite', 'gemini-2.5-flash'];

  /// Claude(Anthropic) 키를 넣었을 때 쓰는 모델과, 그 모델이 없을 때 차례로 시도할 모델
  static const String defaultClaudeModel = 'claude-haiku-5-5';
  static const List<String> claudeFallbackModels = <String>['claude-haiku-5-5', 'claude-sonnet-5-5'];

  /// Claude API 주소. 단위 테스트에서 가짜 서버로 바꿔 끼울 수 있게 변수로 둔다.
  static Uri claudeEndpoint = defaultClaudeEndpoint;
  static final Uri defaultClaudeEndpoint = Uri.https('api.anthropic.com', '/v1/messages');

  /// 키의 모양으로 어느 회사의 키인지 안다. Anthropic 키는 "sk-ant-"로 시작한다.
  /// 키 대신 쓰는 표시: "내 키 없이, 로그인한 계정으로 서버가 대신 불러 준다".
  static const String serverKey = 'server';

  /// 서버에게 대신 불러 달라고 하는 함수(동기화가 시작할 때 넣어 준다). 일의 종류(lines/doc/speech)와 글을 받아 답을 돌려준다.
  /// 실패하면 이유를 담은 [LlmServerException]을 던진다.
  static Future<String> Function(String task, String text)? serverCall;

  static bool isClaudeKey(String key) => key.trim().startsWith('sk-ant-');

  /// 키에 맞는 서비스 이름(설정 화면에 보여 준다)
  static String providerName(String key) => isClaudeKey(key) ? 'Claude' : 'Gemini';

  static const int _maxCandidates = 4;

  /// 요청을 보낼 주소. 단위 테스트에서 가짜 서버로 바꿔 끼울 수 있게 변수로 둔다.
  static Uri Function(String model) endpointFor = defaultEndpoint;

  static Uri defaultEndpoint(String model) =>
      Uri.https('generativelanguage.googleapis.com', '/v1beta/models/$model:generateContent');

  /// 한도 초과·서버 오류일 때 다시 시도하기 전에 기다리는 시간
  static Duration retryDelay = const Duration(milliseconds: 1500);

  /// 마지막 실패 사유(성공하면 null)
  String? lastError;

  // 설정한 모델 이름 → 실제로 응답한 모델 이름(대체 모델을 찾았을 때 다음부터 바로 쓴다)
  final Map<String, String> _resolvedModel = <String, String>{};

  // ================================================================ 1)+2) 줄 분석
  static const String lineSystem = '''
너는 대학생의 손글씨 필기를 다루는 도구다. 줄마다 두 가지 일을 한다.

[1] 교정
각 줄에는 손글씨 인식기가 낸 후보가 가능성 높은 순서로 주어진다. 후보에는 글자 모양이 비슷해서 생긴 오류(받침 누락, 비슷한 자모 혼동, 띄어쓰기 오류)가 섞여 있다.
- 후보들과 앞줄 문맥, 과목 목록을 참고해 글쓴이가 실제로 쓴 문장 하나를 추정해 "text"에 넣는다.
- 후보에 있는 글자를 바탕으로 오인식만 고친다. 후보에 없는 내용을 새로 만들거나 덧붙이지 않는다.
- 글쓴이의 줄임말과 말투를 그대로 둔다("담주", "낼", "데구" 같은 말을 풀어 쓰지 않는다). 문장을 다듬거나 요약하지 않는다.
- 숫자, 날짜, 시각, 영문, 기호는 후보에 있는 그대로 둔다. 확실하지 않으면 1번 후보의 값을 쓴다.
- 과목 목록은 후보에 이미 그 과목 이름이나 줄임말과 비슷한 글자가 있을 때만 참고한다. 후보에 없는 과목 이름을 문장에 넣지 않는다.
- 필기는 과목과 상관없는 일상적인 메모일 수도 있다. 뜻이 통하게 만들려고 낱말을 바꿔 넣지 않는다.
- 고칠 근거가 없으면 1번 후보를 그대로 쓴다.

[2] 일정
교정한 문장이 "날짜가 정해진 일정"이면 "schedule"에 적고, 아니면 null로 둔다.
- 일정으로 보는 것: 과제·보고서 제출 마감, 시험, 퀴즈, 휴강, 보강, 발표, 그 밖에 날짜가 정해진 약속.
- 일정이 아닌 것: 날짜가 없는 문장, 수업 내용 설명, 시험 범위 안내, 이미 지난 일.
- date: [날짜 기준]의 달력으로 계산한 실제 날짜(YYYY-MM-DD). "담주"·"다음주"는 다음 주, "낼"은 내일, "N주차"는 그 주의 월요일(요일이 함께 있으면 그 요일)이다. 요일만 있으면 오늘 이후 가장 가까운 그 요일이다.
- time: 문장에 시각이 있으면 24시간제 HH:MM, 없으면 null. 오전·오후 표시가 없는 1~7시는 오후로 본다.
- type: submit(과제·보고서 제출), exam(시험), quiz(퀴즈), cancel(휴강), makeup(보강), presentation(발표), other(그 밖의 일정) 중 하나.
- subject: [과목 목록]에 있는 과목이면 그 정식 이름, 없으면 null.
- 날짜를 확실히 정할 수 없으면 schedule을 null로 둔다.

입력에 있는 모든 줄 번호에 대해 정확히 하나씩 답한다. 출력은 JSON 하나만 낸다. 설명을 붙이지 않는다.
{"lines":[{"row":줄번호,"text":"교정한 문장","schedule":null},{"row":줄번호,"text":"교정한 문장","schedule":{"date":"YYYY-MM-DD","time":null,"type":"submit","subject":null}}]}''';

  /// 날짜 계산에 쓸 기준표. LLM은 날짜 셈을 자주 틀리므로 달력을 직접 보여 준다.
  static String buildDateBlock(DateTime now, {DateTime? semesterStart}) {
    final today = dateOnly(now);
    final b = StringBuffer();
    b.writeln('[날짜 기준]');
    var todayLine = '오늘: ${fmtIso(today)} (${weekdayName(today)})';
    if (semesterStart != null) {
      final s = dateOnly(semesterStart);
      final firstMonday = addDays(s, -(s.weekday - 1));
      final diff = daysBetween(firstMonday, today);
      if (diff >= 0) todayLine += ', ${diff ~/ 7 + 1}주차';
      b.writeln(todayLine);
      b.writeln('1주차 월요일: ${fmtIso(firstMonday)}');
    } else {
      b.writeln(todayLine);
    }
    final monday = addDays(today, -(today.weekday - 1));
    const names = <String>['이번 주', '다음 주', '다다음 주'];
    for (var w = 0; w < names.length; w++) {
      final days = <String>[for (var i = 0; i < 7; i++) fmtMd(addDays(monday, w * 7 + i))];
      b.writeln('${names[w]}: ${days.join(' ')}');
    }
    return b.toString();
  }

  /// 줄 분석 요청의 본문. 테스트할 수 있게 순수 함수로 둔다.
  static String buildLinePrompt({
    required List<LlmLine> lines,
    required DateTime now,
    DateTime? semesterStart,
    List<String> contextLines = const <String>[],
    List<Subject> subjects = const <Subject>[],
  }) {
    final b = StringBuffer();
    b.writeln(buildDateBlock(now, semesterStart: semesterStart));
    _writeSubjects(b, subjects);
    if (contextLines.isNotEmpty) {
      b.writeln('[앞줄] (이미 확정된 내용, 고치지 않는다)');
      for (final c in contextLines) {
        b.writeln(_oneLine(c));
      }
      b.writeln();
    }
    b.writeln('[분석할 줄]');
    for (final l in lines) {
      b.writeln('줄 ${l.row}');
      final cands = l.candidates.take(_maxCandidates).toList();
      for (var i = 0; i < cands.length; i++) {
        b.writeln('  ${i + 1}. ${_oneLine(cands[i])}');
      }
    }
    return b.toString();
  }

  static void _writeSubjects(StringBuffer b, List<Subject> subjects) {
    if (subjects.isEmpty) return;
    b.writeln('[과목 목록] (괄호 안은 줄임말)');
    for (final s in subjects) {
      b.writeln(s.aliases.isEmpty ? '- ${s.name}' : '- ${s.name} (${s.aliases.join(', ')})');
    }
    b.writeln();
  }

  static String _oneLine(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

  /// 모델이 낸 글에서 JSON 객체를 꺼낸다(```json 으로 감싼 경우 포함). 실패하면 null.
  static Map<Object?, Object?>? _decodeObject(String text) {
    final t = text.trim();
    final start = t.indexOf('{');
    final end = t.lastIndexOf('}');
    if (start < 0 || end <= start) return null;
    try {
      final decoded = jsonDecode(t.substring(start, end + 1));
      return decoded is Map ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// 줄 분석 응답 해석. [byRow]는 요청했던 줄 번호 → 후보들. 형식이 어긋난 줄은 버린다.
  static Map<int, LlmLineResult> parseLineResponse(String text, Map<int, List<String>> byRow, DateTime now) {
    final out = <int, LlmLineResult>{};
    final decoded = _decodeObject(text);
    if (decoded == null) return out;
    final list = decoded['lines'];
    if (list is! List) return out;
    for (final item in list) {
      if (item is! Map) continue;
      final row = _toInt(item['row']);
      if (row == null || !byRow.containsKey(row) || out.containsKey(row)) continue;
      String? fixed;
      final textValue = item['text'];
      if (textValue is String) {
        final t = _oneLine(textValue);
        if (isPlausible(t, byRow[row]!)) fixed = t;
      }
      final schedule = parseSchedule(item['schedule'], now);
      if (fixed == null && schedule == null) continue;
      out[row] = LlmLineResult(text: fixed, schedule: schedule);
    }
    return out;
  }

  static int? _toInt(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v.trim());
    return null;
  }

  static final RegExp _reTime = RegExp(r'^(\d{1,2}):(\d{2})$');

  /// LLM이 준 일정을 검사한다. 날짜 형식이 틀렸거나, 지난 날짜이거나, 1년 넘게 먼 날짜이거나,
  /// 종류가 목록에 없으면 버린다(null).
  static LlmSchedule? parseSchedule(Object? json, DateTime now) {
    if (json is! Map) return null;
    final dateValue = json['date'];
    if (dateValue is! String) return null;
    final day = parseIsoDate(dateValue);
    if (day == null) return null;
    final today = dateOnly(now);
    if (day.isBefore(today) || daysBetween(today, day) > 366) return null;

    EventType? type;
    final typeValue = json['type'];
    if (typeValue is String) {
      for (final t in EventType.values) {
        if (t != EventType.review && t.name == typeValue.trim()) type = t;
      }
    }
    if (type == null) return null;

    var date = day;
    var hasTime = false;
    final timeValue = json['time'];
    if (timeValue is String) {
      final m = _reTime.firstMatch(timeValue.trim());
      if (m != null) {
        final h = int.parse(m.group(1)!);
        final mi = int.parse(m.group(2)!);
        if (h >= 0 && h <= 23 && mi >= 0 && mi <= 59) {
          date = DateTime(day.year, day.month, day.day, h, mi);
          hasTime = true;
        }
      }
    }

    String? subject;
    final subjectValue = json['subject'];
    if (subjectValue is String && subjectValue.trim().isNotEmpty && subjectValue.trim() != 'null') {
      subject = subjectValue.trim();
    }
    return LlmSchedule(date: date, hasTime: hasTime, type: type, subjectName: subject);
  }

  /// 교정 결과가 믿을 만한지 본다. 후보와 길이가 크게 다르면(내용을 지어냈거나 잘라먹은 경우) 버린다.
  static bool isPlausible(String corrected, List<String> candidates) {
    final c = corrected.replaceAll(' ', '');
    if (c.isEmpty || candidates.isEmpty) return false;
    var minLen = 1 << 30;
    var maxLen = 0;
    for (final cand in candidates.take(_maxCandidates)) {
      final n = cand.replaceAll(' ', '').length;
      if (n == 0) continue;
      if (n < minLen) minLen = n;
      if (n > maxLen) maxLen = n;
    }
    if (maxLen == 0) return false;
    // 글자 수가 가장 짧은 후보의 절반보다 짧거나, 가장 긴 후보보다 2글자+30% 넘게 길면 의심
    if (c.length * 2 < minLen) return false;
    if (c.length > maxLen + 2 + (maxLen * 3) ~/ 10) return false;
    // 가장 가까운 후보와 글자의 절반 넘게 다르면 "교정"이 아니라 다른 문장을 쓴 것이다
    var best = 1 << 30;
    var bestLen = 1;
    for (final cand in candidates.take(_maxCandidates)) {
      final k = cand.replaceAll(' ', '');
      if (k.isEmpty) continue;
      final d = editDistance(c, k);
      if (d < best) {
        best = d;
        bestLen = c.length > k.length ? c.length : k.length;
      }
    }
    if (best * 2 > bestLen) return false;
    return true;
  }

  /// 두 문자열의 편집 거리(글자 단위): 한쪽을 다른 쪽으로 바꾸는 데 필요한 삽입·삭제·교체 횟수
  static int editDistance(String a, String b) {
    if (a.isEmpty) return b.length;
    if (b.isEmpty) return a.length;
    var prev = List<int>.generate(b.length + 1, (int i) => i);
    for (var i = 1; i <= a.length; i++) {
      final cur = List<int>.filled(b.length + 1, 0);
      cur[0] = i;
      for (var j = 1; j <= b.length; j++) {
        final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
        var v = prev[j - 1] + cost;
        if (prev[j] + 1 < v) v = prev[j] + 1;
        if (cur[j - 1] + 1 < v) v = cur[j - 1] + 1;
        cur[j] = v;
      }
      prev = cur;
    }
    return prev[b.length];
  }

  /// 여러 줄을 한 번에 분석한다. 돌려주는 맵에는 쓸 만한 결과가 나온 줄만 들어 있다.
  Future<Map<int, LlmLineResult>> analyzeLines({
    required String apiKey,
    String model = defaultModel,
    required List<LlmLine> lines,
    List<String> contextLines = const <String>[],
    List<Subject> subjects = const <Subject>[],
    DateTime? now,
    DateTime? semesterStart,
  }) async {
    if (lines.isEmpty) return <int, LlmLineResult>{};
    final at = now ?? DateTime.now();
    final text = await _generate(
      apiKey: apiKey,
      model: model,
      system: lineSystem,
      user: buildLinePrompt(
        lines: lines,
        now: at,
        semesterStart: semesterStart,
        contextLines: contextLines,
        subjects: subjects,
      ),
      timeout: const Duration(seconds: 12),
    );
    if (text == null) return <int, LlmLineResult>{};
    final byRow = <int, List<String>>{for (final l in lines) l.row: l.candidates};
    return parseLineResponse(text, byRow, at);
  }

  // ================================================================ 3) 문서 정리
  static const String docSystem = '''
너는 대학생의 필기 텍스트를 읽기 좋은 문서로 정리하는 도구다.

규칙
1. 원문에 있는 내용만 쓴다. 설명, 예시, 추측을 덧붙이지 않는다. 원문의 숫자·날짜·용어는 그대로 둔다.
2. 형식: 첫 줄은 "# 제목"(원문 내용을 대표하는 짧은 제목). 필요하면 "## 소제목"으로 묶고, 내용은 "- "로 시작하는 짧은 항목으로 쓴다.
3. 과제·시험·휴강처럼 날짜가 있는 일정은 "## 일정" 아래에 모은다. 일정이 없으면 이 소제목을 만들지 않는다.
4. 줄임말은 뜻이 분명할 때만 과목 목록의 정식 이름으로 바꾼다.
5. 원문이 아주 짧으면 억지로 늘리지 않는다.
6. summary에는 노트 전체 내용을 한 문장(40자 이내)으로 줄여 쓴다. 원문에 없는 내용은 넣지 않는다.
7. 원문의 "# 제목", 줄 앞의 빈칸(들여쓰기), "- " 목록, 번호(1. ①), **강조**는 필기한 사람이 직접 만든 구조다. 줄의 순서와 상하 관계(들여쓰기)를 바꾸지 말고 그대로 살린다. 이미 구조가 있는 부분은 새로 묶거나 나누지 않는다. 구조가 없는 부분만 2번 형식으로 정리한다.

출력은 JSON 하나만 낸다. 설명을 붙이지 않는다.
{"title":"제목","summary":"한 줄 요약","body":"# 제목\\n\\n- 항목"}''';

  static String buildDocPrompt({required String text, List<Subject> subjects = const <Subject>[]}) {
    final b = StringBuffer();
    _writeSubjects(b, subjects);
    b.writeln('[원문]');
    b.writeln(text.trim());
    return b.toString();
  }

  /// 문서 정리 응답 해석. 원문보다 지나치게 길면(내용을 지어낸 경우) 버린다.
  static LlmDoc? parseDocResponse(String text, String original) {
    final decoded = _decodeObject(text);
    if (decoded == null) return null;
    final bodyValue = decoded['body'];
    if (bodyValue is! String) return null;
    final body = bodyValue.replaceAll('\r\n', '\n').trim();
    if (body.isEmpty) return null;
    if (body.length > original.trim().length * 2 + 200) return null;
    var title = '';
    final titleValue = decoded['title'];
    if (titleValue is String) title = _oneLine(titleValue);
    if (title.isEmpty) {
      final first = body.split('\n').first.trim();
      if (first.startsWith('# ')) title = first.substring(2).trim();
    }
    if (title.length > 40) title = title.substring(0, 40);
    var summary = '';
    final summaryValue = decoded['summary'];
    if (summaryValue is String) summary = _oneLine(summaryValue);
    if (summary.length > 60) summary = '${summary.substring(0, 60)}…';
    return LlmDoc(title, body, summary: summary);
  }

  /// 노트 전체 텍스트를 문서로 정리한다. 실패하면 null(이유는 [lastError]).
  Future<LlmDoc?> tidy({
    required String apiKey,
    String model = defaultModel,
    required String text,
    List<Subject> subjects = const <Subject>[],
  }) async {
    if (text.trim().isEmpty) {
      lastError = '정리할 내용이 없습니다';
      return null;
    }
    final out = await _generate(
      apiKey: apiKey,
      model: model,
      system: docSystem,
      user: buildDocPrompt(text: text, subjects: subjects),
      timeout: const Duration(seconds: 25),
    );
    if (out == null) return null;
    final doc = parseDocResponse(out, text);
    if (doc == null) lastError = '정리 결과를 읽지 못했습니다';
    return doc;
  }

  // ================================================================ 4) 녹음 요약
  static const String speechSystem = '''
너는 수업·회의 녹음을 글로 옮긴 것을 읽고 요약하는 도구다. 글은 음성 인식 결과라 틀린 낱말이 섞여 있다.

규칙
1. 녹음에 나온 내용만 쓴다. 설명이나 추측을 덧붙이지 않는다. 숫자와 날짜는 그대로 둔다.
2. title: 내용을 대표하는 짧은 제목(20자 이내).
3. summary: "- "로 시작하는 짧은 항목 3~8개. 한 줄에 하나씩, 줄바꿈으로 나눈다. 과제·시험처럼 날짜가 있는 일정은 "- [일정] "으로 시작한다.
4. 분명한 인식 오류는 문맥과 과목 목록을 보고 바로잡아 쓴다. 확실하지 않으면 원문대로 둔다.
5. 내용이 아주 짧으면 억지로 늘리지 않는다.

출력은 JSON 하나: {"title": "...", "summary": "- ...\\n- ..."}
''';

  /// 녹음 요약 응답 해석: (제목, 요약). 요약이 없거나 원문보다 길면(지어낸 경우) null.
  static (String, String)? parseSpeechResponse(String text, String original) {
    final decoded = _decodeObject(text);
    if (decoded == null) return null;
    final value = decoded['summary'];
    if (value is! String) return null;
    final lines = <String>[
      for (final l in value.replaceAll('\r\n', '\n').split('\n'))
        if (l.trim().isNotEmpty) l.trim().startsWith('-') ? l.trim() : '- ${l.trim()}'
    ];
    if (lines.isEmpty) return null;
    final summary = lines.take(12).join('\n');
    if (summary.length > original.trim().length + 200) return null;
    var title = decoded['title'] is String ? _oneLine(decoded['title'] as String) : '';
    if (title.length > 30) title = title.substring(0, 30);
    return (title, summary);
  }

  /// 녹음을 옮긴 글을 요약한다. 실패하면 null(이유는 [lastError]).
  Future<(String, String)?> summarizeSpeech({
    required String apiKey,
    String model = defaultModel,
    required String text,
    List<Subject> subjects = const <Subject>[],
  }) async {
    var body = text.trim();
    if (body.length < 20) {
      lastError = '요약할 내용이 너무 짧습니다';
      return null;
    }
    // 아주 긴 녹음은 앞에서부터 6만 자까지만 보낸다(한 시간 수업이 2만 자쯤이다)
    if (body.length > 60000) body = body.substring(0, 60000);
    final out = await _generate(
      apiKey: apiKey,
      model: model,
      system: speechSystem,
      user: buildDocPrompt(text: body, subjects: subjects),
      timeout: const Duration(seconds: 40),
    );
    if (out == null) return null;
    final parsed = parseSpeechResponse(out, body);
    if (parsed == null) lastError = '요약 결과를 읽지 못했습니다';
    return parsed;
  }

  // ================================================================ 요청
  /// Gemini API 응답 전체(JSON 문자열)에서 모델이 낸 글만 꺼낸다.
  static String? extractModelText(String body) {
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } catch (_) {
      return null;
    }
    if (decoded is! Map) return null;
    final candidates = decoded['candidates'];
    if (candidates is! List || candidates.isEmpty) return null;
    final first = candidates.first;
    if (first is! Map) return null;
    final content = first['content'];
    if (content is! Map) return null;
    final parts = content['parts'];
    if (parts is! List) return null;
    final b = StringBuffer();
    for (final p in parts) {
      if (p is Map && p['text'] is String) b.write(p['text'] as String);
    }
    final s = b.toString();
    return s.isEmpty ? null : s;
  }

  /// 시도할 모델 순서: 지난번에 성공한 모델 → 설정한 모델 → 대체 모델들
  List<String> _modelOrder(String model) {
    final requested = model.trim().isEmpty ? defaultModel : model.trim();
    final out = <String>[];
    void add(String? m) {
      if (m != null && m.isNotEmpty && !out.contains(m)) out.add(m);
    }

    add(_resolvedModel[requested]);
    add(requested);
    for (final m in fallbackModels) {
      add(m);
    }
    return out;
  }

  Future<String?> _generate({
    required String apiKey,
    required String model,
    required String system,
    required String user,
    required Duration timeout,
  }) async {
    final key = apiKey.trim();
    if (key.isEmpty) {
      lastError = 'API 키가 없습니다';
      return null;
    }
    if (key == serverKey) {
      // 내 키 없이: 서버가 같은 지시문으로 대신 부른다(지시문은 서버가 가진 것을 쓴다)
      final call = serverCall;
      final task = identical(system, lineSystem) ? 'lines' : (identical(system, docSystem) ? 'doc' : (identical(system, speechSystem) ? 'speech' : null));
      if (call == null || task == null) {
        lastError = '로그인이 필요합니다';
        return null;
      }
      try {
        final text = await call(task, user).timeout(timeout + const Duration(seconds: 20));
        lastError = null;
        return text;
      } on LlmServerException catch (e) {
        lastError = e.message;
        return null;
      } catch (_) {
        lastError = '서버에 닿지 못했습니다';
        return null;
      }
    }
    if (!looksLikeKey(key)) {
      // 키 칸에 다른 글이 들어간 경우. 그대로 보내면 요청 자체가 만들어지지 않는다.
      lastError = keyFormatError;
      return null;
    }
    if (isClaudeKey(key)) {
      return _generateClaude(key: key, model: model, system: system, user: user, timeout: timeout);
    }
    final requested = model.trim().isEmpty ? defaultModel : model.trim();
    final payload = jsonEncode({
      'systemInstruction': {
        'parts': [
          {'text': system}
        ]
      },
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': user}
          ]
        }
      ],
      'generationConfig': {
        'temperature': 0, // 매번 같은 답이 나오게
        'responseMimeType': 'application/json',
      },
    });

    final models = _modelOrder(requested);
    var index = 0;
    var retried = false;
    while (index < models.length) {
      final (status, body) = await _postOnce(key, models[index], payload, timeout);
      if (status == 200) {
        final text = extractModelText(body);
        if (text == null) {
          lastError = '응답에 내용이 없습니다';
          return null;
        }
        _resolvedModel[requested] = models[index];
        lastError = null;
        return text;
      }
      if (status == 404 && index + 1 < models.length) {
        index++; // 이 모델이 없으면 다음 후보로
        continue;
      }
      if ((status == 429 || status == 500 || status == 503) && !retried) {
        retried = true; // 잠깐 기다렸다가 한 번만 다시 시도
        await Future<void>.delayed(retryDelay);
        continue;
      }
      lastError = status < 0 ? body : describeError(status, body);
      return null;
    }
    lastError = '쓸 수 있는 모델을 찾지 못했습니다';
    return null;
  }

  // ---------------------------------------------------------------- Claude
  /// Claude API 응답 전체(JSON 문자열)에서 모델이 낸 글만 꺼낸다.
  static String? extractClaudeText(String body) {
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } catch (_) {
      return null;
    }
    if (decoded is! Map) return null;
    final content = decoded['content'];
    if (content is! List) return null;
    final b = StringBuffer();
    for (final part in content) {
      if (part is Map && part['type'] == 'text' && part['text'] is String) b.write(part['text'] as String);
    }
    final s = b.toString();
    return s.isEmpty ? null : s;
  }

  /// Claude로 같은 일을 시킨다. 지시문과 입력은 Gemini와 똑같고, 요청과 응답의 모양만 다르다.
  /// 설정의 모델 칸에 Gemini 모델 이름이 들어 있으면(기본값) Claude 기본 모델을 쓴다.
  Future<String?> _generateClaude({
    required String key,
    required String model,
    required String system,
    required String user,
    required Duration timeout,
  }) async {
    final requested = model.trim().startsWith('claude') ? model.trim() : defaultClaudeModel;
    final models = <String>[];
    for (final m in <String?>[_resolvedModel[requested], requested, ...claudeFallbackModels]) {
      if (m != null && m.isNotEmpty && !models.contains(m)) models.add(m);
    }
    var index = 0;
    var retried = false;
    while (index < models.length) {
      final payload = jsonEncode({
        'model': models[index],
        'max_tokens': 4096,
        'temperature': 0,
        'system': system,
        'messages': [
          {'role': 'user', 'content': user}
        ],
      });
      final (status, body) = await _postOnce(key, models[index], payload, timeout, claude: true);
      if (status == 200) {
        final text = extractClaudeText(body);
        if (text == null) {
          lastError = '응답에 내용이 없습니다';
          return null;
        }
        _resolvedModel[requested] = models[index];
        lastError = null;
        return text;
      }
      if (status == 404 && index + 1 < models.length) {
        index++;
        continue;
      }
      if ((status == 429 || status == 500 || status == 503 || status == 529) && !retried) {
        retried = true;
        await Future<void>.delayed(retryDelay);
        continue;
      }
      lastError = status < 0 ? body : describeError(status, body);
      return null;
    }
    lastError = '쓸 수 있는 모델을 찾지 못했습니다';
    return null;
  }

  static const String keyFormatError = 'API 키 형식이 올바르지 않습니다. 설정 > AI에서 키를 다시 넣어 주세요';
  static final RegExp _reKey = RegExp(r'^[A-Za-z0-9_.\-]{20,200}$');

  /// API 키처럼 생겼는가: 영문·숫자·`_`·`-`·`.`만으로 된 20자 이상의 한 낱말.
  /// 한글이나 빈칸, 줄바꿈이 섞여 있으면(다른 글을 잘못 붙여 넣은 경우) 키가 아니다.
  static bool looksLikeKey(String key) => _reKey.hasMatch(key.trim());

  /// 요청 한 번. (상태 코드, 본문)을 돌려준다. 네트워크 오류는 음수 코드와 안내 문장으로 돌려준다.
  Future<(int, String)> _postOnce(
    String key,
    String model,
    String payload,
    Duration timeout, {
    bool claude = false,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final uri = claude ? claudeEndpoint : endpointFor(model);
      final request = await client.postUrl(uri).timeout(timeout);
      request.headers.set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');
      // 키는 주소가 아니라 헤더로 보낸다
      if (claude) {
        request.headers.set('x-api-key', key);
        request.headers.set('anthropic-version', '2023-06-01');
      } else {
        request.headers.set('x-goog-api-key', key);
      }
      final bytes = utf8.encode(payload);
      request.contentLength = bytes.length;
      request.add(bytes);
      final response = await request.close().timeout(timeout);
      final body = await response.transform(utf8.decoder).join().timeout(timeout);
      return (response.statusCode, body);
    } on TimeoutException {
      return (-1, '응답이 늦습니다(시간 초과)');
    } on SocketException {
      return (-2, '인터넷에 연결되어 있지 않습니다');
    } on HandshakeException {
      return (-3, '보안 연결에 실패했습니다');
    } on FormatException {
      // 헤더에 넣을 수 없는 글자가 키에 있을 때. 오류 문장에 키가 그대로 들어 있으므로 화면에 내보내지 않는다.
      return (-4, keyFormatError);
    } catch (e) {
      final message = '$e'.replaceAll(key, '(키)');
      return (-9, message.length > 120 ? '${message.substring(0, 120)}…' : message);
    } finally {
      client.close(force: true);
    }
  }

  /// HTTP 오류를 사용자에게 보여 줄 문장으로 바꾼다.
  static String describeError(int status, String body) {
    var detail = '';
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['error'] is Map) {
        final m = (decoded['error'] as Map)['message'];
        if (m is String) detail = m;
      }
    } catch (_) {
      // 본문이 JSON이 아니면 상태 코드만 알린다
    }
    if (detail.length > 120) detail = '${detail.substring(0, 120)}…';
    switch (status) {
      case 400:
        return 'API 키 또는 요청이 잘못되었습니다 (400) $detail'.trim();
      case 401:
      case 403:
        return 'API 키를 사용할 수 없습니다 ($status) $detail'.trim();
      case 404:
        return '모델 이름을 찾을 수 없습니다 (404) $detail'.trim();
      case 429:
        return '요청 한도를 넘었습니다. 잠시 뒤 다시 시도해 주세요 (429)';
      default:
        return '서버 오류 ($status) $detail'.trim();
    }
  }
}

/// 서버가 대신 부르다가 실패했을 때(이유는 사용자에게 보여 줄 수 있는 말).
class LlmServerException implements Exception {
  final String message;
  const LlmServerException(this.message);
  @override
  String toString() => message;
}
