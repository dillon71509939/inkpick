// 처음 실행할 때 보이는 앱 소개(한 장)와 사용법(세 장).
// 사용법의 그림은 GIF 파일 대신 코드로 그려서 움직인다.
import 'package:flutter/material.dart';

import 'onboarding_page.dart';
import 'theme.dart';
import 'widgets/logo.dart';

/// 앱 소개 한 장. "시작하기"는 처음 설정으로, "사용법 먼저 보기"는 사용법 세 장으로 간다.
class IntroPage extends StatelessWidget {
  const IntroPage({super.key});

  void _start(BuildContext context) {
    Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => const OnboardingPage()));
  }

  void _tutorial(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext routeContext) => TutorialPage(
          onDone: () => Navigator.of(routeContext).pushAndRemoveUntil(
            MaterialPageRoute<void>(builder: (_) => const OnboardingPage()),
            (Route<dynamic> route) => false,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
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
                          const Row(
                            children: [InkPickLogo(size: 52), SizedBox(width: 12), InkPickWordmark()],
                          ),
                          const SizedBox(height: 28),
                          const Text(
                            '손으로 쓰면\n문서와 일정이 됩니다',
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
                            '필기는 그대로 하고, 정리와 일정 관리는 앱에 맡기세요.',
                            style: TextStyle(color: kOnNavyMuted, fontSize: 15, height: 1.6),
                          ),
                          const SizedBox(height: 28),
                          _feature(Icons.edit_outlined, '손글씨를 텍스트로', '악필도 AI가 문맥으로 고쳐 읽습니다'),
                          _feature(Icons.calendar_month_outlined, '필기 속 일정을 자동 등록', '과제, 시험, 휴강을 플래너와 캘린더에'),
                          _feature(Icons.article_outlined, '읽기 좋은 문서로 정리', '제목과 항목으로 정리하고 복사'),
                        ],
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const SizedBox(height: 24),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: kYellow,
                              foregroundColor: const Color(0xFF1B2C4F),
                              minimumSize: const Size.fromHeight(54),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                              textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                            ),
                            onPressed: () => _start(context),
                            child: const Text('시작하기'),
                          ),
                          TextButton(
                            style: TextButton.styleFrom(
                              foregroundColor: Colors.white,
                              minimumSize: const Size.fromHeight(48),
                            ),
                            onPressed: () => _tutorial(context),
                            child: const Text('사용법 먼저 보기'),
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

  static Widget _feature(IconData icon, String title, String body) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: kNavyLight, borderRadius: BorderRadius.circular(18)),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(color: kNavy, borderRadius: BorderRadius.circular(12)),
            child: Icon(icon, color: kYellow, size: 22),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(body, style: const TextStyle(color: kOnNavyMuted, fontSize: 13)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 사용법 세 장(필기 → 텍스트 변환 → 일정). 마지막 장의 "시작하기"나 "건너뛰기"를 누르면 [onDone]을 부른다.
class TutorialPage extends StatefulWidget {
  final VoidCallback onDone;
  final String doneLabel;

  const TutorialPage({super.key, required this.onDone, this.doneLabel = '시작하기'});

  @override
  State<TutorialPage> createState() => _TutorialPageState();
}

class _TutorialPageState extends State<TutorialPage> with SingleTickerProviderStateMixin {
  static const int _count = 3;
  final PageController _pages = PageController();
  late final AnimationController _anim; // 그림을 움직이는 시계(한 바퀴 3.6초, 계속 반복)
  int _page = 0;

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(vsync: this, duration: const Duration(milliseconds: 3600))..repeat();
  }

  @override
  void dispose() {
    _anim.dispose();
    _pages.dispose();
    super.dispose();
  }

  void _next() {
    if (_page >= _count - 1) {
      widget.onDone();
      return;
    }
    _pages.nextPage(duration: const Duration(milliseconds: 280), curve: Curves.easeOut);
  }

  void _onPage(int i) {
    setState(() => _page = i);
    _anim
      ..reset()
      ..repeat(); // 장을 넘기면 그림을 처음부터 다시 보여 준다
  }

  @override
  Widget build(BuildContext context) {
    final last = _page == _count - 1;
    // 사용법 화면은 그림이 밝은 종이 기준이라 어두운 화면 모드에서도 밝게 보여 준다
    return Theme(
      data: buildAppTheme(Brightness.light),
      child: _buildPage(last),
    );
  }

  Widget _buildPage(bool last) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 4, 24, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: 48,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: last
                          ? null
                          : TextButton(
                              onPressed: widget.onDone,
                              child: const Text('건너뛰기', style: TextStyle(color: kLightMuted)),
                            ),
                    ),
                  ),
                  Expanded(
                    child: PageView(
                      controller: _pages,
                      onPageChanged: _onPage,
                      children: [
                        _slide(
                          0,
                          '평소처럼 손으로 쓰세요',
                          '펜이나 손가락으로 공책에 쓰듯 필기합니다. 글씨가 반듯하지 않아도 괜찮습니다.',
                        ),
                        _slide(
                          1,
                          '악필도 텍스트로 바뀝니다',
                          '쓰고 잠시 멈추면 줄마다 글자로 바뀝니다. 잘못 읽힌 글자는 AI가 앞뒤 문맥을 보고 고칩니다.',
                        ),
                        _slide(
                          2,
                          '일정은 알아서 챙깁니다',
                          '필기에 과제, 시험, 휴강 같은 일정이 나오면 플래너와 캘린더에 넣고 알려 줍니다. 잘못 들어가면 바로 취소할 수 있습니다.',
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (var i = 0; i < _count; i++)
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          margin: const EdgeInsets.symmetric(horizontal: 3),
                          width: i == _page ? 22 : 6,
                          height: 6,
                          decoration: BoxDecoration(
                            color: i == _page ? kNavy : const Color(0xFFC9D0DA),
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: kNavy,
                      minimumSize: const Size.fromHeight(54),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                      textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                    onPressed: _next,
                    child: Text(last ? widget.doneLabel : '다음'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _slide(int index, String title, String body) {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: 300,
            child: AnimatedBuilder(
              animation: _anim,
              builder: (BuildContext context, Widget? child) {
                // 움직이지 않는 장은 다 그려진 상태로 둔다(넘기는 도중에 옆 장이 보일 때).
                final t = index == _page ? _anim.value : 1.0;
                if (index == 0) return _WriteArt(t);
                if (index == 1) return _ConvertArt(t);
                return _ScheduleArt(t);
              },
            ),
          ),
          const SizedBox(height: 32),
          Text(
            title,
            style: const TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
              height: 1.3,
              color: Color(0xFF111827),
            ),
          ),
          const SizedBox(height: 10),
          Text(body, style: const TextStyle(fontSize: 15, color: Color(0xFF4B5563), height: 1.6)),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}

/// 손글씨처럼 보이는 구불구불한 선. 가로 [width]만큼, [waves]번 굽이친다.
Path _scribble(double x, double y, double width, int waves, double amp) {
  final path = Path()..moveTo(x, y);
  final step = width / waves;
  for (var i = 0; i < waves; i++) {
    final x0 = x + step * i;
    final up = i.isEven ? -amp : amp;
    path.cubicTo(x0 + step * 0.35, y + up, x0 + step * 0.65, y - up, x0 + step, y + (i.isEven ? -2 : 2));
  }
  return path;
}

final Paint _inkPaint = Paint()
  ..color = const Color(0xFF1A1A1A)
  ..style = PaintingStyle.stroke
  ..strokeWidth = 3.2
  ..strokeCap = StrokeCap.round;

/// 1장: 줄 공책에 세 줄이 차례로 써진다.
class _WriteArt extends StatelessWidget {
  final double t;
  const _WriteArt(this.t);

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: kPaper,
        border: Border.all(color: kPaperRule),
        borderRadius: BorderRadius.circular(28),
      ),
      clipBehavior: Clip.antiAlias,
      child: CustomPaint(painter: _WritePainter(t), size: Size.infinite),
    );
  }
}

class _WritePainter extends CustomPainter {
  final double t;
  _WritePainter(this.t);

  @override
  void paint(Canvas canvas, Size size) {
    final rule = Paint()
      ..color = kPaperRule
      ..strokeWidth = 1;
    final rowH = size.height / 4;
    for (var i = 1; i < 4; i++) {
      canvas.drawLine(Offset(0, rowH * i), Offset(size.width, rowH * i), rule);
    }
    canvas.drawLine(const Offset(34, 0), Offset(34, size.height), Paint()..color = const Color(0xFFF0C9C5));

    final w = size.width - 56 - 40;
    final lines = <Path>[
      _scribble(56, rowH * 0.75, w, 8, 14),
      _scribble(56, rowH * 1.75, w * 0.72, 6, 12),
      _scribble(56, rowH * 2.75, w * 0.45, 4, 12),
    ];
    const starts = <double>[0.04, 0.3, 0.52];
    const ends = <double>[0.3, 0.52, 0.7];
    Offset? tip;
    for (var i = 0; i < lines.length; i++) {
      final p = span(t, starts[i], ends[i]);
      if (p <= 0) continue;
      final part = partialPath(lines[i], p);
      canvas.drawPath(part, _inkPaint);
      if (p < 1) {
        final metrics = part.computeMetrics().toList();
        if (metrics.isNotEmpty) {
          tip = metrics.last.getTangentForOffset(metrics.last.length)?.position;
        }
      }
    }
    // 쓰고 있는 동안에는 선 끝에 펜을 그린다.
    final at = tip;
    if (at != null) {
      canvas.save();
      canvas.translate(at.dx, at.dy);
      canvas.rotate(0.66);
      canvas.drawPath(
        Path()
          ..moveTo(0, 0)
          ..lineTo(-8, -20)
          ..lineTo(8, -20)
          ..close(),
        Paint()..color = kYellow,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(const Rect.fromLTWH(-8, -104, 16, 84), const Radius.circular(4)),
        Paint()..color = kNavy,
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_WritePainter old) => old.t != t;
}

/// 2장: 손글씨 → 인식 결과 → AI가 고친 결과
class _ConvertArt extends StatelessWidget {
  final double t;
  const _ConvertArt(this.t);

  @override
  Widget build(BuildContext context) {
    final arrow = span(t, 0.3, 0.42);
    final card = Curves.easeOut.transform(span(t, 0.4, 0.55));
    final fixed = t >= 0.7; // 여기부터 교정된 글자로 바뀐다
    return Container(
      decoration: BoxDecoration(color: kLightBackground, borderRadius: BorderRadius.circular(28)),
      padding: const EdgeInsets.all(22),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: 92,
            decoration: BoxDecoration(
              color: kPaper,
              border: Border.all(color: kPaperRule),
              borderRadius: BorderRadius.circular(16),
            ),
            child: CustomPaint(painter: _OneLinePainter(span(t, 0.02, 0.3))),
          ),
          const SizedBox(height: 12),
          Opacity(
            opacity: arrow,
            child: const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.arrow_downward, size: 18, color: kNavy),
                SizedBox(width: 8),
                Text('인식하고, AI가 문맥으로 교정', style: TextStyle(color: kNavy, fontSize: 12, fontWeight: FontWeight.w700)),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Opacity(
            opacity: card,
            child: Transform.translate(
              offset: Offset(0, 8 * (1 - card)),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 250),
                            layoutBuilder: (Widget? current, List<Widget> previous) =>
                                Align(alignment: Alignment.centerLeft, child: current),
                            child: Text(
                              fixed ? '담주 수 데구 과제' : '당주 수 데구 과재',
                              key: ValueKey<bool>(fixed),
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                                color: fixed ? const Color(0xFF111827) : kLightMuted,
                              ),
                            ),
                          ),
                        ),
                        Opacity(
                          opacity: fixed ? 1 : 0,
                          child: const Icon(Icons.auto_fix_high, size: 18, color: kNavy),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Opacity(
                      opacity: fixed ? 1 : 0,
                      child: const Text('교정 전: 당주 수 데구 과재', style: TextStyle(fontSize: 12, color: kLightMuted)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _OneLinePainter extends CustomPainter {
  final double t;
  _OneLinePainter(this.t);

  @override
  void paint(Canvas canvas, Size size) {
    final path = _scribble(22, size.height / 2 + 4, size.width - 44, 9, 16);
    canvas.drawPath(partialPath(path, t), _inkPaint);
  }

  @override
  bool shouldRepaint(_OneLinePainter old) => old.t != t;
}

/// 3장: 등록 알림이 내려오고, 달력의 그 날짜에 표시가 생긴다.
class _ScheduleArt extends StatelessWidget {
  final double t;
  const _ScheduleArt(this.t);

  @override
  Widget build(BuildContext context) {
    final chip = Curves.easeOutCubic.transform(span(t, 0.08, 0.3));
    final mark = Curves.easeOutBack.transform(span(t, 0.45, 0.65));
    const days = <String>['월', '화', '수', '목', '금', '토', '일'];
    const dates = <int>[30, 1, 2, 3, 4, 5, 6];
    return Container(
      decoration: BoxDecoration(color: kLightBackground, borderRadius: BorderRadius.circular(28)),
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Opacity(
            opacity: chip,
            child: Transform.translate(
              offset: Offset(0, -18 * (1 - chip)),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(color: kGreenDeep, borderRadius: BorderRadius.circular(18)),
                child: const Row(
                  children: [
                    Icon(Icons.check_circle, color: Colors.white, size: 22),
                    SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('일정을 등록했습니다', style: TextStyle(fontSize: 11, color: Color(0xFFD5EBDF))),
                          Text(
                            '12/2(수) 데이터구조 과제 제출',
                            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Colors.white),
                          ),
                        ],
                      ),
                    ),
                    Text('취소', style: TextStyle(fontSize: 13, color: Colors.white, fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(18)),
            child: Column(
              children: [
                const Text('2026년 12월', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                const SizedBox(height: 10),
                Row(
                  children: [
                    for (var i = 0; i < 7; i++)
                      Expanded(
                        child: Column(
                          children: [
                            Text(days[i], style: const TextStyle(fontSize: 11, color: kLightMuted)),
                            const SizedBox(height: 6),
                            Container(
                              width: 28,
                              height: 28,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: i == 2 ? kNavy.withValues(alpha: mark.clamp(0.0, 1.0)) : null,
                                shape: BoxShape.circle,
                              ),
                              child: Text(
                                '${dates[i]}',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: i == 2 ? FontWeight.w800 : FontWeight.w400,
                                  color: i == 2 && mark > 0.5 ? Colors.white : const Color(0xFF111827),
                                ),
                              ),
                            ),
                            const SizedBox(height: 3),
                            Transform.scale(
                              scale: i == 2 ? mark.clamp(0.0, 1.3) : 0,
                              child: Container(
                                width: 5,
                                height: 5,
                                decoration: const BoxDecoration(color: kBlue, shape: BoxShape.circle),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
