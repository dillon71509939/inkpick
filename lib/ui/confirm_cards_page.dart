// 저장할 때 뜨는 확인 카드: 전체 줄을 다시 분석해 찾은 일정을 고치거나 등록·무시한다.
import 'package:flutter/material.dart';

import '../db/app_database.dart';
import '../models/models.dart';
import '../parser/schedule_parser.dart';
import '../services/app_settings.dart';
import '../services/schedule_service.dart';
import '../util/dates.dart';
import 'theme.dart';
import 'widgets/subject_picker.dart';

class ConfirmCardsPage extends StatefulWidget {
  final Note note;
  final List<(int, ParseResult)> results; // (줄 번호, 해석)

  /// 날짜나 종류가 빠져 있어 사용자가 채워야 하는 줄들
  final List<(int, ParseResult)> pending;

  const ConfirmCardsPage({
    super.key,
    required this.note,
    required this.results,
    this.pending = const <(int, ParseResult)>[],
  });

  @override
  State<ConfirmCardsPage> createState() => _ConfirmCardsPageState();
}

/// 카드 한 장의 편집 상태
class _CardState {
  final int row;
  final ParseResult result;
  DateTime date;
  EventType type;
  Subject? subject;
  bool learnAlias = false;
  bool done = false;
  bool busy = false; // 등록 처리 중(두 번 눌러 중복 등록되는 것을 막는다)
  final bool pending; // 날짜나 종류가 빠져 있는 카드
  bool filled = false; // 빠진 것을 사용자가 채웠는가

  _CardState({
    required this.row,
    required this.result,
    required this.date,
    required this.type,
    this.subject,
    this.pending = false,
  });

  /// 등록할 수 있는 상태인가(빠진 것이 있는 카드는 채운 뒤에만)
  bool get ready => !pending || filled;
}

class _ConfirmCardsPageState extends State<ConfirmCardsPage> {
  final ScheduleService _service = ScheduleService();
  final List<_CardState> _cards = <_CardState>[];
  List<Subject> _subjects = <Subject>[];
  AppSettings _settings = AppSettings();
  bool _busy = false;
  int _registered = 0;

  @override
  void initState() {
    super.initState();
    for (final (row, r) in widget.results) {
      _cards.add(_CardState(
        row: row,
        result: r,
        date: r.date ?? r.today,
        type: r.type ?? EventType.other,
        subject: r.subject,
      ));
    }
    for (final (row, r) in widget.pending) {
      var date = r.date ?? r.today;
      final minutes = r.timeMinutes;
      if (!r.hasTime && minutes != null) {
        date = DateTime(date.year, date.month, date.day, minutes ~/ 60, minutes % 60);
      }
      _cards.add(_CardState(
        row: row,
        result: r,
        date: date,
        type: r.type ?? EventType.other,
        subject: r.subject,
        pending: true,
      ));
    }
    _load();
  }

  Future<void> _load() async {
    final subjects = await AppDatabase.instance.subjects();
    final settings = await AppSettings.load();
    if (!mounted) return;
    setState(() {
      _subjects = subjects;
      _settings = settings;
    });
  }

  Future<void> _pickDate(_CardState c) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: c.date,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 2),
    );
    if (picked == null || !mounted) return;
    setState(() {
      // 시간은 그대로 두고 날짜만 바꾼다
      c.date = DateTime(picked.year, picked.month, picked.day, c.date.hour, c.date.minute);
      if (c.result.needsDate) c.filled = true;
    });
  }

  Future<void> _pickSubject(_CardState c) async {
    final words = c.result.raw.trim().split(RegExp(r'\s+')).length;
    final choice = await pickSubject(
      context,
      subjects: _subjects,
      hint: c.result.subject == null ? c.result.subjectHint : null,
      selectedId: c.subject?.id,
      learnDefault: words <= 5, // 긴 문장에서 뽑은 낱말은 기본으로 기억하지 않는다
    );
    if (choice == null || !mounted) return;
    setState(() {
      c.subject = choice.subject;
      c.learnAlias = choice.learnAlias && choice.subject != null;
    });
  }

  Future<void> _register(_CardState c) async {
    if (c.done || c.busy || !c.ready) return;
    setState(() => c.busy = true);
    final r = c.result.copyWith(
      date: c.date,
      type: c.type,
      hasTime: c.result.hasTime || c.result.timeMinutes != null,
    );
    try {
      await _service.accept(
        r,
        noteId: widget.note.id,
        row: c.row,
        chosenSubject: c.subject,
        subjectChosen: true, // 카드에서 '과목 없음'을 골랐으면 그대로 따른다
        learnAlias: c.learnAlias,
        promptCalendar: true, // 사용자가 직접 등록을 눌렀으므로 권한이 없으면 물어본다
        settings: _settings,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => c.busy = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('등록하지 못했습니다: $e')));
      return;
    }
    if (!mounted) return;
    setState(() {
      c.busy = false;
      c.done = true;
      _registered++;
    });
  }

  Future<void> _registerAll() async {
    setState(() => _busy = true);
    for (final c in List<_CardState>.of(_cards)) {
      if (!c.done && c.ready) await _register(c);
      if (!mounted) return;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    // 빠진 것을 채워야 하는 카드가 남아 있으면 닫지 않는다
    if (_cards.every((_CardState c) => c.done)) Navigator.of(context).pop();
  }

  /// 카드를 넘긴다. 빠진 것이 있는 카드는 '무시'로 기록해 플래너에도 다시 나오지 않게 한다.
  Future<void> _skip(_CardState c) async {
    setState(() => c.done = true);
    final id = widget.note.id;
    if (c.pending && id != null) await _service.dismissPending(id, c.row, c.result.raw);
  }

  @override
  Widget build(BuildContext context) {
    final remaining = [
      for (final c in _cards)
        if (!c.done) c
    ];
    return Scaffold(
      appBar: AppBar(
        title: Text(
          remaining.isEmpty
              ? '일정 등록 완료'
              : (remaining.every((_CardState c) => c.pending)
                  ? '확인이 필요한 일정 ${remaining.length}개'
                  : '일정 ${remaining.length}개를 찾았습니다'),
        ),
        actions: [
          TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(), child: Text('닫기')),
        ],
      ),
      body: remaining.isEmpty
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.check_circle, color: Color(0xFF2E9E6B), size: 56),
                  SizedBox(height: 12),
                  Text('$_registered개 등록했습니다'),
                  SizedBox(height: 16),
                  FilledButton(onPressed: () => Navigator.of(context).pop(), child: Text('확인')),
                ],
              ),
            )
          : ListView(
              padding: EdgeInsets.fromLTRB(12, 8, 12, 96),
              children: [
                for (final c in remaining) _buildCard(c),
              ],
            ),
      floatingActionButton: remaining.where((_CardState c) => c.ready).length < 2
          ? null
          : FloatingActionButton.extended(
              onPressed: _busy ? null : _registerAll,
              icon: Icon(Icons.done_all),
              label: Text('모두 등록'),
            ),
    );
  }

  Widget _buildCard(_CardState c) {
    final r = c.result;
    final showTime = r.hasTime || r.timeMinutes != null;
    final dateMissing = c.pending && r.needsDate && !c.filled;
    final typeMissing = c.pending && r.needsType && !c.filled;
    final when = dateMissing
        ? '날짜 선택'
        : (showTime ? '${fmtMd(c.date)} ${fmtTime(c.date)}' : fmtMd(c.date));
    final hint = r.subject == null ? r.subjectHint : null;
    final subjectLabel = c.subject?.name ?? (hint == null ? '과목 없음' : '과목 선택 ($hint?)');
    return Card(
      elevation: 0,
      color: kCard,
      margin: EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 14, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('"${r.raw.trim()}"', style: TextStyle(color: kMuted, fontSize: 13)),
            if (c.pending)
              Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  r.needsDate ? '날짜가 적혀 있지 않습니다. 날짜를 정해 주세요.' : '종류가 적혀 있지 않습니다. 종류를 골라 주세요.',
                  style: TextStyle(color: kOrangeDark, fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ),
            SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ActionChip(
                  avatar: Icon(Icons.calendar_today, size: 16),
                  label: Text(when),
                  onPressed: () => _pickDate(c),
                ),
                PopupMenuButton<EventType>(
                  tooltip: '종류 바꾸기',
                  onSelected: (EventType t) => setState(() {
                    c.type = t;
                    if (c.result.needsType) c.filled = true;
                  }),
                  itemBuilder: (BuildContext ctx) => [
                    for (final t in EventType.values)
                      if (t != EventType.review) PopupMenuItem<EventType>(value: t, child: Text(t.label)),
                  ],
                  child: Chip(
                    avatar: Icon(Icons.label_outline, size: 16),
                    label: Text(typeMissing ? '종류 선택' : c.type.label),
                  ),
                ),
                ActionChip(
                  avatar: CircleAvatar(backgroundColor: Color(c.subject?.color ?? 0xFFB0B7C3), radius: 7),
                  label: Text(subjectLabel),
                  onPressed: () => _pickSubject(c),
                ),
              ],
            ),
            if (r.dateExpr.isNotEmpty || r.fromLlm)
              Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  r.fromLlm ? 'AI가 찾은 일정입니다. 날짜와 종류를 확인해 주세요.' : '해석: "${r.dateExpr}" → $when',
                  style: TextStyle(fontSize: 12, color: kMuted),
                ),
              ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: _busy || c.busy ? null : () => _skip(c),
                  child: Text('무시'),
                ),
                SizedBox(width: 4),
                FilledButton(
                  onPressed: _busy || c.busy || !c.ready ? null : () => _register(c),
                  child: Text('등록'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
