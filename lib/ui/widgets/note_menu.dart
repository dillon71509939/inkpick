// 노트의 메뉴(즐겨찾기, 폴더로 이동, 공유, PDF, 상세정보, 삭제). 홈과 노트 목록에서 같이 쓴다.
import 'package:flutter/material.dart';

import '../../db/app_database.dart';
import '../../models/models.dart';
import '../../services/note_export.dart';
import '../../util/dates.dart';
import '../../util/note_sort.dart';
import '../theme.dart';
import 'folder_dialogs.dart';

/// 메뉴를 띄우고 고른 동작을 처리한다. 목록을 다시 읽어야 하면(즐겨찾기 변경, 삭제) true를 돌려준다.
Future<bool> showNoteMenu(
  BuildContext context,
  Note note, {
  Subject? subject,
  int eventCount = 0,
  List<Subject>? folders, // 주면 "폴더로 이동"이 보인다
}) async {
  final id = note.id;
  if (id == null) return false;
  final action = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    backgroundColor: kCard,
    builder: (BuildContext ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                note.title.isEmpty ? '(제목 없음)' : note.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
            ),
          ),
          ListTile(
            leading: Icon(note.favorite ? Icons.star : Icons.star_border, color: kStar),
            title: Text(note.favorite ? '즐겨찾기 해제' : '즐겨찾기에 추가'),
            onTap: () => Navigator.of(ctx).pop('favorite'),
          ),
          if (folders != null)
            ListTile(
              leading: Icon(Icons.drive_file_move_outlined),
              title: Text('폴더로 이동'),
              subtitle: Text(subject == null ? '지금: 미분류' : '지금: ${subject.name}'),
              onTap: () => Navigator.of(ctx).pop('move'),
            ),
          ListTile(
            leading: Icon(Icons.ios_share),
            title: Text('텍스트로 공유'),
            onTap: () => Navigator.of(ctx).pop('share'),
          ),
          ListTile(
            leading: Icon(Icons.picture_as_pdf_outlined),
            title: Text('PDF로 내보내기'),
            onTap: () => Navigator.of(ctx).pop('pdf'),
          ),
          ListTile(
            leading: Icon(Icons.info_outline),
            title: Text('상세정보'),
            onTap: () => Navigator.of(ctx).pop('details'),
          ),
          ListTile(
            leading: Icon(Icons.delete_outline, color: kRed),
            title: Text('삭제', style: TextStyle(color: kRed)),
            onTap: () => Navigator.of(ctx).pop('delete'),
          ),
        ],
      ),
    ),
  );
  if (action == null || !context.mounted) return false;
  final db = AppDatabase.instance;
  if (action == 'favorite') {
    final next = !note.favorite;
    await db.setFavorite(id, next);
    note.favorite = next;
    return true;
  }
  if (action == 'move') {
    final picked = await pickFolder(context, folders: folders ?? <Subject>[], selectedId: subject?.id);
    if (picked == null) return false;
    await db.moveNotes(<int>[id], picked.id);
    note.subjectId = picked.id;
    return true;
  }
  if (action == 'share') {
    await shareNoteText(context, note, subject: subject);
    return false;
  }
  if (action == 'pdf') {
    await exportNotePdf(context, note, subject: subject);
    return false;
  }
  if (action == 'details') {
    await showNoteDetails(context, note, subject: subject, eventCount: eventCount);
    return false;
  }
  if (action == 'delete') {
    return confirmDeleteNote(context, note);
  }
  return false;
}

/// 노트의 글을 다른 앱으로 보낸다(공유 창이 뜬다).
Future<void> shareNoteText(BuildContext context, Note note, {Subject? subject}) async {
  final messenger = ScaffoldMessenger.of(context);
  if (note.text.trim().isEmpty && note.doc.trim().isEmpty) {
    messenger.showSnackBar(SnackBar(content: Text('공유할 글이 없습니다. 손글씨는 먼저 텍스트로 변환되어야 합니다.')));
    return;
  }
  try {
    await NoteExport.shareAsText(note, subject: subject);
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('공유하지 못했습니다: $e')));
  }
}

/// 노트를 PDF로 만들어 공유 창을 띄운다(저장하거나 다른 앱으로 보낼 수 있다).
Future<void> exportNotePdf(BuildContext context, Note note, {Subject? subject}) async {
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context, rootNavigator: true);
  if (note.isBlank) {
    messenger.showSnackBar(SnackBar(content: Text('내보낼 내용이 없습니다.')));
    return;
  }
  // 쪽을 그리는 동안 기다리라는 창을 띄운다
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (BuildContext ctx) => PopScope<Object?>(
      canPop: false,
      child: AlertDialog(
        content: Row(
          children: [
            SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5)),
            SizedBox(width: 16),
            Expanded(child: Text('PDF를 만드는 중입니다…')),
          ],
        ),
      ),
    ),
  );
  Object? error;
  try {
    await Future<void>.delayed(const Duration(milliseconds: 80)); // 창이 먼저 보이게 한 박자 쉰다
    final file = await NoteExport.writePdf(note, subject: subject);
    navigator.pop(); // 기다림 창 닫기
    await NoteExport.shareFile(file, title: note.title);
    return;
  } catch (e) {
    error = e;
  }
  navigator.pop();
  messenger.showSnackBar(SnackBar(content: Text('PDF를 만들지 못했습니다: $error')));
}

/// 삭제할지 묻고, 그렇다고 하면 휴지통에 넣는다(30일 동안 되살릴 수 있다). 넣었으면 true.
Future<bool> confirmDeleteNote(BuildContext context, Note note) async {
  final id = note.id;
  if (id == null) return false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (BuildContext ctx) => AlertDialog(
      title: Text('노트 삭제'),
      content: Text('노트를 휴지통으로 옮깁니다. 30일 안에는 노트 탭의 휴지통에서 되살릴 수 있습니다.\n이 노트에서 등록한 일정은 플래너에 그대로 남습니다.'),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text('취소')),
        FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text('삭제')),
      ],
    ),
  );
  if (ok != true) return false;
  await AppDatabase.instance.trashNotes(<int>[id]);
  return true;
}

String _howWritten(Note note) {
  final typed = note.lines.values.where((NoteLine l) => l.typed).length;
  if (note.strokes.isEmpty) return '키보드';
  if (typed == 0) return '손글씨 (획 ${note.strokes.length}개)';
  return '손글씨 (획 ${note.strokes.length}개) + 키보드 $typed줄';
}

/// 상세정보: 처음 만든 때, 마지막으로 고친 때, 글자 수 등
Future<void> showNoteDetails(BuildContext context, Note note, {Subject? subject, int eventCount = 0}) {
  final (noSpaces, withSpaces) = countChars(note.text);
  final rows = <(String, String)>[
    ('처음 작성', '${fmtFull(note.createdAt)} ${fmtTime(note.createdAt)}'),
    ('마지막 수정', '${fmtFull(note.updatedAt)} ${fmtTime(note.updatedAt)}'),
    ('글자 수', '$noSpaces자 (공백 포함 $withSpaces자)'),
    ('줄 수', '${note.lines.length}줄'),
    ('쓴 방식', _howWritten(note)),
    ('폴더', subject?.name ?? '미분류'),
    ('등록한 일정', '$eventCount개'),
    ('즐겨찾기', note.favorite ? '예' : '아니오'),
  ];
  return showDialog<void>(
    context: context,
    builder: (BuildContext ctx) => AlertDialog(
      title: Text(note.title.isEmpty ? '(제목 없음)' : note.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (label, value) in rows)
              Padding(
                padding: EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(width: 92, child: Text(label, style: TextStyle(color: kMuted, fontSize: 13))),
                    Expanded(child: Text(value, style: TextStyle(fontSize: 14))),
                  ],
                ),
              ),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text('닫기'))],
    ),
  );
}
