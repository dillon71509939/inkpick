// 홈: 인사말, 오늘 수업, 다가오는 일정, 즐겨찾기, 최근 노트를 한 화면에 모아 보여 준다.
import 'package:flutter/material.dart';

import '../db/app_database.dart';
import '../models/models.dart';
import '../services/app_settings.dart';
import '../services/schedule_service.dart';
import '../services/sync_service.dart';
import '../util/dates.dart';
import '../util/folder_rules.dart';
import 'note_editor_page.dart';
import 'text_input_page.dart';
import 'theme.dart';
import 'timetable_page.dart';
import 'widgets/ink_canvas.dart';
import 'widgets/logo.dart';
import 'widgets/note_menu.dart';
import 'widgets/update_banner.dart';

class HomePage extends StatefulWidget {
  final VoidCallback onOpenPlanner; // "플래너 열기"
  final VoidCallback onOpenNotes; // 최근 노트의 "전체 보기"
  final VoidCallback onOpenFavorites; // 즐겨찾기의 "전체 보기"

  const HomePage({
    super.key,
    required this.onOpenPlanner,
    required this.onOpenNotes,
    required this.onOpenFavorites,
  });

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  static const int _maxEvents = 3;
  static const int _maxRecent = 4;

  final AppDatabase _db = AppDatabase.instance;
  bool _loading = true;
  String _name = '';
  int? _week;
  List<ScheduleEvent> _upcoming = <ScheduleEvent>[]; // 오늘 이후, 완료하지 않은 일정(가까운 순)
  int _thisWeekCount = 0;
  int _pendingCount = 0; // 날짜나 종류가 빠져 확인이 필요한 일정 수
  List<Note> _favorites = <Note>[];
  List<Note> _recent = <Note>[];
  Map<int, Subject> _subjects = <int, Subject>{};
  Map<int, int> _eventCounts = <int, int>{};
  List<Subject> _subjectList = <Subject>[];
  List<ClassSlot> _todayClasses = <ClassSlot>[]; // 시간표의 오늘 수업(시작 순서)
  bool _hasTimetable = false;
  int _weekNotes = 0; // 이번 주에 쓴 노트 수
  int _streak = 0; // 연속으로 필기한 날 수

  @override
  void initState() {
    super.initState();
    _load();
    // 웹이나 다른 기기에서 고친 것이 들어오면 목록을 다시 읽는다
    SyncService.instance.revision.addListener(_onSynced);
    SyncService.instance.serverLlm.addListener(_maybeOfferAi);
  }

  @override
  void dispose() {
    SyncService.instance.revision.removeListener(_onSynced);
    SyncService.instance.serverLlm.removeListener(_maybeOfferAi);
    super.dispose();
  }

  void _onSynced() {
    if (mounted) _load();
  }

  Future<void> _load() async {
    try {
      final settings = await AppSettings.load();
      final semester = await _db.getSemester();
      final notes = await _db.notes();
      final subjects = await _db.subjects();
      final events = await _db.events();
      final counts = await _db.eventCounts();
      final pending = await ScheduleService().pendingAll();
      final slots = await _db.classSlots();
      if (!mounted) return;
      final now = DateTime.now();
      final (weekNotes, streak) = writingStats(notes, now);
      final today = dateOnly(now);
      final weekEnd = addDays(today, 7 - today.weekday); // 이번 주 일요일
      final upcoming = <ScheduleEvent>[
        for (final e in events)
          if (!e.done && !dateOnly(e.date).isBefore(today)) e
      ];
      setState(() {
        _name = settings.userName;
        _week = semester == null ? null : ScheduleService.currentWeek(semester.startDate, now);
        _upcoming = upcoming;
        _pendingCount = pending.length;
        _thisWeekCount = upcoming.where((ScheduleEvent e) => !dateOnly(e.date).isAfter(weekEnd)).length;
        _favorites = [
          for (final n in notes)
            if (n.favorite) n
        ];
        _recent = notes.take(_maxRecent).toList();
        _subjects = <int, Subject>{
          for (final s in subjects)
            if (s.id != null) s.id!: s
        };
        _eventCounts = counts;
        _subjectList = subjects;
        _todayClasses = classesOn(slots, now);
        _hasTimetable = slots.isNotEmpty;
        _weekNotes = weekNotes;
        _streak = streak;
        _loading = false;
      });
      _maybeOfferAi();
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('불러오지 못했습니다: $e')));
    }
  }

  Future<void> _openNote(Note n) async {
    await Navigator.of(context).push(
      MaterialPageRoute<Object?>(
        builder: (_) => NoteEditorPage(note: n, startInTextView: n.strokes.isEmpty && n.lines.isNotEmpty),
      ),
    );
    if (!mounted) return;
    _load();
  }

  /// 길게 누르면 나오는 메뉴(즐겨찾기, 상세정보, 삭제)
  Future<void> _showMenu(Note n) async {
    final changed = await showNoteMenu(
      context,
      n,
      subject: _subjectOf(n.subjectId),
      eventCount: n.id == null ? 0 : (_eventCounts[n.id] ?? 0),
      folders: _subjectList,
    );
    if (!mounted || !changed) return;
    _load();
  }

  Future<void> _openTimetable() async {
    await Navigator.of(context).push(MaterialPageRoute<Object?>(builder: (_) => TimetablePage()));
    if (!mounted) return;
    _load();
  }

  /// 필기 통계 한 줄. 쓴 것이 없으면 빈 문자열.
  String get _statsLine {
    if (_weekNotes == 0 && _streak == 0) return '';
    final parts = <String>[
      if (_weekNotes > 0) '이번 주 노트 $_weekNotes개',
      if (_streak >= 2) '$_streak일 연속 필기 중',
    ];
    return parts.join(' · ');
  }

  Subject? _subjectOf(int? id) => id == null ? null : _subjects[id];

  @override
  Widget build(BuildContext context) {
    if (_loading) return Scaffold(body: Center(child: CircularProgressIndicator()));
    final now = DateTime.now();
    final week = _week;
    return Scaffold(
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: EdgeInsets.fromLTRB(20, 20, 20, 24),
            children: [
              Text(
                '${now.month}월 ${now.day}일 ${weekdayName(now)}요일${week == null || week < 1 ? '' : ' · $week주차'}',
                style: TextStyle(fontSize: 13, color: kMuted, fontWeight: FontWeight.w500),
              ),
              SizedBox(height: 2),
              Text(
                greetingHello(_name),
                style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, letterSpacing: -0.5),
              ),
              SizedBox(height: 2),
              Text(
                '${greetingLine(now)} ${_thisWeekCount == 0 ? '이번 주 남은 일정은 없습니다.' : '이번 주 남은 일정은 $_thisWeekCount개입니다.'}',
                style: TextStyle(fontSize: 14, color: kTextSoft, height: 1.5),
              ),
              if (_statsLine.isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Text(_statsLine, style: TextStyle(fontSize: 13, color: kMuted)),
                ),
              SizedBox(height: 16),
              UpdateBanner(),
              _buildQuickActions(),
              SizedBox(height: 18),
              _buildToday(now),
              _buildUpcoming(now),
              if (_pendingCount > 0) _buildPendingBanner(),
              SizedBox(height: 22),
              _sectionHeader('즐겨찾기', _favorites.isEmpty ? null : widget.onOpenFavorites),
              SizedBox(height: 10),
              _buildFavorites(),
              SizedBox(height: 22),
              _sectionHeader('최근 노트', _recent.isEmpty ? null : widget.onOpenNotes),
              SizedBox(height: 8),
              _buildRecent(now),
            ],
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------ 바로 가기
  Future<void> _push(Widget page) async {
    await Navigator.of(context).push(MaterialPageRoute<Object?>(builder: (_) => page));
    if (mounted) _load();
  }

  /// 자주 하는 일 네 가지를 한 번에 누를 수 있게 둔다.
  Widget _buildQuickActions() {
    Widget action(IconData icon, String label, Color tint, VoidCallback onTap) {
      return Expanded(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: Column(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(color: tint.withValues(alpha: AppColors.dark ? 0.22 : 0.12), borderRadius: BorderRadius.circular(16)),
                  child: Icon(icon, color: tint, size: 26),
                ),
                SizedBox(height: 6),
                Text(label, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: kTextSoft)),
              ],
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        action(Icons.edit_outlined, '새 필기', kPrimaryFg, () => _push(NoteEditorPage(note: Note()))),
        action(Icons.mic_none, '녹음 노트', kRed, () => _push(NoteEditorPage(note: Note(), openRecorder: true))),
        action(Icons.content_paste_outlined, '공지 붙여넣기', kOrange, () => _push(TextInputPage())),
        action(Icons.schedule, '시간표', kGreen, _openTimetable),
      ],
    );
  }

  /// 로그인해서 키 없이 AI를 쓸 수 있게 됐는데 아직 켤지 정한 적이 없으면 한 번 묻는다.
  Future<void> _maybeOfferAi() async {
    if (_offeredAi) return;
    _offeredAi = true;
    try {
      if (!SyncService.instance.signedIn || !SyncService.instance.serverLlm.value) return;
      if (await _db.getSetting('llm_enabled') != null) return; // 이미 켜거나 끈 적이 있다
      if (!mounted) return;
      final on = await showDialog<bool>(
        context: context,
        builder: (BuildContext ctx) => AlertDialog(
          title: Text('AI 교정을 켤까요?'),
          content: Text(
            '로그인한 계정으로 바로 쓸 수 있습니다. 키를 넣을 필요가 없습니다.\n\n'
            '켜면 인식한 글과 과목 목록이 잉크픽 서버를 거쳐 Google의 AI로 전송되어, 틀린 글자를 바로잡고 일정을 더 잘 찾습니다. 필기 획과 그림은 보내지 않습니다. 설정에서 언제든 끌 수 있습니다.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('쓰지 않기')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text('켜기')),
          ],
        ),
      );
      if (on == null) {
        _offeredAi = false; // 바깥을 눌러 닫았으면 다음에 다시 묻는다
        return;
      }
      await _db.setSetting('llm_enabled', on ? '1' : '0');
    } catch (_) {
      // 묻지 못해도 앱은 그대로 쓴다
    }
  }

  bool _offeredAi = false;

  Widget _sectionHeader(String title, VoidCallback? onAll) {
    return Row(
      children: [
        Expanded(child: Text(title, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
        if (onAll != null)
          InkWell(
            onTap: onAll,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              child: Text('전체 보기', style: TextStyle(fontSize: 12, color: kMuted)),
            ),
          ),
      ],
    );
  }

  // ------------------------------------------------------------ 오늘 수업
  /// 시간표의 오늘 수업. 시간표를 아직 안 만들었으면 만들라는 한 줄만 보인다.
  Widget _buildToday(DateTime now) {
    if (!_hasTimetable) {
      return Padding(
        padding: EdgeInsets.only(bottom: 12),
        child: Material(
          color: kCard,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: _openTimetable,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                children: [
                  Icon(Icons.schedule, color: kPrimaryFg, size: 22),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '시간표를 넣어 두면 수업 시간에 쓴 필기가 그 과목 폴더로 들어갑니다.',
                      style: TextStyle(fontSize: 13, color: kTextSoft, height: 1.45),
                    ),
                  ),
                  Icon(Icons.chevron_right, color: kMuted),
                ],
              ),
            ),
          ),
        ),
      );
    }
    final minutes = now.hour * 60 + now.minute;
    final current = currentClass(_todayClasses, now);
    return Padding(
      padding: EdgeInsets.only(bottom: 12),
      child: Material(
        color: kCard,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _openTimetable,
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 12, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text('오늘 수업', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: kMuted)),
                    ),
                    Text('시간표', style: TextStyle(fontSize: 12, color: kMuted)),
                    Icon(Icons.chevron_right, color: kMuted, size: 18),
                  ],
                ),
                SizedBox(height: 6),
                if (_todayClasses.isEmpty)
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: 4),
                    child: Text('오늘은 수업이 없습니다.', style: TextStyle(fontSize: 14, color: kTextSoft)),
                  ),
                for (final s in _todayClasses)
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Container(
                          width: 4,
                          height: 22,
                          decoration: BoxDecoration(
                            color: Color(_subjectOf(s.subjectId)?.color ?? 0xFFB0B7C3),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                        SizedBox(width: 10),
                        SizedBox(
                          width: 92,
                          child: Text(
                            '${fmtMinutes(s.startMinutes)}–${fmtMinutes(s.endMinutes)}',
                            style: TextStyle(fontSize: 13, color: kTextSoft),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            '${_subjectOf(s.subjectId)?.name ?? '(지워진 과목)'}${s.room.isEmpty ? '' : ' · ${s.room}'}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: identical(s, current) ? FontWeight.w800 : FontWeight.w500,
                              // 끝난 수업은 흐리게
                              color: s.endMinutes <= minutes ? kMuted : kText,
                            ),
                          ),
                        ),
                        if (identical(s, current))
                          Container(
                            padding: EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(color: kSelectedBg, borderRadius: BorderRadius.circular(10)),
                            child: Text(
                              s.startMinutes > minutes ? '곧 시작' : '수업 중',
                              style: TextStyle(fontSize: 11, color: kPrimaryFg, fontWeight: FontWeight.w700),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------ 다가오는 일정
  Widget _buildUpcoming(DateTime now) {
    final shown = _upcoming.take(_maxEvents).toList();
    return Container(
      padding: EdgeInsets.all(16),
      decoration: BoxDecoration(color: kNavy, borderRadius: BorderRadius.circular(20)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '다가오는 일정',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: kOnNavyMuted),
                ),
              ),
              InkWell(
                onTap: widget.onOpenPlanner,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                  child: Text('플래너 열기', style: TextStyle(fontSize: 12, color: kOnNavyMuted)),
                ),
              ),
            ],
          ),
          SizedBox(height: 6),
          if (shown.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: 14),
              child: Text(
                '다가오는 일정이 없습니다.\n필기에 과제나 시험 날짜를 쓰면 여기에 모입니다.',
                style: TextStyle(color: Colors.white, fontSize: 14, height: 1.6),
              ),
            ),
          for (var i = 0; i < shown.length; i++) _eventRow(shown[i], now, first: i == 0),
          if (_upcoming.length > shown.length)
            Padding(
              padding: EdgeInsets.only(top: 6, left: 12),
              child: Text(
                '외 ${_upcoming.length - shown.length}개',
                style: TextStyle(fontSize: 12, color: kOnNavyMuted),
              ),
            ),
        ],
      ),
    );
  }

  /// 일정 한 줄. 가장 가까운 일정([first])은 밝은 칸과 노란 D-day로 강조한다.
  Widget _eventRow(ScheduleEvent e, DateTime now, {required bool first}) {
    final subject = _subjectOf(e.subjectId);
    final when = e.hasTime ? '${fmtMd(e.date)} ${fmtTime(e.date)}' : fmtMd(e.date);
    return InkWell(
      onTap: widget.onOpenPlanner,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        margin: EdgeInsets.only(top: 4),
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: first ? 10 : 6),
        decoration: BoxDecoration(
          color: first ? kNavyLight : null,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Container(
              constraints: BoxConstraints(minWidth: 52),
              padding: EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: first ? kYellow : null,
                border: first ? null : Border.all(color: Color(0xFF6F86B3), width: 1.5),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                ddayLabel(e.date, now),
                style: TextStyle(
                  color: first ? Color(0xFF1B2C4F) : Colors.white,
                  fontWeight: FontWeight.w800,
                  fontSize: 13,
                ),
              ),
            ),
            SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    e.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Colors.white),
                  ),
                  Text(
                    subject == null ? when : '$when · ${subject.name}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: kOnNavyMuted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 확인이 필요한 일정이 있으면 플래너로 안내한다.
  Widget _buildPendingBanner() {
    return Padding(
      padding: EdgeInsets.only(top: 10),
      child: Material(
        color: kOrangeSoft,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: widget.onOpenPlanner,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                Icon(Icons.help_outline, color: kOrangeDark, size: 20),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '확인이 필요한 일정 $_pendingCount개 · 날짜나 종류가 빠져 있습니다',
                    style: TextStyle(fontSize: 13, color: kOrangeDark, fontWeight: FontWeight.w600),
                  ),
                ),
                Icon(Icons.chevron_right, color: kOrangeDark, size: 18),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------ 즐겨찾기
  Widget _buildFavorites() {
    if (_favorites.isEmpty) {
      return _emptyCard(Icons.star_border, '자주 보는 노트에 별을 누르면 여기에 모입니다.');
    }
    return SizedBox(
      height: 142,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _favorites.length,
        separatorBuilder: (_, __) => SizedBox(width: 10),
        itemBuilder: (BuildContext context, int i) {
          final n = _favorites[i];
          final subject = _subjectOf(n.subjectId);
          return Material(
            color: kCard,
            borderRadius: BorderRadius.circular(16),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => _openNote(n),
              onLongPress: () => _showMenu(n),
              child: SizedBox(
                width: 136,
                child: Padding(
                  padding: EdgeInsets.all(10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Stack(
                        children: [
                          n.strokes.isEmpty
                              ? Container(
                                  width: 116,
                                  height: 64,
                                  decoration: BoxDecoration(
                                    color: kNotePaper,
                                    border: Border.all(color: kNoteRule),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Icon(Icons.notes, color: kNoSubject),
                                )
                              : InkThumbnail(strokes: previewStrokes(n), width: 116, size: 64),
                          Positioned(right: 5, top: 5, child: Icon(Icons.star, size: 16, color: kStar)),
                        ],
                      ),
                      SizedBox(height: 8),
                      Text(
                        n.title.isEmpty ? '(제목 없음)' : n.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                      ),
                      SizedBox(height: 2),
                      Text(
                        subject?.name ?? fmtRecent(n.updatedAt, DateTime.now()),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: kMuted),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // ------------------------------------------------------------ 최근 노트
  Widget _buildRecent(DateTime now) {
    if (_recent.isEmpty) {
      return _emptyCard(Icons.draw_outlined, '아직 노트가 없습니다. 아래 가운데 버튼을 눌러 첫 필기를 시작하세요.');
    }
    return Material(
      color: kCard,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var i = 0; i < _recent.length; i++) ...[
            if (i > 0) Divider(height: 1, color: kRule),
            _recentRow(_recent[i], now),
          ],
        ],
      ),
    );
  }

  Widget _recentRow(Note n, DateTime now) {
    final subject = _subjectOf(n.subjectId);
    final count = n.id == null ? 0 : (_eventCounts[n.id] ?? 0);
    final sub = n.subtitle;
    return InkWell(
      onTap: () => _openNote(n),
      onLongPress: () => _showMenu(n),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: subject == null ? kNoSubject : Color(subject.color),
                shape: BoxShape.circle,
              ),
            ),
            SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    n.title.isEmpty ? '(제목 없음)' : n.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                  ),
                  if (sub.isNotEmpty)
                    Text(
                      sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: kMuted),
                    ),
                ],
              ),
            ),
            if (count > 0)
              Container(
                margin: EdgeInsets.only(left: 8),
                padding: EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: kGreenSoft, borderRadius: BorderRadius.circular(10)),
                child: Text(
                  '일정 $count',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: kGreenDark),
                ),
              ),
            SizedBox(width: 10),
            Text(fmtRecent(n.updatedAt, now), style: TextStyle(fontSize: 12, color: kMuted)),
          ],
        ),
      ),
    );
  }

  Widget _emptyCard(IconData icon, String text) {
    return Container(
      padding: EdgeInsets.all(16),
      decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(16)),
      child: Row(
        children: [
          Icon(icon, color: kMuted),
          SizedBox(width: 12),
          Expanded(child: Text(text, style: TextStyle(color: kMuted, fontSize: 13, height: 1.5))),
        ],
      ),
    );
  }
}
