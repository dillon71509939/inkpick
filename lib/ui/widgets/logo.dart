// 잉크픽 로고(펜으로 쓴 선 + 노란 형광펜 줄)와 그리는 애니메이션.
// GIF 파일을 쓰지 않고 코드로 직접 그린다: 용량이 늘지 않고 어떤 화면 크기에서도 선명하다.
import 'dart:ui' show PathMetric;

import 'package:flutter/material.dart';

const Color kYellow = Color(0xFFFFC43D);
const Color kNavyLight = Color(0xFF2B4A80);

/// [path]의 앞에서부터 [t](0~1) 비율만큼만 잘라 낸다. 선이 그려지는 효과에 쓴다.
Path partialPath(Path path, double t) {
  if (t >= 1) return path;
  final out = Path();
  if (t <= 0) return out;
  var total = 0.0;
  final metrics = path.computeMetrics().toList();
  for (final PathMetric m in metrics) {
    total += m.length;
  }
  var remain = total * t;
  for (final PathMetric m in metrics) {
    if (remain <= 0) break;
    final len = remain < m.length ? remain : m.length;
    out.addPath(m.extractPath(0, len), Offset.zero);
    remain -= len;
  }
  return out;
}

/// 구간 [a, b]에서 0→1로 변하는 값(구간 밖에서는 0 또는 1).
double span(double t, double a, double b) {
  if (t <= a) return 0;
  if (t >= b) return 1;
  return (t - a) / (b - a);
}

/// 로고 한 칸. [ink]는 펜 선이 그려진 정도, [bar]는 노란 줄이 뻗은 정도(둘 다 0~1).
class InkPickLogo extends StatelessWidget {
  final double size;
  final double ink;
  final double bar;

  const InkPickLogo({super.key, this.size = 52, this.ink = 1, this.bar = 1});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: DecoratedBox(
        decoration: BoxDecoration(color: kNavyLight, borderRadius: BorderRadius.circular(size * 0.27)),
        child: CustomPaint(painter: _LogoPainter(ink, bar)),
      ),
    );
  }
}

class _LogoPainter extends CustomPainter {
  final double ink;
  final double bar;

  _LogoPainter(this.ink, this.bar);

  @override
  void paint(Canvas canvas, Size size) {
    // 시안의 34×34 좌표를 칸 크기에 맞춘다(둘레에 여백을 둔다).
    final s = size.width * 0.66 / 34;
    canvas.save();
    canvas.translate(size.width * 0.17, size.height * 0.17);
    canvas.scale(s);

    if (bar > 0) {
      final w = 19 * Curves.easeOutCubic.transform(bar);
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(5, 17, w, 7), const Radius.circular(3.5)),
        Paint()..color = kYellow,
      );
    }
    if (ink > 0) {
      final path = Path()
        ..moveTo(6, 11)
        ..cubicTo(9, 6, 11, 16, 14, 11)
        ..cubicTo(17, 6, 19, 15, 22, 10)
        ..cubicTo(25, 5, 26, 13, 28, 10);
      canvas.drawPath(
        partialPath(path, ink),
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.6
          ..strokeCap = StrokeCap.round,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_LogoPainter old) => old.ink != ink || old.bar != bar;
}

/// 앱 이름 글자. 로고 옆이나 아래에 쓴다.
class InkPickWordmark extends StatelessWidget {
  final double fontSize;
  const InkPickWordmark({super.key, this.fontSize = 22});

  @override
  Widget build(BuildContext context) {
    return Text(
      '잉크픽',
      style: TextStyle(color: Colors.white, fontSize: fontSize, fontWeight: FontWeight.w800, letterSpacing: -0.3),
    );
  }
}

/// 남색 배경 화면에서 같이 쓰는 색
const Color kOnNavyMuted = Color(0xFFC9D6EE);
