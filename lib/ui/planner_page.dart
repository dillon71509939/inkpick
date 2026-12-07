// 플래너: 월 달력 + 고른 날의 일정 + 다가오는 일정(D-day).
// 필기에서 찾은 일정과 직접 추가한 일정을 한곳에서 보고, 완료 표시·수정·삭제를 한다.
import 'package:flutter/material.dart';

import '../db/app_database.dart';
import '../models/models.dart';
import '../services/app_settings.dart';
import '../services/calendar_service.dart';
import '../services/schedule_service.dart';
import '../util/dates.dart';
import 'note_editor_page.dart';
import 'theme.dart';
import 'widgets/event_editor.dart';
import 'widgets/month_calendar.dart';

class PlannerPage extends StatefulWidget {
  const PlannerPage({super.key});

  @override
  State<PlannerPage> createState() => _PlannerPageState();
}

class _PlannerPageState extends State<PlannerPage> {
  final AppDatabase _db = AppDatabase.instance;
  final ScheduleService _service = ScheduleService();

  List<ScheduleEvent> _events = <ScheduleEvent>[];
  List<PendingItem> _pending = <PendingItem>[]; // 날짜나 종류가 빠져 등록하지 못한 줄
  Map<int, Subject> _subjects = <int, Subject>{};
  List<Subject> _subjectList = <Subject>[];
  AppSettings _settings = AppSettings();
  bool _loading = true;
  bool _calendarOk = true;
  bool _showPast = false;
  late DateTime _month;
  late DateTime _selected;

  @override
  void initState() {
    super.initState();
    final today = dateOnly(DateTime.now());
    _selected = today;
    _month = DateTime(today.year, today.month);
    _load();
  }

  Future<void> _load() async {
    List<ScheduleEvent> events;
    List<Subject> subjects;
    AppSettings settings;
    List<PendingItem> pending;
    try {
      events = await _db.events();
      subjects = await _db.subjects();
      settings = await AppSettings.load();
      pending = await _service.pendingAll();
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('일정을 불러오지 못했습니다: $e')));
      return;
    }
    final ok = settings.calendarSync ? await CalendarService.instance.hasPermission() : true;
    if (!mounted) return;
    setState(() {
      _events = events;
      _pending = pending;
      _subjectList = subjects;
      _subjects = <int, Subject>{
        for (final s in subjects)
          if (s.id != null) s.id!: s
      };
      _settings = settings;
      _calendarOk = ok;
      _loading = false;
    });
  }

  // ------------------------------------------------------------ 동작
  void _moveMonth(int delta) {
    setState(() {
      _month = DateTime(_month.year, _month.month + delta);
      // 달을 넘기면 그 달의 1일(이번 달이면 오늘)을 고른 날로 둔다
      final today = dateOnly(DateTime.now());
      _selected = (today.year == _month.year && today.month == _month.month) ? today : _month;
    });
  }

  void _goToday() {
    final today = dateOnly(DateTime.now());
    setState(() {
      _selected = today;
      _month = DateTime(today.year, today.month);
    });
  }

  void _select(DateTime d) {
    setState(() {
      _selected = dateOnly(d);
      _month = DateTime(d.year, d.month);
    });
  }

  Future<void> _add() async {
    final result = await showEventEditor(context, initialDate: _selected, subjects: _subjectList);
    final e = result?.saved;
    if (e == null || !mounted) return;
    await _service.saveEvent(e, settings: _settings, promptCalendar: true);
    if (!mounted) return;
    _select(e.date);
    await _load();
  }

  /// 확인이 필요한 줄: 빠진 것을 채워 일정으로 등록한다.
  Future<void> _resolvePending(PendingItem item) async {
    final result = await showEventEditor(
      context,
      draft: item.toDraft(),
      hint: item.result.needsDate ? '날짜가 적혀 있지 않습니다. 날짜를 정해 주세요.' : '종류가 적혀 있지 않습니다. 종류를 골라 주세요.',
      subjects: _subjectList,
    );
    final e = result?.saved;
    if (e == null || !mounted) return;
    await _service.saveEvent(e, settings: _settings, promptCalendar: true);
    if (!mounted) return;
    _select(e.date);
    await _load();
  }

  Future<void> _dismissPending(PendingItem item) async {
    final id = item.note.id;
    if (id == null) return;
    setState(() => _pending.remove(item));
    await _service.dismissPending(id, item.row, item.text);
  }

  Future<void> _edit(ScheduleEvent e) async {
    final result = await showEventEditor(context, event: e, subjects: _subjectList);
    if (result == null || !mounted) return;
    if (result.deleted) {
      await _delete(e);
      return;
    }
    await _service.saveEvent(e, settings: _settings, promptCalendar: true);
    if (!mounted) return;
    await _load();
  }

  Future<void> _delete(ScheduleEvent e) async {
    setState(() => _events.remove(e));
    await _service.remove(e);
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('"${e.title}" 삭제'),
        action: SnackBarAction(
          label: '되돌리기',
          onPressed: () async {
            // 지운 일정을 새 일정으로 다시 넣는다
            e.id = null;
            e.calendarEventId = null;
            await _service.saveEvent(e, settings: _settings);
            if (mounted) _load();
          },
        ),
      ),
    );
  }

  Future<void> _toggleDone(ScheduleEvent e, bool done) async {
    setState(() => e.done = done);
    await _service.setDone(e, done);
  }

  Future<void> _openNote(ScheduleEvent e) async {
    final id = e.noteId;
    if (id == null) return;
    final note = await _db.note(id);
    if (!mounted) return;
    if (note == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('이 일정이 나온 노트는 삭제되었습니다.')));
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<Object?>(
        builder: (_) => NoteEditorPage(note: note, startInTextView: note.strokes.isEmpty && note.lines.isNotEmpty),
      ),
    );
    if (mounted) _load();
  }

  Future<void> _allowCalendar() async {
    final ok = await CalendarService.instance.requestPermission();
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('캘린더 권한이 없습니다. 기기 설정 > 앱 > 잉크픽 > 권한에서 허용해 주세요.')),
      );
      return;
    }
    final n = await _service.syncUnsynced(settings: _settings);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(n == 0 ? '이제부터 일정이 캘린더에도 등록됩니다.' : '일정 $n개를 캘린더에 올렸습니다.')),
    );
    _load();
  }

  // ------------------------------------------------------------ 화면
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('플래너'),
        actions: [
          TextButton(onPressed: _goToday, child: Text('오늘')),
          SizedBox(width: 4),
        ],
      ),
      body: _loading ? Center(child: CircularProgressIndicator()) : _buildBody(),
      floatingActionButton: FloatingActionButton(
        onPressed: _add,
        tooltip: '일정 추가',
        child: Icon(Icons.add),
      ),
    );
  }

  Widget _buildBody() {
    final today = dateOnly(DateTime.now());

    // 달력에 찍을 점: 날짜 → 그날 일정들의 색
    final dots = <int, List<int>>{};
    for (final e in _events) {
      if (e.done) continue;
      final color = _subjects[e.subjectId]?.color ?? kNoSubject.toARGB32();
      (dots[dayKey(e.date)] ??= <int>[]).add(color);
    }

    final onSelected = <ScheduleEvent>[
      for (final e in _events)
        if (sameDay(e.date, _selected)) e
    ];
    final upcoming = <ScheduleEvent>[
      for (final e in _events)
        if (!e.done && !dateOnly(e.date).isBefore(today) && !sameDay(e.date, _selected)) e
    ];
    final past = <ScheduleEvent>[
      for (final e in _events)
        if ((e.done || dateOnly(e.date).isBefore(today)) && !sameDay(e.date, _selected)) e
    ].reversed.toList();

    return ListView(
      padding: EdgeInsets.fromLTRB(12, 0, 12, 96),
      children: [
        if (_settings.calendarSync && !_calendarOk) _buildPermissionBanner(),
        Card(
          child: Padding(
            padding: EdgeInsets.fromLTRB(8, 4, 8, 8),
            child: GestureDetector(
              // 좌우로 밀어 달을 넘긴다
              onHorizontalDragEnd: (DragEndDetails d) {
                final v = d.primaryVelocity ?? 0;
                if (v < -200) _moveMonth(1);
                if (v > 200) _moveMonth(-1);
              },
              child: Column(
                children: [
                  Row(
                    children: [
                      IconButton(
                        tooltip: '이전 달',
                        icon: Icon(Icons.chevron_left),
                        onPressed: () => _moveMonth(-1),
                      ),
                      Expanded(
                        child: Center(
                          child: Text(fmtYm(_month), style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                        ),
                      ),
                      IconButton(
                        tooltip: '다음 달',
                        icon: Icon(Icons.chevron_right),
                        onPressed: () => _moveMonth(1),
                      ),
                    ],
                  ),
                  MonthCalendar(month: _month, selected: _selected, today: today, dots: dots, onSelect: _select),
                ],
              ),
            ),
          ),
        ),
        _sectionTitle(
          sameDay(_selected, today) ? '오늘 · ${fmtMd(_selected)}' : fmtFull(_selected),
          trailing: ddayLabel(_selected, today),
        ),
        if (onSelected.isEmpty)
          Card(
            child: ListTile(
              leading: Icon(Icons.event_busy_outlined, color: kMuted),
              title: Text('이 날에는 일정이 없습니다', style: TextStyle(color: kMuted)),
              trailing: TextButton(onPressed: _add, child: Text('추가')),
            ),
          )
        else
          _buildGroup(onSelected, today),
        if (_pending.isNotEmpty) ...[
          _sectionTitle('확인이 필요한 일정', trailing: '${_pending.length}개'),
          _buildPending(),
        ],
        if (upcoming.isNotEmpty) ...[
          _sectionTitle('다가오는 일정', trailing: '${upcoming.length}개'),
          _buildGroup(upcoming, today),
        ],
        if (_events.isEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(16, 24, 16, 0),
            child: Text(
              '필기에 "담주 수 데구 과제"처럼 쓰면\n일정이 여기에 자동으로 들어옵니다.',
              textAlign: TextAlign.center,
              style: TextStyle(color: kMuted, height: 1.6),
            ),
          ),
        if (past.isNotEmpty) ...[
          SizedBox(height: 8),
          TextButton.icon(
            onPressed: () => setState(() => _showPast = !_showPast),
            icon: Icon(_showPast ? Icons.expand_less : Icons.expand_more),
            label: Text('지난·완료한 일정 ${past.length}개'),
          ),
          if (_showPast) _buildGroup(past, today),
        ],
      ],
    );
  }

  /// 날짜나 종류가 빠져서 자동으로 등록하지 못한 줄들. 누르면 빠진 것을 채워 등록한다.
  Widget _buildPending() {
    return Card(
      color: kOrangeSoft,
      child: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Text(
              '일정으로 보이지만 날짜나 종류가 빠져 등록하지 못한 줄입니다. 누르면 빠진 것을 채워 등록합니다.',
              style: TextStyle(fontSize: 12, color: kOrangeDark, height: 1.4),
            ),
          ),
          for (final item in _pending)
            ListTile(
              leading: Icon(Icons.help_outline, color: kOrangeDark),
              title: Text(item.text, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                '${item.result.missingLabel} · ${item.note.title.isEmpty ? '(제목 없음)' : item.note.title}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: TextButton(onPressed: () => _dismissPending(item), child: Text('무시')),
              onTap: () => _resolvePending(item),
            ),
        ],
      ),
    );
  }

  Widget _buildPermissionBanner() {
    return Padding(
      padding: EdgeInsets.only(bottom: 8),
      child: Card(
        color: kOrangeSoft,
        child: ListTile(
          leading: Icon(Icons.event_note, color: kOrangeDark),
          title: Text('캘린더 권한이 없습니다'),
          subtitle: Text('일정이 앱 안에만 저장되고 있습니다. 허용하면 기기 캘린더에도 등록되고 알림이 옵니다.'),
          trailing: FilledButton.tonal(onPressed: _allowCalendar, child: Text('허용')),
        ),
      ),
    );
  }

  Widget _sectionTitle(String text, {String? trailing}) {
    return Padding(
      padding: EdgeInsets.fromLTRB(8, 18, 8, 8),
      child: Row(
        children: [
          Expanded(child: Text(text, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800))),
          if (trailing != null) Text(trailing, style: TextStyle(fontSize: 13, color: kMuted)),
        ],
      ),
    );
  }

  /// 일정 여러 개를 한 카드 안에 줄지어 보여 준다.
  Widget _buildGroup(List<ScheduleEvent> events, DateTime today) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var i = 0; i < events.length; i++) ...[
            if (i > 0) Divider(height: 1, indent: 56),
            _buildTile(events[i], today),
          ],
        ],
      ),
    );
  }

  Widget _buildTile(ScheduleEvent e, DateTime today) {
    final subject = _subjects[e.subjectId];
    final days = daysBetween(today, e.date);
    Color badge;
    if (e.done || days < 0) {
      badge = kMuted;
    } else if (days <= 1) {
      badge = kRed;
    } else if (days <= 3) {
      badge = kOrange;
    } else {
      badge = kNavy;
    }
    final when = e.hasTime ? '${fmtMd(e.date)} ${fmtTime(e.date)}' : fmtMd(e.date);
    final subtitle = subject == null ? when : '$when · ${subject.name}';
    return Dismissible(
      key: ValueKey<String>('event-${e.id}-${identityHashCode(e)}'),
      direction: DismissDirection.endToStart,
      background: Container(
        color: kRed,
        alignment: Alignment.centerRight,
        padding: EdgeInsets.only(right: 20),
        child: Icon(Icons.delete_outline, color: Colors.white),
      ),
      onDismissed: (DismissDirection _) => _delete(e),
      child: ListTile(
        contentPadding: EdgeInsets.only(left: 4, right: 12),
        leading: Checkbox(
          value: e.done,
          shape: CircleBorder(),
          activeColor: kGreen,
          onChanged: (bool? v) => _toggleDone(e, v ?? false),
        ),
        title: Row(
          children: [
            Container(
              width: 4,
              height: 18,
              margin: EdgeInsets.only(right: 8),
              decoration: BoxDecoration(
                color: subject == null ? kNoSubject : Color(subject.color),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Expanded(
              child: Text(
                e.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: e.done ? kMuted : kText,
                  decoration: e.done ? TextDecoration.lineThrough : null,
                ),
              ),
            ),
          ],
        ),
        subtitle: Padding(
          padding: EdgeInsets.only(left: 12),
          child: Row(
            children: [
              Flexible(child: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis)),
              if (e.calendarEventId != null)
                Padding(
                  padding: EdgeInsets.only(left: 6),
                  child: Tooltip(message: '기기 캘린더에 등록됨', child: Icon(Icons.event_available, size: 14, color: kGreen)),
                ),
              if (e.noteId != null)
                Padding(
                  padding: EdgeInsets.only(left: 6),
                  child: InkWell(
                    onTap: () => _openNote(e),
                    child: Tooltip(message: '이 일정이 나온 노트 열기', child: Icon(Icons.draw_outlined, size: 14, color: kBlue)),
                  ),
                ),
            ],
          ),
        ),
        trailing: Container(
          padding: EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(color: badge.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
          child: Text(
            e.done ? '완료' : ddayLabel(e.date, today),
            style: TextStyle(color: badge, fontWeight: FontWeight.w800, fontSize: 12.5),
          ),
        ),
        onTap: () => _edit(e),
      ),
    );
  }
}
