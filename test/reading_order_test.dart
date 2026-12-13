// 줄 가운데를 지우고 다시 쓴 글자가 문장 맨 뒤로 가지 않게: 획을 읽는 순서로 늘어놓기.
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpick/models/models.dart';
import 'package:inkpick/util/ink_rows.dart';

/// x부터 w만큼 가로로 그은 획 하나. [t]는 쓰기 시작한 시각.
InkStroke stroke(String id, double x, int t, {double w = 30}) =>
    InkStroke([InkPoint(x, 30, t), InkPoint(x + w, 40, t + 100)], id: id);

List<String> ids(List<InkStroke> s) => [for (final x in s) x.id];

void main() {
  const rowH = 64.0;
  group('읽는 순서', () {
    test('왼쪽에서 오른쪽으로 쓴 줄은 그대로', () {
      final s = [for (var i = 0; i < 6; i++) stroke('s$i', i * 50.0, i * 300)];
      expect(ids(orderForReading(s, rowH)), ['s0', 's1', 's2', 's3', 's4', 's5']);
    });
    test('받침처럼 글자 안에서 조금 되돌아가는 획은 순서를 바꾸지 않는다', () {
      // 가(0) 나(50) 의 ㅏ(80) 다음에 받침이 왼쪽(55)으로 내려온다
      final s = [stroke('a', 0, 0), stroke('b', 50, 300), stroke('c', 80, 600, w: 10), stroke('d', 55, 900), stroke('e', 130, 1200)];
      expect(ids(orderForReading(s, rowH)), ['a', 'b', 'c', 'd', 'e']);
    });
    test('가운데를 지우고 다시 쓰면 그 자리로 들어간다', () {
      // "담주 수 [  ] 과제"를 쓰고(가운데 200~300은 지워서 비었다) 나중에 그 자리에 두 획을 썼다
      final s = [
        stroke('담', 0, 0), stroke('주', 50, 300), stroke('수', 120, 600),
        stroke('과', 340, 900), stroke('제', 390, 1200),
        stroke('새1', 200, 9000), stroke('새2', 250, 9300),
      ];
      expect(ids(orderForReading(s, rowH)), ['담', '주', '수', '새1', '새2', '과', '제']);
    });
    test('맨 앞에 나중에 덧붙인 글자는 맨 앞으로', () {
      final s = [stroke('b', 200, 0), stroke('c', 250, 300), stroke('a', 20, 5000)];
      expect(ids(orderForReading(s, rowH)), ['a', 'b', 'c']);
    });
    test('두 군데를 따로 고쳐 써도 각각 제자리로', () {
      final s = [
        stroke('a', 0, 0), stroke('d', 300, 300), stroke('g', 600, 600),
        stroke('e', 400, 5000), stroke('b', 100, 9000),
      ];
      expect(ids(orderForReading(s, rowH)), ['a', 'b', 'd', 'e', 'g']);
    });
    test('저장된 차례가 뒤섞여 있어도(동기화로 받은 획) 쓴 시각으로 먼저 맞춘다', () {
      final s = [stroke('c', 100, 600), stroke('a', 0, 0), stroke('b', 50, 300)];
      expect(ids(orderForReading(s, rowH)), ['a', 'b', 'c']);
    });
  });
}
