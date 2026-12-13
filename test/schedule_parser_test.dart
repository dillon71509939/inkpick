// 일정 파서 단위 테스트. 실행: flutter test
// 기준일을 고정해서(2026-11-12 목요일) 언제 돌려도 같은 결과가 나오게 한다.
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpick/models/models.dart';
import 'package:inkpick/parser/schedule_parser.dart';

void main() {
  // 9/28이 6주차가 되도록 1주차 월요일 = 2026-08-24
  final semester = Semester(startDate: DateTime(2026, 8, 24));
  final subjects = <Subject>[
    Subject(id: 1, name: '데이터구조', aliases: <String>['데구', '자료구조']),
    Subject(id: 2, name: '자바프로그래밍', aliases: <String>['자바']),
    Subject(id: 3, name: '앱프로그래밍기초', aliases: <String>['앱프', '앱프로']),
  ];
  final parser = ScheduleParser(semester: semester, subjects: subjects);
  final now = DateTime(2026, 11, 12, 10); // 목요일 오전 10시

  ParseResult p(String s, {DateTime? at}) => parser.parse(s, now: at ?? now);

  group('상대 날짜', () {
    test('옆 일정 줄의 과목은 이어받지 않는다', () {
      final lines = <String>['12월 18일 금요일', '10시 데구 기말 시험', '13시 앱 발표'];
      final prev = <ParseResult>[];
      late ParseResult last;
      for (final l in lines) {
        last = p(l).inheritDate(prev);
        prev.insert(0, p(l));
      }
      expect(last.date, DateTime(2026, 12, 18, 13));
      expect(last.type, EventType.presentation);
      expect(last.subject, isNull); // 데이터구조가 아니다
    });
    test('내일모래(오타)도 모레로 읽는다', () {
      for (final text in <String>['내일모래 시험 2시', '내일 모래 시험 2시', '낼모레 시험 2시', '내일모레 시험 2시']) {
        final r = p(text);
        expect(r.date, DateTime(2026, 11, 14, 14), reason: text);
        expect(r.type, EventType.exam, reason: text);
        expect(r.subjectHint, isNull, reason: text);
      }
      expect(p('내일 시험 2시').date, DateTime(2026, 11, 13, 14));
      expect(p('모래 놀이').date, isNull); // 혼자 쓴 "모래"는 날짜가 아니다
    });
    test('담주 수 데구 과제', () {
      final r = p('담주 수 데구 과제');
      expect(r.date, DateTime(2026, 11, 18));
      expect(r.type, EventType.submit);
      expect(r.subject?.name, '데이터구조');
      expect(r.isSuggestible, isTrue);
      expect(r.title, '데이터구조 과제 제출');
    });
    test('다음주·이번주·다다음주', () {
      expect(p('다음주 수요일 자료구조 과제 제출').date, DateTime(2026, 11, 18));
      expect(p('다음 주 금 자바 퀴즈').date, DateTime(2026, 11, 20));
      expect(p('이번주 금까지 앱프 레포트').date, DateTime(2026, 11, 13));
      expect(p('다다음주 월 자바 시험').date, DateTime(2026, 11, 23));
      expect(p('다음주 화요일까지 자바 과제').date, DateTime(2026, 11, 17));
    });
    test('요일이 없으면 그 주 월요일', () {
      expect(p('담주 자바 발표').date, DateTime(2026, 11, 16));
    });
    test('"수업"의 수는 요일이 아니다', () {
      expect(p('다음주 수업 과제').date, DateTime(2026, 11, 16));
    });
    test('내일·모레·낼', () {
      expect(p('내일 휴강').date, DateTime(2026, 11, 13));
      expect(p('모레 앱프 보강').date, DateTime(2026, 11, 14));
      expect(p('내일모레 자바 퀴즈').date, DateTime(2026, 11, 14));
      expect(p('낼 데구 과제').date, DateTime(2026, 11, 13));
      expect(p('보낼 과제 정리').date, isNull);
    });
    test('오늘은 "오늘까지"처럼 쓸 때만 날짜', () {
      final a = p('오늘까지 자바 제출');
      expect(a.date, DateTime(2026, 11, 12));
      expect(a.isSuggestible, isTrue);
      final b = p('오늘 배운 내용 시험에 나옴');
      expect(b.date, isNull);
      expect(b.isSuggestible, isFalse);
    });
    test('요일만 / 일만', () {
      expect(p('금요일 자바 제출').date, DateTime(2026, 11, 13));
      expect(p('월요일 자바 제출').date, DateTime(2026, 11, 16));
      expect(p('목요일 퀴즈').date, DateTime(2026, 11, 12));
      expect(p('20일까지 데구 과제').date, DateTime(2026, 11, 20));
      expect(p('5일까지 과제').date, DateTime(2026, 12, 5));
      expect(p('3일간 실습 과제').date, isNull);
    });
    test('이번 주(요일 없음)는 금요일, 지났으면 오늘', () {
      final r = p('이번주까지 자바 과제 제출');
      expect(r.date, DateTime(2026, 11, 13));
      expect(r.isSuggestible, isTrue);
      expect(p('이번주 자바 과제', at: DateTime(2026, 11, 14)).date, DateTime(2026, 11, 14));
    });
    test('N일 뒤, N주 후', () {
      expect(p('3일 뒤 자바 퀴즈').date, DateTime(2026, 11, 15));
      expect(p('2주 후 데구 시험').date, DateTime(2026, 11, 26));
      expect(p('3일 전 공지 과제').date, isNull);
    });
    test('기준일이 달라지면 결과도 달라진다', () {
      expect(p('담주 수 데구 과제', at: DateTime(2026, 10, 20)).date, DateTime(2026, 10, 28));
      expect(p('일요일 과제', at: DateTime(2026, 11, 15)).date, DateTime(2026, 11, 15));
      expect(p('이번주 월 과제', at: DateTime(2026, 11, 15)).date, DateTime(2026, 11, 9));
    });
  });

  group('학사 주차', () {
    test('6주차 = 9/28', () {
      expect(ScheduleParser.weekToDate(6, semester.startDate), DateTime(2026, 9, 28));
    });
    test('14주차 목요일 데구 시험', () {
      final r = p('14주차 목요일 데구 시험');
      expect(r.date, DateTime(2026, 11, 26));
      expect(r.type, EventType.exam);
      expect(r.isSuggestible, isTrue);
    });
    test('범위 안내는 일정으로 제안하지 않는다', () {
      final r = p('5주차부터 중간범위');
      expect(r.isRange, isTrue);
      expect(r.isSuggestible, isFalse);
    });
    test('"기말"이 낱말 하나로 쓰이면 시험', () {
      final r = p('16주차 기말');
      expect(r.type, EventType.exam);
      expect(r.date, DateTime(2026, 12, 7));
    });
  });

  group('절대 날짜', () {
    test('여러 표기', () {
      expect(p('11/20 자바 퀴즈').date, DateTime(2026, 11, 20));
      expect(p('11월 25일 데구 과제').date, DateTime(2026, 11, 25));
      expect(p('2026.12.10 기말고사').date, DateTime(2026, 12, 10));
      expect(p('12.3까지 앱프 발표').date, DateTime(2026, 12, 3));
      expect(p('데구 과제 11. 19.(목)까지').date, DateTime(2026, 11, 19));
      expect(p('11/20(금) 자바 퀴즈').date, DateTime(2026, 11, 20));
      expect(p('과제는 2026. 11. 20. 까지 제출합니다.').date, DateTime(2026, 11, 20));
    });
    test('연도 없이 두 달 넘게 지난 날짜는 내년', () {
      final r = p('1/5 자바 과제');
      expect(r.date, DateTime(2027, 1, 5));
      expect(r.isSuggestible, isTrue);
    });
    test('지난 날짜는 제안하지 않는다', () {
      final r = p('10/28 데구 과제');
      expect(r.date, DateTime(2026, 10, 28));
      expect(r.isSuggestible, isFalse);
    });
    test('소수는 날짜가 아니다', () {
      expect(p('12.3 앱프 발표').date, isNull);
      expect(p('교재 2.3 과제').isSuggestible, isFalse);
    });
    test('없는 날짜', () {
      expect(p('2/30 과제').date, isNull);
    });
    test('날짜와 요일이 같이 있으면 날짜가 우선, 발표가 기말보다 우선', () {
      final r = p('12월 7일 월요일 기말 발표');
      expect(r.date, DateTime(2026, 12, 7));
      expect(r.type, EventType.presentation);
    });
  });

  group('시간', () {
    test('오후 3시', () {
      final r = p('내일 오후 3시 자바 퀴즈');
      expect(r.date, DateTime(2026, 11, 13, 15));
      expect(r.hasTime, isTrue);
    });
    test('14:30, 2시 반, 9시 30분', () {
      expect(p('11/20 14:30 데구 시험').date, DateTime(2026, 11, 20, 14, 30));
      expect(p('담주 화 2시 반 앱프 발표').date, DateTime(2026, 11, 17, 14, 30));
      expect(p('내일 9시 30분 보강').date, DateTime(2026, 11, 13, 9, 30));
      expect(p('내일 밤 12시 과제 마감').date, DateTime(2026, 11, 13));
      expect(p('내일 오후 12시 발표').date, DateTime(2026, 11, 13, 12));
    });
    test('시험·시간·교시는 시각이 아니다', () {
      expect(p('11/20 시험').hasTime, isFalse);
      expect(p('과제 2시간 걸림 내일 제출').hasTime, isFalse);
      expect(p('3교시 자바 내일 퀴즈').hasTime, isFalse);
      expect(p('담주 수업 시간에 퀴즈').hasTime, isFalse);
    });
  });

  group('손글씨 오인식 흡수 (자모 1개 차이)', () {
    test('자모 편집 거리', () {
      expect(ScheduleParser.jamoDistance('과재', '과제'), 1);
      expect(ScheduleParser.jamoDistance('휴깅', '휴강'), 1);
      expect(ScheduleParser.jamoDistance('과정', '과제'), 2);
      expect(ScheduleParser.jamoDistance('과제', '과제'), 0);
    });
    test('과재→과제, 휴깅→휴강, 조사 붙은 꼴', () {
      expect(p('담주 금 데구 과재').type, EventType.submit);
      expect(p('내일 휴깅').type, EventType.cancel);
      expect(p('내일 과재를 제출').type, EventType.submit);
    });
    test('비슷하지만 다른 낱말은 걸러 낸다', () {
      expect(p('내일 실험 준비').type, isNull);
      expect(p('내일 휴가').type, isNull);
      expect(p('내일 축제').type, isNull);
      expect(p('내일 과정 설명').type, isNull);
      expect(p('내일 국제 정세').type, isNull);
      expect(p('중간에 쉬는 시간 내일').type, isNull);
    });
    test('인식 후보 여러 개 중 일정으로 읽히는 것을 고른다', () {
      final r = parser.parseBest(<String>['담주 수 데구 과저1', '담주 수 데구 과제'], now: now);
      expect(r.isSuggestible, isTrue);
      expect(r.raw, '담주 수 데구 과제');
    });
  });

  group('제안 조건', () {
    test('날짜만 있거나 행위만 있으면 제안하지 않는다', () {
      expect(p('담주 수 데구').isSuggestible, isFalse);
      expect(p('데구 과제 열심히').isSuggestible, isFalse);
      expect(p('').isSuggestible, isFalse);
      expect(p('ㅋㅋㅋ 12345').isSuggestible, isFalse);
    });
    test('같은 해석은 같은 열쇠(signature)를 갖는다', () {
      expect(p('담주 수 데구 과제').signature, p('11/18 데구 과제 제출').signature);
    });
  });

  group('과목', () {
    test('긴 이름이 약어보다 우선', () {
      expect(p('내일 자료구조 과제').subject?.name, '데이터구조');
    });
    test('사전에 없는 과목은 후보 낱말로만 돌려준다', () {
      final r = p('담주 목 운영체제 과제');
      expect(r.subject, isNull);
      expect(r.subjectHint, '운영체제');
      expect(r.title, '운영체제 과제 제출'); // 사전에 없어도 줄에 적힌 이름은 제목에 쓴다(폴더 연결은 하지 않는다)
    });
    test('두 줄에 나눠 쓴 일정: 날짜와 과목은 윗줄에서, 시각과 종류는 아랫줄에서', () {
      final head = p('담주 월요일 인공지능학개론');
      expect(head.subjectHint, '인공지능학개론');
      final own = p('오전 9시30분 시험시작');
      expect(own.subjectHint, isNull); // "시작", "오전"은 과목 이름이 아니다
      final r = own.inheritDate(<ParseResult>[head]);
      expect(r.isSuggestible, isTrue);
      expect(r.date!.hour * 60 + r.date!.minute, 9 * 60 + 30);
      expect(r.title, '인공지능학개론 시험');
      // 아랫줄에 과목이 따로 있으면 그것을 쓴다
      expect(p('오후 2시 자바 퀴즈').inheritDate(<ParseResult>[head]).title, '자바프로그래밍 퀴즈');
    });
    test('세 줄에 나눠 쓴 일정: "아닌"이 붙은 이름은 빼고 가장 가까운 줄의 이름을 쓴다', () {
      final l1 = p('오 모레 객체지향이 아닌');
      final l2 = p('머신러닝 딥러닝');
      final l3 = p('오후 8시 시험이다');
      expect(l1.subjectHint, isNull); // 아니라고 한 낱말
      expect(l2.subjectHint, '머신러닝');
      expect(l3.subjectHint, isNull); // "시험이다"의 "이다"는 과목이 아니다
      final r = l3.inheritDate(<ParseResult>[l2, l1]); // 가까운 줄이 먼저
      expect(r.isSuggestible, isTrue);
      expect(r.title, '머신러닝 시험');
    });
    test('"내일 모레"는 모레로 읽는다', () {
      // 기준일은 11/12(목). 내일 = 13일, 모레 = 14일
      expect(p('오 내일 모레 객체지향이 아닌').date?.day, 14);
      expect(p('내일모레 자바 시험').date?.day, 14);
      expect(p('내일 자바 시험').date?.day, 13);
    });
    test('종류 낱말에 붙은 꼬리는 과목 후보가 아니다', () {
      expect(p('내일 시험이다').subjectHint, isNull);
      expect(p('내일 과제임').subjectHint, isNull);
      expect(p('내일 운영체제시험').subjectHint, '운영체제'); // 앞에 붙은 이름은 남는다
    });
    test('문장 끝말은 과목 후보가 아니다', () {
      expect(p('다음 주 화요일 퀴즈 봅니다.').subjectHint, isNull);
      expect(p('내일 휴강').subjectHint, isNull);
    });
  });

  group('붙여 쓴 인식 결과', () {
    test('띄어쓰기가 없어도 읽는다', () {
      final a = p('담주수 데구과제');
      expect(a.date, DateTime(2026, 11, 18));
      expect(a.type, EventType.submit);
      final b = p('11/20자바퀴즈');
      expect(b.date, DateTime(2026, 11, 20));
      expect(b.subject?.name, '자바프로그래밍');
    });
  });

  group('모델', () {
    test('획이 속한 줄은 점이 가장 많이 놓인 칸', () {
      final s = InkStroke(<InkPoint>[
        const InkPoint(10, 60, 0),
        const InkPoint(11, 70, 1),
        const InkPoint(12, 80, 2),
        const InkPoint(13, 90, 3),
      ]);
      expect(s.rowFor(64), 1); // y 64~127 → 1번 줄
    });
    test('노트를 저장했다가 읽으면 그대로다', () {
      final n = Note(title: '테스트');
      n.strokes.add(InkStroke(<InkPoint>[const InkPoint(1, 2, 3), const InkPoint(4, 5, 6)], color: 0xFF112233, width: 2.5));
      n.lines[0] = NoteLine('담주 수 데구 과제');
      n.lines[2] = NoteLine('내일 휴강', manual: true);
      final row = n.toRow();
      row['id'] = 7;
      final back = Note.fromRow(row);
      expect(back.id, 7);
      expect(back.title, '테스트');
      expect(back.strokes.length, 1);
      expect(back.strokes.first.points.length, 2);
      expect(back.strokes.first.points.last.x, 4);
      expect(back.strokes.first.color, 0xFF112233);
      expect(back.strokes.first.width, 2.5);
      expect(back.text, '담주 수 데구 과제\n내일 휴강');
      expect(back.lines[2]!.manual, isTrue);
    });
    test('일정을 저장했다가 읽으면 그대로다', () {
      final e = ScheduleEvent(type: EventType.quiz, date: DateTime(2026, 11, 20, 14, 30), hasTime: true, title: '자바 퀴즈');
      final back = ScheduleEvent.fromRow(e.toRow());
      expect(back.type, EventType.quiz);
      expect(back.date, DateTime(2026, 11, 20, 14, 30));
      expect(back.hasTime, isTrue);
      expect(back.title, '자바 퀴즈');
    });
  });
  group('확인이 필요한 일정(날짜나 종류가 빠진 줄)', () {
    test('종류와 과목은 있는데 날짜가 없다', () {
      final r = p('자바 시험');
      expect(r.isSuggestible, isFalse);
      expect(r.needsDate, isTrue);
      expect(r.needsConfirm, isTrue);
      expect(r.missingLabel, '날짜 없음');
    });
    test('시각과 종류만 있어도 확인 대상이고, 시각을 기억한다', () {
      final r = p('2시 시험');
      expect(r.needsDate, isTrue);
      expect(r.timeMinutes, 14 * 60);
    });
    test('날짜와 과목은 있는데 종류가 없다', () {
      final r = p('금요일 3시 데구');
      expect(r.needsType, isTrue);
      expect(r.missingLabel, '종류 없음');
      expect(r.date, DateTime(2026, 11, 13, 15));
    });
    test('종류 낱말만 있는 설명 문장은 대상이 아니다', () {
      expect(p('시험에 나옴').needsConfirm, isFalse);
      expect(p('과제 설명').needsConfirm, isFalse);
      expect(p('자바는 객체지향 언어').needsConfirm, isFalse);
      expect(p('다음 국밥버거 구매').needsConfirm, isFalse);
    });
    test('범위 안내와 지난 날짜는 대상이 아니다', () {
      expect(p('5주차부터 중간 범위 자바').needsConfirm, isFalse);
      expect(p('11/3 데구').needsConfirm, isFalse);
    });
    test('온전한 일정은 대상이 아니다', () {
      final r = p('담주 수 데구 과제');
      expect(r.isSuggestible, isTrue);
      expect(r.needsConfirm, isFalse);
      expect(r.missingLabel, '');
    });
    test('copyWith가 시각을 그대로 넘긴다', () {
      expect(p('2시 시험').copyWith(date: DateTime(2026, 11, 20, 14)).timeMinutes, 14 * 60);
    });
  });
}
