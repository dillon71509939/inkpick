// 줄 배정, 달력 계산, 저장 형식 테스트. 실행: flutter test
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpick/models/models.dart';
import 'package:inkpick/util/dates.dart';
import 'package:inkpick/util/ink_rows.dart';
import 'package:inkpick/util/note_sort.dart';

/// 세로 좌표들로 획을 만든다(가로로는 조금씩 나아간다).
InkStroke stroke(List<double> ys, {double x = 100, int t0 = 1000}) {
  return InkStroke(<InkPoint>[
    for (var i = 0; i < ys.length; i++) InkPoint(x + i, ys[i], t0 + i * 10),
  ]);
}

/// 필기 흉내를 낼 때 쓰는 펜 상태
class _Pen {
  int t = 1000;
  int? active;
  int? lastEnd;
  double? lastX;
}

double _cos(double turn) => math.cos(turn * 2 * math.pi);
double _sin(double turn) => math.sin(turn * 2 * math.pi);

void main() {
  group('획을 줄에 넣기 (밑줄 칸 64, 글씨는 칸보다 크다)', () {
    const rh = 64.0;

    /// 한 줄을 쓴다: 글자마다 획 3개(위·가운데·아래 받침)를 왼쪽에서 오른쪽으로. 돌려주는 값은 획에 매겨진 줄 번호들.
    List<int> writeLine(
      List<InkStroke> page,
      _Pen pen, {
      required double top,
      required double height,
      double startX = 150,
      int syllables = 8,
      int pauseBefore = 900,
    }) {
      final rows = <int>[];
      pen.t += pauseBefore;
      for (var i = 0; i < syllables; i++) {
        final x = startX + i * 70.0;
        // 글자마다 높이가 조금씩 들쭉날쭉하다
        final wobble = (i % 3 - 1) * height * 0.08;
        final parts = <List<double>>[
          <double>[top + wobble, top + wobble + height * 0.45], // 초성
          <double>[top + wobble + height * 0.1, top + wobble + height * 0.6], // 중성
          <double>[top + wobble + height * 0.65, top + wobble + height], // 받침
        ];
        for (var k = 0; k < parts.length; k++) {
          final s = InkStroke(<InkPoint>[
            InkPoint(x + k * 14, parts[k][0], pen.t),
            InkPoint(x + k * 14 + 20, (parts[k][0] + parts[k][1]) / 2, pen.t + 40),
            InkPoint(x + k * 14 + 8, parts[k][1], pen.t + 80),
          ]);
          final row = assignLine(
            stroke: s,
            rowHeight: rh,
            bands: buildBands(page),
            activeRow: pen.active,
            lastEndMs: pen.lastEnd,
            lastEndX: pen.lastX,
          );
          s.row = row;
          page.add(s);
          rows.add(row);
          if (row >= 0) pen.active = row;
          pen.lastEnd = pen.t + 80;
          pen.lastX = s.points.last.x;
          pen.t += 80 + 180;
        }
      }
      return rows;
    }

    test('칸 두 개에 걸치는 큰 글씨도 한 줄로 묶인다', () {
      final page = <InkStroke>[];
      final pen = _Pen();
      final rows = writeLine(page, pen, top: 270, height: 110); // 칸 4~5에 걸친다
      expect(rows.toSet().length, 1);
    });

    test('줄 간격이 글씨 높이와 비슷해도 줄마다 따로 묶인다', () {
      final page = <InkStroke>[];
      final pen = _Pen();
      final ids = <int>[];
      for (var line = 0; line < 6; line++) {
        final rows = writeLine(page, pen, top: 270 + line * 125.0, height: 105);
        expect(rows.toSet().length, 1, reason: '줄 $line 이 쪼개짐: $rows');
        ids.add(rows.first);
      }
      expect(ids.toSet().length, 6, reason: '다른 줄이 합쳐짐: $ids');
      final sorted = List<int>.of(ids)..sort();
      expect(ids, sorted); // 위에서 아래 순서가 번호 순서와 같다
    });

    test('짧은 줄 다음 줄도 따로 묶인다', () {
      final page = <InkStroke>[];
      final pen = _Pen();
      final a = writeLine(page, pen, top: 300, height: 100, syllables: 3);
      final b = writeLine(page, pen, top: 430, height: 100, syllables: 3);
      expect(a.toSet().length, 1);
      expect(b.toSet().length, 1);
      expect(a.first == b.first, isFalse);
    });

    test('작은 글씨를 칸 안에 써도 줄마다 따로 묶인다', () {
      final page = <InkStroke>[];
      final pen = _Pen();
      final ids = <int>[];
      for (var line = 0; line < 4; line++) {
        final rows = writeLine(page, pen, top: 70 + line * 64.0, height: 44);
        expect(rows.toSet().length, 1, reason: '줄 $line: $rows');
        ids.add(rows.first);
      }
      expect(ids.toSet().length, 4);
    });

    test('한참 뒤에 돌아와 덧쓴 획은 겹치는 줄에 들어간다', () {
      final page = <InkStroke>[];
      final pen = _Pen();
      final first = writeLine(page, pen, top: 270, height: 110).first;
      writeLine(page, pen, top: 400, height: 110);
      final late = InkStroke(<InkPoint>[InkPoint(700, 300, pen.t + 9000), InkPoint(720, 350, pen.t + 9050)]);
      final row = assignLine(
        stroke: late,
        rowHeight: rh,
        bands: buildBands(page),
        activeRow: pen.active,
        lastEndMs: pen.lastEnd,
        lastEndX: pen.lastX,
      );
      expect(row, first);
    });

    test('긴 화살표, 밑줄, 큰 동그라미는 글씨가 아니다', () {
      final arrow = InkStroke(<InkPoint>[
        for (var i = 0; i <= 20; i++) InkPoint(800 - i * 28.0, 700 + i * 14.0, i * 10),
      ]);
      expect(isDrawingStroke(arrow, rh), isTrue);
      final underline = InkStroke(<InkPoint>[
        for (var i = 0; i <= 20; i++) InkPoint(100 + i * 25.0, 500 + (i % 2) * 2.0, i * 10),
      ]);
      expect(isDrawingStroke(underline, rh), isTrue);
      final circle = InkStroke(<InkPoint>[
        for (var i = 0; i <= 40; i++)
          InkPoint(600 + 115 * _cos(i / 40), 400 + 62 * _sin(i / 40), i * 10),
      ]);
      expect(isDrawingStroke(circle, rh), isTrue);
      expect(assignLine(stroke: circle, rowHeight: rh, bands: <int, LineBand>{}), kDrawingRow);
    });

    test('글자 획(큰 ㅇ, 긴 세로획)은 글씨로 본다', () {
      final ieung = InkStroke(<InkPoint>[
        for (var i = 0; i <= 20; i++) InkPoint(200 + 28 * _cos(i / 20), 300 + 30 * _sin(i / 20), i * 10),
      ]);
      expect(isDrawingStroke(ieung, rh), isFalse);
      final tall = InkStroke(<InkPoint>[InkPoint(300, 250, 0), InkPoint(302, 330, 50), InkPoint(301, 400, 100)]);
      expect(isDrawingStroke(tall, rh), isFalse);
    });

    test('그림 획은 줄 범위에 넣지 않는다', () {
      final s = stroke(<double>[100, 120, 140]);
      s.row = kDrawingRow;
      expect(buildBands(<InkStroke>[s]), isEmpty);
    });
  });

  group('달력', () {
    test('2026년 11월: 1일이 일요일', () {
      final g = monthGrid(DateTime(2026, 11, 15));
      expect(g.length, 42);
      expect(g.first, DateTime(2026, 11, 1));
      expect(g[25], DateTime(2026, 11, 26));
      expect(g.last, DateTime(2026, 12, 12));
    });
    test('2026년 12월: 1일이 화요일 → 앞에 11월 날짜 2칸', () {
      final g = monthGrid(DateTime(2026, 12));
      expect(g.first, DateTime(2026, 11, 29));
      expect(g[2], DateTime(2026, 12, 1));
      expect(g.first.weekday, DateTime.sunday);
    });
    test('날짜 문자열', () {
      expect(parseIsoDate('2026-11-18'), DateTime(2026, 11, 18));
      expect(parseIsoDate(' 2026-2-3 '), DateTime(2026, 2, 3));
      expect(parseIsoDate('2026-02-30'), isNull);
      expect(parseIsoDate('2026-13-01'), isNull);
      expect(parseIsoDate('11/18'), isNull);
      expect(fmtIso(DateTime(2026, 2, 3)), '2026-02-03');
      expect(fmtYm(DateTime(2026, 11, 18)), '2026년 11월');
      expect(dayKey(DateTime(2026, 11, 18, 15)), 20261118);
      expect(sameDay(DateTime(2026, 11, 18, 1), DateTime(2026, 11, 18, 23)), isTrue);
      expect(sameDay(DateTime(2026, 11, 18), DateTime(2026, 11, 19)), isFalse);
    });
  });

  group('저장 형식 (v1.0에서 늘어난 칸)', () {
    test('획의 줄 번호, 정리 문서가 저장되고 다시 읽힌다', () {
      final n = Note(title: 't', doc: '# 제목\n- 항목');
      final s = stroke(<double>[126, 135, 140]);
      s.row = 1;
      n.strokes.add(s);
      n.strokes.add(stroke(<double>[10, 20, 30]));
      final row = n.toRow();
      row['id'] = 3;
      final back = Note.fromRow(row);
      expect(back.doc, '# 제목\n- 항목');
      expect(back.strokes[0].row, 1);
      expect(back.strokes[1].row, isNull); // 줄 번호가 없는 획(예전 노트)도 읽힌다
      expect(back.strokes[1].rowFor(64), 0);
    });
    test('예전 버전에서 저장한 노트(doc 칸 없음)도 읽힌다', () {
      final back = Note.fromRow(<String, dynamic>{
        'id': 1,
        'title': 'old',
        'strokes': '[]',
        'lines': '{"0":{"t":"내일 휴강","m":0}}',
        'created_at': 0,
        'updated_at': 0,
      });
      expect(back.doc, '');
      expect(back.text, '내일 휴강');
    });
    test('일정의 완료 표시와 줄 번호', () {
      final e = ScheduleEvent(type: EventType.submit, date: DateTime(2026, 12, 2), title: '과제', sourceRow: 4, done: true);
      final back = ScheduleEvent.fromRow(e.toRow());
      expect(back.sourceRow, 4);
      expect(back.done, isTrue);
      final old = ScheduleEvent.fromRow(<String, dynamic>{'type': 'quiz', 'date': 0, 'title': 'x'});
      expect(old.done, isFalse);
      expect(old.sourceRow, isNull);
    });
    test('획의 범위', () {
      final s = stroke(<double>[30, 10, 20], x: 5);
      expect(s.minY, 10);
      expect(s.maxY, 30);
      expect(s.minX, 5);
      expect(s.maxX, 7);
    });
  });
  group('홈 화면', () {
    test('시간대별 인사말', () {
      expect(greetingLine(DateTime(2026, 11, 30, 8)), '오늘도 좋은 하루 보내세요!');
      expect(greetingLine(DateTime(2026, 11, 30, 12, 30)), '좋은 점심 되세요!');
      expect(greetingLine(DateTime(2026, 11, 30, 19)), '오늘 하루는 어땠나요?');
      expect(greetingLine(DateTime(2026, 11, 30, 2)), '오늘 하루는 어땠나요?');
      expect(greetingLine(DateTime(2026, 11, 30, 11)), '좋은 점심 되세요!');
      expect(greetingLine(DateTime(2026, 11, 30, 15)), '오늘 하루는 어땠나요?');
    });
    test('이름이 있으면 이름을 넣고, 없으면 뺀다', () {
      expect(greetingHello('성준'), '안녕하세요, 성준님');
      expect(greetingHello('  '), '안녕하세요');
    });
    test('최근 날짜 표기', () {
      final now = DateTime(2026, 11, 30, 10);
      expect(fmtRecent(DateTime(2026, 11, 30, 1), now), '오늘');
      expect(fmtRecent(DateTime(2026, 11, 27, 23), now), '11/27');
    });
    test('즐겨찾기와 요약이 저장 형식에 들어가고 다시 읽힌다', () {
      final n = Note(title: '큐와 덱', summary: '큐는 선입선출', favorite: true);
      final row = n.toRow();
      expect(row['fav'], 1);
      expect(row['summary'], '큐는 선입선출');
      final back = Note.fromRow(row);
      expect(back.favorite, isTrue);
      expect(back.summary, '큐는 선입선출');
      expect(back.subtitle, '큐는 선입선출');
    });
    test('예전 버전에서 저장한 노트는 즐겨찾기 아님, 요약 없음', () {
      final row = Note(title: 'x').toRow()
        ..remove('fav')
        ..remove('summary');
      final back = Note.fromRow(row);
      expect(back.favorite, isFalse);
      expect(back.summary, '');
    });
    test('요약이 없으면 변환 텍스트 앞부분을 보인다', () {
      final n = Note(lines: <int, NoteLine>{0: NoteLine('담주 수 데구 과제'), 1: NoteLine('큐는 선입선출')});
      expect(n.subtitle, '담주 수 데구 과제 · 큐는 선입선출');
    });
  });
  group('노트 정렬과 글자 수', () {
    Note n(String title, int created, int updated) => Note(
          title: title,
          createdAt: DateTime(2026, 11, created),
          updatedAt: DateTime(2026, 11, updated),
        );
    final notes = <Note>[n('나비', 1, 20), n('', 2, 25), n('가방', 3, 10), n('다리', 4, 15)];
    List<String> titles(NoteSort s) => [for (final x in sortNotes(notes, s)) x.title];

    test('수정한 날짜', () {
      expect(titles(NoteSort.updatedDesc), <String>['', '나비', '다리', '가방']);
      expect(titles(NoteSort.updatedAsc), <String>['가방', '다리', '나비', '']);
    });
    test('만든 날짜', () {
      expect(titles(NoteSort.createdDesc), <String>['다리', '가방', '', '나비']);
      expect(titles(NoteSort.createdAsc), <String>['나비', '', '가방', '다리']);
    });
    test('이름순: 제목 없는 노트는 어느 방향이든 맨 뒤', () {
      expect(titles(NoteSort.nameAsc), <String>['가방', '나비', '다리', '']);
      expect(titles(NoteSort.nameDesc), <String>['다리', '나비', '가방', '']);
    });
    test('원래 목록은 바꾸지 않는다', () {
      sortNotes(notes, NoteSort.nameAsc);
      expect(notes.first.title, '나비');
    });
    test('저장된 이름으로 정렬 방식을 찾는다', () {
      expect(noteSortFromName('nameAsc'), NoteSort.nameAsc);
      expect(noteSortFromName(null), NoteSort.updatedDesc);
      expect(noteSortFromName('없는값'), NoteSort.updatedDesc);
    });
    test('글자 수: 공백 제외와 공백 포함', () {
      expect(countChars('담주 수 데구 과제'), (7, 10));
      expect(countChars('가나\n다 라'), (4, 5));
      expect(countChars(''), (0, 0));
    });
  });
  group('키보드로 쓴 줄', () {
    test('자리가 저장되고 다시 읽힌다', () {
      final n = Note(lines: <int, NoteLine>{
        2: NoteLine('담주 수 데구 과제', manual: true, x: 40.26, y: 128),
        5: NoteLine('손글씨 줄'),
      });
      final back = Note.fromRow(n.toRow());
      expect(back.lines[2]!.typed, isTrue);
      expect(back.lines[2]!.x, 40.3);
      expect(back.lines[2]!.y, 128);
      expect(back.lines[2]!.manual, isTrue);
      expect(back.lines[5]!.typed, isFalse);
      expect(back.lines[5]!.x, isNull);
    });
    test('줄 번호: 그 자리의 칸 번호, 이미 쓰는 번호면 아래의 빈 번호', () {
      expect(freeRowFor(130, 64, <int>{}), 2);
      expect(freeRowFor(130, 64, <int>{2}), 3);
      expect(freeRowFor(130, 64, <int>{2, 3, 4}), 5);
      expect(freeRowFor(-5, 64, <int>{}), 0);
    });
  });
  group('키보드 입력 칸(여러 줄)', () {
    test('엔터로 나뉜 줄을 줄 순서와 함께 나눈다. 빈 줄은 빠지지만 자리는 차지한다', () {
      expect(splitTypedLines('첫 줄\n둘째 줄'), <(int, String)>[(0, '첫 줄'), (1, '둘째 줄')]);
      expect(splitTypedLines('첫 줄\n\n  셋째 줄  \n'), <(int, String)>[(0, '첫 줄'), (2, '셋째 줄')]);
      expect(splitTypedLines('  \n'), <(int, String)>[]);
    });
    test('엔터를 눌러도 앞줄의 글이 뒷줄에 다시 들어가지 않는다', () {
      final lines = splitTypedLines('자바 시험\n');
      expect(lines.length, 1);
      expect(lines.first, (0, '자바 시험'));
    });
    test('위아래로 이어진 키보드 줄을 한 덩어리로 찾는다', () {
      final lines = <int, NoteLine>{
        1: NoteLine('가', manual: true, x: 40, y: 64),
        2: NoteLine('나', manual: true, x: 40, y: 128),
        9: NoteLine('다', manual: true, x: 40, y: 192), // 줄 번호는 떨어져 있어도 자리가 이어지면 같은 덩어리
        4: NoteLine('라', manual: true, x: 40, y: 320), // 한 줄 건너뜀 → 다른 덩어리
        5: NoteLine('마', manual: true, x: 200, y: 256), // 왼쪽 자리가 다름
        6: NoteLine('손글씨'),
      };
      expect(typedBlock(lines, 2, 64), <int>[1, 2, 9]);
      expect(typedBlock(lines, 9, 64), <int>[1, 2, 9]);
      expect(typedBlock(lines, 4, 64), <int>[4]);
      expect(typedBlock(lines, 6, 64), <int>[]);
      expect(typedBlock(lines, 99, 64), <int>[]);
    });
  });
  group('형광펜', () {
    test('반투명한 색의 획은 형광펜이다', () {
      final pts = <InkPoint>[InkPoint(0, 0, 0), InkPoint(10, 0, 5)];
      expect(InkStroke(pts, color: 0x73FFE100, width: 20).isHighlighter, isTrue);
      expect(InkStroke(pts, color: 0xFF1A1A1A).isHighlighter, isFalse);
    });
    test('형광펜 색이 저장되고 다시 읽힌다', () {
      final pts = <InkPoint>[InkPoint(0, 0, 0), InkPoint(10, 0, 5)];
      final n = Note(strokes: <InkStroke>[InkStroke(pts, color: 0x73FFE100, width: 20, row: -1)]);
      final back = Note.fromRow(n.toRow());
      expect(back.strokes.single.isHighlighter, isTrue);
      expect(back.strokes.single.color, 0x73FFE100);
      expect(back.strokes.single.width, 20);
    });
  });
}
