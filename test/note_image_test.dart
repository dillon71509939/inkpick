// 노트에 붙인 그림: 서버에서 받은 레코드를 그림으로 읽기.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpick/models/models.dart';

void main() {
  group('붙인 그림', () {
    final src = 'data:image/jpeg;base64,${base64Encode(<int>[1, 2, 3, 4, 5])}';
    test('자리와 크기, 그림 바이트를 읽는다', () {
      final im = NoteImage.fromData('i1', <String, dynamic>{'x': 40, 'y': 120.5, 'w': 320, 'h': 180, 'src': src})!;
      expect([im.x, im.y, im.w, im.h], [40.0, 120.5, 320.0, 180.0]);
      expect(im.bytes, [1, 2, 3, 4, 5]);
    });
    test('그림이 아닌 것은 받지 않는다', () {
      Map<String, dynamic> d(Map<String, dynamic> extra) => <String, dynamic>{'x': 0, 'y': 0, 'w': 10, 'h': 10, 'src': src, ...extra};
      expect(NoteImage.fromData('a', d(<String, dynamic>{'src': 'data:image/svg+xml;base64,PHN2Zz4='})), isNull); // 코드가 들어갈 수 있는 형식
      expect(NoteImage.fromData('b', d(<String, dynamic>{'src': 'https://example.com/a.png'})), isNull);
      expect(NoteImage.fromData('c', d(<String, dynamic>{'w': 0})), isNull);
      expect(NoteImage.fromData('d', d(<String, dynamic>{'x': '40'})), isNull);
      expect(NoteImage.fromData('e', <String, dynamic>{}), isNull);
    });
    test('깨진 데이터는 빈 그림으로(화면에서 건너뛴다)', () {
      final im = NoteImage.fromData('i2', <String, dynamic>{'x': 0, 'y': 0, 'w': 10, 'h': 10, 'src': 'data:image/png;base64,@@@'})!;
      expect(im.bytes, isEmpty);
    });
  });
}
