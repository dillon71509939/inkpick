import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../util/list_continue.dart';
import '../theme.dart';

/// 도구 줄의 펜·형광펜 버튼. 펜 모양 그림을 지금 고른 색으로 칠해 보여 준다.
///
/// - 펜: 끝이 뾰족한 펜. 몸통이 펜 색.
/// - 형광펜: 끝이 납작하고 굵은 펜. 몸통이 형광펜 색이고 아래에 그은 자국이 있다.
/// - 쓰는 중이면 바탕이 칠해지고 작은 ▾가 붙는다(한 번 더 누르면 색 목록이 내려온다는 표시).
class PenToolButton extends StatelessWidget {
  final bool marker; // true면 형광펜
  final Color color; // 몸통에 칠할 색
  final bool active; // 지금 이 도구를 쓰는 중인가
  final String tooltip;
  final VoidCallback onTap;

  const PenToolButton({
    super.key,
    required this.marker,
    required this.color,
    required this.active,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        selected: active,
        label: marker ? '형광펜' : '펜',
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Container(
            margin: EdgeInsets.symmetric(horizontal: 2),
            padding: EdgeInsets.fromLTRB(7, 5, active ? 1 : 7, 5),
            decoration: BoxDecoration(
              color: active ? kSelectedBg : null,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: active ? kPrimaryFg : Colors.transparent, width: 1.4),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 26,
                  height: 26,
                  child: CustomPaint(painter: _PenShapePainter(marker: marker, color: color, outline: kText)),
                ),
                if (active) Icon(Icons.arrow_drop_down, size: 16, color: kPrimaryFg),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 비스듬히 누운 펜을 그린다. 26x26 칸 기준.
class _PenShapePainter extends CustomPainter {
  final bool marker;
  final Color color;
  final Color outline;

  _PenShapePainter({required this.marker, required this.color, required this.outline});

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 26;
    canvas.save();
    canvas.scale(s);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..strokeJoin = StrokeJoin.round
      ..color = outline;
    final fill = Paint()..color = color;

    if (marker) {
      // 종이에 그은 형광펜 자국
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(2, 20.5, 22, 4), Radius.circular(1.5)),
        Paint()..color = color.withValues(alpha: 0.55),
      );
    }

    // 펜을 45도 눕힌다: 끝이 왼쪽 아래를 향한다
    canvas.translate(13, marker ? 11 : 13);
    canvas.rotate(math.pi / 4);
    final w = marker ? 8.0 : 5.6; // 몸통 굵기
    final body = RRect.fromRectAndRadius(Rect.fromLTWH(-w / 2, -11, w, 14), Radius.circular(1.6));
    canvas.drawRRect(body, fill);
    canvas.drawRRect(body, line);
    final tip = Path();
    if (marker) {
      // 납작한 끝
      tip
        ..moveTo(-w / 2 + 1, 3)
        ..lineTo(w / 2 - 1, 3)
        ..lineTo(w / 2 - 2.2, 8)
        ..lineTo(-w / 2 + 2.2, 8)
        ..close();
    } else {
      // 뾰족한 끝
      tip
        ..moveTo(-w / 2, 3)
        ..lineTo(w / 2, 3)
        ..lineTo(0, 9.5)
        ..close();
    }
    canvas.drawPath(tip, Paint()..color = marker ? color : outline.withValues(alpha: 0.25));
    canvas.drawPath(tip, line);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PenShapePainter old) => old.marker != marker || old.color != color || old.outline != outline;
}

/// 버튼 바로 아래에 내려오는 색 목록. 고른 색을 돌려주고, 바깥을 누르면 null.
///
/// [anchor]는 색 목록을 붙일 버튼의 BuildContext, [swatch]는 색 하나를 화면에 칠할 때의 색(다크 모드 보정 등).
Future<int?> showColorDropdown({
  required BuildContext anchor,
  required List<int> colors,
  required int selected,
  required Color Function(int color) swatch,
  required bool square,
  String? note,
}) {
  final box = anchor.findRenderObject() as RenderBox;
  final overlay = Overlay.of(anchor).context.findRenderObject() as RenderBox;
  final position = RelativeRect.fromRect(
    Rect.fromPoints(
      box.localToGlobal(box.size.bottomLeft(Offset.zero), ancestor: overlay),
      box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay),
    ),
    Offset.zero & overlay.size,
  );
  return showMenu<int>(
    context: anchor,
    position: position,
    color: kCard,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    items: [
      // 칸 하나에 색을 네 개씩 늘어놓는다. 칸 자체는 눌리지 않고 안의 색만 눌린다
      PopupMenuItem<int>(
        enabled: false,
        padding: EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Builder(
          builder: (BuildContext ctx) => SizedBox(
            width: 4 * 48,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  children: [
                    for (final c in colors)
                      Semantics(
                        button: true,
                        selected: c == selected,
                        child: InkWell(
                          customBorder: CircleBorder(),
                          onTap: () => Navigator.of(ctx).pop(c),
                          child: Container(
                            margin: EdgeInsets.all(5),
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: swatch(c),
                              shape: square ? BoxShape.rectangle : BoxShape.circle,
                              borderRadius: square ? BorderRadius.circular(10) : null,
                              border: Border.all(color: c == selected ? Color(0xFFFFB300) : kRule, width: c == selected ? 3.5 : 1),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                if (note != null)
                  Padding(
                    padding: EdgeInsets.fromLTRB(5, 2, 5, 4),
                    child: Text(note, style: TextStyle(fontSize: 11.5, color: kMuted)),
                  ),
              ],
            ),
          ),
        ),
      ),
    ],
  );
}

/// 키보드 입력 칸에서 목록을 이어 쓰게 한다: "1. 사과"에서 줄을 바꾸면 "2. "가 미리 들어간다.
class ListContinueFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final sel = newValue.selection;
    if (!sel.isValid || !sel.isCollapsed) return newValue;
    final out = continueList(oldValue.text, newValue.text, sel.baseOffset);
    if (out == null) return newValue;
    return TextEditingValue(text: out.text, selection: TextSelection.collapsed(offset: out.cursor));
  }
}
