// 잉크픽 — 손으로 쓰면 텍스트로 바꾸고, 쓰는 중에 일정을 찾아 캘린더에 넣어 주는 필기 노트앱
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'db/app_database.dart';
import 'services/rec_service.dart';
import 'services/error_log.dart';
import 'services/sync_service.dart';
import 'ui/splash_page.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 앱에서 난 오류를 기기에 적어 둔다(밖으로 보내지 않는다. 설정의 "문제 보고"에서 사용자가 복사할 때만 쓴다)
  final previous = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    ErrorLog.add(details.exceptionAsString(), details.stack);
    previous?.call(details);
  };
  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    ErrorLog.add(error, stack);
    return false; // 원래 하던 처리(기록 출력)도 그대로 하게 둔다
  };
  // 저장해 둔 화면 모드(자동/라이트/다크)를 먼저 읽는다. 못 읽으면 자동으로 시작한다.
  try {
    appThemeMode.value = themeModeFromName(await AppDatabase.instance.getSetting('theme_mode'));
    appAccent.value = accentFromSetting(await AppDatabase.instance.getSetting('theme_accent'));
  } catch (_) {
    // 저장소 문제는 첫 화면에서 다시 알린다
  }
  // 동기화 준비: 로그인해 둔 계정이 있으면 서버와 맞추기 시작한다. 실패해도 앱은 그대로 쓴다.
  try {
    await SyncService.instance.init();
  } catch (_) {
    // 동기화 없이 시작한다
  }
  // 하다 만 녹음 변환을 이어 간다. 실패해도 앱은 그대로 쓴다.
  try {
    await RecService.instance.init();
  } catch (_) {
    // 녹음 없이 시작한다
  }
  runApp(const InkPickApp());
}

class InkPickApp extends StatelessWidget {
  const InkPickApp({super.key});

  @override
  Widget build(BuildContext context) {
    // 화면 모드나 테마 색이 바뀌면 앱을 다시 만든다
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[appThemeMode, appAccent]),
      builder: (BuildContext context, Widget? child) => MaterialApp(
        title: '잉크픽',
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(Brightness.light),
        darkTheme: buildAppTheme(Brightness.dark),
        themeMode: appThemeMode.value,
        locale: const Locale('ko'),
        supportedLocales: const [Locale('ko'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: (BuildContext context, Widget? page) => _BrightnessSync(child: page ?? const SizedBox.shrink()),
        // 로고 화면 → (처음이면) 소개·설정 → 홈
        home: const SplashPage(),
      ),
    );
  }
}

/// 지금 화면이 밝은지 어두운지를 [AppColors.dark]에 맞춰 놓는다.
/// 색을 돌려주는 getter(kBackground 등)는 이 값을 보고 색을 고른다.
/// 밝기나 테마 색이 바뀌면 아래의 모든 화면을 다시 그리게 한다(색을 상수처럼 쓰는 위젯은 스스로 다시 그리지 않으므로).
class _BrightnessSync extends StatefulWidget {
  final Widget child;
  const _BrightnessSync({required this.child});

  @override
  State<_BrightnessSync> createState() => _BrightnessSyncState();
}

class _BrightnessSyncState extends State<_BrightnessSync> {
  bool? _applied;
  int? _appliedAccent;

  void _rebuildAll(Element element) {
    element.markNeedsBuild();
    element.visitChildren(_rebuildAll);
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    AppColors.dark = dark;
    final accent = appAccent.value;
    if (_applied != null && (_applied != dark || _appliedAccent != accent)) {
      // 이번 그리기가 끝난 뒤 아래 화면 전체를 한 번 더 그린다
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        context.visitChildElements(_rebuildAll);
      });
    }
    _applied = dark;
    _appliedAccent = accent;
    return widget.child;
  }
}
