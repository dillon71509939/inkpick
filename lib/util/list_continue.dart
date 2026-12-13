// 목록을 이어 쓰기: "1. 사과"를 쓰고 줄을 바꾸면 다음 줄이 "2. "로 시작한다.
// 화면과 상관없는 순수한 글 처리라 여기 두고 테스트한다.

/// 한 줄을 보고 "다음 줄을 무엇으로 시작할지"를 알려 준다.
///
/// - `1. 사과`   → lead `2. `   (숫자는 하나 올린다. `1)`도 같다)
/// - `- 사과`    → lead `- `
/// - `[x] 사과`  → lead `[ ] `  (새 할 일은 안 끝낸 상태로)
/// - 목록이 아닌 줄 → null
///
/// [empty]가 true면 기호만 있고 내용이 없는 줄이다("2. "에서 또 줄을 바꿈). 목록을 끝내려는 것으로 본다.
({String lead, bool empty})? nextListLead(String line) {
  final numbered = RegExp(r'^(\s*)(\d{1,3})([.)])\s+(.*)$').firstMatch(line);
  if (numbered != null) {
    final next = int.parse(numbered.group(2)!) + 1;
    return (lead: '${numbered.group(1)}$next${numbered.group(3)} ', empty: numbered.group(4)!.trim().isEmpty);
  }
  final todo = RegExp(r'^(\s*)((?:[-*]\s+)?)\[[ xX]\]\s+(.*)$').firstMatch(line);
  if (todo != null) {
    return (lead: '${todo.group(1)}${todo.group(2)}[ ] ', empty: todo.group(3)!.trim().isEmpty);
  }
  final bullet = RegExp(r'^(\s*)([-*•])\s+(.*)$').firstMatch(line);
  if (bullet != null) {
    return (lead: '${bullet.group(1)}${bullet.group(2)} ', empty: bullet.group(3)!.trim().isEmpty);
  }
  return null;
}

/// 입력 칸의 글이 [before]에서 [after]로 바뀌었고 커서가 [cursor]에 있을 때, 방금 줄바꿈 하나가 들어간 것이면
/// 목록을 이어 쓴 결과(글과 새 커서 자리)를 돌려준다. 손댈 것이 없으면 null.
({String text, int cursor})? continueList(String before, String after, int cursor) {
  if (after.length != before.length + 1 || cursor < 1 || cursor > after.length) return null;
  if (after[cursor - 1] != '\n') return null;
  // 줄바꿈 하나만 끼어든 것인지 확인한다(붙여넣기나 고쳐 쓰기는 건드리지 않는다)
  if (after.substring(0, cursor - 1) + after.substring(cursor) != before) return null;
  final lineStart = after.lastIndexOf('\n', cursor - 2) + 1;
  final line = after.substring(lineStart, cursor - 1);
  final next = nextListLead(line);
  if (next == null) return null;
  if (next.empty) {
    // 내용 없이 또 줄을 바꿨다: 기호를 지우고 목록을 끝낸다(줄바꿈도 넣지 않는다)
    return (text: after.substring(0, lineStart) + after.substring(cursor), cursor: lineStart);
  }
  return (text: after.substring(0, cursor) + next.lead + after.substring(cursor), cursor: cursor + next.lead.length);
}
