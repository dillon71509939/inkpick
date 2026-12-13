// 목록 이어 쓰기(이슈 #13): 번호, 글머리표, 할 일.
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpick/util/list_continue.dart';

void main() {
  group('다음 줄의 기호', () {
    test('번호는 하나 올린다', () {
      expect(nextListLead('1. 사과')!.lead, '2. ');
      expect(nextListLead('9. 사과')!.lead, '10. ');
      expect(nextListLead('3) 사과')!.lead, '4) ');
      expect(nextListLead('  2. 들여 쓴 줄')!.lead, '  3. ');
    });
    test('글머리표와 할 일', () {
      expect(nextListLead('- 사과')!.lead, '- ');
      expect(nextListLead('[x] 끝낸 일')!.lead, '[ ] ');
      expect(nextListLead('- [ ] 할 일')!.lead, '- [ ] ');
    });
    test('목록이 아닌 줄과 날짜는 건드리지 않는다', () {
      expect(nextListLead('그냥 글'), isNull);
      expect(nextListLead('12.10 시험'), isNull); // 점 뒤에 빈칸이 없다
      expect(nextListLead('2026. 12. 14 발표'), isNull); // 네 자리 숫자는 번호가 아니다
    });
    test('내용이 없는 줄은 empty', () {
      expect(nextListLead('2. ')!.empty, isTrue);
      expect(nextListLead('2. 배')!.empty, isFalse);
    });
  });

  group('입력 칸에서 줄을 바꿀 때', () {
    test('번호 목록을 이어 쓴다', () {
      final out = continueList('1. 사과', '1. 사과\n', 6)!;
      expect(out.text, '1. 사과\n2. ');
      expect(out.cursor, 9);
    });
    test('글 중간에서 줄을 바꿔도 그 자리에 넣는다', () {
      final out = continueList('1. 사과\n끝', '1. 사과\n\n끝', 6)!;
      expect(out.text, '1. 사과\n2. \n끝');
    });
    test('내용 없이 또 줄을 바꾸면 기호를 지우고 목록을 끝낸다', () {
      final out = continueList('1. 사과\n2. ', '1. 사과\n2. \n', 10)!;
      expect(out.text, '1. 사과\n');
      expect(out.cursor, 6);
    });
    test('줄바꿈이 아니거나 목록이 아니면 그대로 둔다', () {
      expect(continueList('1. 사', '1. 사과', 5), isNull);
      expect(continueList('그냥', '그냥\n', 3), isNull);
      expect(continueList('1. 사과', '1. 사과\n2. 배\n', 12), isNull); // 붙여넣기
    });
  });
}
