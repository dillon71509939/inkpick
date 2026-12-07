// 노트를 밖으로 내보낸다: 텍스트 공유, PDF 만들기·공유.
//
// PDF는 쪽마다 화면에 그리듯 그림으로 만든다(pdf_writer.dart 참고).
//   1) 글 쪽: 제목, 날짜·과목, 본문(AI 정리본이 있으면 정리본, 없으면 변환 텍스트)
//   2) 원본 필기 쪽: 손글씨 획과 키보드로 쓴 글을 종이 모양 그대로
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:share_plus/share_plus.dart';

import '../models/models.dart';
import '../util/dates.dart';
import '../util/doc_structure.dart';
import 'pdf_writer.dart';

class NoteExport {
  NoteExport._();

  // 쪽 크기(점). A4 비율이고 약 133dpi.
  static const int pageW = 1100;
  static const int pageH = 1556;
  static const double margin = 84;
  static const double footerH = 56;

  static const Color _ink = Color(0xFF1A1A1A);
  static const Color _muted = Color(0xFF6B7280);
  static const Color _rule = Color(0xFFDDE3EA);

  /// 공유할 글: 제목, 날짜·과목, 본문
  static String shareText(Note note, {Subject? subject, bool useDoc = true}) {
    final b = StringBuffer();
    final title = note.title.trim();
    if (title.isNotEmpty) b.writeln(title);
    b.writeln('${fmtFull(note.createdAt)}${subject == null ? '' : ' · ${subject.name}'}');
    b.writeln();
    // 메신저로 보내는 글이라 강조 표시(**)는 뺀다
    b.write(bodyText(note, useDoc: useDoc).replaceAll('**', ''));
    return b.toString().trim();
  }

  /// 본문: 정리본이 있으면 정리본, 없으면 필기의 형식(들여쓰기, 목록, 제목, 강조)을 살린 변환 텍스트
  static String bodyText(Note note, {bool useDoc = true}) {
    final doc = note.doc.trim();
    return (useDoc && doc.isNotEmpty) ? doc : structuredTextOf(note);
  }

  /// 텍스트로 공유한다(다른 앱 고르기 창이 뜬다).
  static Future<void> shareAsText(Note note, {Subject? subject}) async {
    final text = shareText(note, subject: subject);
    if (text.isEmpty) throw StateError('공유할 내용이 없습니다');
    await SharePlus.instance.share(ShareParams(text: text, subject: note.title.trim().isEmpty ? null : note.title));
  }

  /// 만든 PDF 파일을 공유 창으로 보낸다(저장하거나 다른 앱으로 보낼 수 있다).
  static Future<void> shareFile(File file, {String title = ''}) async {
    await SharePlus.instance.share(
      ShareParams(
        files: <XFile>[XFile(file.path, mimeType: 'application/pdf')],
        subject: title.trim().isEmpty ? null : title,
      ),
    );
  }

  /// PDF 파일을 앱의 임시 폴더에 만든다.
  static Future<File> writePdf(Note note, {Subject? subject}) async {
    final pictures = <ui.Picture>[
      ..._textPages(note, subject),
      ..._inkPages(note),
    ];
    if (pictures.isEmpty) throw StateError('내보낼 내용이 없습니다');
    final pages = <PdfImagePage>[];
    for (var i = 0; i < pictures.length; i++) {
      final withFooter = _withFooter(pictures[i], i + 1, pictures.length);
      final image = await withFooter.toImage(pageW, pageH);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      if (data == null) throw StateError('쪽을 그리지 못했습니다');
      pages.add(PdfImagePage(pageW, pageH, rgbaToRgb(Uint8List.view(data.buffer, data.offsetInBytes, data.lengthInBytes))));
    }
    final bytes = buildImagePdf(pages, title: note.title);
    final file = File('${Directory.systemTemp.path}/${safeFileName(note.title)}.pdf');
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  // ------------------------------------------------------------ 그리기 도구
  static TextPainter _layout(String text, TextStyle style, double maxWidth) {
    return TextPainter(text: TextSpan(text: text, style: style), textDirection: TextDirection.ltr)
      ..layout(maxWidth: maxWidth);
  }

  static (ui.PictureRecorder, Canvas) _newPage() {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, pageW.toDouble(), pageH.toDouble()));
    canvas.drawRect(Rect.fromLTWH(0, 0, pageW.toDouble(), pageH.toDouble()), Paint()..color = const Color(0xFFFFFFFF));
    return (recorder, canvas);
  }

  /// 쪽 아래에 "잉크픽 · 1/3"을 덧그린다.
  static ui.Picture _withFooter(ui.Picture page, int number, int total) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, pageW.toDouble(), pageH.toDouble()));
    canvas.drawPicture(page);
    final tp = _layout('잉크픽 · $number / $total', const TextStyle(fontSize: 18, color: _muted), pageW - margin * 2);
    tp.paint(canvas, Offset(pageW - margin - tp.width, pageH - margin * 0.75));
    return recorder.endRecording();
  }

  // ------------------------------------------------------------ 1) 글 쪽
  /// 본문 한 줄의 모양: "# 제목", "## 소제목", "- 항목", 줄 앞 빈칸(들여쓰기), **강조**를 구분한다.
  static (String, TextStyle, double, double) _styleOf(String rawLine) {
    // (보여 줄 글, 글자 모양, 위 여백, 들여쓰기)
    final trimmed = rawLine.trimLeft();
    final depth = (rawLine.length - trimmed.length) ~/ 2; // 빈칸 2개가 한 단계
    final bold = trimmed.contains('**');
    final line = trimmed.replaceAll('**', '');
    final weight = bold ? FontWeight.w800 : FontWeight.w400;
    if (line.startsWith('## ')) {
      return (
        line.substring(3).trim(),
        const TextStyle(fontSize: 30, fontWeight: FontWeight.w800, color: _ink, height: 1.4),
        22,
        0,
      );
    }
    if (line.startsWith('# ')) {
      return (
        line.substring(2).trim(),
        const TextStyle(fontSize: 34, fontWeight: FontWeight.w800, color: _ink, height: 1.4),
        10,
        0,
      );
    }
    if (line.startsWith('- ')) {
      return (
        '${depth > 0 ? '◦' : '•'} ${line.substring(2).trim()}',
        TextStyle(fontSize: 26, color: _ink, height: 1.5, fontWeight: weight),
        6,
        18.0 + depth * 30,
      );
    }
    return (line, TextStyle(fontSize: 26, color: _ink, height: 1.5, fontWeight: weight), 6, depth * 30.0);
  }

  static List<ui.Picture> _textPages(Note note, Subject? subject) {
    final body = bodyText(note).trim();
    if (body.isEmpty && note.title.trim().isEmpty) return const <ui.Picture>[];
    final width = pageW - margin * 2;
    final bottom = pageH - margin - footerH;
    final out = <ui.Picture>[];

    var (recorder, canvas) = _newPage();
    var y = margin;

    // 머리: 제목, 날짜·과목, 가로줄
    final title = _layout(
      note.title.trim().isEmpty ? '(제목 없음)' : note.title.trim(),
      const TextStyle(fontSize: 44, fontWeight: FontWeight.w800, color: _ink, height: 1.3),
      width,
    );
    title.paint(canvas, Offset(margin, y));
    y += title.height + 10;
    final meta = _layout(
      '${fmtFull(note.createdAt)}${subject == null ? '' : ' · ${subject.name}'}',
      const TextStyle(fontSize: 22, color: _muted),
      width,
    );
    meta.paint(canvas, Offset(margin, y));
    y += meta.height + 18;
    canvas.drawLine(Offset(margin, y), Offset(pageW - margin, y), Paint()
      ..color = _rule
      ..strokeWidth = 2);
    y += 24;

    for (final raw in body.split('\n')) {
      final line = raw.trimRight();
      if (line.trim().isEmpty) {
        y += 14;
        continue;
      }
      final (text, style, gap, indent) = _styleOf(line);
      // 정리본의 첫 "# 제목"이 노트 제목과 같으면 두 번 쓰지 않는다
      if (line.startsWith('# ') && text == note.title.trim() && out.isEmpty && y < margin + 260) continue;
      final tp = _layout(text, style, width - indent);
      if (y + gap + tp.height > bottom && y > margin + 1) {
        out.add(recorder.endRecording());
        (recorder, canvas) = _newPage();
        y = margin;
      }
      y += gap;
      tp.paint(canvas, Offset(margin + indent, y));
      y += tp.height;
    }
    out.add(recorder.endRecording());
    return out;
  }

  // ------------------------------------------------------------ 2) 원본 필기 쪽
  static List<ui.Picture> _inkPages(Note note) {
    if (note.strokes.isEmpty) return const <ui.Picture>[];
    final typed = <NoteLine>[
      for (final l in note.lines.values)
        if (l.typed) l
    ];
    final rowH = note.rowHeight;

    // 필기가 차지한 범위
    var right = 0.0;
    var bottom = 0.0;
    for (final s in note.strokes) {
      if (s.points.isEmpty) continue;
      if (s.maxX > right) right = s.maxX;
      if (s.maxY > bottom) bottom = s.maxY;
    }
    for (final l in typed) {
      if (l.y! + rowH > bottom) bottom = l.y! + rowH;
      final end = l.x! + l.text.length * rowH * 0.38; // 글자 폭 어림
      if (end > right) right = end;
    }
    if (right <= 0 || bottom <= 0) return const <ui.Picture>[];
    final sourceWidth = right + 24;

    final headerH = 64.0; // 쪽 위의 "원본 필기" 머리
    final areaW = pageW - margin * 2;
    final areaH = pageH - margin * 2 - footerH - headerH;
    final scale = areaW / sourceWidth;
    // 한 쪽에 들어가는 높이(필기 좌표). 줄 중간에서 잘리지 않게 줄 간격의 배수로 맞춘다.
    var slice = areaH / scale;
    if (slice > rowH * 2) slice = (slice / rowH).floor() * rowH;
    final pageCount = (bottom / slice).ceil().clamp(1, 40);

    final out = <ui.Picture>[];
    for (var p = 0; p < pageCount; p++) {
      final (recorder, canvas) = _newPage();
      final head = _layout(
        pageCount == 1 ? '원본 필기' : '원본 필기 (${p + 1}/$pageCount)',
        const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: _muted),
        areaW,
      );
      head.paint(canvas, Offset(margin, margin));

      final top = margin + headerH;
      final from = p * slice;
      canvas.save();
      canvas.clipRect(Rect.fromLTWH(margin, top, areaW, slice * scale));
      canvas.translate(margin, top - from * scale);
      canvas.scale(scale);
      // 밑줄
      final rulePaint = Paint()
        ..color = _rule
        ..strokeWidth = 1 / scale;
      for (var ry = (from / rowH).floor() * rowH; ry <= from + slice; ry += rowH) {
        canvas.drawLine(Offset(0, ry), Offset(sourceWidth, ry), rulePaint);
      }
      // 손글씨(형광펜을 먼저 깔고 그 위에 펜 글씨)
      final ordered = <InkStroke>[
        for (final s in note.strokes)
          if (s.isHighlighter) s,
        for (final s in note.strokes)
          if (!s.isHighlighter) s,
      ];
      for (final s in ordered) {
        if (s.points.isEmpty || s.maxY < from || s.minY > from + slice) continue;
        final paint = Paint()
          ..color = Color(s.color)
          ..strokeWidth = s.width
          ..strokeCap = s.isHighlighter ? StrokeCap.square : StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke
          ..isAntiAlias = true;
        if (s.points.length == 1) {
          canvas.drawPoints(ui.PointMode.points, <Offset>[Offset(s.points.first.x, s.points.first.y)], paint);
          continue;
        }
        final path = Path()..moveTo(s.points.first.x, s.points.first.y);
        for (var i = 1; i < s.points.length; i++) {
          path.lineTo(s.points[i].x, s.points[i].y);
        }
        canvas.drawPath(path, paint);
      }
      // 키보드로 쓴 글
      final fontSize = (rowH * 0.38).clamp(16.0, 24.0);
      for (final l in typed) {
        if (l.y! + rowH < from || l.y! > from + slice) continue;
        final tp = _layout(l.text, TextStyle(fontSize: fontSize, color: _ink, height: 1.2), sourceWidth - l.x!);
        tp.paint(canvas, Offset(l.x!, l.y! + (rowH - tp.height) / 2));
      }
      canvas.restore();
      out.add(recorder.endRecording());
    }
    return out;
  }
}
