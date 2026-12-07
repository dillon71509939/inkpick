// 필기의 "형식"을 읽는다. 순수 Dart.
//
// 글자 인식은 줄마다 글만 돌려준다. 이 파일은 그 줄들이 종이 위에 놓인 모양을 보고
// 사용자가 손으로 만든 구조를 찾아낸다:
//   · 줄의 시작이 오른쪽으로 들어가 있으면  → 들여쓰기(하위 항목)
//   · 글씨가 다른 줄보다 크면              → 제목
//   · 줄 사이가 한 줄 넘게 떨어져 있으면    → 문단 나눔
//   · 줄 앞의 -, •, 1., ① 같은 표시         → 글머리·번호 목록
//   · 형광펜이 덮은 줄                      → 강조
// AI가 구조를 지어내는 것이 아니라, 쓴 사람이 만든 구조를 그대로 옮기는 것이 목적이다.
import '../models/models.dart';
import 'ink_rows.dart';

enum DocKind { heading, bullet, numbered, text }

/// 형식이 붙은 한 줄
class DocLine {
  final int row; // 노트의 줄 번호
  final String text; // 글머리·번호 표시를 뗀 글
  final DocKind kind;
  final int indent; // 들여쓰기 단계(0~3)
  final bool emphasized; // 형광펜으로 칠한 줄
  final bool gapBefore; // 앞줄과 떨어져 있다(문단이 바뀐다)
  final String marker; // 번호 목록의 번호("1.", "①"). 그 밖에는 빈 문자열

  const DocLine({
    required this.row,
    required this.text,
    this.kind = DocKind.text,
    this.indent = 0,
    this.emphasized = false,
    this.gapBefore = false,
    this.marker = '',
  });
}

/// 줄이 종이 위에서 차지한 자리
class _Box {
  final int row;
  final double left;
  final double right;
  final double top;
  final double bottom;
  final bool ink; // 손글씨인가(키보드로 쓴 줄은 글씨 크기로 제목을 가리지 않는다)
  const _Box(this.row, this.left, this.right, this.top, this.bottom, this.ink);
  double get height => bottom - top;
}

final RegExp _reBullet = RegExp(r'^\s*([-–—•·*○●▪■□▶▷→>ㅡ])\s+(\S.*)$');
final RegExp _reBulletTight = RegExp(r'^\s*([•·○●▪■□▶▷→])(\S.*)$');
final RegExp _reNumbered = RegExp(r'^\s*(\d{1,2}[.)]|\(\d{1,2}\)|[①-⑳]|[가나다라마바사아자차카타파하][.)])\s*(\S.*)$');
final RegExp _reHash = RegExp(r'^\s*(#{1,3})\s+(\S.*)$');

double _median(List<double> values) {
  if (values.isEmpty) return 0;
  final v = List<double>.of(values)..sort();
  return v[v.length ~/ 2];
}

/// 노트의 줄들을 위에서 아래 순서로, 형식을 붙여 돌려준다. 글이 없는 줄은 뺀다.
List<DocLine> buildStructure(Note note) {
  final rowH = note.rowHeight;
  final bands = buildBands(note.strokes.where((InkStroke s) => !s.isHighlighter));
  final highlights = <InkStroke>[
    for (final s in note.strokes)
      if (s.isHighlighter && s.points.isNotEmpty) s
  ];

  // 1) 줄마다 자리를 구한다
  final boxes = <int, _Box>{};
  for (final e in note.lines.entries) {
    final line = e.value;
    if (line.text.trim().isEmpty) continue;
    final band = bands[e.key];
    if (line.typed) {
      // 키보드로 쓴 줄: 놓인 자리와 글자 수로 어림한다
      final size = (rowH * 0.38).clamp(16.0, 24.0);
      boxes[e.key] = _Box(
        e.key,
        line.x!,
        line.x! + line.text.length * size * 0.9,
        line.y! + (rowH - size) / 2,
        line.y! + (rowH + size) / 2,
        false,
      );
    } else if (band != null && band.count > 0) {
      boxes[e.key] = _Box(e.key, band.left, band.right, band.top, band.bottom, true);
    }
  }

  // 2) 위에서 아래 순서. 자리를 모르는 줄(붙여 넣은 글 등)은 줄 번호 순서로 끼워 넣는다
  final rows = <int>[
    for (final r in note.lines.keys)
      if (note.lines[r]!.text.trim().isNotEmpty) r
  ];
  double orderOf(int r) => boxes[r]?.top ?? r * rowH;
  rows.sort((int a, int b) {
    final c = orderOf(a).compareTo(orderOf(b));
    return c != 0 ? c : a.compareTo(b);
  });

  // 3) 기준값: 가장 왼쪽 시작 자리, 보통 글씨 높이
  final inkHeights = <double>[
    for (final b in boxes.values)
      if (b.ink) b.height
  ];
  final typical = _median(inkHeights);
  var base = double.infinity;
  for (final b in boxes.values) {
    if (b.left < base) base = b.left;
  }
  // 들여쓰기 한 단계의 너비: 글자 하나 남짓. 너무 작게 잡으면 조금 비뚤게 쓴 줄까지 들여쓰기로 읽는다
  final unit = (typical * 1.2 > rowH * 0.7) ? typical * 1.2 : rowH * 0.7;

  final out = <DocLine>[];
  _Box? previous;
  for (final r in rows) {
    final rawText = note.lines[r]!.text;
    var text = rawText.trim();
    final box = boxes[r];
    var kind = DocKind.text;
    var marker = '';

    // 글 앞의 표시로 종류를 정한다
    final hash = _reHash.firstMatch(text);
    final bullet = _reBullet.firstMatch(text) ?? _reBulletTight.firstMatch(text);
    final numbered = _reNumbered.firstMatch(text);
    if (hash != null) {
      kind = DocKind.heading;
      text = hash.group(2)!.trim();
    } else if (bullet != null) {
      kind = DocKind.bullet;
      text = bullet.group(2)!.trim();
    } else if (numbered != null) {
      kind = DocKind.numbered;
      marker = numbered.group(1)!;
      text = numbered.group(2)!.trim();
    }

    var indent = 0;
    var emphasized = false;
    var gap = false;
    if (box != null) {
      // 시작 자리가 기준보다 얼마나 들어갔는가(조금 비뚤게 쓴 것은 봐준다)
      indent = ((box.left - base) / unit + 0.35).floor().clamp(0, 3);
      // 다른 줄보다 눈에 띄게 큰 손글씨는 제목(줄이 셋 이상일 때만 비교한다)
      if (kind == DocKind.text && box.ink && inkHeights.length >= 3 && typical > 0) {
        if (box.height >= typical * 1.45 && text.length <= 24 && indent == 0) kind = DocKind.heading;
      }
      for (final h in highlights) {
        // 형광펜은 굵다. 획의 가운데 선이 아니라 칠해진 폭으로 겹침을 본다
        final half = h.width / 2;
        final hTop = h.minY - half;
        final hBottom = h.maxY + half;
        final overlapY = (hBottom < box.bottom ? hBottom : box.bottom) - (hTop > box.top ? hTop : box.top);
        final overlapX = (h.maxX < box.right ? h.maxX : box.right) - (h.minX > box.left ? h.minX : box.left);
        final width = box.right - box.left;
        // 형광펜은 굵어서 줄 높이의 일부만 겹쳐도 그 줄을 칠한 것이다
        if (overlapY >= box.height * 0.35 && overlapX >= (width < 1 ? 1 : width) * 0.3) {
          emphasized = true;
          break;
        }
      }
      final p = previous;
      if (p != null && box.top - p.bottom > rowH * 0.95) gap = true;
      previous = box;
    }
    if (box == null) {
      // 붙여 넣은 글: 줄 앞의 빈칸이 들여쓰기다(빈칸 2개 또는 탭 하나가 한 단계)
      final lead = rawText.substring(0, rawText.length - rawText.trimLeft().length).replaceAll('\t', '  ');
      indent = ((lead.length + 1) ~/ 2).clamp(0, 3);
    }
    if (text.isEmpty) continue;
    out.add(DocLine(
      row: r,
      text: text,
      kind: kind,
      indent: indent,
      emphasized: emphasized,
      gapBefore: gap && out.isNotEmpty,
      marker: marker,
    ));
  }
  return out;
}

/// 형식을 글로 옮긴다. 앱의 문서 표기("# 제목", "## 소제목", "- 항목", 들여쓰기는 빈칸 2개, 강조는 **글**)를 쓴다.
/// 공유, PDF, AI 정리의 입력에 쓴다.
String structuredText(List<DocLine> lines, {bool markEmphasis = true}) {
  final b = StringBuffer();
  var first = true;
  for (final l in lines) {
    if (l.gapBefore && !first) b.writeln();
    final body = (l.emphasized && markEmphasis) ? '**${l.text}**' : l.text;
    final pad = '  ' * l.indent;
    switch (l.kind) {
      case DocKind.heading:
        b.writeln(first ? '# $body' : '## $body');
      case DocKind.bullet:
        b.writeln('$pad- $body');
      case DocKind.numbered:
        b.writeln('$pad${l.marker} $body');
      case DocKind.text:
        // 들여쓴 보통 줄은 윗줄의 하위 항목으로 본다
        b.writeln(l.indent > 0 ? '$pad- $body' : body);
    }
    first = false;
  }
  return b.toString().trimRight();
}

/// 노트 전체를 형식이 살아 있는 글로. [markEmphasis]가 false면 강조 표시(**)를 넣지 않는다(메신저로 보낼 때).
String structuredTextOf(Note note, {bool markEmphasis = true}) =>
    structuredText(buildStructure(note), markEmphasis: markEmphasis);
