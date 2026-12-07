// 과목 고르기 바텀시트. 여러 화면에서 같이 쓴다.
import 'package:flutter/material.dart';

import '../../models/models.dart';

class SubjectChoice {
  final Subject? subject; // null이면 '과목 없음'
  final bool learnAlias; // 사전에 없던 낱말을 이 과목의 약어로 기억할지
  const SubjectChoice(this.subject, {this.learnAlias = false});
}

/// 반환값이 null이면 사용자가 아무것도 고르지 않고 닫은 것.
Future<SubjectChoice?> pickSubject(
  BuildContext context, {
  required List<Subject> subjects,
  String? hint,
  int? selectedId,
  bool learnDefault = true,
}) {
  return showModalBottomSheet<SubjectChoice>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (BuildContext sheetContext) {
      var learn = learnDefault && hint != null && hint.length >= 2;
      return StatefulBuilder(
        builder: (BuildContext ctx, StateSetter setSheetState) {
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
              child: ListView(
                shrinkWrap: true,
                children: [
                  ListTile(
                    title: Text(
                      hint == null ? '과목 선택' : '"$hint" 은(는) 어느 과목인가요?',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  if (hint != null && hint.length >= 2)
                    CheckboxListTile(
                      dense: true,
                      value: learn,
                      onChanged: (bool? v) => setSheetState(() => learn = v ?? false),
                      title: Text('다음부터 "$hint"도 이 과목으로 인식'),
                      controlAffinity: ListTileControlAffinity.leading,
                    ),
                  for (final s in subjects)
                    ListTile(
                      leading: CircleAvatar(backgroundColor: Color(s.color), radius: 9),
                      title: Text(s.name),
                      subtitle: s.aliases.isEmpty ? null : Text(s.aliases.join(', ')),
                      trailing: s.id == selectedId ? Icon(Icons.check) : null,
                      onTap: () => Navigator.of(sheetContext).pop(SubjectChoice(s, learnAlias: learn)),
                    ),
                  ListTile(
                    leading: Icon(Icons.remove_circle_outline),
                    title: Text('과목 없음'),
                    onTap: () => Navigator.of(sheetContext).pop(SubjectChoice(null)),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );
}
