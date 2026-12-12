// 앱을 켜면 처음 보이는 화면. 로고가 그려지는 동안 저장소를 열고, 끝나면 다음 화면으로 넘어간다.
import 'package:flutter/material.dart';

import '../db/app_database.dart';
import 'home_shell.dart';
import '../services/sync_service.dart';
import 'intro_page.dart';
import 'login_page.dart';
import 'theme.dart';
import 'widgets/logo.dart';

class SplashPage extends StatefulWidget {
  const SplashPage({super.key});

  @override
  State<SplashPage> createState() => _SplashPageState();
}

class _SplashPageState extends State<SplashPage> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool? _onboarded;
  bool _loginSkipped = false; // "로그인 없이 써 보기"를 고른 적이 있는가
  String? _error;
  bool _animationDone = false;
  bool _left = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 1500));
    _controller.addStatusListener((AnimationStatus status) {
      if (status == AnimationStatus.completed) {
        _animationDone = true;
        _leaveIfReady();
      }
    });
    _controller.forward();
    _check();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    try {
      final semester = await AppDatabase.instance.getSemester();
      _loginSkipped = (await AppDatabase.instance.getSetting('login_skipped')) == '1';
      _onboarded = semester != null;
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
      return;
    }
    _leaveIfReady();
  }

  /// 애니메이션도 끝나고 저장소도 열렸을 때만 넘어간다.
  void _leaveIfReady() {
    final done = _onboarded;
    if (_left || !_animationDone || done == null || !mounted) return;
    _left = true;
    Navigator.of(context).pushReplacement(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 350),
        pageBuilder: (_, __, ___) {
          final Widget next = done ? const HomeShell() : const IntroPage();
          // 로그인이 안 돼 있으면 로그인 화면을 먼저 보인다("로그인 없이 써 보기"를 고른 적이 있으면 건너뛴다)
          return (SyncService.instance.signedIn || _loginSkipped) ? next : LoginPage(next: next);
        },
        transitionsBuilder: (_, Animation<double> a, __, Widget child) => FadeTransition(opacity: a, child: child),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    if (error != null) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('저장소를 열지 못했습니다.\n$error', textAlign: TextAlign.center),
          ),
        ),
      );
    }
    return Scaffold(
      backgroundColor: kNavy,
      body: Center(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (BuildContext context, Widget? child) {
            final t = _controller.value;
            // 순서: 칸이 커지며 나타남 → 펜 선이 그려짐 → 노란 줄이 뻗음 → 이름이 올라옴
            final pop = Curves.easeOutBack.transform(span(t, 0, 0.28));
            final ink = Curves.easeInOut.transform(span(t, 0.18, 0.6));
            final bar = span(t, 0.5, 0.74);
            final name = Curves.easeOut.transform(span(t, 0.66, 0.92));
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Opacity(
                  opacity: span(t, 0, 0.15),
                  child: Transform.scale(
                    scale: 0.6 + 0.4 * pop,
                    child: InkPickLogo(size: 104, ink: ink, bar: bar),
                  ),
                ),
                const SizedBox(height: 20),
                Opacity(
                  opacity: name,
                  child: Transform.translate(
                    offset: Offset(0, 10 * (1 - name)),
                    child: const InkPickWordmark(fontSize: 30),
                  ),
                ),
                const SizedBox(height: 6),
                Opacity(
                  opacity: name,
                  child: const Text('손으로 쓰면 문서와 일정이 됩니다', style: TextStyle(color: kOnNavyMuted, fontSize: 14)),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
