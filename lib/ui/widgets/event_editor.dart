// 일정 추가·수정 바텀시트. 플래너와 필기 화면에서 같이 쓴다.
// 이 시트는 값을 고르기만 하고, 저장·삭제는 부른 쪽에서 한다.
import 'package:flutter/material.dart';

import '../../models/models.dart';
import '../../util/dates.dart';
import '../theme.dart';
import 'subject_picker.dart';

class EventEditResult {
  final ScheduleEvent? saved; // 저장을 눌렀을 때의 일정(고친 값이 들어 있다)
  final bool deleted; // 삭제를 눌렀는가
  const EventEditResult.saved(ScheduleEvent e)
      : saved = e,
        deleted = false;
  const EventEditResult.deleted()
      : saved = null,
        deleted = true;
}

/// [event]가 null이면 새 일정, 아니면 그 일정을 고친다. 닫기만 하면 null을 돌려준다.
/// [draft]는 값이 미리 채워진 새 일정(아직 저장되지 않음), [hint]는 위에 보여 줄 안내 문장.
Future<EventEditResult?> showEventEditor(
  BuildContext context, {
  ScheduleEvent? event,
  ScheduleEvent? draft,
  String? hint,
  DateTime? initialDate,
  required List<Subject> subjects,
}) {
  return showModalBottomSheet<EventEditResult>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: kCard,
    builder: (BuildContext ctx) =>
        _EventEditor(event: event, draft: draft, hint: hint, initialDate: initialDate, subjects: subjects),
  );
}

class _EventEditor extends StatefulWidget {
  final ScheduleEvent? event;
  final ScheduleEvent? draft;
  final String? hint;
  final DateTime? initialDate;
  final List<Subject> subjects;

  const _EventEditor({
    required this.event,
    required this.draft,
    required this.hint,
    required this.initialDate,
    required this.subjects,
  });

  @override
  State<_EventEditor> createState() => _EventEditorState();
}

class _EventEditorState extends State<_EventEditor> {
  late final TextEditingController _title;
  late EventType _type;
  late DateTime _date; // 날짜(자정)
  TimeOfDay? _time;
  Subject? _subject;
  bool _titleEdited = false; // 사용자가 제목을 직접 고쳤으면 자동 제목으로 덮어쓰지 않는다

  @override
  void initState() {
    super.initState();
    final e = widget.event ?? widget.draft;
    _type = e?.type ?? EventType.submit;
    final base = e?.date ?? widget.initialDate ?? DateTime.now();
    _date = dateOnly(base);
    _time = (e != null && e.hasTime) ? TimeOfDay(hour: e.date.hour, minute: e.date.minute) : null;
    if (e != null) {
      for (final s in widget.subjects) {
        if (s.id != null && s.id == e.subjectId) _subject = s;
      }
    }
    final initial = e?.title ?? _autoTitle();
    _title = TextEditingController(text: initial);
    _titleEdited = e != null && initial != _autoTitle();
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  String _autoTitle() {
    final s = _subject?.name ?? '';
    return s.isEmpty ? _type.label : '$s ${_type.label}';
  }

  void _refreshTitle() {
    if (!_titleEdited) _title.text = _autoTitle();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 2, 12, 31),
    );
    if (picked == null || !mounted) return;
    setState(() => _date = dateOnly(picked));
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(context: context, initialTime: _time ?? TimeOfDay(hour: 9, minute: 0));
    if (picked == null || !mounted) return;
    setState(() => _time = picked);
  }

  Future<void> _pickSubject() async {
    final choice = await pickSubject(context, subjects: widget.subjects, selectedId: _subject?.id);
    if (choice == null || !mounted) return;
    setState(() {
      _subject = choice.subject;
      _refreshTitle();
    });
  }

  void _save() {
    final t = _time;
    final date = t == null ? _date : DateTime(_date.year, _date.month, _date.day, t.hour, t.minute);
    final title = _title.text.trim().isEmpty ? _autoTitle() : _title.text.trim();
    final e = widget.event ?? widget.draft ?? ScheduleEvent(type: _type, date: date, title: title);
    e.type = _type;
    e.date = date;
    e.hasTime = t != null;
    e.title = title;
    e.subjectId = _subject?.id;
    Navigator.of(context).pop(EventEditResult.saved(e));
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.event;
    final source = (widget.event ?? widget.draft)?.sourceLine ?? '';
    final hint = widget.hint;
    final t = _time;
    final timeLabel = t == null
        ? '시간 없음'
        : fmtTime(DateTime(_date.year, _date.month, _date.day, t.hour, t.minute));
    return Padding(
      // 키보드가 올라오면 시트도 그만큼 올린다
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                e == null ? '일정 추가' : '일정 고치기',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              if (hint != null)
                Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text(hint, style: TextStyle(fontSize: 13, color: kOrangeDark, fontWeight: FontWeight.w600)),
                ),
              SizedBox(height: 12),
              TextField(
                controller: _title,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(labelText: '제목', border: OutlineInputBorder(), isDense: true),
                onChanged: (String v) => _titleEdited = v.trim().isNotEmpty && v.trim() != _autoTitle(),
              ),
              SizedBox(height: 14),
              Text('종류', style: TextStyle(fontSize: 12, color: kMuted)),
              SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 0,
                children: [
                  for (final type in EventType.values)
                    if (type != EventType.review || _type == EventType.review)
                      ChoiceChip(
                        label: Text(type.label),
                        selected: _type == type,
                        visualDensity: VisualDensity.compact,
                        onSelected: (bool _) => setState(() {
                          _type = type;
                          _refreshTitle();
                        }),
                      ),
                ],
              ),
              SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  ActionChip(
                    avatar: Icon(Icons.calendar_today, size: 16),
                    label: Text(fmtFull(_date)),
                    onPressed: _pickDate,
                  ),
                  InputChip(
                    avatar: Icon(Icons.schedule, size: 16),
                    label: Text(timeLabel),
                    onPressed: _pickTime,
                    onDeleted: t == null ? null : () => setState(() => _time = null),
                    deleteButtonTooltipMessage: '시간 지우기',
                  ),
                  ActionChip(
                    avatar: CircleAvatar(backgroundColor: Color(_subject?.color ?? kNoSubject.toARGB32()), radius: 7),
                    label: Text(_subject?.name ?? '과목 없음'),
                    onPressed: _pickSubject,
                  ),
                ],
              ),
              if (source.isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(top: 10),
                  child: Text('필기 원문: $source', style: TextStyle(fontSize: 12, color: kMuted)),
                ),
              SizedBox(height: 16),
              Row(
                children: [
                  if (e != null)
                    TextButton.icon(
                      onPressed: () => Navigator.of(context).pop(EventEditResult.deleted()),
                      icon: Icon(Icons.delete_outline, size: 18),
                      label: Text('삭제'),
                      style: TextButton.styleFrom(foregroundColor: kRed),
                    ),
                  Spacer(),
                  TextButton(onPressed: () => Navigator.of(context).pop(), child: Text('취소')),
                  SizedBox(width: 6),
                  FilledButton(onPressed: _save, child: Text('저장')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
