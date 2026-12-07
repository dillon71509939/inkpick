// 필기의 형식 읽기(들여쓰기·제목·목록·강조·문단)와 일정 맥락 이어받기 테스트.
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpick/models/models.dart';
import 'package:inkpick/parser/schedule_parser.dart';
import 'package:inkpick/util/doc_structure.dart';

/// (left, top)에서 시작해 너비 w, 높이 h를 차지하는 손글씨 한 줄
InkStroke ink(int row, double left, double top, {double w = 200, double h = 30}) => InkStroke(
      <InkPoint>[InkPoint(left, top, 0), InkPoint(left + w, top + h, 10)],
      row: row,
    );

void main() {
  group('필기 형식 읽기', () {
    Note sample() {
      final n = Note(rowHeight: 64);
      // 0: 큰 글씨 제목, 1~2: 본문, 3: 들여쓴 줄, 4: 한 줄 건너뛴 문단
      n.strokes.addAll(<InkStroke>[
        ink(0, 40, 10, h: 50),
        ink(1, 40, 80),
        ink(2, 40, 144),
        ink(3, 110, 208),
        ink(5, 40, 340),
        // 2번 줄 위에 그은 형광펜
        InkStroke(<InkPoint>[InkPoint(40, 158, 0), InkPoint(240, 160, 5)], color: 0x66FFE100, width: 18, row: -1),
      ]);
      n.lines[0] = NoteLine('자료구조 3주차');
      n.lines[1] = NoteLine('- 스택은 후입선출');
      n.lines[2] = NoteLine('시험에 나옴');
      n.lines[3] = NoteLine('push pop');
      n.lines[5] = NoteLine('1. 큐는 선입선출');
      return n;
    }

    test('제목·목록·들여쓰기·강조·문단', () {
      final s = buildStructure(sample());
      expect(s.length, 5);
      expect(s[0].kind, DocKind.heading);
      expect(s[1].kind, DocKind.bullet);
      expect(s[1].text, '스택은 후입선출');
      expect(s[2].emphasized, isTrue);
      expect(s[1].emphasized, isFalse);
      expect(s[3].indent, 1);
      expect(s[4].kind, DocKind.numbered);
      expect(s[4].marker, '1.');
      expect(s[4].gapBefore, isTrue);
      expect(s[3].gapBefore, isFalse);
    });

    test('글로 옮기기', () {
      final t = structuredTextOf(sample());
      expect(t, '# 자료구조 3주차\n- 스택은 후입선출\n**시험에 나옴**\n  - push pop\n\n1. 큐는 선입선출');
      expect(structuredTextOf(sample(), markEmphasis: false).contains('**'), isFalse);
    });

    test('붙여 넣은 글은 줄 앞 빈칸이 들여쓰기', () {
      final n = Note();
      n.lines[0] = NoteLine('다음주 목요일 일정', manual: true);
      n.lines[1] = NoteLine('  09시~12시 정규 자바 수업', manual: true);
      n.lines[2] = NoteLine('    범위 1~10장', manual: true);
      final s = buildStructure(n);
      expect(<int>[for (final l in s) l.indent], <int>[0, 1, 2]);
      expect(structuredText(s), '다음주 목요일 일정\n  - 09시~12시 정규 자바 수업\n    - 범위 1~10장');
    });

    test('키보드로 쓴 줄은 놓인 자리로 순서와 들여쓰기를 정한다', () {
      final n = Note(rowHeight: 64);
      n.strokes.add(ink(0, 40, 80));
      n.lines[0] = NoteLine('손글씨 줄');
      n.lines[7] = NoteLine('위에 놓은 글', manual: true, x: 40, y: 0);
      n.lines[8] = NoteLine('들여 놓은 글', manual: true, x: 120, y: 128);
      final s = buildStructure(n);
      expect(<int>[for (final l in s) l.row], <int>[7, 0, 8]);
      expect(s[2].indent > 0, isTrue);
    });
  });

  group('일정 맥락 이어받기', () {
    final parser = ScheduleParser(
      semester: Semester(startDate: DateTime(2026, 8, 24)),
      subjects: <Subject>[
        Subject(id: 2, name: '자바프로그래밍', aliases: <String>['자바']),
        Subject(id: 4, name: '사무자동화', aliases: <String>[]),
      ],
    );
    final now = DateTime(2026, 12, 7, 10); // 월요일
    final lines = <String>[
      '@all 다음주 목요일 자바보강 12시~13시으로 땡겼습니다.',
      '다음주 목요일 일정',
      '09시~12시 정규 자바 수업',
      '12시~13시 보강 자바 수업',
      '14시~15시 학과장님 주관 사무자동화 필기시험(범위 1~10장)',
    ];
    List<ParseResult> run() {
      final before = <ParseResult>[];
      final out = <ParseResult>[];
      for (final l in lines) {
        final r = parser.parse(l, now: now).inheritDate(before);
        out.add(r);
        before.insert(0, r);
      }
      return out;
    }

    test('날짜 없는 줄이 윗줄의 날짜를 이어받는다', () {
      final r = run();
      expect(r[0].date, DateTime(2026, 12, 17, 12));
      expect(r[0].type, EventType.makeup);
      expect(r[3].date, DateTime(2026, 12, 17, 12));
      expect(r[3].type, EventType.makeup);
      expect(r[4].date, DateTime(2026, 12, 17, 14));
      expect(r[4].type, EventType.exam);
      expect(r[4].isRange, isFalse);
      expect(r[4].isSuggestible, isTrue);
      expect(r[2].date, DateTime(2026, 12, 17, 9));
    });

    test('시각이 없는 줄과 범위 안내 줄은 이어받지 않는다', () {
      final head = parser.parse('다음주 목요일 일정', now: now);
      expect(parser.parse('자바 과제', now: now).inheritDate(<ParseResult>[head]).date, isNull);
      final range = parser.parse('중간 범위는 5주차부터', now: now);
      expect(range.isRange, isTrue);
      expect(range.inheritDate(<ParseResult>[head]).isSuggestible, isFalse);
    });
  });
}
