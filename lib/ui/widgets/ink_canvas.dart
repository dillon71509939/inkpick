// 필기 캔버스: 펜·손가락의 움직임을 획(좌표+시각)으로 모으고 화면에 그린다.
//
// 입력
//  - GestureDetector가 아니라 Listener를 쓴다. GestureDetector의 드래그는 손가락이 조금 움직인 뒤에야
//    시작으로 인정해서 획의 앞부분이 잘리고 점이 찍히지 않는다. Listener는 닿는 순간부터 그대로 받는다.
//  - 펜 전용 모드에서는 손가락 한 개로 스크롤한다. 손가락으로 쓰는 모드에서는 두 손가락으로 스크롤한다.
//  - 펜의 옆 버튼을 누른 채 그으면 지우개가 된다.
//
// 그리기(펜이 밀리지 않게 세 겹으로 나눈다)
//  - 바닥: 종이와 밑줄            → 줄 수나 쓰는 줄이 바뀔 때만 다시 그린다
//  - 가운데: 이미 끝난 획들       → 획 목록이 바뀔 때만 다시 그린다
//  - 맨 위: 지금 긋고 있는 획 하나 → 펜이 움직일 때마다 이것만 다시 그린다
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../models/models.dart';
import '../theme.dart';

/// 점들을 부드러운 곡선으로 잇는다(점과 점의 가운데를 지나는 2차 곡선).
Path buildInkPath(List<InkPoint> pts) {
  final path = Path();
  if (pts.isEmpty) return path;
  path.moveTo(pts.first.x, pts.first.y);
  if (pts.length < 3) {
    for (var i = 1; i < pts.length; i++) {
      path.lineTo(pts[i].x, pts[i].y);
    }
    return path;
  }
  for (var i = 1; i < pts.length - 1; i++) {
    final midX = (pts[i].x + pts[i + 1].x) / 2;
    final midY = (pts[i].y + pts[i + 1].y) / 2;
    path.quadraticBezierTo(pts[i].x, pts[i].y, midX, midY);
  }
  path.lineTo(pts.last.x, pts.last.y);
  return path;
}

/// 반투명한 색(형광펜)은 끝을 네모나게 그린다.
Paint inkPaint(int color, double width) => Paint()
  ..color = Color(color)
  ..strokeWidth = width
  ..strokeCap = ((color >> 24) & 0xFF) < 0xFF ? StrokeCap.square : StrokeCap.round
  ..strokeJoin = StrokeJoin.round
  ..style = PaintingStyle.stroke
  ..isAntiAlias = true;

class InkCanvas extends StatefulWidget {
  final List<InkStroke> strokes;
  final int revision; // 획 목록이 바뀔 때마다 1씩 늘어난다(끝난 획들을 다시 그릴지 판단)
  final double rowHeight;
  final int rowCount;
  final double? activeTop; // 지금 쓰고 있는 줄의 글씨 범위(옅게 표시)
  final double? activeBottom;
  final int penColor;
  final double penWidth;
  final bool eraser;
  final double eraserRadius;
  final bool penOnly; // true면 손가락은 스크롤, 펜만 필기
  final ValueChanged<InkStroke> onStrokeEnd;
  final ValueChanged<Offset> onErase;
  final ValueChanged<double> onScrollBy;
  final VoidCallback onStylusSeen;

  const InkCanvas({
    super.key,
    required this.strokes,
    required this.revision,
    required this.rowHeight,
    required this.rowCount,
    required this.activeTop,
    required this.activeBottom,
    required this.penColor,
    required this.penWidth,
    required this.eraser,
    this.eraserRadius = 14,
    required this.penOnly,
    required this.onStrokeEnd,
    required this.onErase,
    required this.onScrollBy,
    required this.onStylusSeen,
  });

  @override
  State<InkCanvas> createState() => _InkCanvasState();
}

class _InkCanvasState extends State<InkCanvas> {
  final ValueNotifier<int> _tick = ValueNotifier<int>(0); // 맨 위 겹을 다시 그리라는 신호
  final Set<int> _touches = <int>{}; // 지금 닿아 있는 손가락들

  List<InkPoint>? _current; // 지금 긋고 있는 획
  Offset? _eraserAt; // 지우개가 지나가는 자리(동그라미 표시)
  int? _pointer; // 추적 중인 손가락/펜 번호
  bool _pointerIsTouch = false;
  bool _scrolling = false; // 손가락 하나로 스크롤 중(펜 전용 모드)
  bool _erasing = false;
  bool _twoFinger = false; // 두 손가락 스크롤 중

  int _now() => DateTime.now().millisecondsSinceEpoch;

  @override
  void dispose() {
    _tick.dispose();
    super.dispose();
  }

  void _repaintLive() => _tick.value++;

  /// 긋던 획을 버린다(두 번째 손가락이 닿았거나 펜이 끼어든 경우).
  void _cancelCurrent() {
    _current = null;
    _eraserAt = null;
    _scrolling = false;
    _erasing = false;
    _repaintLive();
  }

  void _down(PointerDownEvent e) {
    final isStylus = e.kind == PointerDeviceKind.stylus || e.kind == PointerDeviceKind.invertedStylus;
    final isTouch = e.kind == PointerDeviceKind.touch;
    if (isTouch) _touches.add(e.pointer);
    if (isStylus) widget.onStylusSeen();

    if (_twoFinger) return; // 두 손가락 스크롤 중에는 새 입력을 받지 않는다
    if (_pointer != null) {
      if (isStylus && _pointerIsTouch) {
        _cancelCurrent(); // 손바닥이 먼저 닿아 있어도 펜이 우선
      } else if (isTouch && _pointerIsTouch && !widget.penOnly) {
        // 손가락으로 쓰다가 두 번째 손가락이 닿으면 → 두 손가락 스크롤
        _cancelCurrent();
        _pointer = null;
        _twoFinger = true;
        return;
      } else {
        return; // 그 밖의 추가 입력은 무시
      }
    }

    _pointer = e.pointer;
    _pointerIsTouch = isTouch;
    _scrolling = false;
    _erasing = false;

    if (widget.penOnly && isTouch) {
      _scrolling = true;
      return;
    }
    final sideButton = e.kind == PointerDeviceKind.stylus && (e.buttons & kSecondaryButton) != 0;
    if (widget.eraser || e.kind == PointerDeviceKind.invertedStylus || sideButton) {
      _erasing = true;
      _eraserAt = e.localPosition;
      widget.onErase(e.localPosition);
      _repaintLive();
      return;
    }
    _current = <InkPoint>[InkPoint(e.localPosition.dx, e.localPosition.dy, _now())];
    _repaintLive();
  }

  void _move(PointerMoveEvent e) {
    if (_twoFinger) {
      if (_touches.contains(e.pointer)) widget.onScrollBy(-e.delta.dy / 2);
      return;
    }
    if (e.pointer != _pointer) return;
    if (_scrolling) {
      widget.onScrollBy(-e.delta.dy);
      return;
    }
    if (_erasing) {
      _eraserAt = e.localPosition;
      widget.onErase(e.localPosition);
      _repaintLive();
      return;
    }
    final cur = _current;
    if (cur == null) return;
    final last = cur.last;
    final dx = e.localPosition.dx - last.x;
    final dy = e.localPosition.dy - last.y;
    if (dx * dx + dy * dy < 0.25) return; // 거의 안 움직였으면 점을 더하지 않는다
    cur.add(InkPoint(e.localPosition.dx, e.localPosition.dy, _now()));
    _repaintLive();
  }

  void _up(int pointer) {
    _touches.remove(pointer);
    if (_twoFinger) {
      if (_touches.isEmpty) _twoFinger = false;
      return;
    }
    if (pointer != _pointer) return;
    _pointer = null;
    final cur = _current;
    _current = null;
    _eraserAt = null;
    final wasDrawing = !_scrolling && !_erasing;
    _scrolling = false;
    _erasing = false;
    _repaintLive();
    if (!wasDrawing || cur == null || cur.isEmpty) return;
    if (cur.length == 1) {
      // 톡 찍은 점도 획으로 남도록 아주 짧은 선으로 만든다
      final p = cur.first;
      cur.add(InkPoint(p.x + 0.5, p.y + 0.5, p.t + 1));
    }
    widget.onStrokeEnd(InkStroke(cur, color: widget.penColor, width: widget.penWidth));
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _down,
      onPointerMove: _move,
      onPointerUp: (PointerUpEvent e) => _up(e.pointer),
      onPointerCancel: (PointerCancelEvent e) => _up(e.pointer),
      child: Stack(
        fit: StackFit.expand,
        children: [
          CustomPaint(
            painter: _PagePainter(
              rowHeight: widget.rowHeight,
              rowCount: widget.rowCount,
              activeTop: widget.activeTop,
              activeBottom: widget.activeBottom,
            ),
          ),
          RepaintBoundary(
            child: CustomPaint(
              isComplex: true,
              painter: _StrokesPainter(strokes: widget.strokes, revision: widget.revision),
            ),
          ),
          RepaintBoundary(
            child: CustomPaint(
              painter: _LivePainter(state: this, repaint: _tick),
            ),
          ),
        ],
      ),
    );
  }
}

/// 바닥 겹: 종이, 쓰는 줄 표시, 밑줄
class _PagePainter extends CustomPainter {
  final double rowHeight;
  final int rowCount;
  final double? activeTop;
  final double? activeBottom;

  _PagePainter({
    required this.rowHeight,
    required this.rowCount,
    required this.activeTop,
    required this.activeBottom,
  });

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = kPaper);
    final top = activeTop;
    final bottom = activeBottom;
    if (top != null && bottom != null) {
      canvas.drawRect(
        Rect.fromLTRB(0, top - 6, size.width, bottom + 6),
        Paint()..color = Color(0x0E2E75B6),
      );
    }
    final rule = Paint()
      ..color = kPaperRule
      ..strokeWidth = 1;
    for (var i = 1; i <= rowCount; i++) {
      final y = i * rowHeight;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), rule);
    }
    // 왼쪽 여백선(공책 느낌 + 줄의 시작 위치 안내)
    canvas.drawLine(
      Offset(28, 0),
      Offset(28, size.height),
      Paint()
        ..color = Color(0x33C0392B)
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(covariant _PagePainter old) =>
      old.rowHeight != rowHeight ||
      old.rowCount != rowCount ||
      old.activeTop != activeTop ||
      old.activeBottom != activeBottom;
}

/// 가운데 겹: 이미 끝난 획들. 획마다 만든 곡선(Path)을 기억해 두고 다시 쓴다.
class _StrokesPainter extends CustomPainter {
  static final Expando<Path> _paths = Expando<Path>('inkPath');

  final List<InkStroke> strokes;
  final int revision;

  _StrokesPainter({required this.strokes, required this.revision});

  @override
  void paint(Canvas canvas, Size size) {
    // 형광펜을 먼저 깔고 그 위에 펜 글씨를 그린다(나중에 그은 형광펜이 글씨를 가리지 않게)
    for (final highlighter in <bool>[true, false]) {
      for (final s in strokes) {
        if (s.points.isEmpty || s.isHighlighter != highlighter) continue;
        final path = _paths[s] ??= buildInkPath(s.points);
        canvas.drawPath(path, inkPaint(s.color, s.width));
      }
    }
  }

  @override
  bool shouldRepaint(covariant _StrokesPainter old) => old.revision != revision || !identical(old.strokes, strokes);
}

/// 맨 위 겹: 지금 긋고 있는 획과 지우개 표시
class _LivePainter extends CustomPainter {
  final _InkCanvasState state;

  _LivePainter({required this.state, required Listenable repaint}) : super(repaint: repaint);

  @override
  void paint(Canvas canvas, Size size) {
    final cur = state._current;
    if (cur != null && cur.isNotEmpty) {
      final w = state.widget.penWidth;
      if (cur.length == 1) {
        canvas.drawCircle(
          Offset(cur.first.x, cur.first.y),
          w / 2,
          Paint()..color = Color(state.widget.penColor),
        );
      } else {
        canvas.drawPath(buildInkPath(cur), inkPaint(state.widget.penColor, w));
      }
    }
    final at = state._eraserAt;
    if (at != null) {
      canvas.drawCircle(
        at,
        state.widget.eraserRadius,
        Paint()
          ..color = Color(0x33000000)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _LivePainter old) => true;
}

/// 미리보기에 쓸 획: 맨 위에서부터 몇 줄 높이까지만(노트 전체를 줄이면 알아볼 수 없다).
List<InkStroke> previewStrokes(Note n) {
  var first = double.infinity;
  for (final s in n.strokes) {
    if (s.points.isNotEmpty && s.minY < first) first = s.minY;
  }
  final limit = first + n.rowHeight * 4;
  return [
    for (final s in n.strokes)
      if (s.points.isNotEmpty && s.minY <= limit) s
  ];
}

/// 노트 목록에 쓰는 작은 필기 미리보기. 획 전체를 칸 크기에 맞게 줄여 그린다.
class InkThumbnail extends StatelessWidget {
  final List<InkStroke> strokes;
  final double size; // 높이(가로를 따로 주지 않으면 가로도 같다)
  final double? width;

  const InkThumbnail({super.key, required this.strokes, this.size = 52, this.width});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width ?? size,
      height: size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: kPaper,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: kPaperRule),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: CustomPaint(painter: _ThumbPainter(strokes)),
        ),
      ),
    );
  }
}

class _ThumbPainter extends CustomPainter {
  final List<InkStroke> strokes;

  _ThumbPainter(this.strokes);

  @override
  void paint(Canvas canvas, Size size) {
    if (strokes.isEmpty) return;
    var minX = double.infinity, minY = double.infinity, maxX = double.negativeInfinity, maxY = double.negativeInfinity;
    for (final s in strokes) {
      for (final p in s.points) {
        if (p.x < minX) minX = p.x;
        if (p.y < minY) minY = p.y;
        if (p.x > maxX) maxX = p.x;
        if (p.y > maxY) maxY = p.y;
      }
    }
    if (!minX.isFinite || !minY.isFinite) return;
    final w = (maxX - minX) < 1 ? 1.0 : (maxX - minX);
    final h = (maxY - minY) < 1 ? 1.0 : (maxY - minY);
    const pad = 5.0;
    final sx = (size.width - pad * 2) / w;
    final sy = (size.height - pad * 2) / h;
    final scale = sx < sy ? sx : sy;
    final dx = pad + (size.width - pad * 2 - w * scale) / 2 - minX * scale;
    final dy = pad + (size.height - pad * 2 - h * scale) / 2 - minY * scale;
    final paint = Paint()
      ..strokeWidth = 1.1
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true;
    for (final s in strokes) {
      if (s.points.isEmpty) continue;
      paint.color = Color(s.color);
      paint.strokeWidth = s.isHighlighter ? 4 : 1.1;
      final path = Path()..moveTo(s.points.first.x * scale + dx, s.points.first.y * scale + dy);
      // 미리보기는 작으므로 점을 건너뛰며 잇는다
      final step = s.points.length > 24 ? s.points.length ~/ 12 : 1;
      for (var i = step; i < s.points.length; i += step) {
        path.lineTo(s.points[i].x * scale + dx, s.points[i].y * scale + dy);
      }
      path.lineTo(s.points.last.x * scale + dx, s.points.last.y * scale + dy);
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _ThumbPainter old) => old.strokes.length != strokes.length;
}
