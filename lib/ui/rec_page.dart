// 노트의 녹음 화면: 녹음하기, 글로 바뀐 내용 보기, 다시 듣기, 말한 내용에서 일정 찾기, AI 요약.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../db/app_database.dart';
import '../models/models.dart';
import '../models/rec.dart';
import '../services/app_settings.dart';
import '../services/llm_service.dart';
import '../services/rec_service.dart';
import '../services/schedule_service.dart';
import '../services/sync_service.dart';
import '../util/dates.dart';
import '../util/rec_text.dart';
import 'theme.dart';
import 'widgets/subject_picker.dart';

class RecPage extends StatefulWidget {
  final Note note;
  final bool readOnly; // 보기만 할 수 있는 공유 노트
  final String? openId; // 처음에 펼쳐 둘 녹음

  /// 녹음의 글을 노트에 넣어 달라는 요청(필기 화면이 노트의 맨 아래에 붙인다). 없으면 그 메뉴를 보이지 않는다.
  final void Function(List<String> lines)? onInsert;

  const RecPage({super.key, required this.note, this.readOnly = false, this.openId, this.onInsert});

  @override
  State<RecPage> createState() => _RecPageState();
}

class _RecPageState extends State<RecPage> {
  final RecService _rec = RecService.instance;
  final AppDatabase _db = AppDatabase.instance;
  final ScheduleService _schedule = ScheduleService();
  final ScrollController _segScroll = ScrollController();

  List<NoteRec> _recs = <NoteRec>[];
  NoteRec? _open; // 펼쳐 보고 있는 녹음
  bool _loaded = false;
  Map<String, dynamic>? _info; // 서버가 알려 준 변환 한도
  List<RecSchedule>? _found; // 펼친 녹음에서 찾은 일정
  final Set<String> _added = <String>{}; // 이 화면에서 등록한 일정
  bool _summarizing = false;
  int _lastSeg = -1;

  @override
  void initState() {
    super.initState();
    _rec.revision.addListener(_reload);
    _rec.playback.addListener(_onPlayback);
    _reload();
    _loadInfo();
  }

  @override
  void dispose() {
    _rec.revision.removeListener(_reload);
    _rec.playback.removeListener(_onPlayback);
    _segScroll.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final recs = await _db.recsOf(widget.note.uid);
    if (!mounted) return;
    setState(() {
      _recs = recs.reversed.toList(); // 최근 것이 위로
      final want = _open?.id ?? (_loaded ? null : widget.openId);
      if (want != null) {
        final i = _recs.indexWhere((NoteRec r) => r.id == want);
        final next = i < 0 ? null : _recs[i];
        if (next?.segs.length != _open?.segs.length) _found = null;
        _open = next;
      }
      _loaded = true;
    });
  }

  Future<void> _loadInfo() async {
    try {
      final info = await SyncService.instance.sttInfo();
      if (mounted) setState(() => _info = info);
    } catch (_) {
      // 한도를 못 읽어도 화면은 쓸 수 있다
    }
  }

  void _onPlayback() {
    if (!mounted) return;
    final open = _open;
    final p = _rec.playback.value;
    if (open == null || p == null || p.id != open.id) return;
    final i = segAt(open.segs, p.pos);
    if (i != _lastSeg) {
      _lastSeg = i;
      // 말하고 있는 곳이 화면에 보이게 따라간다(조각 하나를 대략 64px로 본다)
      if (i >= 0 && _segScroll.hasClients && p.playing) {
        final target = (i * 64.0 - 120).clamp(0.0, _segScroll.position.maxScrollExtent);
        _segScroll.animateTo(target, duration: Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    }
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  // ------------------------------------------------------------ 녹음
  Future<void> _startRecording() async {
    // 다른 사람의 말을 녹음하는 일이므로 처음 한 번은 꼭 알린다
    if (await _db.getSetting('rec_notice') != '1') {
      if (!mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (BuildContext ctx) => AlertDialog(
          title: Text('녹음하기 전에'),
          content: Text(
            '· 수업이나 회의는 말하는 사람의 허락을 받고 녹음해 주세요.\n'
            '· 녹음 파일은 이 기기에만 저장됩니다.\n'
            '· 글로 바꿀 때는 녹음이 잉크픽 서버를 거쳐 음성 인식 서비스로 전송되고, 서버에는 남지 않습니다.\n'
            '· 글로 바뀐 내용은 노트와 함께 동기화됩니다.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('취소')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text('확인하고 녹음')),
          ],
        ),
      );
      if (ok != true) return;
      await _db.setSetting('rec_notice', '1');
    }
    final error = await _rec.start(widget.note.uid);
    if (error != null) _toast(error);
  }

  Future<void> _stopRecording() async {
    final rec = await _rec.stop();
    if (!mounted) return;
    if (rec == null) {
      _toast('너무 짧아서 저장하지 않았습니다.');
      return;
    }
    _toast(SyncService.instance.signedIn ? '녹음을 저장했습니다. 글로 바꾸는 중입니다.' : '녹음을 저장했습니다. 로그인하면 글로 바꿀 수 있습니다.');
    _loadInfo();
  }

  // ------------------------------------------------------------ 기록 하나에 하는 일
  Future<void> _transcribe(NoteRec rec) async {
    final subjects = await _db.subjects();
    // 과목 이름과 약어를 알려 주면 그 낱말을 더 잘 알아듣는다
    final words = <String>{
      for (final s in subjects) ...<String>[s.name, ...s.aliases]
    }.toList();
    final error = await _rec.transcribe(rec, keywords: words);
    if (error != null) _toast(error);
    _loadInfo();
  }

  Future<void> _rename(NoteRec rec) async {
    final controller = TextEditingController(text: rec.title);
    final title = await showDialog<String>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: Text('녹음 이름'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 60,
          onSubmitted: (String v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text('취소')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text), child: Text('저장')),
        ],
      ),
    );
    if (title == null || title.trim().isEmpty) return;
    rec.title = title.trim();
    await _rec.save(rec);
  }

  Future<void> _delete(NoteRec rec) async {
    final choice = await showDialog<String>(
      context: context,
      builder: (BuildContext ctx) => SimpleDialog(
        title: Text('"${rec.title}" 지우기'),
        children: [
          if (rec.hasAudio && rec.hasText)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, 'audio'),
              child: ListTile(
                leading: Icon(Icons.music_off_outlined),
                title: Text('녹음 파일만 지우기'),
                subtitle: Text('글은 남기고 기기 저장 공간을 비웁니다'),
                contentPadding: EdgeInsets.zero,
              ),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 'all'),
            child: ListTile(
              leading: Icon(Icons.delete_outline, color: kRed),
              title: Text('녹음과 글 모두 지우기', style: TextStyle(color: kRed)),
              subtitle: Text('되돌릴 수 없습니다'),
              contentPadding: EdgeInsets.zero,
            ),
          ),
          SimpleDialogOption(onPressed: () => Navigator.pop(ctx), child: Text('취소')),
        ],
      ),
    );
    if (choice == null) return;
    await _rec.delete(rec, audioOnly: choice == 'audio');
    if (!mounted) return;
    if (choice == 'all') setState(() => _open = null);
  }

  Future<void> _copy(NoteRec rec) async {
    await Clipboard.setData(ClipboardData(text: recPlainText(rec, withTime: true)));
    _toast('글을 복사했습니다.');
  }

  /// 요약이나 글 전체를 노트의 맨 아래에 글 줄로 넣는다.
  Future<void> _insert(NoteRec rec) async {
    final insert = widget.onInsert;
    if (insert == null) return;
    final what = await showDialog<String>(
      context: context,
      builder: (BuildContext ctx) => SimpleDialog(
        title: Text('노트에 넣기'),
        children: [
          if (rec.summary.trim().isNotEmpty)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, 'summary'),
              child: ListTile(
                leading: Icon(Icons.auto_awesome_outlined),
                title: Text('요약'),
                subtitle: Text('${rec.summary.trim().split('\n').length}줄'),
                contentPadding: EdgeInsets.zero,
              ),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 'all'),
            child: ListTile(
              leading: Icon(Icons.notes),
              title: Text('글 전체'),
              subtitle: Text('${rec.segs.length}마디 · 긴 녹음은 줄이 많아집니다'),
              contentPadding: EdgeInsets.zero,
            ),
          ),
          SimpleDialogOption(onPressed: () => Navigator.pop(ctx), child: Text('취소')),
        ],
      ),
    );
    if (what == null) return;
    final lines = <String>['[${rec.title.isEmpty ? '녹음' : rec.title}]', ...wrapForNote(what == 'summary' ? rec.summary : recPlainText(rec))];
    insert(lines);
    _toast('노트의 맨 아래에 ${lines.length}줄을 넣었습니다.');
  }

  Future<void> _findSchedules(NoteRec rec) async {
    final parser = await _schedule.parser();
    final found = findRecSchedules(parser, rec);
    if (!mounted) return;
    setState(() => _found = found);
    if (found.isEmpty) _toast('일정으로 보이는 말을 찾지 못했습니다.');
  }

  Future<void> _addSchedule(RecSchedule item) async {
    final r = item.result;
    final subjects = await _db.subjects();
    if (!mounted) return;
    Subject? chosen;
    var learn = false;
    if (r.subject == null && subjects.isNotEmpty) {
      final choice = await pickSubject(context, subjects: subjects, hint: r.subjectHint);
      if (!mounted || choice == null) return;
      chosen = choice.subject;
      learn = choice.learnAlias && chosen != null;
    }
    final settings = await AppSettings.load();
    final event = await _schedule.accept(
      r,
      noteId: widget.note.id,
      chosenSubject: chosen,
      subjectChosen: chosen != null,
      learnAlias: learn,
      promptCalendar: true,
      settings: settings,
    );
    if (!mounted) return;
    setState(() => _added.add(item.key));
    final synced = event.calendarEventId != null ? ' · 캘린더에도 추가' : '';
    _toast('${fmtMd(event.date)} ${event.title} 등록$synced');
  }

  Future<void> _summarize(NoteRec rec) async {
    if (_summarizing) return;
    final settings = await AppSettings.load();
    if (!settings.llmReady) {
      _toast('설정에서 AI를 켜면 녹음을 요약할 수 있습니다.');
      return;
    }
    setState(() => _summarizing = true);
    final llm = LlmService.instance;
    (String, String)? out;
    try {
      out = await llm.summarizeSpeech(
        apiKey: settings.effectiveLlmKey,
        model: settings.llmModel,
        text: recPlainText(rec),
        subjects: await _db.subjects(),
      );
    } catch (e) {
      debugPrint('녹음 요약 실패: $e');
    }
    if (!mounted) return;
    setState(() => _summarizing = false);
    if (out == null) {
      _toast('요약하지 못했습니다: ${llm.lastError ?? '알 수 없는 오류'}');
      return;
    }
    rec.summary = out.$2;
    // 이름을 고치지 않은 녹음이면 요약에서 나온 제목을 붙인다
    if (out.$1.isNotEmpty && rec.title == defaultRecTitle(DateTime.fromMillisecondsSinceEpoch(rec.at))) rec.title = out.$1;
    await _rec.save(rec);
  }

  // ------------------------------------------------------------ 화면
  @override
  Widget build(BuildContext context) {
    final open = _open;
    return PopScope<Object?>(
      canPop: open == null,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (!didPop) setState(() => _open = null); // 펼친 녹음에서 뒤로 가면 목록으로
      },
      child: Scaffold(
        backgroundColor: kBackground,
        appBar: AppBar(
          backgroundColor: kCard,
          title: Text(open == null ? '녹음' : open.title, overflow: TextOverflow.ellipsis),
          actions: open == null ? null : _detailActions(open),
        ),
        body: !_loaded ? Center(child: CircularProgressIndicator()) : (open == null ? _buildList() : _buildDetail(open)),
        bottomNavigationBar: open == null ? _buildRecordBar() : _buildPlayerBar(open),
      ),
    );
  }

  String _statusLabel(NoteRec r) {
    switch (r.status) {
      case RecStatus.sending:
        return '서버로 올리는 중';
      case RecStatus.working:
        return '글로 바꾸는 중';
      case RecStatus.error:
        return r.error ?? '글로 바꾸지 못했습니다';
      case RecStatus.done:
        return r.segs.isEmpty ? '글 없음' : r.segs.first.t;
      case RecStatus.idle:
        return r.hasText ? r.segs.first.t : (r.hasAudio ? '아직 글로 바꾸지 않음' : '글 없음');
    }
  }

  Widget _buildList() {
    final info = _info;
    final enabled = info != null && info['enabled'] == true;
    final used = ((info?['usedSeconds'] as num?) ?? 0) ~/ 60;
    final limit = ((info?['limitSeconds'] as num?) ?? 0) ~/ 60;
    return ListView(
      padding: EdgeInsets.fromLTRB(12, 12, 12, 24),
      children: [
        if (!SyncService.instance.signedIn)
          _notice(Icons.cloud_off_outlined, '로그인하지 않아도 녹음하고 다시 들을 수 있습니다. 글로 바꾸려면 설정에서 로그인해 주세요.')
        else if (info != null && !enabled)
          _notice(Icons.info_outline, '서버에 음성 인식이 아직 연결되지 않았습니다. 녹음은 저장되고, 연결되면 글로 바꿀 수 있습니다.')
        else if (info != null)
          Padding(
            padding: EdgeInsets.fromLTRB(4, 0, 4, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('이번 달 글로 바꾼 시간  $used분 / $limit분', style: TextStyle(fontSize: 12.5, color: kMuted)),
                SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: limit <= 0 ? 0 : (used / limit).clamp(0.0, 1.0),
                    minHeight: 5,
                    backgroundColor: kRule,
                    color: used >= limit ? kRed : kPrimaryFg,
                  ),
                ),
              ],
            ),
          ),
        if (_recs.isEmpty)
          Padding(
            padding: EdgeInsets.only(top: 72),
            child: Column(
              children: [
                Icon(Icons.mic_none, size: 56, color: kFaint),
                SizedBox(height: 12),
                Text('아직 녹음이 없습니다', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: kTextSoft)),
                SizedBox(height: 6),
                Text(
                  widget.readOnly ? '보기만 할 수 있는 노트입니다.' : '아래 단추를 누르면 녹음을 시작합니다.\n녹음하면서 필기하면, 나중에 글씨를 눌러 그때 한 말을 들을 수 있습니다.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: kMuted, height: 1.5),
                ),
              ],
            ),
          ),
        for (final r in _recs) _buildCard(r),
      ],
    );
  }

  Widget _notice(IconData icon, String text) => Container(
        margin: EdgeInsets.only(bottom: 10),
        padding: EdgeInsets.all(12),
        decoration: BoxDecoration(color: kSubtleBg, borderRadius: BorderRadius.circular(10)),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: kMuted),
            SizedBox(width: 8),
            Expanded(child: Text(text, style: TextStyle(fontSize: 13, color: kTextSoft, height: 1.45))),
          ],
        ),
      );

  Widget _buildCard(NoteRec r) {
    final busy = r.status == RecStatus.sending || r.status == RecStatus.working;
    final failed = r.status == RecStatus.error;
    final at = DateTime.fromMillisecondsSinceEpoch(r.at);
    return Card(
      color: kCard,
      elevation: 0,
      margin: EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: kRule)),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => setState(() {
          _open = r;
          _found = null;
          _lastSeg = -1;
        }),
        child: Padding(
          padding: EdgeInsets.fromLTRB(14, 12, 8, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(r.title.isEmpty ? '녹음' : r.title,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, color: kText)),
                    SizedBox(height: 3),
                    Text('${fmtMd(at)} ${fmtTime(at)} · ${clock(r.dur)}${r.hasAudio ? '' : ' · 글만'}', style: TextStyle(fontSize: 12, color: kMuted)),
                    SizedBox(height: 6),
                    Row(
                      children: [
                        if (busy) ...[
                          SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2)),
                          SizedBox(width: 8),
                        ],
                        Expanded(
                          child: Text(
                            _statusLabel(r),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 13, color: failed ? kRed : kTextSoft, height: 1.4),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (!widget.readOnly && r.hasAudio && !r.hasText && !busy)
                TextButton(onPressed: () => _transcribe(r), child: Text(failed ? '다시 시도' : '글로 바꾸기'))
              else
                Icon(Icons.chevron_right, color: kFaint),
            ],
          ),
        ),
      ),
    );
  }

  /// 목록 아래: 녹음 단추(녹음 중이면 시계와 끝내기).
  Widget? _buildRecordBar() {
    if (widget.readOnly) return null;
    return SafeArea(
      child: ValueListenableBuilder<RecLive?>(
        valueListenable: _rec.live,
        builder: (BuildContext ctx, RecLive? live, Widget? _) {
          if (live == null) {
            return Padding(
              padding: EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: FilledButton.icon(
                style: FilledButton.styleFrom(minimumSize: Size.fromHeight(52), backgroundColor: kRed, foregroundColor: Colors.white),
                onPressed: _startRecording,
                icon: Icon(Icons.mic),
                label: Text('녹음 시작', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              ),
            );
          }
          final here = live.noteUid == widget.note.uid;
          return Container(
            padding: EdgeInsets.fromLTRB(16, 10, 16, 12),
            decoration: BoxDecoration(color: kCard, border: Border(top: BorderSide(color: kRule))),
            child: Row(
              children: [
                Icon(Icons.fiber_manual_record, color: kRed, size: 16),
                SizedBox(width: 8),
                ValueListenableBuilder<int>(
                  valueListenable: _rec.elapsed,
                  builder: (BuildContext c, int ms, Widget? _) => Text(
                    clock(ms),
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: kText, fontFeatures: const <FontFeature>[FontFeature.tabularFigures()]),
                  ),
                ),
                SizedBox(width: 10),
                Expanded(
                  child: Text(here ? '녹음 중 · 노트로 돌아가 필기해도 계속됩니다' : '다른 노트에서 녹음 중', style: TextStyle(fontSize: 12.5, color: kMuted)),
                ),
                FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: kRed, foregroundColor: Colors.white),
                  onPressed: _stopRecording,
                  icon: Icon(Icons.stop),
                  label: Text('끝내기'),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  List<Widget> _detailActions(NoteRec rec) => <Widget>[
        if (rec.hasText) IconButton(tooltip: '글 복사', icon: Icon(Icons.copy_outlined), onPressed: () => _copy(rec)),
        if (!widget.readOnly)
          PopupMenuButton<String>(
            tooltip: '더 보기',
            onSelected: (String v) {
              if (v == 'rename') _rename(rec);
              if (v == 'insert') _insert(rec);
              if (v == 'again') _transcribe(rec);
              if (v == 'delete') _delete(rec);
            },
            itemBuilder: (BuildContext ctx) => <PopupMenuEntry<String>>[
              PopupMenuItem<String>(value: 'rename', child: ListTile(leading: Icon(Icons.edit_outlined), title: Text('이름 바꾸기'), dense: true)),
              if (rec.hasText && widget.onInsert != null)
                PopupMenuItem<String>(value: 'insert', child: ListTile(leading: Icon(Icons.playlist_add), title: Text('노트에 넣기'), dense: true)),
              if (rec.hasAudio && rec.status != RecStatus.sending && rec.status != RecStatus.working)
                PopupMenuItem<String>(
                  value: 'again',
                  child: ListTile(leading: Icon(Icons.refresh), title: Text(rec.hasText ? '다시 글로 바꾸기' : '글로 바꾸기'), dense: true),
                ),
              PopupMenuItem<String>(value: 'delete', child: ListTile(leading: Icon(Icons.delete_outline), title: Text('지우기'), dense: true)),
            ],
          ),
      ];

  Widget _buildDetail(NoteRec rec) {
    final busy = rec.status == RecStatus.sending || rec.status == RecStatus.working;
    final found = _found;
    return ValueListenableBuilder<RecPlayback?>(
      valueListenable: _rec.playback,
      builder: (BuildContext ctx, RecPlayback? p, Widget? _) {
        final current = p != null && p.id == rec.id ? segAt(rec.segs, p.pos) : -1;
        return ListView(
          controller: _segScroll,
          padding: EdgeInsets.fromLTRB(12, 12, 12, 24),
          children: [
            if (busy)
              _notice(Icons.hourglass_top, rec.status == RecStatus.sending ? '녹음을 서버로 올리고 있습니다.' : '글로 바꾸고 있습니다. 긴 녹음은 몇 분 걸립니다. 이 화면을 닫아도 계속됩니다.')
            else if (rec.status == RecStatus.error)
              _notice(Icons.error_outline, rec.error ?? '글로 바꾸지 못했습니다.')
            else if (!rec.hasText)
              _notice(Icons.info_outline, rec.hasAudio ? '아직 글로 바꾸지 않았습니다.' : '이 기록에는 글이 없습니다.'),
            if (!rec.hasText && rec.hasAudio && !busy && !widget.readOnly)
              Padding(
                padding: EdgeInsets.only(bottom: 10),
                child: FilledButton.icon(onPressed: () => _transcribe(rec), icon: Icon(Icons.text_fields), label: Text('글로 바꾸기')),
              ),
            if (rec.hasText) ...[
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  ActionChip(
                    avatar: Icon(Icons.event_available_outlined, size: 18),
                    label: Text(found == null ? '일정 찾기' : '일정 ${found.length}개'),
                    onPressed: () => _findSchedules(rec),
                  ),
                  if (!widget.readOnly)
                    ActionChip(
                      avatar: _summarizing
                          ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                          : Icon(Icons.auto_awesome_outlined, size: 18),
                      label: Text(rec.summary.isEmpty ? 'AI 요약' : '다시 요약'),
                      onPressed: _summarizing ? null : () => _summarize(rec),
                    ),
                ],
              ),
              SizedBox(height: 8),
            ],
            if (found != null && found.isNotEmpty) _buildFound(rec, found),
            if (rec.summary.isNotEmpty)
              Container(
                margin: EdgeInsets.only(bottom: 10),
                padding: EdgeInsets.all(14),
                decoration: BoxDecoration(color: kSelectedBg, borderRadius: BorderRadius.circular(12)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('요약', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: kPrimaryFg)),
                    SizedBox(height: 6),
                    SelectableText(rec.summary, style: TextStyle(fontSize: 14.5, color: kText, height: 1.55)),
                  ],
                ),
              ),
            for (var i = 0; i < rec.segs.length; i++) _buildSeg(rec, i, i == current),
          ],
        );
      },
    );
  }

  Widget _buildFound(NoteRec rec, List<RecSchedule> found) => Container(
        margin: EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(12), border: Border.all(color: kRule)),
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(14, 10, 14, 2),
              child: Row(
                children: [
                  Expanded(child: Text('말한 내용에서 찾은 일정', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: kMuted))),
                  Text('맞는 것만 골라 등록하세요', style: TextStyle(fontSize: 11.5, color: kFaint)),
                ],
              ),
            ),
            for (final item in found)
              ListTile(
                dense: true,
                title: Text(
                  '${item.result.date == null ? '' : '${fmtMd(item.result.date!)} '}${item.result.titleFor(item.result.subject)}'.trim(),
                  style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: kText),
                ),
                subtitle: Text('${clock(item.at)}  ${item.text}', maxLines: 2, overflow: TextOverflow.ellipsis),
                onTap: rec.hasAudio ? () => _play(rec, item.at) : null,
                trailing: _added.contains(item.key)
                    ? Icon(Icons.check_circle, color: kGreen)
                    : (widget.readOnly ? null : TextButton(onPressed: () => _addSchedule(item), child: Text('등록'))),
              ),
          ],
        ),
      );

  Future<void> _play(NoteRec rec, int? at) async {
    final error = await _rec.play(rec, atMs: at);
    if (error != null) _toast(error);
  }

  Widget _buildSeg(NoteRec rec, int i, bool current) {
    final g = rec.segs[i];
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: rec.hasAudio ? () => _play(rec, g.s) : null,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        decoration: BoxDecoration(color: current ? kSelectedBg : null, borderRadius: BorderRadius.circular(8)),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 52,
              child: Text(
                clock(g.s),
                style: TextStyle(fontSize: 12, color: current ? kPrimaryFg : kMuted, height: 1.7, fontFeatures: const <FontFeature>[FontFeature.tabularFigures()]),
              ),
            ),
            Expanded(
              child: Text(
                g.sp == null ? g.t : '화자 ${g.sp! + 1}  ${g.t}',
                style: TextStyle(fontSize: 15, color: kText, height: 1.55, fontWeight: current ? FontWeight.w600 : FontWeight.w400),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 펼친 녹음 아래: 재생 막대.
  Widget? _buildPlayerBar(NoteRec rec) {
    if (!rec.hasAudio) return null;
    return SafeArea(
      child: Container(
        padding: EdgeInsets.fromLTRB(8, 4, 8, 6),
        decoration: BoxDecoration(color: kCard, border: Border(top: BorderSide(color: kRule))),
        child: RecPlayerControls(rec: rec, onError: _toast),
      ),
    );
  }
}

/// 재생 단추·위치 막대·빠르기. 녹음 화면과 필기 화면이 같이 쓴다.
class RecPlayerControls extends StatelessWidget {
  final NoteRec rec;
  final ValueChanged<String> onError;
  final VoidCallback? onClose; // 있으면 닫기 단추를 보인다(필기 화면의 작은 막대)

  const RecPlayerControls({super.key, required this.rec, required this.onError, this.onClose});

  @override
  Widget build(BuildContext context) {
    final service = RecService.instance;
    return ValueListenableBuilder<RecPlayback?>(
      valueListenable: service.playback,
      builder: (BuildContext ctx, RecPlayback? p, Widget? _) {
        final cur = (p != null && p.id == rec.id) ? p : null;
        final mine = cur != null;
        final int dur = cur != null && cur.dur > 0 ? cur.dur : rec.dur;
        final int pos = cur == null ? 0 : (cur.pos < 0 ? 0 : (cur.pos > dur ? dur : cur.pos));
        final playing = cur != null && cur.playing;
        Future<void> toggle() async {
          if (playing) {
            await service.pause();
          } else {
            final error = await service.play(rec);
            if (error != null) onError(error);
          }
        }

        return Row(
          children: [
            IconButton(
              tooltip: playing ? '멈춤' : '재생',
              iconSize: 30,
              icon: Icon(playing ? Icons.pause_circle_filled : Icons.play_circle_fill, color: kPrimaryFg),
              onPressed: toggle,
            ),
            IconButton(
              tooltip: '10초 앞으로',
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.replay_10),
              onPressed: mine ? () => service.seek(pos - 10000) : null,
            ),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SliderTheme(
                    data: SliderTheme.of(ctx).copyWith(
                      trackHeight: 3,
                      thumbShape: RoundSliderThumbShape(enabledThumbRadius: 6),
                      overlayShape: RoundSliderOverlayShape(overlayRadius: 12),
                    ),
                    child: Slider(
                      value: dur <= 0 ? 0 : pos / dur,
                      onChanged: mine ? (double v) => service.seek((v * dur).round()) : null,
                    ),
                  ),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(clock(pos), style: TextStyle(fontSize: 11, color: kMuted)),
                        Text(clock(dur), style: TextStyle(fontSize: 11, color: kMuted)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: mine ? service.nextRate : null,
              style: TextButton.styleFrom(minimumSize: Size(44, 36), padding: EdgeInsets.symmetric(horizontal: 6)),
              child: Text('${cur == null ? '1' : _rateLabel(cur.rate)}배'),
            ),
            if (onClose != null) IconButton(tooltip: '닫기', visualDensity: VisualDensity.compact, icon: Icon(Icons.close), onPressed: onClose),
          ],
        );
      },
    );
  }

  static String _rateLabel(double r) => r == r.roundToDouble() ? r.toStringAsFixed(0) : r.toString();
}
