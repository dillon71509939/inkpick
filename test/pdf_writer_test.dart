// PDF 작성기 테스트. 실행: flutter test
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpick/services/pdf_writer.dart';

void main() {
  PdfImagePage blank(int w, int h) => PdfImagePage(w, h, Uint8List(w * h * 3)..fillRange(0, w * h * 3, 255));

  group('PDF 작성기', () {
    test('머리말, 쪽 수, 끝 표시가 들어간다', () {
      final bytes = buildImagePdf(<PdfImagePage>[blank(4, 6), blank(4, 6), blank(4, 6)], title: '스택');
      final text = latin1.decode(bytes);
      expect(text.startsWith('%PDF-1.4'), isTrue);
      expect(text.trimRight().endsWith('%%EOF'), isTrue);
      expect(text.contains('/Type /Pages /Count 3'), isTrue);
      expect('/Type /Page /Parent'.allMatches(text).length, 3);
      expect(text.contains('/MediaBox [0 0 595 842]'), isTrue);
      expect(text.contains('/Width 4 /Height 6'), isTrue);
    });
    test('위치 표(xref)의 숫자가 실제 객체 위치와 맞는다', () {
      final bytes = buildImagePdf(<PdfImagePage>[blank(8, 8), blank(8, 8)]);
      final text = latin1.decode(bytes);
      final start = int.parse(RegExp(r'startxref\n(\d+)').firstMatch(text)!.group(1)!);
      expect(text.substring(start, start + 4), 'xref');
      final entries = RegExp(r'(\d{10}) 00000 n ').allMatches(text).toList();
      expect(entries.length, 3 + 2 * 3); // 문서, 쪽 목록, 정보 + 쪽마다 3개
      for (var i = 0; i < entries.length; i++) {
        final offset = int.parse(entries[i].group(1)!);
        expect(text.substring(offset).startsWith('${i + 1} 0 obj'), isTrue);
      }
    });
    test('쪽이 없으면 만들지 않는다', () {
      var threw = false;
      try {
        buildImagePdf(<PdfImagePage>[]);
      } on ArgumentError {
        threw = true;
      }
      expect(threw, isTrue);
    });
    test('RGBA를 RGB로: 투명한 곳은 흰 바탕과 섞는다', () {
      final rgb = rgbaToRgb(Uint8List.fromList(<int>[10, 20, 30, 255, 0, 0, 0, 0, 255, 0, 0, 128]));
      expect(rgb.sublist(0, 3), <int>[10, 20, 30]);
      expect(rgb.sublist(3, 6), <int>[255, 255, 255]);
      expect(rgb[6], 255);
      expect(rgb[7], 127);
    });
    test('한글 제목은 UTF-16 16진수로 적는다', () {
      expect(pdfTextString('가A'), '<FEFFAC000041>');
      expect(pdfTextString(''), '<FEFF>');
    });
    test('파일 이름에 쓸 수 없는 글자를 뺀다', () {
      expect(safeFileName('자료구조: 3장/스택?'), '자료구조 3장 스택');
      expect(safeFileName('   '), 'inkpick_note');
      expect(safeFileName('가' * 80).length, 40);
    });
  });
}
