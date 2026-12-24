// 로그인 화면. 앱을 켰는데 로그인이 안 돼 있으면 로고 화면 다음에 이 화면이 먼저 나온다.
// 로그인하면 노트가 서버에 올라가 웹과 다른 기기에서 같은 노트를 볼 수 있다.
// 인터넷이 없거나 서버가 꺼져 있을 때를 위해 "로그인 없이 써 보기"를 작게 둔다(나중에 설정에서 로그인할 수 있다).
import 'package:flutter/material.dart';

import '../db/app_database.dart';
import '../services/sync_service.dart';
import 'theme.dart';
import 'widgets/logo.dart';

class LoginPage extends StatefulWidget {
  /// 로그인하거나 건너뛴 뒤에 갈 화면
  final Widget next;

  const LoginPage({super.key, required this.next});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  bool _busy = false;
  String? _error;

  void _leave() {
    Navigator.of(context).pushReplacement(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 300),
        pageBuilder: (_, __, ___) => widget.next,
        transitionsBuilder: (_, Animation<double> a, __, Widget child) => FadeTransition(opacity: a, child: child),
      ),
    );
  }

  Future<void> _signIn() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await SyncService.instance.signInWithGoogle();
    if (!mounted) return;
    if (error == null) {
      _leave();
    } else {
      setState(() {
        _busy = false;
        _error = error;
      });
    }
  }

  Future<void> _skip() async {
    // 건너뛴 것을 기억해 다음에 켤 때 다시 묻지 않는다. 설정 > 계정과 동기화에서 언제든 로그인할 수 있다.
    await AppDatabase.instance.setSetting('login_skipped', '1');
    if (!mounted) return;
    _leave();
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    return Scaffold(
      backgroundColor: kNavy,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints box) => SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 40, 24, 20),
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: box.maxHeight - 60),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Row(children: [InkPickLogo(size: 52), SizedBox(width: 12), InkPickWordmark()]),
                          const SizedBox(height: 28),
                          const Text(
                            '어디서나\n같은 노트',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 30,
                              fontWeight: FontWeight.w800,
                              height: 1.35,
                              letterSpacing: -0.6,
                            ),
                          ),
                          const SizedBox(height: 10),
                          const Text(
                            '로그인하면 여기서 쓴 필기가 웹(memo.eskr.co.kr)과 다른 기기에 그대로 나타납니다. 웹에서 고친 것도 바로 돌아옵니다.',
                            style: TextStyle(color: kOnNavyMuted, fontSize: 15, height: 1.6),
                          ),
                        ],
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const SizedBox(height: 32),
                          if (error != null)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: Text(
                                error,
                                textAlign: TextAlign.center,
                                style: const TextStyle(color: Color(0xFFFFB4A8), fontSize: 14, height: 1.5),
                              ),
                            ),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: Colors.white,
                              foregroundColor: kNavy,
                              disabledBackgroundColor: Colors.white70,
                              minimumSize: const Size.fromHeight(54),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                              textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                            ),
                            onPressed: _busy ? null : _signIn,
                            child: _busy
                                ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                                : const Text('Google 계정으로 로그인'),
                          ),
                          const SizedBox(height: 10),
                          const Text(
                            '비밀번호를 따로 만들지 않습니다. 이 기기에 있던 노트도 함께 올라갑니다.\n로그인하면 이용약관과 개인정보 처리방침(설정 > 앱 정보)에 동의한 것으로 봅니다.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: kOnNavyMuted, fontSize: 12.5, height: 1.5),
                          ),
                          const SizedBox(height: 8),
                          TextButton(
                            onPressed: _busy ? null : _skip,
                            style: TextButton.styleFrom(foregroundColor: kOnNavyMuted),
                            child: const Text('로그인 없이 써 보기'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
