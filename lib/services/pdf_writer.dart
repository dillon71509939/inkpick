// 아주 작은 PDF 작성기. 순수 Dart(패키지 없음).
//
// 쪽마다 그림 한 장(RGB)을 A4 가득 넣는 PDF만 만든다. 글자를 PDF 글꼴로 넣지 않고
// 화면에 그리듯 그림으로 만들어 넣기 때문에 한글 글꼴 파일을 앱에 넣지 않아도 되고,
// 손글씨도 같은 방식으로 들어간다. 대신 PDF 안의 글자를 검색하거나 복사할 수는 없다.
import 'dart:convert';
import 'dart:io' show zlib;
import 'dart:typed_data';

/// 한 쪽에 들어갈 그림. [rgb]는 왼쪽 위부터 한 점에 3바이트(R, G, B).
class PdfImagePage {
  final int width;
  final int height;
  final Uint8List rgb;

  PdfImagePage(this.width, this.height, this.rgb)
      : assert(rgb.length == width * height * 3, 'rgb 길이가 가로×세로×3과 달라요');
}

/// 화면에서 얻은 RGBA(한 점 4바이트)를 RGB로 바꾼다. 투명한 곳은 흰 바탕과 섞는다.
Uint8List rgbaToRgb(Uint8List rgba) {
  final n = rgba.length ~/ 4;
  final out = Uint8List(n * 3);
  for (var i = 0, j = 0; i < n * 4; i += 4, j += 3) {
    final a = rgba[i + 3];
    if (a == 255) {
      out[j] = rgba[i];
      out[j + 1] = rgba[i + 1];
      out[j + 2] = rgba[i + 2];
    } else {
      // 흰 바탕 위에 올린 색
      out[j] = (rgba[i] * a + 255 * (255 - a)) ~/ 255;
      out[j + 1] = (rgba[i + 1] * a + 255 * (255 - a)) ~/ 255;
      out[j + 2] = (rgba[i + 2] * a + 255 * (255 - a)) ~/ 255;
    }
  }
  return out;
}

/// PDF 문서 정보에 넣는 글자열. 한글이 들어갈 수 있으므로 UTF-16(앞에 FEFF)을 16진수로 적는다.
String pdfTextString(String s) {
  final b = StringBuffer('<FEFF');
  for (final unit in s.codeUnits) {
    b.write(unit.toRadixString(16).padLeft(4, '0').toUpperCase());
  }
  b.write('>');
  return b.toString();
}

/// [pages]를 A4 PDF로 만든다. 쪽이 하나도 없으면 [ArgumentError].
Uint8List buildImagePdf(List<PdfImagePage> pages, {String title = ''}) {
  if (pages.isEmpty) throw ArgumentError('쪽이 없습니다');
  const pageW = 595; // A4, 1/72인치 단위
  const pageH = 842;

  final out = BytesBuilder(copy: false);
  final offsets = <int>[]; // 객체 번호 → 파일에서의 시작 위치(0번은 비움)
  void write(String s) => out.add(latin1.encode(s));
  void beginObject(int number) {
    while (offsets.length <= number) {
      offsets.add(0);
    }
    offsets[number] = out.length;
    write('$number 0 obj\n');
  }

  // 객체 번호: 1=문서, 2=쪽 목록, 3=문서 정보, 그 뒤로 쪽마다 3개(쪽, 내용, 그림)
  int pageObject(int i) => 4 + i * 3;
  int contentObject(int i) => 5 + i * 3;
  int imageObject(int i) => 6 + i * 3;
  final total = 3 + pages.length * 3;

  out.add(<int>[0x25, 0x50, 0x44, 0x46, 0x2D, 0x31, 0x2E, 0x34, 0x0A]); // %PDF-1.4
  out.add(<int>[0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]); // 이진 파일임을 알리는 줄

  beginObject(1);
  write('<< /Type /Catalog /Pages 2 0 R >>\nendobj\n');

  beginObject(2);
  final kids = [for (var i = 0; i < pages.length; i++) '${pageObject(i)} 0 R'].join(' ');
  write('<< /Type /Pages /Count ${pages.length} /Kids [$kids] >>\nendobj\n');

  beginObject(3);
  write('<< /Title ${pdfTextString(title)} /Producer ${pdfTextString('InkPick')} >>\nendobj\n');

  for (var i = 0; i < pages.length; i++) {
    final p = pages[i];
    beginObject(pageObject(i));
    write('<< /Type /Page /Parent 2 0 R /MediaBox [0 0 $pageW $pageH] '
        '/Resources << /XObject << /Im0 ${imageObject(i)} 0 R >> >> '
        '/Contents ${contentObject(i)} 0 R >>\nendobj\n');

    // 그림을 쪽 전체 크기로 놓는다
    final content = 'q\n$pageW 0 0 $pageH 0 0 cm\n/Im0 Do\nQ\n';
    beginObject(contentObject(i));
    write('<< /Length ${content.length} >>\nstream\n$content\nendstream\nendobj\n');

    final packed = zlib.encode(p.rgb);
    beginObject(imageObject(i));
    write('<< /Type /XObject /Subtype /Image /Width ${p.width} /Height ${p.height} '
        '/ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /Length ${packed.length} >>\nstream\n');
    out.add(packed);
    write('\nendstream\nendobj\n');
  }

  final xrefAt = out.length;
  write('xref\n0 ${total + 1}\n');
  write('0000000000 65535 f \n');
  for (var n = 1; n <= total; n++) {
    write('${offsets[n].toString().padLeft(10, '0')} 00000 n \n');
  }
  write('trailer\n<< /Size ${total + 1} /Root 1 0 R /Info 3 0 R >>\nstartxref\n$xrefAt\n%%EOF\n');
  return out.toBytes();
}

/// 파일 이름으로 쓸 수 없는 글자를 빼고, 너무 길면 자른다.
String safeFileName(String title) {
  var s = title.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  if (s.length > 40) s = s.substring(0, 40).trim();
  return s.isEmpty ? 'inkpick_note' : s;
}
