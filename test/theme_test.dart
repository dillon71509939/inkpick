// 테마 테스트: 어두운 종이에서의 펜 색, 테마 색 설정 읽기.
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpick/ui/theme.dart';

void main() {
  group('어두운 종이의 펜 색', () {
    test('밝은 화면에서는 그대로', () {
      AppColors.dark = false;
      expect(displayInk(0xFF1A1A1A), 0xFF1A1A1A);
    });
    test('어두운 화면에서는 검정 계열만 밝게', () {
      AppColors.dark = true;
      expect(displayInk(0xFF1A1A1A), 0xFFE9ECF1);
      expect(displayInk(0xFFC0392B), 0xFFC0392B); // 빨강은 그대로
      expect(displayInk(0xFF1F5FBF), 0xFF1F5FBF); // 파랑은 그대로
      expect(displayInk(0x73FFE100), 0x73FFE100); // 형광펜은 그대로
      AppColors.dark = false;
    });
    test('테마 색 설정 읽기', () {
      expect(accentFromSetting(null), kAccentChoices[0].$2);
      expect(accentFromSetting('${kAccentChoices[3].$2}'), kAccentChoices[3].$2);
      expect(accentFromSetting('12345'), kAccentChoices[0].$2);
    });
  });

  group('종이 모양의 선 간격', () {
    test('모양마다 (가로줄, 세로줄, 점) 간격', () {
      expect(paperSpacing('lined', 64), (64.0, 0.0, 0.0));
      expect(paperSpacing('lined_narrow', 64), (32.0, 0.0, 0.0));
      expect(paperSpacing('lined_wide', 64), (128.0, 0.0, 0.0));
      expect(paperSpacing('grid', 64), (32.0, 32.0, 0.0));
      expect(paperSpacing('grid_narrow', 64), (16.0, 16.0, 0.0));
      expect(paperSpacing('grid_wide', 64), (64.0, 64.0, 0.0));
      expect(paperSpacing('dots', 64), (0.0, 0.0, 32.0));
      expect(paperSpacing('plain', 64), (0.0, 0.0, 0.0));
    });
    test('모르는 이름은 줄로 그린다', () {
      expect(paperSpacing('something', 50), (50.0, 0.0, 0.0));
    });
    test('고르는 창의 이름은 모두 서로 다르다', () {
      expect(kPaperKinds.map((k) => k.$1).toSet().length, kPaperKinds.length);
    });
  });
}
