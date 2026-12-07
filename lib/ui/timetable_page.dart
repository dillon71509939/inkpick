// 시간표: 요일마다 수업(과목 폴더, 시작·끝 시각, 강의실)을 적어 둔다.
// 적어 두면 ① 홈에 오늘 수업이 보이고 ② 수업 시간에 새 필기를 열면 그 과목의 폴더에 알아서 들어간다.
import 'package:flutter/material.dart';

import '../db/app_database.dart';
import '../models/models.dart';
import '../util/dates.dart';
import '../util/folder_rules.dart';
import 'theme.dart';
import 'widgets/folder_dialogs.dart';

class TimetablePage extends StatefulWidget {
  const TimetablePage({super.key});

  @override
  State<TimetablePage> createState() => _TimetablePageState();
}

class _TimetablePageState extends State<TimetablePage> {
  final AppDatabase _db = AppDatabase.instance;
  List<ClassSlot> _slots = <ClassSlot>[];
  List<Subject> _subjects = <Subject>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final slots = await _db.classSlots();
      final subjects = await _db.subjects();
      if (!mounted) return;
      setState(() {
        _slots = slots;
        _subjects = subjects;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('시간표를 불러오지 못했습니다: $e')));
    }
  }

  Subject? _subjectOf(int id) {
    for (final s in _subjects) {
      if (s.id == id) return s;
    }
    return null;
  }

  Future<int?> _pickTime(int initial, String help) async {
    final t = await showTimePicker(
      context: context,
      helpText: help,
      initialTime: TimeOfDay(hour: initial ~/ 60, minute: initial % 60),
    );
    return t == null ? null : t.hour * 60 + t.minute;
  }

  /// 수업을 더하거나([slot]이 null) 고친다. [weekday]는 새로 더할 때의 요일.
  Future<void> _edit({ClassSlot? slot, int weekday = 1}) async {
    if (_subjects.isEmpty) {
      // 과목 폴더가 하나도 없으면 먼저 만든다
      final id = await showFolderEditor(context, all: _subjects);
      if (id == null || id < 0 || !mounted) return;
      await _load();
      if (!mounted) return;
    }
    var subjectId = slot?.subjectId ?? _subjects.first.id!;
    var day = slot?.weekday ?? weekday;
    var start = slot?.startMinutes ?? 9 * 60;
    var end = slot?.endMinutes ?? 10 * 60 + 50;
    final room = TextEditingController(text: slot?.room ?? '');
    String? error;

    final action = await showDialog<String>(
      context: context,
      builder: (BuildContext ctx) => StatefulBuilder(
        builder: (BuildContext ctx, StateSetter setDialogState) => AlertDialog(
          title: Text(slot == null ? '수업 추가' : '수업 고치기'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DropdownButtonFormField<int>(
                  initialValue: subjectId,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: '과목 (폴더)'),
                  items: [
                    for (final s in _subjects)
                      DropdownMenuItem<int>(value: s.id, child: Text(s.name, overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: (int? v) => setDialogState(() => subjectId = v ?? subjectId),
                ),
                SizedBox(height: 14),
                Text('요일', style: TextStyle(fontSize: 12, color: kMuted)),
                SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  children: [
                    for (var d = 1; d <= 7; d++)
                      ChoiceChip(
                        label: Text(kWeekdayNames[d - 1]),
                        selected: day == d,
                        showCheckmark: false,
                        onSelected: (_) => setDialogState(() => day = d),
                      ),
                  ],
                ),
                SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () async {
                          final v = await _pickTime(start, '시작 시각');
                          if (v == null) return;
                          setDialogState(() {
                            // 시작을 옮기면 수업 길이는 그대로 둔다
                            final length = end - start;
                            start = v;
                            end = (v + (length > 0 ? length : 50)).clamp(0, 24 * 60 - 1);
                          });
                        },
                        child: Text('시작 ${fmtMinutes(start)}'),
                      ),
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () async {
                          final v = await _pickTime(end, '끝나는 시각');
                          if (v != null) setDialogState(() => end = v);
                        },
                        child: Text('끝 ${fmtMinutes(end)}'),
                      ),
                    ),
                  ],
                ),
                TextField(
                  controller: room,
                  decoration: InputDecoration(labelText: '강의실 (선택)', errorText: error),
                ),
              ],
            ),
          ),
          actions: [
            if (slot != null)
              TextButton(
                onPressed: () => Navigator.of(ctx).pop('delete'),
                child: Text('삭제', style: TextStyle(color: kRed)),
              ),
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text('취소')),
            FilledButton(
              onPressed: () {
                if (end <= start) {
                  setDialogState(() => error = '끝나는 시각이 시작보다 늦어야 합니다.');
                  return;
                }
                Navigator.of(ctx).pop('save');
              },
              child: Text('저장'),
            ),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;
    if (action == 'delete') {
      final id = slot?.id;
      if (id != null) await _db.deleteClassSlot(id);
    } else {
      final saved = ClassSlot(
        id: slot?.id,
        subjectId: subjectId,
        weekday: day,
        startMinutes: start,
        endMinutes: end,
        room: room.text.trim(),
      );
      final clash = overlapsOther(_slots, saved);
      await _db.upsertClassSlot(saved);
      if (clash && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('같은 요일의 다른 수업과 시간이 겹칩니다. 저장은 했습니다.')),
        );
      }
    }
    if (!mounted) return;
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now().weekday;
    // 수업이 있는 요일과 평일(월~금)은 항상 보인다. 주말은 수업이 있을 때만.
    final days = <int>[
      for (var d = 1; d <= 7; d++)
        if (d <= 5 || _slots.any((ClassSlot s) => s.weekday == d)) d
    ];
    return Scaffold(
      appBar: AppBar(title: Text('시간표')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(weekday: today <= 5 ? today : 1),
        icon: Icon(Icons.add),
        label: Text('수업 추가'),
      ),
      body: _loading
          ? Center(child: CircularProgressIndicator())
          : ListView(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 96),
              children: [
                Padding(
                  padding: EdgeInsets.only(bottom: 10),
                  child: Text(
                    '수업을 적어 두면 홈에 오늘 수업이 보이고, 수업 시간에 연 새 필기는 그 과목의 폴더에 알아서 들어갑니다.',
                    style: TextStyle(fontSize: 13, color: kMuted, height: 1.5),
                  ),
                ),
                for (final d in days) _buildDay(d, d == today),
              ],
            ),
    );
  }

  Widget _buildDay(int weekday, bool isToday) {
    final list = <ClassSlot>[
      for (final s in _slots)
        if (s.weekday == weekday) s
    ]..sort((ClassSlot a, ClassSlot b) => a.startMinutes.compareTo(b.startMinutes));
    return Card(
      elevation: 0,
      color: kCard,
      margin: EdgeInsets.symmetric(vertical: 5),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          InkWell(
            onTap: () => _edit(weekday: weekday),
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 10, 8, 10),
              child: Row(
                children: [
                  Text(
                    '${kWeekdayNames[weekday - 1]}요일',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: isToday ? kPrimaryFg : kText),
                  ),
                  if (isToday)
                    Padding(
                      padding: EdgeInsets.only(left: 8),
                      child: Text('오늘', style: TextStyle(fontSize: 12, color: kPrimaryFg, fontWeight: FontWeight.w700)),
                    ),
                  Spacer(),
                  if (list.isEmpty) Text('수업 없음', style: TextStyle(fontSize: 13, color: kMuted)),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8),
                    child: Icon(Icons.add, size: 20, color: kMuted, semanticLabel: '이 요일에 수업 추가'),
                  ),
                ],
              ),
            ),
          ),
          for (final s in list) _buildSlot(s),
        ],
      ),
    );
  }

  Widget _buildSlot(ClassSlot s) {
    final subject = _subjectOf(s.subjectId);
    return InkWell(
      onTap: () => _edit(slot: s),
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 10),
        child: Row(
          children: [
            Container(
              width: 4,
              height: 34,
              decoration: BoxDecoration(
                color: subject == null ? kNoSubject : Color(subject.color),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            SizedBox(width: 12),
            SizedBox(
              width: 96,
              child: Text(
                '${fmtMinutes(s.startMinutes)}–${fmtMinutes(s.endMinutes)}',
                style: TextStyle(fontSize: 13, color: kTextSoft, fontWeight: FontWeight.w600),
              ),
            ),
            Expanded(
              child: Text(
                subject?.name ?? '(지워진 과목)',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
              ),
            ),
            if (s.room.isNotEmpty) Text(s.room, style: TextStyle(fontSize: 13, color: kMuted)),
          ],
        ),
      ),
    );
  }
}
