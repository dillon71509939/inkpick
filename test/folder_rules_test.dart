// 자동 분류, 시간표, 검색, 필기 통계 규칙 테스트.
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpick/models/models.dart';
import 'package:inkpick/util/folder_rules.dart';

void main() {
  final subjects = <Subject>[
    Subject(id: 1, name: '데이터구조', aliases: <String>['데구', '자료구조']),
    Subject(id: 2, name: '자바프로그래밍', aliases: <String>['자바']),
  ];

  group('자동 분류', () {
    test('글에 가장 많이 나온 과목을 고른다', () {
      final s = suggestSubject(title: '', text: '자바 클래스\n자바 상속\n데구 과제', subjects: subjects);
      expect(s?.id, 2);
    });
    test('제목에 나온 과목이 우선한다', () {
      final s = suggestSubject(title: '자료구조 3주차', text: '자바 자바', subjects: subjects);
      expect(s?.id, 1);
    });
    test('안 나오거나 똑같이 나오면 고르지 않는다', () {
      expect(suggestSubject(title: '', text: '오늘 점심 메뉴', subjects: subjects), isNull);
      expect(suggestSubject(title: '', text: '자바 데구', subjects: subjects), isNull);
    });
  });

  group('시간표', () {
    final slots = <ClassSlot>[
      ClassSlot(id: 1, subjectId: 2, weekday: 4, startMinutes: 9 * 60, endMinutes: 12 * 60),
      ClassSlot(id: 2, subjectId: 1, weekday: 4, startMinutes: 12 * 60, endMinutes: 13 * 60),
      ClassSlot(id: 3, subjectId: 1, weekday: 1, startMinutes: 14 * 60, endMinutes: 16 * 60),
    ];
    test('지금 수업', () {
      expect(currentClass(slots, DateTime(2026, 12, 17, 10, 30))?.id, 1); // 목요일
      expect(currentClass(slots, DateTime(2026, 12, 17, 8, 52))?.id, 1); // 시작 10분 전부터
      expect(currentClass(slots, DateTime(2026, 12, 17, 11, 55))?.id, 2); // 다음 수업 직전에는 다음 수업
      expect(currentClass(slots, DateTime(2026, 12, 17, 13, 0)), isNull);
      expect(currentClass(slots, DateTime(2026, 12, 18, 10, 0)), isNull);
    });
    test('오늘 수업은 시작 순서', () {
      final today = classesOn(slots.reversed.toList(), DateTime(2026, 12, 17));
      expect(<int?>[for (final s in today) s.id], <int?>[1, 2]);
    });
    test('겹침', () {
      final added = ClassSlot(subjectId: 1, weekday: 4, startMinutes: 11 * 60, endMinutes: 12 * 60 + 30);
      expect(overlapsOther(slots, added), isTrue);
      final ok = ClassSlot(subjectId: 1, weekday: 4, startMinutes: 13 * 60, endMinutes: 14 * 60);
      expect(overlapsOther(slots, ok), isFalse);
      expect(overlapsOther(slots, slots[0]), isFalse);
      expect(fmtMinutes(9 * 60 + 5), '9:05');
    });
  });

  group('검색', () {
    final n = Note(title: 'Java 정리');
    n.lines[0] = NoteLine('스택은 후입선출');
    n.lines[1] = NoteLine('  큐는 선입선출 queue');
    test('검색어가 든 줄을 찾는다', () {
      expect(matchLine(n, '큐'), '큐는 선입선출 queue');
      expect(matchLine(n, 'QUEUE'), '큐는 선입선출 queue');
      expect(matchLine(n, 'java'), isNull); // 제목에만 있다
      expect(noteMatches(n, 'java'), isTrue);
      expect(noteMatches(n, '트리'), isFalse);
    });
    test('검색어 조각 나누기', () {
      expect(splitByQuery('큐는 큐다', '큐'), <(String, bool)>[('큐', true), ('는 ', false), ('큐', true), ('다', false)]);
      expect(splitByQuery('abc', ''), <(String, bool)>[('abc', false)]);
    });
  });

  test('필기 통계: 이번 주 노트 수와 연속 기록', () {
    final now = DateTime(2026, 12, 10, 15); // 목요일
    Note at(int day) => Note(createdAt: DateTime(2026, 12, day, 9));
    final (week, streak) = writingStats(<Note>[at(10), at(9), at(9), at(8), at(5)], now);
    expect(week, 4); // 12/7(월) 이후
    expect(streak, 3); // 10, 9, 8
    final (_, s2) = writingStats(<Note>[at(9), at(8)], now); // 오늘은 아직 안 썼다
    expect(s2, 2);
    final (w3, s3) = writingStats(<Note>[], now);
    expect(w3 + s3, 0);
  });
}
