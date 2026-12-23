// 필기 캔버스: 펜·손가락의 움직임을 획(좌표+시각)으로 모으고 화면에 그린다.
//
// 입력
//  - GestureDetector가 아니라 Listener를 쓴다. GestureDetector의 드래그는 손가락이 조금 움직인 뒤에야
//    시작으로 인정해서 획의 앞부분이 잘리고 점이 찍히지 않는다. Listener는 닿는 순간부터 그대로 받는다.
//  - 펜 전용 모드에서는 손가락 한 개로 스크롤한다. 손가락으로 쓰는 모드에서는 두 손가락으로 스크롤한다.
//  - 어느 모드에서든 두 손가락을 벌리거나 오므리면 종이가 커지거나 작아진다.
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
/// 색은 지금 화면에 맞춰 그린다(어두운 종이에서는 검은 펜을 밝게).
Paint inkPaint(int color, double width) => Paint()
  ..color = Color(displayInk(color))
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
  final String paper; // 종이 모양: lined / grid / plain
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
  final ValueChanged<double>? onScrollXBy; // 좌우로 밀기(확대했을 때)
  final VoidCallback onStylusSeen;

  /// 있으면 필기 대신 "누른 자리"를 알려 준다(녹음을 들으며 글씨를 눌러 그때로 가는 모드). 밀면 스크롤이다.
  final ValueChanged<Offset>? onTap;

  /// 두 손가락을 벌리거나 오므릴 때: (배율 변화, 두 손가락의 가운데(화면 좌표), 가운데가 움직인 거리)
  final void Function(double factor, Offset focal, Offset pan)? onPinch;

  /// 종이 바로 위, 필기 아래에 놓을 것들(붙인 그림). Stack의 자식으로 들어가므로 Positioned로 자리를 준다.
  final List<Widget> underlay;

  const InkCanvas({
    super.key,
    required this.strokes,
    required this.revision,
    required this.rowHeight,
    required this.rowCount,
    this.paper = 'lined',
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
    this.onPinch,
    this.onScrollXBy,
    this.onTap,
    this.underlay = const <Widget>[],
  });

  @override
  State<InkCanvas> createState() => _InkCanvasState();
}

class _InkCanvasState extends State<InkCanvas> {
  final ValueNotifier<int> _tick = ValueNotifier<int>(0); // 맨 위 겹을 다시 그리라는 신호
  final Map<int, Offset> _touches = <int, Offset>{}; // 지금 닿아 있는 손가락들과 그 자리(화면 좌표)

  List<InkPoint>? _current; // 지금 긋고 있는 획
  Offset? _eraserAt; // 지우개가 지나가는 자리(동그라미 표시)
  int? _pointer; // 추적 중인 손가락/펜 번호
  bool _pointerIsTouch = false;
  bool _scrolling = false; // 손가락 하나로 스크롤 중(펜 전용 모드)
  bool _erasing = false;
  Offset? _tapAt; // 누르기 모드에서 처음 닿은 자리(종이 좌표)
  double _tapMoved = 0; // 닿은 뒤 움직인 거리(많이 움직였으면 누른 것이 아니라 민 것)
  bool _twoFinger = false; // 두 손가락으로 밀거나 확대하는 중
  double? _pinchStart; // 두 손가락이 닿았을 때의 손가락 사이 거리
  bool _pinching = false; // 손가락 사이 거리가 충분히 달라져서 확대·축소로 보기 시작했는가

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
    if (isTouch) _touches[e.pointer] = e.position;
    if (isStylus) widget.onStylusSeen();

    if (_twoFinger) {
      if (!isStylus) return; // 두 손가락으로 미는 중에는 다른 손가락 입력을 받지 않는다
      _twoFinger = false; // 손바닥 두 군데가 닿아 있어도 펜이 닿으면 펜이 우선
    }
    if (_pointer != null) {
      if (isStylus && _pointerIsTouch) {
        _cancelCurrent(); // 손바닥이 먼저 닿아 있어도 펜이 우선
      } else if (isTouch && _pointerIsTouch) {
        // 손가락 하나가 닿아 있는데 두 번째 손가락이 닿으면 → 두 손가락으로 밀기·확대·축소
        _cancelCurrent();
        _pointer = null;
        _twoFinger = true;
        _pinchStart = null;
        _pinching = false;
        return;
      } else {
        return; // 그 밖의 추가 입력은 무시
      }
    }

    _pointer = e.pointer;
    _pointerIsTouch = isTouch;
    _scrolling = false;
    _erasing = false;
    _tapAt = null;

    if (widget.onTap != null) {
      // 누르기 모드: 긋지 않는다. 그대로 떼면 누른 것, 밀면 스크롤
      _tapAt = e.localPosition;
      _tapMoved = 0;
      _scrolling = true;
      return;
    }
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
      if (!_touches.containsKey(e.pointer)) return;
      // 화면 좌표로 계산한다(종이 좌표는 확대하는 동안 배율이 바뀌어서 쓸 수 없다)
      final before = _twoFingerState();
      _touches[e.pointer] = e.position;
      final after = _twoFingerState();
      if (before == null || after == null) return;
      final pan = after.$1 - before.$1;
      final pinch = widget.onPinch;
      if (pinch != null) {
        // 두 손가락으로 그냥 밀 때 손가락 사이가 조금씩 흔들려도 확대되지 않게,
        // 처음 거리에서 8% 넘게 달라진 뒤부터만 확대·축소로 본다
        final start = _pinchStart ??= before.$2;
        var factor = 1.0;
        if (_pinching) {
          factor = before.$2 < 1 ? 1.0 : after.$2 / before.$2;
        } else if (start > 1 && (after.$2 / start - 1).abs() > 0.08) {
          _pinching = true;
        }
        pinch(factor, after.$1, pan);
      } else {
        widget.onScrollBy(-pan.dy);
      }
      return;
    }
    if (_touches.containsKey(e.pointer)) _touches[e.pointer] = e.position;
    if (e.pointer != _pointer) return;
    if (_scrolling) {
      _tapMoved += e.delta.distance;
      widget.onScrollBy(-e.delta.dy);
      widget.onScrollXBy?.call(-e.delta.dx);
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

  /// 두 손가락의 (가운데, 사이 거리). 닿은 손가락이 둘이 아니면 null.
  (Offset, double)? _twoFingerState() {
    if (_touches.length != 2) return null;
    final a = _touches.values.first;
    final b = _touches.values.last;
    return ((a + b) / 2, (a - b).distance);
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
    final tapAt = _tapAt;
    _tapAt = null;
    if (tapAt != null && _tapMoved < 12) widget.onTap?.call(tapAt);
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
              paper: widget.paper,
              dark: AppColors.dark,
              activeTop: widget.activeTop,
              activeBottom: widget.activeBottom,
            ),
          ),
          ...widget.underlay,
          RepaintBoundary(
            child: CustomPaint(
              isComplex: true,
              painter: _StrokesPainter(strokes: widget.strokes, revision: widget.revision, dark: AppColors.dark),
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

/// 종이 모양에 맞는 선(줄, 격자, 점)을 그린다. 필기 화면과 종이 모양 고르는 창의 미리보기가 같이 쓴다.
void paintPaperRules(Canvas canvas, Size size, String paper, double rowHeight, Color color) {
  final (h, v, dots) = paperSpacing(paper, rowHeight);
  final rule = Paint()
    ..color = color
    ..strokeWidth = 1;
  if (h > 0) {
    for (var y = h; y < size.height; y += h) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), rule);
    }
  }
  if (v > 0) {
    for (var x = v; x < size.width; x += v) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), rule);
    }
  }
  if (dots > 0) {
    final dot = Paint()..color = color;
    for (var y = dots; y < size.height; y += dots) {
      for (var x = dots; x < size.width; x += dots) {
        canvas.drawCircle(Offset(x, y), 1.2, dot);
      }
    }
  }
}

/// 종이 모양 미리보기(고르는 창의 작은 그림)
class PaperPreview extends StatelessWidget {
  final String paper;
  const PaperPreview({super.key, required this.paper});

  @override
  Widget build(BuildContext context) => CustomPaint(painter: _PaperPreviewPainter(paper, AppColors.dark));
}

class _PaperPreviewPainter extends CustomPainter {
  final String paper;
  final bool dark;
  _PaperPreviewPainter(this.paper, this.dark);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = kNotePaper);
    // 작은 그림에서도 모양이 구분되게 줄 간격을 20으로 잡는다. 선은 조금 진하게
    paintPaperRules(canvas, size, paper, 20, Color.lerp(kNoteRule, kMuted, 0.45)!);
  }

  @override
  bool shouldRepaint(covariant _PaperPreviewPainter old) => old.paper != paper || old.dark != dark;
}

/// 바닥 겹: 종이, 쓰는 줄 표시, 밑줄(또는 모눈)
class _PagePainter extends CustomPainter {
  final double rowHeight;
  final int rowCount;
  final String paper;
  final bool dark; // 화면 밝기가 바뀌면 다시 그리려고 들고 있다
  final double? activeTop;
  final double? activeBottom;

  _PagePainter({
    required this.rowHeight,
    required this.rowCount,
    required this.paper,
    required this.dark,
    required this.activeTop,
    required this.activeBottom,
  });

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = kNotePaper);
    final top = activeTop;
    final bottom = activeBottom;
    if (top != null && bottom != null) {
      canvas.drawRect(
        Rect.fromLTRB(0, top - 6, size.width, bottom + 6),
        Paint()..color = Color(dark ? 0x162E75B6 : 0x0E2E75B6),
      );
    }
    paintPaperRules(canvas, size, paper, rowHeight, kNoteRule);
    if (paper == 'lined') {
      // 왼쪽 여백선(공책 느낌 + 줄의 시작 위치 안내)
      canvas.drawLine(
        Offset(28, 0),
        Offset(28, size.height),
        Paint()
          ..color = Color(dark ? 0x44E57368 : 0x33C0392B)
          ..strokeWidth = 1,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _PagePainter old) =>
      old.rowHeight != rowHeight ||
      old.rowCount != rowCount ||
      old.paper != paper ||
      old.dark != dark ||
      old.activeTop != activeTop ||
      old.activeBottom != activeBottom;
}

/// 가운데 겹: 이미 끝난 획들. 획마다 만든 곡선(Path)을 기억해 두고 다시 쓴다.
class _StrokesPainter extends CustomPainter {
  static final Expando<Path> _paths = Expando<Path>('inkPath');

  final List<InkStroke> strokes;
  final int revision;
  final bool dark;

  _StrokesPainter({required this.strokes, required this.revision, required this.dark});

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
  bool shouldRepaint(covariant _StrokesPainter old) =>
      old.revision != revision || old.dark != dark || !identical(old.strokes, strokes);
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
          Paint()..color = Color(displayInk(state.widget.penColor)),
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
          ..color = Color(AppColors.dark ? 0x66FFFFFF : 0x33000000)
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
          color: kNotePaper,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: kNoteRule),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: CustomPaint(painter: _ThumbPainter(strokes, AppColors.dark)),
        ),
      ),
    );
  }
}

class _ThumbPainter extends CustomPainter {
  final List<InkStroke> strokes;
  final bool dark;

  _ThumbPainter(this.strokes, this.dark);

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
      paint.color = Color(displayInk(s.color));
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
  bool shouldRepaint(covariant _ThumbPainter old) => old.strokes.length != strokes.length || old.dark != dark;
}
