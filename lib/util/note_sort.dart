// 노트 목록 정렬. 순수 Dart(테스트하기 쉽게 따로 둔다).
import '../models/models.dart';

enum NoteSort { updatedDesc, updatedAsc, createdDesc, createdAsc, nameAsc, nameDesc }

extension NoteSortLabel on NoteSort {
  String get label {
    switch (this) {
      case NoteSort.updatedDesc:
        return '수정한 날짜 (최근 먼저)';
      case NoteSort.updatedAsc:
        return '수정한 날짜 (오래된 것 먼저)';
      case NoteSort.createdDesc:
        return '만든 날짜 (최근 먼저)';
      case NoteSort.createdAsc:
        return '만든 날짜 (오래된 것 먼저)';
      case NoteSort.nameAsc:
        return '이름 (가나다)';
      case NoteSort.nameDesc:
        return '이름 (가나다 역순)';
    }
  }
}

/// 저장해 둔 이름으로 정렬 방식을 찾는다. 모르는 값이면 기본(수정한 날짜, 최근 먼저).
NoteSort noteSortFromName(String? name) {
  for (final s in NoteSort.values) {
    if (s.name == name) return s;
  }
  return NoteSort.updatedDesc;
}

/// 정렬한 새 목록을 돌려준다(원래 목록은 바꾸지 않는다).
/// 이름순에서 제목이 없는 노트는 맨 뒤로 보내고, 같은 값끼리는 최근에 고친 것을 앞에 둔다.
List<Note> sortNotes(List<Note> notes, NoteSort sort) {
  final out = List<Note>.of(notes);
  int byUpdated(Note a, Note b) => b.updatedAt.compareTo(a.updatedAt);
  int byName(Note a, Note b) {
    final x = a.title.trim();
    final y = b.title.trim();
    if (x.isEmpty != y.isEmpty) return x.isEmpty ? 1 : -1;
    return x.compareTo(y);
  }

  out.sort((Note a, Note b) {
    int c;
    switch (sort) {
      case NoteSort.updatedDesc:
        c = b.updatedAt.compareTo(a.updatedAt);
      case NoteSort.updatedAsc:
        c = a.updatedAt.compareTo(b.updatedAt);
      case NoteSort.createdDesc:
        c = b.createdAt.compareTo(a.createdAt);
      case NoteSort.createdAsc:
        c = a.createdAt.compareTo(b.createdAt);
      case NoteSort.nameAsc:
        c = byName(a, b);
      case NoteSort.nameDesc:
        // 역순이어도 제목 없는 노트는 맨 뒤에 둔다
        final x = a.title.trim();
        final y = b.title.trim();
        c = (x.isEmpty != y.isEmpty) ? (x.isEmpty ? 1 : -1) : y.compareTo(x);
    }
    return c != 0 ? c : byUpdated(a, b);
  });
  return out;
}

/// 글자 수: (공백을 뺀 글자 수, 공백을 포함한 글자 수). 줄바꿈은 세지 않는다.
(int, int) countChars(String text) {
  final withSpaces = text.replaceAll('\n', '').runes.length;
  final noSpaces = text.replaceAll(RegExp(r'\s'), '').runes.length;
  return (noSpaces, withSpaces);
}
