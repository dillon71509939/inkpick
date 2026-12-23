// 앱 전체에서 같이 쓰는 색과 테마.
//
// 밝은 화면과 어두운 화면에서 달라지는 색은 상수가 아니라 "지금 화면 밝기에 맞는 값"을 돌려주는 getter다.
// 지금 밝기는 [AppColors.dark]에 들어 있고, main.dart가 테마가 바뀔 때마다 맞춰 놓는다.
// 필기 종이도 어두운 화면에서는 어두워진다. 이때 검은 펜 글씨는 화면에서만 밝은 색으로 바꿔 그린다
// (저장된 색은 그대로라서 밝은 화면·웹·PDF에서는 원래대로 검게 보인다).
//
// 강조색(테마 색)은 설정에서 고른다. 지금 고른 색은 [appAccent]에 들어 있고, 바뀌면 앱 전체가 다시 그려진다.
import 'package:flutter/material.dart';

class AppColors {
  AppColors._();

  /// 지금 어두운 화면인가
  static bool dark = false;

  static Color _pick(int light, int darkValue) => Color(dark ? darkValue : light);
}

/// 화면 모드 설정(자동/라이트/다크). 바뀌면 앱 전체가 다시 그려진다.
final ValueNotifier<ThemeMode> appThemeMode = ValueNotifier<ThemeMode>(ThemeMode.system);

ThemeMode themeModeFromName(String? name) {
  if (name == 'light') return ThemeMode.light;
  if (name == 'dark') return ThemeMode.dark;
  return ThemeMode.system;
}

String themeModeName(ThemeMode mode) {
  if (mode == ThemeMode.light) return 'light';
  if (mode == ThemeMode.dark) return 'dark';
  return 'system';
}

String themeModeLabel(ThemeMode mode) {
  if (mode == ThemeMode.light) return '라이트';
  if (mode == ThemeMode.dark) return '다크';
  return '자동 (기기 설정에 맞춤)';
}

// ---------------------------------------------------------------- 밝기에 따라 바뀌는 색
/// 화면 바탕
Color get kBackground => AppColors._pick(0xFFF4F6F9, 0xFF111418);

/// 카드·시트·입력 칸 바탕
Color get kCard => AppColors._pick(0xFFFFFFFF, 0xFF1D2229);

/// 본문 글자
Color get kText => AppColors._pick(0xFF111827, 0xFFE9ECF1);

/// 본문보다 한 단계 옅은 글자
Color get kTextSoft => AppColors._pick(0xFF4B5563, 0xFFBAC2CE);

/// 보조 글자(날짜, 설명)
Color get kMuted => AppColors._pick(0xFF6B7280, 0xFF98A2B0);

/// 아주 옅은 글자(줄 번호, 빈 화면 안내)
Color get kFaint => AppColors._pick(0xFFB6BCC6, 0xFF667080);

/// 구분선·테두리
Color get kRule => AppColors._pick(0xFFDDE3EA, 0xFF2D343E);

/// 글자·아이콘에 쓰는 강조색(어두운 화면에서는 짙은 색이 안 보이므로 같은 색을 밝게 만든 것)
Color get kPrimaryFg => AppColors.dark ? _mix(kNavy, const Color(0xFFFFFFFF), 0.58) : kNavy;

/// 고른 항목의 바탕(강조색을 바탕색에 옅게 섞는다)
Color get kSelectedBg => AppColors.dark
    ? _mix(const Color(0xFF1D2229), kNavy, 0.42)
    : _mix(const Color(0xFFFFFFFF), kNavy, 0.11);

/// 필기 종이
Color get kNotePaper => AppColors._pick(0xFFFCFCF8, 0xFF16191E);

/// 종이의 밑줄·모눈
Color get kNoteRule => AppColors._pick(0xFFDDE3EA, 0xFF2B323C);

/// 종이 위에 키보드로 쓴 글자
Color get kNoteInk => AppColors._pick(0xFF1A1A1A, 0xFFE9ECF1);

/// [a]에 [b]를 [t]만큼 섞은 색(0이면 a, 1이면 b)
Color _mix(Color a, Color b, double t) => Color.lerp(a, b, t)!;

/// 획의 색을 지금 화면에 맞게 바꾼다. 어두운 종이에서는 검정에 가까운 펜 색이 안 보이므로 밝은 색으로 그린다.
/// 형광펜(반투명)과 색이 있는 펜은 그대로 둔다. 저장된 값은 건드리지 않는다.
int displayInk(int color) {
  if (!AppColors.dark) return color;
  if (((color >> 24) & 0xFF) < 0xFF) return color; // 형광펜
  final r = (color >> 16) & 0xFF, g = (color >> 8) & 0xFF, b = color & 0xFF;
  final max = r > g ? (r > b ? r : b) : (g > b ? g : b);
  final min = r < g ? (r < b ? r : b) : (g < b ? g : b);
  // 어둡고(가장 밝은 성분이 낮음) 색이 거의 없는(성분 차이가 작음) 색만 바꾼다
  if (max < 0x60 && max - min < 0x28) return 0xFFE9ECF1;
  return color;
}

/// 은은한 바탕(문서 화면의 띠 등)
Color get kSubtleBg => AppColors._pick(0xFFF1F3F6, 0xFF191D23);

/// 안내 띠(주황): 바탕과 글자
Color get kOrangeSoft => AppColors._pick(0xFFFFF1E2, 0xFF3A2A17);
Color get kOrangeDark => AppColors._pick(0xFF9A4B00, 0xFFF2B36B);

/// 초록 표시(일정 수): 바탕과 글자
Color get kGreenSoft => AppColors._pick(0xFFE3F2EA, 0xFF183226);
Color get kGreenDark => AppColors._pick(0xFF1E6B4A, 0xFF7FD3A8);

// ---------------------------------------------------------------- 밝기와 상관없는 색
/// 테마 색 후보. 모두 흰 글자를 올려도 읽히는 짙은 색이다(노랑은 그래서 황토색에 가깝다).
const List<(String, int)> kAccentChoices = [
  ('남색', 0xFF1F3864),
  ('파랑', 0xFF1F5FBF),
  ('초록', 0xFF1E6B4A),
  ('보라', 0xFF6A4BA3),
  ('분홍', 0xFFB8437F),
  ('빨강', 0xFFB23A3A),
  ('주황', 0xFFB85C1E),
  ('노랑', 0xFF94760A),
  ('회색', 0xFF4B5563),
  ('검정', 0xFF22262C),
];

/// 지금 고른 테마 색(ARGB 정수). 바뀌면 앱 전체가 다시 그려진다.
final ValueNotifier<int> appAccent = ValueNotifier<int>(kAccentChoices[0].$2);

/// 저장해 둔 값에서 테마 색을 읽는다. 후보에 없는 값이면 기본(남색).
int accentFromSetting(String? value) {
  final v = int.tryParse(value ?? '');
  for (final c in kAccentChoices) {
    if (c.$2 == v) return c.$2;
  }
  return kAccentChoices[0].$2;
}

/// 바탕으로 쓰는 강조색(위에는 흰 글자). 이름은 처음에 남색뿐이던 때의 것을 그대로 쓴다.
Color get kNavy => Color(appAccent.value);
const Color kGreenDeep = Color(0xFF1E6B4A); // 바탕으로 쓰는 초록(위에는 흰 글자)
const Color kPaper = Color(0xFFFCFCF8); // 항상 밝은 종이(사용법 그림). 실제 필기 종이는 kNotePaper
const Color kPaperRule = Color(0xFFDDE3EA); // 항상 밝은 종이의 밑줄
const Color kInk = Color(0xFF1A1A1A); // 항상 밝은 종이 위의 글자
const Color kLightBackground = Color(0xFFF4F6F9); // 항상 밝은 바탕(사용법 그림)
const Color kLightMuted = Color(0xFF6B7280);
const Color kGreen = Color(0xFF2E9E6B);
const Color kRed = Color(0xFFC0392B);
const Color kOrange = Color(0xFFE07B28);
const Color kBlue = Color(0xFF2E75B6);
const Color kNoSubject = Color(0xFFB0B7C3);
const Color kStar = Color(0xFFE0A100);

/// 과목 색상 후보 (ARGB 정수)
const List<int> kSubjectPalette = [
  0xFF2E75B6,
  0xFF2E9E6B,
  0xFFE07B28,
  0xFF7A4FB5,
  0xFFC0392B,
  0xFF0E8FA8,
  0xFF8D6E3F,
  0xFF5B6B7A,
];

/// 펜 색상 (ARGB 정수): 검정, 파랑, 빨강, 초록, 주황, 보라, 분홍, 회색
const List<int> kPenColors = [
  0xFF1A1A1A,
  0xFF1F5FBF,
  0xFFC0392B,
  0xFF1E8A4C,
  0xFFE07B28,
  0xFF7A4FB5,
  0xFFD6408A,
  0xFF6B7280,
];

/// 형광펜 색상 (ARGB 정수, 반투명): 노랑, 연두, 분홍, 하늘, 주황
const List<int> kHighlighterColors = [
  0x73FFE100,
  0x735FE07A,
  0x73FF7DB6,
  0x7362BBFF,
  0x73FFAB45,
];

/// 펜 굵기 선택지(매우 가늘게 ~ 매우 굵게). 슬라이더로는 이 사이의 값도 고를 수 있다
const List<double> kPenWidths = [1.4, 2.2, 3.0, 4.5, 6.5];
const double kPenWidthMin = 1.0;
const double kPenWidthMax = 9.0;

/// 종이 모양(저장하는 이름, 화면에 보이는 이름). 웹(server/public/app.js)과 같은 이름을 쓴다
const List<(String, String)> kPaperKinds = [
  ('plain', '빈 페이지'),
  ('lined', '줄'),
  ('lined_narrow', '좁은 줄'),
  ('lined_wide', '넓은 줄'),
  ('grid', '격자'),
  ('grid_narrow', '좁은 격자'),
  ('grid_wide', '넓은 격자'),
  ('dots', '점'),
];

/// 종이 모양의 선 간격: (가로줄 간격, 세로줄 간격, 점 간격). 0이면 그리지 않는다. [rowHeight]는 노트의 줄 간격.
(double, double, double) paperSpacing(String paper, double rowHeight) {
  switch (paper) {
    case 'plain':
      return (0, 0, 0);
    case 'lined_narrow':
      return (rowHeight / 2, 0, 0);
    case 'lined_wide':
      return (rowHeight * 2, 0, 0);
    case 'grid':
      return (rowHeight / 2, rowHeight / 2, 0);
    case 'grid_narrow':
      return (rowHeight / 4, rowHeight / 4, 0);
    case 'grid_wide':
      return (rowHeight, rowHeight, 0);
    case 'dots':
      return (0, 0, rowHeight / 2);
    default:
      return (rowHeight, 0, 0); // 줄(lined). 모르는 이름도 줄로 그린다
  }
}

/// 밝기별 테마. 색은 위의 getter와 같은 값을 쓰도록 여기서는 직접 적는다
/// (테마를 만드는 시점에는 [AppColors.dark]가 아직 이 밝기로 맞춰지지 않았을 수 있다).
ThemeData buildAppTheme([Brightness brightness = Brightness.light]) {
  final dark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(seedColor: Color(appAccent.value), brightness: brightness);
  final background = Color(dark ? 0xFF111418 : 0xFFF4F6F9);
  final card = Color(dark ? 0xFF1D2229 : 0xFFFFFFFF);
  final text = Color(dark ? 0xFFE9ECF1 : 0xFF111827);
  final rule = Color(dark ? 0xFF2D343E : 0xFFDDE3EA);
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: background,
    appBarTheme: AppBarTheme(
      backgroundColor: background,
      surfaceTintColor: Colors.transparent,
      foregroundColor: text,
      elevation: 0,
      scrolledUnderElevation: 0.5,
      titleTextStyle: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: text),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: card,
      surfaceTintColor: Colors.transparent,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    // 창과 아래에서 올라오는 판: 모서리를 넉넉히 둥글게
    dialogTheme: DialogThemeData(
      backgroundColor: card,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      titleTextStyle: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: text),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: card,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      dragHandleColor: rule,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: card,
      surfaceTintColor: Colors.transparent,
      elevation: 6,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    dividerTheme: DividerThemeData(color: rule, thickness: 1),
    // 목록의 한 줄: 글자 크기와 간격을 한곳에서 맞춘다
    listTileTheme: ListTileThemeData(
      iconColor: Color(dark ? 0xFF98A2B0 : 0xFF6B7280),
      titleTextStyle: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: text),
      subtitleTextStyle: TextStyle(fontSize: 13, color: Color(dark ? 0xFF98A2B0 : 0xFF6B7280), height: 1.4),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: Color(dark ? 0xFF191D23 : 0xFFF1F3F6),
      side: BorderSide.none,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      labelStyle: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: text),
    ),
    switchTheme: SwitchThemeData(
      trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: scheme.primary, linearTrackColor: rule),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
    ),
    // 화면이 바뀔 때: 살짝 밀리며 나타난다(가장자리를 쓸어 뒤로 가는 동작은 넣지 않는다. 필기와 겹친다)
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: <TargetPlatform, PageTransitionsBuilder>{
        TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
      },
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
      ),
    ),
  );
}
