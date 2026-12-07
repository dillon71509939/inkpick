// 폴더(과목) 만들기·고치기·지우기 창과, 노트를 옮길 폴더를 고르는 창. 노트 목록과 노트 메뉴에서 같이 쓴다.
// 이 앱에서 폴더는 곧 과목이다. 폴더 이름과 줄임말이 일정 인식(어느 과목의 일정인가)과 자동 분류에 그대로 쓰인다.
import 'package:flutter/material.dart';

import '../../db/app_database.dart';
import '../../models/models.dart';
import '../../services/schedule_service.dart';
import '../theme.dart';

/// 폴더를 새로 만들거나([folder]가 null) 고친다. 바뀐 것이 있으면 그 폴더의 id를, 지웠으면 -1을, 취소하면 null을 돌려준다.
Future<int?> showFolderEditor(
  BuildContext context, {
  Subject? folder,
  required List<Subject> all,
  int noteCount = 0,
}) async {
  final name = TextEditingController(text: folder?.name ?? '');
  final aliases = TextEditingController(text: folder?.aliases.join(', ') ?? '');
  var color = folder?.color ?? kSubjectPalette[all.length % kSubjectPalette.length];
  String? error;

  final action = await showDialog<String>(
    context: context,
    builder: (BuildContext ctx) => StatefulBuilder(
      builder: (BuildContext ctx, StateSetter setDialogState) => AlertDialog(
        title: Text(folder == null ? '새 폴더' : '폴더 고치기'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: name,
                autofocus: folder == null,
                decoration: InputDecoration(labelText: '폴더 이름 (과목명)', errorText: error),
              ),
              TextField(
                controller: aliases,
                decoration: InputDecoration(
                  labelText: '줄임말 (쉼표로 구분, 선택)',
                  hintText: '예) 데구, 자료구조',
                  helperText: '노트에 이 낱말이 나오면 이 폴더로 분류합니다.',
                ),
              ),
              SizedBox(height: 16),
              Text('색', style: TextStyle(fontSize: 12, color: kMuted)),
              SizedBox(height: 8),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final c in kSubjectPalette)
                    InkWell(
                      customBorder: CircleBorder(),
                      onTap: () => setDialogState(() => color = c),
                      child: Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: Color(c),
                          shape: BoxShape.circle,
                          border: Border.all(color: c == color ? kText : Colors.transparent, width: 2.5),
                        ),
                        child: c == color ? Icon(Icons.check, color: Colors.white, size: 18) : null,
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          if (folder != null)
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('delete'),
              child: Text('폴더 삭제', style: TextStyle(color: kRed)),
            ),
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text('취소')),
          FilledButton(
            onPressed: () {
              final n = name.text.trim();
              if (n.isEmpty) {
                setDialogState(() => error = '이름을 입력해 주세요.');
                return;
              }
              if (all.any((Subject s) => s.name == n && s.id != folder?.id)) {
                setDialogState(() => error = '같은 이름의 폴더가 이미 있습니다.');
                return;
              }
              Navigator.of(ctx).pop('save');
            },
            child: Text(folder == null ? '만들기' : '저장'),
          ),
        ],
      ),
    ),
  );
  if (action == null || !context.mounted) return null;
  final db = AppDatabase.instance;

  if (action == 'delete' && folder != null) {
    final id = folder.id;
    if (id == null) return null;
    final ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: Text('"${folder.name}" 폴더 삭제'),
        content: Text(
          noteCount > 0
              ? '폴더만 지웁니다. 안에 있던 노트 $noteCount개는 지워지지 않고 "미분류"로 옮겨집니다.'
              : '폴더를 지웁니다.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text('취소')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text('삭제')),
        ],
      ),
    );
    if (ok != true) return null;
    await db.deleteSubject(id);
    ScheduleService().invalidate();
    return -1;
  }

  final subjectName = name.text.trim();
  final list = <String>[];
  for (final a in aliases.text.split(RegExp(r'[,\s]+'))) {
    final t = a.trim();
    if (t.isNotEmpty && t != subjectName && !list.contains(t)) list.add(t);
  }
  final saved = Subject(id: folder?.id, name: subjectName, aliases: list, color: color);
  final id = await db.upsertSubject(saved);
  ScheduleService().invalidate(); // 일정 파서가 바뀐 이름·줄임말을 알게 한다
  return id;
}

/// 노트를 옮길 폴더를 고른다. 고르지 않고 닫으면 null. 고르면 (폴더 id)를 담아 돌려주며, 미분류는 id가 null이다.
Future<({int? id})?> pickFolder(
  BuildContext context, {
  required List<Subject> folders,
  int? selectedId,
  String title = '어느 폴더로 옮길까요?',
}) async {
  final picked = await showModalBottomSheet<Object>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    backgroundColor: kCard,
    builder: (BuildContext ctx) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(title, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            ),
            for (final s in folders)
              ListTile(
                leading: Icon(Icons.folder, color: Color(s.color)),
                title: Text(s.name),
                trailing: s.id == selectedId ? Icon(Icons.check, color: kPrimaryFg) : null,
                onTap: () => Navigator.of(ctx).pop(s.id ?? 'none'),
              ),
            ListTile(
              leading: Icon(Icons.folder_off_outlined, color: kMuted),
              title: Text('미분류'),
              trailing: selectedId == null ? Icon(Icons.check, color: kPrimaryFg) : null,
              onTap: () => Navigator.of(ctx).pop('none'),
            ),
            Divider(height: 1),
            ListTile(
              leading: Icon(Icons.create_new_folder_outlined, color: kPrimaryFg),
              title: Text('새 폴더 만들어서 옮기기'),
              onTap: () => Navigator.of(ctx).pop('new'),
            ),
          ],
        ),
      ),
    ),
  );
  if (picked == null) return null;
  if (picked is int) return (id: picked);
  if (picked == 'none') return (id: null);
  if (picked == 'new' && context.mounted) {
    final id = await showFolderEditor(context, all: folders);
    if (id == null || id < 0) return null;
    return (id: id);
  }
  return null;
}
