import 'package:flutter_test/flutter_test.dart';
import 'package:inkpick/util/scrub.dart';

void main() {
  group('비밀값 가리기', () {
    test('키·토큰·이메일은 가리고 나머지는 둔다', () {
      final google = 'AIza${'a1B2' * 9}';
      final jwt = 'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abcDEF123456_-xyz';
      final out = scrubSecrets('요청 실패 key=$google 그리고 Authorization: Bearer $jwt (user dillon@example.com) sk-ant-api03-abcdefghijklmnop');
      expect(out.contains(google), isFalse);
      expect(out.contains(jwt), isFalse);
      expect(out.contains('dillon@example.com'), isFalse);
      expect(out.contains('sk-ant-api03'), isFalse);
      expect(out.contains('요청 실패'), isTrue);
      expect(out.contains('[이메일]'), isTrue);
      expect(scrubSecrets('RangeError (index): Invalid value: 3'), 'RangeError (index): Invalid value: 3');
      expect(scrubSecrets('ticket: abcdefghijklmnopqrstuvwxyz').contains('abcdefghijklmnop'), isFalse);
    });

    test('너무 길면 자른다', () {
      expect(scrubSecrets('가' * 1000, max: 100).length, 101);
    });
  });
}
