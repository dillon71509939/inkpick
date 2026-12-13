// 파서 + 제안 판정 + 일정 저장을 묶는 서비스. 화면(UI)은 이 클래스만 부른다.
import '../db/app_database.dart';
import '../models/models.dart';
import '../parser/schedule_parser.dart';
import '../util/dates.dart';
import 'app_settings.dart';
import 'calendar_service.dart';

/// 일정으로 보이지만 날짜나 종류가 빠져서 등록하지 못한 줄 하나
class PendingItem {
  final Note note;
  final int row;
  final ParseResult result;
  const PendingItem(this.note, this.row, this.result);

  String get text => result.raw.trim();

  /// 빠진 것을 채워 등록할 때 쓰는 일정 초안. 날짜가 없으면 오늘, 종류가 없으면 '일정'으로 채워 둔다.
  ScheduleEvent toDraft() {
    final r = result;
    var date = r.date ?? r.today;
    var hasTime = r.hasTime;
    final minutes = r.timeMinutes;
    if (!hasTime && minutes != null) {
      date = DateTime(date.year, date.month, date.day, minutes ~/ 60, minutes % 60);
      hasTime = true;
    }
    final type = r.type ?? EventType.other;
    final subject = r.subject;
    return ScheduleEvent(
      noteId: note.id,
      subjectId: subject?.id,
      type: type,
      date: date,
      hasTime: hasTime,
      title: subject == null ? type.label : '${subject.name} ${type.label}',
      sourceLine: text,
      sourceRow: row,
    );
  }
}

class ScheduleService {
  final AppDatabase _db = AppDatabase.instance;
  // 파서는 앱 전체에서 하나를 같이 쓴다(과목·약어가 바뀌면 invalidate로 버린다).
  static ScheduleParser? _parser;

  /// 과목·학기 설정으로 파서를 만든다(만들어 둔 것이 있으면 재사용).
  Future<ScheduleParser> parser() async {
    final cached = _parser;
    if (cached != null) return cached;
    final semester = await _db.getSemester() ?? Semester(startDate: defaultSemesterStart(DateTime.now()));
    final subjects = await _db.subjects();
    final created = ScheduleParser(semester: semester, subjects: subjects);
    _parser = created;
    return created;
  }

  /// 과목·약어·학기가 바뀌면 호출 → 다음 parser()에서 새로 만든다.
  void invalidate() {
    _parser = null;
  }

  /// 인식 후보들 → 가장 그럴듯한 해석
  Future<ParseResult> interpret(List<String> candidates) async {
    final p = await parser();
    return p.parseBest(candidates);
  }

  /// 실시간 제안 판정: 제안할 만하고, 같은 줄에서 같은 해석을 아직 보여 준 적이 없을 때만 true.
  /// true를 돌려줄 때 "보여 줬다"고 기록한다.
  Future<bool> shouldSuggest({required int noteId, required int row, required ParseResult result}) async {
    if (!result.isSuggestible) return false;
    final sig = result.signature;
    if (await _db.suggestionShown(noteId, row, sig)) return false;
    await _db.logSuggestion(noteId, row, sig, result.raw);
    return true;
  }

  /// 저장할 때 전체 줄을 다시 분석한다. 이미 등록된 일정은 뺀다.
  /// [decided]는 필기 중에 줄마다 이미 정해 둔 해석(LLM이 찾은 일정 포함). 일정으로 읽힌 것이 있으면 그것을 쓴다.
  Future<List<(int, ParseResult)>> analyzeNote(Note note, {Map<int, ParseResult>? decided}) async {
    final p = await parser();
    final registered = <String>{}; // 이미 등록된 해석(날짜|종류)
    final registeredLines = <String>{}; // 이미 등록된 원문 줄(카드에서 날짜를 고쳐 등록한 경우 대비)
    final registeredRows = <int>{}; // 이미 일정이 등록된 줄 번호
    final id = note.id;
    if (id != null) {
      for (final e in await _db.eventsForNote(id)) {
        registered.add('${e.date.year}-${e.date.month}-${e.date.day}|${e.type.name}');
        if (e.sourceLine.isNotEmpty) registeredLines.add(e.sourceLine);
        final sr = e.sourceRow;
        if (sr != null && e.type != EventType.review) registeredRows.add(sr);
      }
    }
    final out = <(int, ParseResult)>[];
    final seen = <String>{};
    final before = <ParseResult>[]; // 앞줄들의 해석(가까운 줄이 먼저). 날짜를 이어받는 데 쓴다
    final titleResult = note.title.trim().isEmpty ? null : p.parse(note.title.trim());
    for (final row in note.sortedRows) {
      final text = note.lines[row]!.text;
      if (text.trim().isEmpty) continue;
      final known = decided?[row];
      var r = ((known != null && known.isSuggestible) ? known : p.parse(text)).inheritDate(before);
      before.insert(0, r);
      // 날짜가 없는 일정 줄은 제목의 날짜를 쓴다(제목을 나중에 붙인 경우도 저장할 때 여기서 잡힌다)
      if (titleResult != null) r = r.withTitleDate(titleResult);
      if (registeredLines.contains(text.trim()) || registeredRows.contains(row)) continue;
      if (!r.isSuggestible) continue;
      final sig = r.signature;
      if (registered.contains(sig) || seen.contains(sig)) continue;
      seen.add(sig);
      out.add((row, r));
    }
    return out;
  }

  /// [row] 줄의 해석 [r]에 앞줄의 날짜를 이어받게 한다(필기 중에 한 줄씩 처리할 때 쓴다).
  Future<ParseResult> withContext(Note note, int row, ParseResult r) async {
    if (r.date != null || r.timeMinutes == null) return r;
    final p = await parser();
    final before = <ParseResult>[];
    for (final other in note.sortedRows) {
      if (other >= row) break;
      final text = note.lines[other]!.text.trim();
      if (text.isNotEmpty) before.insert(0, p.parse(text));
    }
    return r.inheritDate(before);
  }

  /// 날짜가 없는 일정 줄에 노트 제목의 날짜를 쓴다(제목에 날짜가 있을 때만).
  Future<ParseResult> withTitleDate(Note note, ParseResult r) async {
    final title = note.title.trim();
    if (title.isEmpty || r.date != null || r.type == null) return r;
    final p = await parser();
    return r.withTitleDate(p.parse(title));
  }

  // ------------------------------------------------------------ 확인이 필요한 일정
  static String _skipKey(String text) => 'skip|${text.trim()}';
  static String _askKey(String text) => 'ask|${text.trim()}';

  /// 이 노트에서 확인이 필요한 줄들. 이미 일정이 등록된 줄과 사용자가 무시한 줄은 뺀다.
  /// [onlyNew]가 true면 아직 한 번도 물어보지 않은 줄만 돌려주고, 물어봤다고 기록한다(저장할 때 한 번만 묻기 위해).
  Future<List<PendingItem>> pendingForNote(Note note, {bool onlyNew = false}) async {
    final id = note.id;
    if (id == null) return const <PendingItem>[];
    final p = await parser();
    final registeredLines = <String>{};
    final registeredRows = <int>{};
    for (final e in await _db.eventsForNote(id)) {
      if (e.sourceLine.isNotEmpty) registeredLines.add(e.sourceLine);
      final sr = e.sourceRow;
      if (sr != null) registeredRows.add(sr);
    }
    final out = <PendingItem>[];
    final before = <ParseResult>[];
    for (final row in note.sortedRows) {
      final text = note.lines[row]!.text.trim();
      if (text.isEmpty) continue;
      final r = p.parse(text).inheritDate(before);
      before.insert(0, r);
      if (registeredLines.contains(text) || registeredRows.contains(row)) continue;
      if (!r.needsConfirm) continue;
      if (await _db.suggestionShown(id, row, _skipKey(text))) continue;
      if (onlyNew) {
        if (await _db.suggestionShown(id, row, _askKey(text))) continue;
        await _db.logSuggestion(id, row, _askKey(text), text);
      }
      out.add(PendingItem(note, row, r));
    }
    return out;
  }

  /// 모든 노트에서 확인이 필요한 줄들(최근에 고친 노트부터).
  Future<List<PendingItem>> pendingAll() async {
    final out = <PendingItem>[];
    for (final n in await _db.notes()) {
      out.addAll(await pendingForNote(n));
    }
    return out;
  }

  /// 확인이 필요한 줄을 무시한다(같은 줄을 다시 보여 주지 않는다).
  Future<void> dismissPending(int noteId, int row, String text) async {
    if (await _db.suggestionShown(noteId, row, _skipKey(text))) return;
    await _db.logSuggestion(noteId, row, _skipKey(text), text.trim());
  }

  /// 제안 수락 → 일정 저장(+캘린더 등록, +복습 일정).
  /// [chosenSubject]는 사용자가 고른 과목, [learnAlias]가 true면 그 낱말을 약어로 기억한다.
  Future<ScheduleEvent> accept(
    ParseResult r, {
    required int? noteId,
    int? row,
    Subject? chosenSubject,
    bool subjectChosen = false,
    bool learnAlias = false,
    bool promptCalendar = false,
    required AppSettings settings,
  }) async {
    // subjectChosen=true면 사용자가 고른 값을 그대로 쓴다(null이면 '과목 없음').
    final subject = subjectChosen ? chosenSubject : (chosenSubject ?? r.subject);
    final hint = r.subjectHint;
    if (learnAlias && chosenSubject != null && chosenSubject.id != null && hint != null) {
      await _db.addAlias(chosenSubject.id!, hint);
      invalidate();
    }

    final type = r.type ?? EventType.other;
    final date = r.date ?? r.today;
    // 과목 사전에 없는 이름도 줄에 적혀 있으면 제목에 쓴다. 사용자가 '과목 없음'을 고른 경우는 빼고
    final named = r.titleFor(subject, useHint: !(subjectChosen && chosenSubject == null));
    final title = r.type == null ? (named.isEmpty ? type.label : '$named ${type.label}') : named;

    final event = ScheduleEvent(
      noteId: noteId,
      subjectId: subject?.id,
      type: type,
      date: date,
      hasTime: r.hasTime,
      title: title,
      sourceLine: r.raw.trim(),
      sourceRow: row,
    );
    if (settings.calendarSync) {
      event.calendarEventId = await CalendarService.instance.add(event, prompt: promptCalendar);
    }
    await _db.upsertEvent(event);

    if (noteId != null && row != null) {
      final sig = r.signature;
      if (!await _db.suggestionShown(noteId, row, sig)) {
        await _db.logSuggestion(noteId, row, sig, r.raw);
      }
      await _db.markAccepted(noteId, row, sig);
    }

    // 시험·퀴즈면 D-7, D-3, D-1 복습 일정을 앱 안에 만든다(캘린더에는 넣지 않음).
    if (settings.autoReview && (type == EventType.exam || type == EventType.quiz)) {
      final today = dateOnly(DateTime.now());
      for (final n in const [7, 3, 1]) {
        final d = addDays(date, -n);
        if (d.isBefore(today)) continue;
        await _db.upsertEvent(ScheduleEvent(
          noteId: noteId,
          subjectId: subject?.id,
          type: EventType.review,
          date: d,
          title: '$title 복습 (D-$n)',
          sourceLine: r.raw.trim(),
        ));
      }
    }
    return event;
  }

  /// 같은 줄의 내용이 바뀌어 해석이 달라졌을 때, 이미 등록한 일정을 새 해석으로 고친다.
  Future<void> reviseEvent(ScheduleEvent e, ParseResult r, {required AppSettings settings}) async {
    final type = r.type ?? e.type;
    final subject = r.subject;
    if (subject != null) e.subjectId = subject.id;
    e.type = type;
    e.date = r.date ?? e.date;
    e.hasTime = r.hasTime;
    e.sourceLine = r.raw.trim();
    if (subject != null) {
      e.title = '${subject.name} ${type.label}';
    } else if (e.subjectId == null) {
      final named = r.titleFor(null);
      e.title = r.type == null ? type.label : named;
    }
    await saveEvent(e, settings: settings);
  }

  /// 일정을 저장한다(새 일정이면 추가, 있던 일정이면 수정). 캘린더 연동이 켜져 있으면 캘린더에도 반영한다.
  /// [promptCalendar]가 true면 권한이 없을 때 권한 창을 띄운다(사용자가 직접 저장을 누른 경우).
  Future<ScheduleEvent> saveEvent(ScheduleEvent e, {required AppSettings settings, bool promptCalendar = false}) async {
    if (!e.hasTime) e.date = dateOnly(e.date);
    if (settings.calendarSync && e.type != EventType.review) {
      if (e.calendarEventId == null) {
        e.calendarEventId = await CalendarService.instance.add(e, prompt: promptCalendar);
      } else if (!await CalendarService.instance.update(e)) {
        // 고치지 못했으면(캘린더에서 지워졌을 수 있음) 새로 만든다
        final old = e.calendarEventId!;
        final created = await CalendarService.instance.add(e, prompt: promptCalendar);
        if (created != null) {
          await CalendarService.instance.remove(old);
          e.calendarEventId = created;
        }
      }
    }
    await _db.upsertEvent(e);
    return e;
  }

  Future<void> setDone(ScheduleEvent e, bool done) async {
    e.done = done;
    await _db.upsertEvent(e);
  }

  /// 캘린더에 아직 올라가지 않은 앞으로의 일정을 올린다(권한을 나중에 허용한 경우). 올린 개수를 돌려준다.
  Future<int> syncUnsynced({required AppSettings settings}) async {
    if (!settings.calendarSync) return 0;
    if (!await CalendarService.instance.hasPermission()) return 0;
    final today = dateOnly(DateTime.now());
    var n = 0;
    for (final e in await _db.events()) {
      if (e.calendarEventId != null || e.type == EventType.review || e.done) continue;
      if (dateOnly(e.date).isBefore(today)) continue;
      final id = await CalendarService.instance.add(e);
      if (id == null) break; // 캘린더가 없거나 오류 → 더 시도하지 않는다
      e.calendarEventId = id;
      await _db.upsertEvent(e);
      n++;
    }
    return n;
  }

  /// 줄을 지워서 그 줄의 일정도 지울 때: 일정을 지우고, 그 줄에 "이미 물어봤다"는 기록도 지운다
  /// (지운 것을 되돌리면 같은 일정을 다시 등록할 수 있어야 한다).
  Future<void> removeForDeletedLine(ScheduleEvent e, {required int noteId, required int row}) async {
    await remove(e);
    await _db.forgetSuggestions(noteId, row);
  }

  Future<void> remove(ScheduleEvent e) async {
    final calId = e.calendarEventId;
    if (calId != null) await CalendarService.instance.remove(calId);
    final id = e.id;
    if (id != null) await _db.deleteEvent(id);
  }

  /// 학기 시작일을 모를 때의 추정값: 2학기는 8월 넷째 주, 1학기는 3월 첫 주의 월요일.
  static DateTime defaultSemesterStart(DateTime now) {
    DateTime guess;
    if (now.month >= 8) {
      guess = DateTime(now.year, 8, 24);
    } else if (now.month <= 1) {
      guess = DateTime(now.year - 1, 8, 24);
    } else if (now.month == 2) {
      guess = DateTime(now.year, 3, 2);
    } else {
      guess = DateTime(now.year, 3, 2);
    }
    return addDays(guess, -(guess.weekday - 1));
  }

  /// 오늘이 몇 주차인지(1부터). 학기 시작 전이면 1.
  static int currentWeek(DateTime semesterStart, DateTime now) {
    final s = dateOnly(semesterStart);
    final monday = addDays(s, -(s.weekday - 1));
    final diff = daysBetween(monday, now);
    if (diff < 0) return 1;
    return diff ~/ 7 + 1;
  }

  /// "이번 주가 N주차"라고 할 때의 학기 시작일(1주차 월요일).
  static DateTime semesterStartForWeek(int week, DateTime now) {
    final t = dateOnly(now);
    final monday = addDays(t, -(t.weekday - 1));
    return addDays(monday, -7 * (week - 1));
  }
}
