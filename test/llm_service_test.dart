// LLM 서비스의 순수 로직 테스트(네트워크 없이). 실행: flutter test
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpick/models/models.dart';
import 'package:inkpick/parser/schedule_parser.dart';
import 'package:inkpick/services/llm_service.dart';
import 'package:inkpick/services/schedule_decider.dart';

void main() {
  final now = DateTime(2026, 11, 26, 10); // 목요일
  final semesterStart = DateTime(2026, 8, 24);
  final subjects = <Subject>[
    Subject(id: 1, name: '데이터구조', aliases: <String>['데구', '자료구조']),
    Subject(id: 2, name: '자바프로그래밍', aliases: <String>['자바']),
  ];

  group('날짜 기준표', () {
    test('오늘·주차·3주치 달력이 들어간다', () {
      final b = LlmService.buildDateBlock(now, semesterStart: semesterStart);
      expect(b, contains('오늘: 2026-11-26 (목), 14주차'));
      expect(b, contains('1주차 월요일: 2026-08-24'));
      expect(b, contains('이번 주: 11/23(월) 11/24(화) 11/25(수) 11/26(목) 11/27(금) 11/28(토) 11/29(일)'));
      expect(b, contains('다음 주: 11/30(월) 12/1(화)'));
      expect(b, contains('다다음 주: 12/7(월)'));
    });
    test('학기 시작일을 모르면 주차를 적지 않는다', () {
      final b = LlmService.buildDateBlock(now);
      expect(b, contains('오늘: 2026-11-26 (목)'));
      expect(b, isNot(contains('주차')));
    });
  });

  group('줄 분석 프롬프트', () {
    test('날짜·과목·앞줄·후보가 순서대로 들어간다', () {
      final p = LlmService.buildLinePrompt(
        lines: const <LlmLine>[
          LlmLine(3, <String>['당주 수 데구 과재', '담주 수 데구 과제']),
          LlmLine(4, <String>['내일  휴깅']),
        ],
        now: now,
        semesterStart: semesterStart,
        contextLines: const <String>['데이터구조 3장 스택'],
        subjects: subjects,
      );
      expect(p, contains('- 데이터구조 (데구, 자료구조)'));
      expect(p, contains('데이터구조 3장 스택'));
      expect(p, contains('줄 3'));
      expect(p, contains('  1. 당주 수 데구 과재'));
      expect(p, contains('  2. 담주 수 데구 과제'));
      expect(p, contains('  1. 내일 휴깅')); // 공백 여러 칸은 하나로
      expect(p.indexOf('[날짜 기준]') < p.indexOf('[과목 목록]'), isTrue);
      expect(p.indexOf('[과목 목록]') < p.indexOf('[앞줄]'), isTrue);
      expect(p.indexOf('[앞줄]') < p.indexOf('[분석할 줄]'), isTrue);
    });
    test('후보는 4개까지만 보낸다', () {
      final p = LlmService.buildLinePrompt(
        lines: const <LlmLine>[
          LlmLine(0, <String>['가', '나', '다', '라', '마'])
        ],
        now: now,
      );
      expect(p, contains('  4. 라'));
      expect(p, isNot(contains('  5. 마')));
      expect(p, isNot(contains('[과목 목록]')));
      expect(p, isNot(contains('[앞줄]')));
    });
  });

  group('일정 검사', () {
    LlmSchedule? s(Map<String, Object?> m) => LlmService.parseSchedule(m, now);
    test('정상', () {
      final r = s({'date': '2026-12-02', 'time': '15:00', 'type': 'quiz', 'subject': '자바프로그래밍'})!;
      expect(r.date, DateTime(2026, 12, 2, 15));
      expect(r.hasTime, isTrue);
      expect(r.type, EventType.quiz);
      expect(r.subjectName, '자바프로그래밍');
    });
    test('시각이 없거나 틀리면 날짜만', () {
      expect(s({'date': '2026-12-02', 'time': null, 'type': 'submit'})!.hasTime, isFalse);
      final r = s({'date': '2026-12-02', 'time': '25:00', 'type': 'submit'})!;
      expect(r.hasTime, isFalse);
      expect(r.date, DateTime(2026, 12, 2));
    });
    test('오늘은 되고 어제는 안 된다', () {
      expect(s({'date': '2026-11-26', 'type': 'exam'}), isNotNull);
      expect(s({'date': '2026-11-25', 'type': 'exam'}), isNull);
    });
    test('1년 넘게 먼 날짜, 없는 날짜, 형식이 다른 날짜는 버린다', () {
      expect(s({'date': '2028-01-01', 'type': 'exam'}), isNull);
      expect(s({'date': '2026-02-30', 'type': 'exam'}), isNull);
      expect(s({'date': '12/2', 'type': 'exam'}), isNull);
      expect(s({'type': 'exam'}), isNull);
    });
    test('종류가 목록에 없으면 버린다', () {
      expect(s({'date': '2026-12-02', 'type': 'meeting'}), isNull);
      expect(s({'date': '2026-12-02', 'type': 'review'}), isNull);
      expect(s({'date': '2026-12-02'}), isNull);
      expect(s({'date': '2026-12-02', 'type': 'other'})!.type, EventType.other);
    });
    test('과목이 "null" 문자열이거나 비어 있으면 없는 것으로', () {
      expect(s({'date': '2026-12-02', 'type': 'exam', 'subject': 'null'})!.subjectName, isNull);
      expect(s({'date': '2026-12-02', 'type': 'exam', 'subject': ' '})!.subjectName, isNull);
    });
    test('객체가 아니면 null', () {
      expect(LlmService.parseSchedule(null, now), isNull);
      expect(LlmService.parseSchedule('2026-12-02', now), isNull);
    });
  });

  group('줄 분석 응답 해석', () {
    final byRow = <int, List<String>>{
      3: <String>['당주 수 데구 과재'],
      4: <String>['스택은 후입선츨'],
      5: <String>['발표 준비'],
      6: <String>['금욜 교수님 면담'],
    };
    test('교정과 일정을 함께 읽는다', () {
      final m = LlmService.parseLineResponse(
        jsonEncode({
          'lines': [
            {
              'row': 3,
              'text': '담주 수 데구 과제',
              'schedule': {'date': '2026-12-02', 'time': null, 'type': 'submit', 'subject': '데이터구조'}
            },
            {'row': 4, 'text': '스택은 후입선출', 'schedule': null},
            {'row': 9, 'text': '요청하지 않은 줄'},
            {'row': 5, 'text': '완전히 다른 아주 아주 긴 문장을 지어냈습니다 정말로요', 'schedule': null},
          ]
        }),
        byRow,
        now,
      );
      expect(m.keys.toList()..sort(), <int>[3, 4]);
      expect(m[3]!.text, '담주 수 데구 과제');
      expect(m[3]!.schedule!.date, DateTime(2026, 12, 2));
      expect(m[3]!.schedule!.type, EventType.submit);
      expect(m[3]!.schedule!.subjectName, '데이터구조');
      expect(m[4]!.text, '스택은 후입선출');
      expect(m[4]!.schedule, isNull);
    });
    test('교정은 못 믿어도 일정이 유효하면 일정은 쓴다', () {
      final m = LlmService.parseLineResponse(
        '{"lines":[{"row":6,"text":"이번 주 금요일 오후 세 시에 교수님과 면담이 있습니다","schedule":{"date":"2026-11-27","time":"15:00","type":"other","subject":null}}]}',
        byRow,
        now,
      );
      expect(m[6]!.text, isNull);
      expect(m[6]!.schedule!.date, DateTime(2026, 11, 27, 15));
      expect(m[6]!.schedule!.hasTime, isTrue);
    });
    test('코드 블록으로 감싼 JSON, 문자열 줄 번호, 같은 줄 두 번', () {
      final m = LlmService.parseLineResponse(
        '```json\n{"lines":[{"row":"5","text":" 발표  준비 "},{"row":5,"text":"발표 준바"}]}\n```',
        byRow,
        now,
      );
      expect(m.length, 1);
      expect(m[5]!.text, '발표 준비');
    });
    test('JSON이 아니면 빈 결과', () {
      expect(LlmService.parseLineResponse('죄송합니다', byRow, now), isEmpty);
      expect(LlmService.parseLineResponse('{"lines": 3}', byRow, now), isEmpty);
      expect(LlmService.parseLineResponse('{깨진', byRow, now), isEmpty);
    });
    test('API 응답에서 모델 글만 꺼낸다', () {
      final body = jsonEncode({
        'candidates': [
          {
            'content': {
              'role': 'model',
              'parts': [
                {'text': '{"lines":['},
                {'text': '{"row":5,"text":"발표 준비"}]}'},
              ]
            }
          }
        ]
      });
      final text = LlmService.extractModelText(body);
      expect(text, '{"lines":[{"row":5,"text":"발표 준비"}]}');
      expect(LlmService.parseLineResponse(text!, byRow, now)[5]!.text, '발표 준비');
      expect(LlmService.extractModelText('{"candidates":[]}'), isNull);
      expect(LlmService.extractModelText('{"error":{"message":"x"}}'), isNull);
      expect(LlmService.extractModelText('not json'), isNull);
    });
  });

  group('교정 결과 검사', () {
    const cands = <String>['당주 수 데구 과재', '담주 수 데구 과제'];
    test('길이가 비슷하면 받아들인다', () {
      expect(LlmService.isPlausible('담주 수 데구 과제', cands), isTrue);
      expect(LlmService.isPlausible('담주 수요일 데구 과제', cands), isTrue);
    });
    test('내용을 덧붙였거나 잘라먹었으면 버린다', () {
      expect(LlmService.isPlausible('다음 주 수요일까지 데이터구조 과제를 제출해야 합니다', cands), isFalse);
      expect(LlmService.isPlausible('과제', cands), isFalse);
      expect(LlmService.isPlausible('', cands), isFalse);
      expect(LlmService.isPlausible('담주 수 데구 과제', const <String>[]), isFalse);
    });
    test('길이는 비슷해도 글자가 절반 넘게 다르면 버린다(없는 과목 이름을 끼워 넣은 경우)', () {
      expect(LlmService.isPlausible('앱프모든 인적해서', const <String>['펜으든 인식해서']), isTrue); // 8자 중 3자 다름
      expect(LlmService.isPlausible('자바다 근데주위이거', const <String>['잘되나 보다 근데']), isFalse);
      expect(LlmService.isPlausible('자바 퀴즈 내일', const <String>['잘되나 보다']), isFalse);
      expect(LlmService.editDistance('과재', '과제'), 1);
      expect(LlmService.editDistance('', '과제'), 2);
      expect(LlmService.editDistance('담주수데구과제', '당주수데구과재'), 2);
    });
  });

  group('API 키 형식', () {
    test('영문·숫자로 된 긴 낱말만 키로 본다', () {
      expect(LlmService.looksLikeKey('AIzaSyA-abcdefghijklmnopqrstuvwxyz01234'), isTrue);
      expect(LlmService.looksLikeKey('  AIzaSyA-abcdefghijklmnopqrstuvwxyz01234\n'), isTrue);
      expect(LlmService.looksLikeKey(''), isFalse);
      expect(LlmService.looksLikeKey('abc'), isFalse);
      expect(LlmService.looksLikeKey('줄\t인식(ML Kit)\t교정 후\n3\t오펜모은 인적해서'), isFalse);
      expect(LlmService.looksLikeKey('AIzaSyA abcdefghijklmnopqrstuvwxyz01234'), isFalse);
    });
  });

  group('문서 정리 응답', () {
    const original = '데이터구조 3장 스택\n스택은 후입선출\n담주 수 데구 과제';
    test('정상', () {
      final d = LlmService.parseDocResponse(
        jsonEncode({'title': '데이터구조 3장', 'body': '# 데이터구조 3장\n\n- 스택은 후입선출\n\n## 일정\n- 담주 수 데구 과제'}),
        original,
      )!;
      expect(d.title, '데이터구조 3장');
      expect(d.body, contains('## 일정'));
    });
    test('제목이 없으면 본문 첫 줄에서 가져온다', () {
      final d = LlmService.parseDocResponse(jsonEncode({'body': '# 스택 정리\n- 후입선출'}), original)!;
      expect(d.title, '스택 정리');
    });
    test('한 줄 요약을 읽는다(없으면 빈 문자열, 길면 자른다)', () {
      final d = LlmService.parseDocResponse(
        jsonEncode({'title': '스택', 'summary': ' 스택의 개념과\n과제 일정 ', 'body': '# 스택\n- 후입선출'}),
        original,
      )!;
      expect(d.summary, '스택의 개념과 과제 일정');
      final none = LlmService.parseDocResponse(jsonEncode({'body': '# 스택\n- 후입선출'}), original)!;
      expect(none.summary, '');
      final long = LlmService.parseDocResponse(
        jsonEncode({'summary': '가' * 100, 'body': '# 스택\n- 후입선출'}),
        original,
      )!;
      expect(long.summary.length, 61);
    });
    test('본문이 없거나 원문보다 지나치게 길면 버린다', () {
      expect(LlmService.parseDocResponse('{"title":"x"}', original), isNull);
      expect(LlmService.parseDocResponse(jsonEncode({'body': '  '}), original), isNull);
      expect(LlmService.parseDocResponse(jsonEncode({'body': '가' * 400}), original), isNull);
      expect(LlmService.parseDocResponse('정리했습니다', original), isNull);
    });
    test('프롬프트에 원문과 과목이 들어간다', () {
      final p = LlmService.buildDocPrompt(text: original, subjects: subjects);
      expect(p, contains('[원문]'));
      expect(p, contains('스택은 후입선출'));
      expect(p, contains('- 자바프로그래밍 (자바)'));
    });
  });

  group('오류 안내', () {
    test('상태 코드별 문장', () {
      expect(LlmService.describeError(429, ''), contains('한도'));
      expect(LlmService.describeError(403, '{"error":{"message":"API key not valid"}}'), contains('API key not valid'));
      expect(LlmService.describeError(404, 'x'), contains('모델'));
      expect(LlmService.describeError(500, 'x'), contains('500'));
    });
  });

  group('규칙 파서와 LLM 가운데 고르기', () {
    final parser = ScheduleParser(semester: Semester(startDate: semesterStart), subjects: subjects);
    final llm = LlmSchedule(date: DateTime(2026, 11, 27, 15), hasTime: true, type: EventType.other, subjectName: '데구');
    test('규칙 파서가 읽었으면 규칙 파서를 쓴다', () {
      final rule = parser.parse('담주 수 데구 과제', now: now);
      final d = decideSchedule(rule: rule, llm: llm, text: '담주 수 데구 과제', subjects: subjects);
      expect(d.fromLlm, isFalse);
      expect(d.date, DateTime(2026, 12, 2));
      expect(d.type, EventType.submit);
    });
    test('규칙 파서가 못 읽었으면 LLM 일정을 쓴다(물어보고 등록)', () {
      final rule = parser.parse('금욜 3시 교수님 면담', now: now);
      expect(rule.isSuggestible, isFalse);
      final d = decideSchedule(rule: rule, llm: llm, text: '금욜 3시 교수님 면담', subjects: subjects);
      expect(d.fromLlm, isTrue);
      expect(d.isSuggestible, isTrue);
      expect(d.date, DateTime(2026, 11, 27, 15));
      expect(d.hasTime, isTrue);
      expect(d.type, EventType.other);
      expect(d.subject?.name, '데이터구조'); // 줄임말 '데구' → 과목
      expect(d.raw, '금욜 3시 교수님 면담');
    });
    test('날짜만 적힌 줄은 LLM이 일정이라고 해도 일정으로 보지 않는다', () {
      for (final text in <String>['12월 18일 금요일', '다음주 목요일 일정', '12/18 (금)', '담주 월요일', '담주 수']) {
        final rule = parser.parse(text, now: now);
        expect(isDateHeading(rule), isTrue, reason: text);
        expect(decideSchedule(rule: rule, llm: llm, text: text, subjects: subjects).isSuggestible, isFalse, reason: text);
      }
      // 날짜 옆에 내용이 있으면 머리말이 아니다
      for (final text in <String>['12/20 동아리 엠티', '금욜 3시 교수님 면담', '담주 월요일 인공지능개론']) {
        expect(isDateHeading(parser.parse(text, now: now)), isFalse, reason: text);
      }
      expect(parser.parse('12월 18일 금요일', now: now).subjectHint, isNull); // 요일은 과목 후보가 아니다
    });
    test('둘 다 없으면 일정이 아니다', () {
      final rule = parser.parse('스택은 후입선출', now: now);
      final d = decideSchedule(rule: rule, llm: null, text: '스택은 후입선출', subjects: subjects);
      expect(d.isSuggestible, isFalse);
      expect(d.fromLlm, isFalse);
    });
    test('과목 찾기: 정식 이름, 줄임말, 없는 이름', () {
      expect(matchSubject(subjects, '자바프로그래밍')?.id, 2);
      expect(matchSubject(subjects, '자료 구조')?.id, 1);
      expect(matchSubject(subjects, '운영체제'), isNull);
      expect(matchSubject(subjects, null), isNull);
    });
  });
}
