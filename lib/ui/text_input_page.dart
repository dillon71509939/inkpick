// 공지·메모 붙여넣기: 글자로 된 내용을 노트로 저장하고 일정을 찾는다.
// 필기 인식 없이 같은 파서를 쓴다. 저장한 노트는 문서 화면에서 줄마다 고칠 수 있다.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../db/app_database.dart';
import '../models/models.dart';
import '../util/folder_rules.dart';
import '../parser/schedule_parser.dart';
import '../services/app_settings.dart';
import '../services/llm_service.dart';
import '../services/schedule_decider.dart';
import '../services/schedule_service.dart';
import '../util/dates.dart';
import 'confirm_cards_page.dart';
import 'theme.dart';

class TextInputPage extends StatefulWidget {
  const TextInputPage({super.key});

  @override
  State<TextInputPage> createState() => _TextInputPageState();
}

class _TextInputPageState extends State<TextInputPage> {
  final TextEditingController _controller = TextEditingController();
  final TextEditingController _title = TextEditingController();
  final ScheduleService _service = ScheduleService();
  bool _busy = false;

  @override
  void dispose() {
    _controller.dispose();
    _title.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData('text/plain');
    final text = data?.text;
    if (text == null || text.isEmpty || !mounted) return;
    setState(() => _controller.text = text);
  }

  /// 붙여 넣은 글을 줄 단위로 나눈다. 한 줄에 문장이 여러 개면 한글 뒤의 마침표에서도 나눈다
  /// ("2026. 11. 20." 같은 날짜의 점에서는 나누지 않는다).
  List<String> _splitLines(String text, {bool keepIndent = false}) {
    final out = <String>[];
    for (final line in text.split('\n')) {
      final lead = line.substring(0, line.length - line.trimLeft().length).replaceAll('\t', '  ');
      for (final part in line.split(RegExp(r'(?<=[가-힣][.!?])\s+'))) {
        final t = part.trim();
        if (t.isNotEmpty) out.add(keepIndent ? '$lead$t' : t);
      }
    }
    return out;
  }

  /// AI가 켜져 있으면, 규칙 파서가 못 읽는 문장에서도 일정을 찾아 본다(앞 40줄까지).
  /// 붙여 넣은 글은 이미 글자이므로 교정 결과는 쓰지 않고 일정만 쓴다.
  Future<Map<int, ParseResult>?> _askLlm(List<String> lines) async {
    try {
      final settings = await AppSettings.load();
      if (!settings.llmReady) return null;
      final db = AppDatabase.instance;
      final subjects = await db.subjects();
      final semester = await db.getSemester();
      final parser = await _service.parser();
      final count = lines.length < 40 ? lines.length : 40;
      final results = await LlmService.instance.analyzeLines(
        apiKey: settings.effectiveLlmKey,
        model: settings.llmModel,
        lines: [for (var i = 0; i < count; i++) LlmLine(i, <String>[lines[i]])],
        subjects: subjects,
        semesterStart: semester?.startDate,
      );
      final decided = <int, ParseResult>{};
      for (var i = 0; i < count; i++) {
        final r = results[i];
        if (r == null) continue;
        final d = decideSchedule(rule: parser.parse(lines[i]), llm: r.schedule, text: lines[i], subjects: subjects);
        if (d.isSuggestible) decided[i] = d;
      }
      return decided;
    } catch (_) {
      return null; // AI가 실패해도 규칙 파서만으로 계속한다
    }
  }

  Future<void> _analyze() async {
    final lines = _splitLines(_controller.text);
    if (lines.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('내용을 입력해 주세요.')));
      return;
    }
    setState(() => _busy = true);

    // 제목을 쓰지 않았으면 첫 줄을 제목으로 쓴다
    final typedTitle = _title.text.trim();
    final note = Note(
      title: typedTitle.isNotEmpty
          ? typedTitle
          : (lines.first.length > 30 ? lines.first.substring(0, 30) : lines.first),
    );
    // 노트에는 줄 앞의 빈칸(들여쓰기)을 남겨 둔다. 문서 화면이 그것으로 상하 관계를 보여 준다
    final kept = _splitLines(_controller.text, keepIndent: true);
    for (var i = 0; i < kept.length; i++) {
      note.lines[i] = NoteLine(kept[i], manual: true);
    }
    // 자동 분류: 글에 가장 많이 나온 과목의 폴더에 넣는다
    try {
      final guess = suggestSubject(
        title: note.title,
        text: note.text,
        subjects: await AppDatabase.instance.subjects(),
      );
      if (guess != null) note.subjectId = guess.id;
    } catch (_) {
      // 분류에 실패해도 노트는 저장한다
    }
    await AppDatabase.instance.upsertNote(note);
    final decided = await _askLlm(lines);
    final found = await _service.analyzeNote(note, decided: decided);
    final pending = await _service.pendingForNote(note, onlyNew: true);
    if (!mounted) return;
    setState(() => _busy = false);

    if (found.isEmpty && pending.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('노트로 저장했습니다. 일정으로 보이는 줄은 없었습니다.')),
      );
      Navigator.of(context).pop(true);
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ConfirmCardsPage(
          note: note,
          results: found,
          pending: [for (final p in pending) (p.row, p.result)],
        ),
      ),
    );
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final sample = '예)\n데이터구조 과제 ${fmtMd(addDays(DateTime.now(), 7))}까지 제출\n다음주 화요일 자바 퀴즈\n내일 앱프 휴강';
    return Scaffold(
      appBar: AppBar(
        title: Text('공지·메모 붙여넣기'),
        actions: [
          TextButton.icon(onPressed: _paste, icon: Icon(Icons.content_paste), label: Text('붙여넣기')),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'LMS 공지나 단체 대화방 메시지를 붙여 넣으면 노트로 저장하고 줄마다 일정을 찾아 줍니다.',
                style: TextStyle(color: kMuted, height: 1.4),
              ),
              SizedBox(height: 12),
              TextField(
                controller: _title,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: '제목 (비워 두면 첫 줄)',
                  isDense: true,
                  filled: true,
                  fillColor: kCard,
                  border: OutlineInputBorder(),
                ),
              ),
              SizedBox(height: 10),
              Expanded(
                child: TextField(
                  controller: _controller,
                  maxLines: null,
                  expands: true,
                  textAlignVertical: TextAlignVertical.top,
                  decoration: InputDecoration(
                    hintText: sample,
                    hintMaxLines: 6,
                    filled: true,
                    fillColor: kCard,
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _busy ? null : _analyze,
                icon: _busy
                    ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(Icons.save_outlined),
                label: Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('저장하고 일정 찾기')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
