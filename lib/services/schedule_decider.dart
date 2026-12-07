// 규칙 파서의 해석과 LLM이 찾은 일정 가운데 무엇을 쓸지 정한다. 순수 Dart(테스트하기 쉽게 따로 둔다).
import '../models/models.dart';
import '../parser/schedule_parser.dart';
import 'llm_service.dart';

/// 과목 이름(또는 줄임말)으로 사전에서 과목을 찾는다. LLM이 돌려준 이름을 맞출 때 쓴다.
Subject? matchSubject(List<Subject> subjects, String? name) {
  final n = (name ?? '').replaceAll(' ', '');
  if (n.isEmpty) return null;
  for (final s in subjects) {
    if (s.name.replaceAll(' ', '') == n) return s;
  }
  for (final s in subjects) {
    for (final a in s.aliases) {
      if (a.replaceAll(' ', '') == n) return s;
    }
  }
  return null;
}

/// 판단 규칙
///  - 규칙 파서가 일정으로 읽었으면 그것을 쓴다(날짜 계산이 정해진 규칙대로라 믿을 수 있다 → 바로 등록).
///  - 규칙 파서는 못 읽었지만 LLM이 검증을 통과한 일정을 줬으면 그것을 쓴다(fromLlm=true → 물어보고 등록).
///  - 둘 다 아니면 규칙 파서의 결과를 그대로 돌려준다(일정 아님).
ParseResult decideSchedule({
  required ParseResult rule,
  required LlmSchedule? llm,
  required String text,
  required List<Subject> subjects,
}) {
  if (rule.isSuggestible || llm == null) return rule;
  return ParseResult(
    raw: text,
    today: rule.today,
    date: llm.date,
    hasTime: llm.hasTime,
    type: llm.type,
    subject: matchSubject(subjects, llm.subjectName) ?? rule.subject,
    subjectHint: rule.subjectHint,
    fromLlm: true,
  );
}
