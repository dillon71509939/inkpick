// 획을 어느 줄에 넣을지 정한다. 순수 Dart.
//
// v1.0까지는 "밑줄 칸"을 줄로 썼다. 그런데 실제 손글씨는 칸보다 크고 칸을 지키지 않는다.
// 글씨가 두 칸에 걸치면 한 문장이 위아래 두 줄로 쪼개져 엉뚱한 글자가 됐다.
//
// v1.1부터는 칸이 아니라 "이미 쓴 글씨가 차지한 세로 범위(띠)"로 줄을 정한다.
//   1) 방금 쓰던 줄 근처에 이어서 쓴 획이면 그 줄.
//   2) 어떤 줄의 띠와 세로로 많이 겹치면 그 줄.
//   3) 어디에도 속하지 않으면 새 줄.
// 그리고 글씨가 아닌 것(긴 화살표, 큰 동그라미, 밑줄)은 줄에 넣지 않는다(그림으로만 남긴다).
import 'dart:math' as math;

import '../models/models.dart';

/// 글씨가 아니라 그림으로 본 획의 줄 번호
const int kDrawingRow = -1;

/// 한 줄이 차지한 범위
class LineBand {
  double top;
  double bottom;
  double left;
  double right;
  int count; // 이 줄에 든 획 수

  LineBand(this.top, this.bottom, this.left, this.right, this.count);

  double get height => bottom - top;
  double get middle => (top + bottom) / 2;

  void add(InkStroke s) {
    if (s.minY < top) top = s.minY;
    if (s.maxY > bottom) bottom = s.maxY;
    if (s.minX < left) left = s.minX;
    if (s.maxX > right) right = s.maxX;
    count++;
  }
}

/// 획들로부터 줄마다의 범위를 만든다(그림 획은 뺀다).
Map<int, LineBand> buildBands(Iterable<InkStroke> strokes) {
  final bands = <int, LineBand>{};
  for (final s in strokes) {
    final row = s.row;
    if (row == null || row < 0 || s.points.isEmpty) continue;
    final b = bands[row];
    if (b == null) {
      bands[row] = LineBand(s.minY, s.maxY, s.minX, s.maxX, 1);
    } else {
      b.add(s);
    }
  }
  return bands;
}

/// 글씨가 아닌 획인가: 아주 길거나(화살표·밑줄), 여러 글자를 감싸는 큰 닫힌 모양(동그라미).
bool isDrawingStroke(InkStroke s, double rowHeight) {
  if (s.points.length < 2) return false;
  final w = s.maxX - s.minX;
  final h = s.maxY - s.minY;
  if (h > rowHeight * 3.2) return true; // 세 줄 넘게 내려가는 선
  if (w > rowHeight * 6) return true; // 아주 긴 가로선(밑줄, 화살표)
  final big = math.max(w, h);
  if (big > rowHeight * 2.2) {
    // 닫힌 모양인지: 시작점과 끝점이 가깝고, 지나온 길이가 충분히 길다
    final a = s.points.first;
    final z = s.points.last;
    final ends = math.sqrt((a.x - z.x) * (a.x - z.x) + (a.y - z.y) * (a.y - z.y));
    var length = 0.0;
    for (var i = 1; i < s.points.length; i++) {
      final dx = s.points[i].x - s.points[i - 1].x;
      final dy = s.points[i].y - s.points[i - 1].y;
      length += math.sqrt(dx * dx + dy * dy);
    }
    if (ends < big * 0.3 && length > big * 2.2) return true;
  }
  return false;
}

/// 키보드로 쓴 줄에 줄 번호를 준다. 그 자리의 밑줄 칸 번호를 쓰되, 이미 쓰는 번호면 아래쪽의 가까운 빈 번호를 쓴다.
/// [used]는 이미 쓰고 있는 줄 번호들(손글씨 줄과 다른 글자 줄).
int freeRowFor(double y, double rowHeight, Set<int> used) {
  var row = (y / rowHeight).floor();
  if (row < 0) row = 0;
  while (used.contains(row)) {
    row++;
  }
  return row;
}

/// 입력 칸의 글(엔터로 나뉜 여러 줄)을 (몇 번째 줄인지, 글)로 나눈다.
/// 빈 줄은 결과에서 빠지지만 자리는 차지한다(그 아랫줄은 한 칸 더 아래에 놓인다).
List<(int, String)> splitTypedLines(String text) {
  final out = <(int, String)>[];
  final parts = text.split('\n');
  for (var i = 0; i < parts.length; i++) {
    final t = parts[i].trim();
    if (t.isNotEmpty) out.add((i, t));
  }
  return out;
}

/// [row]의 키보드 줄과, 같은 왼쪽 자리에서 바로 위아래로 이어진 키보드 줄들의 번호(위에서부터).
/// 한 번에 쓴 여러 줄을 다시 한 덩어리로 고칠 때 쓴다.
List<int> typedBlock(Map<int, NoteLine> lines, int row, double rowHeight) {
  final start = lines[row];
  if (start == null || !start.typed) return const <int>[];
  int? at(double y) {
    for (final e in lines.entries) {
      final l = e.value;
      if (l.typed && (l.x! - start.x!).abs() < 1 && (l.y! - y).abs() < 1) return e.key;
    }
    return null;
  }

  final out = <int>[row];
  for (var y = start.y! - rowHeight;; y -= rowHeight) {
    final r = at(y);
    if (r == null) break;
    out.insert(0, r);
  }
  for (var y = start.y! + rowHeight;; y += rowHeight) {
    final r = at(y);
    if (r == null) break;
    out.add(r);
  }
  return out;
}

/// 다른 줄들의 높이로 미루어 본 "이 사람 글씨의 한 줄 높이". 아직 모르면 밑줄 칸의 1.5배로 본다.
double typicalLineHeight(Map<int, LineBand> bands, double rowHeight) {
  final hs = <double>[
    for (final b in bands.values)
      if (b.count >= 4) b.height
  ]..sort();
  if (hs.isEmpty) return rowHeight * 1.5;
  final median = hs[hs.length ~/ 2];
  return median.clamp(rowHeight * 0.8, rowHeight * 3.0);
}

/// 새 획이 들어갈 줄 번호를 정한다. 그림이면 [kDrawingRow].
/// [bands]는 지금까지의 줄 범위, [activeRow]는 방금까지 쓰던 줄,
/// [lastEndMs]·[lastEndX]는 앞 획이 끝난 시각과 x좌표.
int assignLine({
  required InkStroke stroke,
  required double rowHeight,
  required Map<int, LineBand> bands,
  int? activeRow,
  int? lastEndMs,
  double? lastEndX,
}) {
  if (stroke.points.isEmpty) return 0;
  if (isDrawingStroke(stroke, rowHeight)) return kDrawingRow;

  final sTop = stroke.minY;
  final sBottom = stroke.maxY;
  final center = (sTop + sBottom) / 2;
  final sHeight = math.max(sBottom - sTop, 1.0);

  // 1) 방금 쓰던 줄에 이어 쓴 획
  final active = activeRow == null ? null : bands[activeRow];
  if (activeRow != null && active != null && lastEndMs != null) {
    final gap = stroke.points.first.t - lastEndMs;
    // 앞 획보다 한참 왼쪽으로 돌아갔으면 줄을 바꾼 것으로 본다
    final jumpedBack =
        lastEndX != null && stroke.minX < lastEndX - rowHeight * 2.5 && stroke.maxX < lastEndX - rowHeight;
    if (gap >= 0 && gap <= 2500 && !jumpedBack) {
      final expected = math.max(active.height, typicalLineHeight(bands, rowHeight));
      // 막 시작한 줄은 아직 범위가 좁으므로 넉넉하게 본다
      final reach = active.count < 5 ? expected * 0.9 : expected * 0.7;
      if (center >= active.middle - reach && center <= active.middle + reach) return activeRow;
    }
  }

  // 2) 어떤 줄의 범위와 세로로 많이 겹치는 획(한참 뒤에 돌아와 덧쓴 경우 포함)
  int? best;
  var bestScore = 0.0;
  bands.forEach((int row, LineBand b) {
    final overlap = math.min(sBottom, b.bottom) - math.max(sTop, b.top);
    final inside = center >= b.top && center <= b.bottom;
    final ratio = overlap / sHeight;
    if (!inside && ratio < 0.6) return;
    // 가로로 그 줄에서 너무 멀면(다른 단에 쓴 글) 같은 줄로 보지 않는다
    if (stroke.minX > b.right + rowHeight * 6 || stroke.maxX < b.left - rowHeight * 6) return;
    final score = ratio + (inside ? 0.5 : 0) + (row == activeRow ? 0.2 : 0);
    if (score > bestScore) {
      bestScore = score;
      best = row;
    }
  });
  final found = best;
  if (found != null) return found;

  // 3) 새 줄. 번호는 그 위치의 밑줄 칸 번호를 쓰고, 이미 쓰는 번호면 가까운 빈 번호를 쓴다.
  var natural = (center / rowHeight).floor();
  if (natural < 0) natural = 0;
  final taken = bands[natural];
  if (taken == null) return natural;
  final down = center >= taken.middle;
  for (var k = 1; k < 200; k++) {
    final cand = down ? natural + k : natural - k;
    if (cand >= 0 && !bands.containsKey(cand)) return cand;
    if (cand < 0) break;
  }
  for (var k = 1; k < 400; k++) {
    if (!bands.containsKey(natural + k)) return natural + k;
  }
  return natural;
}

/// 한 줄의 획을 "읽는 순서"(왼쪽 → 오른쪽)로 늘어놓는다. 인식기에 넘기기 전에 쓴다.
///
/// 인식기는 획이 쓰인 순서대로 글자를 읽는다. 그래서 줄 가운데를 지우고 다시 쓰면
/// 나중에 쓴 글자가 문장 맨 뒤에 붙는다. 이것을 막으려고:
/// 1. 획을 쓴 시각 순으로 놓는다.
/// 2. 이어서 쓴 묶음으로 나눈다. 앞 획보다 글자 하나 너비 넘게 **왼쪽으로 되돌아가** 시작한 획에서 새 묶음이 시작된다
///    (받침처럼 한 글자 안에서 조금 되돌아가는 것은 같은 묶음).
/// 3. 묶음을 차례로, 이미 놓인 획들 가운데 **자기 왼쪽 끝이 들어갈 자리**에 통째로 끼워 넣는다.
///
/// 평소처럼 왼쪽에서 오른쪽으로 쓴 줄은 묶음이 하나라 순서가 바뀌지 않는다.
List<InkStroke> orderForReading(List<InkStroke> strokes, double rowHeight) {
  if (strokes.length < 2) return strokes;
  int start(InkStroke s) => s.points.isEmpty ? 0 : s.points.first.t;
  final byTime = [...strokes]..sort((a, b) => start(a).compareTo(start(b)));
  final back = rowHeight * 0.9; // 글자 하나쯤의 너비
  final runs = <List<InkStroke>>[];
  for (final s in byTime) {
    if (runs.isNotEmpty && s.maxX >= runs.last.last.minX - back) {
      runs.last.add(s);
    } else {
      runs.add([s]);
    }
  }
  if (runs.length == 1) return byTime;
  final out = <InkStroke>[...runs.first];
  for (final run in runs.skip(1)) {
    final left = run.map((s) => s.minX).reduce(math.min);
    // 이 묶음의 왼쪽 끝보다 오른쪽에서 시작하는 첫 획 앞에 넣는다
    var at = out.indexWhere((s) => s.minX > left);
    if (at < 0) at = out.length;
    out.insertAll(at, run);
  }
  return out;
}
