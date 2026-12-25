import 'package:flutter_test/flutter_test.dart';
import 'package:inkpick/models/models.dart';
import 'package:inkpick/models/rec.dart';
import 'package:inkpick/parser/schedule_parser.dart';
import 'package:inkpick/services/llm_service.dart';
import 'package:inkpick/sync/sync_records.dart';
import 'package:inkpick/util/rec_text.dart';

void main() {
  // 2026-12-14(월) 10:00:00 에 시작한 10분짜리 녹음
  final at = DateTime(2026, 12, 14, 10).millisecondsSinceEpoch;
  NoteRec rec() => NoteRec(
        id: 'r1',
        noteUid: 'n1',
        at: at,
        dur: 600000,
        title: '녹음',
        segs: const <RecSeg>[
          RecSeg(0, 2400, '오늘은 스택과 큐를 배웁니다.'),
          RecSeg(2600, 6800, '다음 주 수요일까지 자바 과제 제출하세요. 그리고 다음 주 수요일까지 자바 과제 제출입니다.'),
          RecSeg(7000, 9000, '중간고사 범위는 3장부터 5장까지입니다.'),
          RecSeg(60000, 64000, '12월 18일 금요일 10시에 데구 기말 시험을 봅니다.'),
        ],
      );
  final parser = ScheduleParser(semester: Semester(startDate: DateTime(2026, 8, 24)), subjects: <Subject>[
    Subject(id: 1, name: '데이터구조', aliases: <String>['데구']),
    Subject(id: 2, name: '자바프로그래밍', aliases: <String>['자바']),
  ]);

  group('녹음 기록', () {
    test('시각 표기', () {
      expect(clock(0), '0:00');
      expect(clock(65000), '1:05');
      expect(clock(3723000), '1:02:03');
      expect(clock(-5), '0:00');
      expect(defaultRecTitle(DateTime(2026, 12, 22, 9, 5)), '녹음 12/22 09:05');
    });

    test('재생 위치에서 말하고 있는 조각', () {
      final segs = rec().segs;
      expect(segAt(segs, 0), 0);
      expect(segAt(segs, 2500), 0); // 말 사이에서는 바로 앞 조각
      expect(segAt(segs, 2600), 1);
      expect(segAt(segs, 30000), 2);
      expect(segAt(segs, 999999), 3);
      expect(segAt(const <RecSeg>[RecSeg(500, 900, 'a')], 100), -1);
    });

    test('획을 쓴 때가 녹음의 어디인가', () {
      final r = rec();
      InkStroke stroke(int ms) => InkStroke(<InkPoint>[InkPoint(10, 10, at + ms), InkPoint(20, 12, at + ms + 80)]);
      expect(strokeOffset(r, stroke(30000)), 30000);
      expect(strokeOffset(r, stroke(-500)), 0); // 시작 직전은 처음으로
      expect(strokeOffset(r, stroke(-60000)), isNull); // 녹음 전에 쓴 획
      expect(strokeOffset(r, stroke(700000)), isNull); // 녹음이 끝난 뒤
      // 녹음이 둘이면 그 획을 쓸 때 돌던 것을 고른다
      final later = NoteRec(id: 'r2', noteUid: 'n1', at: at + 3600000, dur: 60000);
      expect(recForStroke(<NoteRec>[r, later], stroke(30000))?.$1.id, 'r1');
      expect(recForStroke(<NoteRec>[r, later], stroke(3600000 + 5000))?.$1.id, 'r2');
      expect(recForStroke(<NoteRec>[r, later], stroke(1800000)), isNull);
      expect(writtenBy(r, stroke(30000), 31000), isTrue);
      expect(writtenBy(r, stroke(30000), 29000), isFalse);
    });

    test('누른 자리에서 가장 가까운 획(형광펜은 건너뛴다)', () {
      final a = InkStroke(<InkPoint>[InkPoint(100, 100, 1), InkPoint(140, 100, 2)]);
      final b = InkStroke(<InkPoint>[InkPoint(100, 200, 3), InkPoint(140, 200, 4)]);
      final hi = InkStroke(<InkPoint>[InkPoint(100, 150, 5), InkPoint(140, 150, 6)], color: 0x66FFD23F);
      expect(strokeNear(<InkStroke>[a, b, hi], 120, 108)?.id, a.id);
      expect(strokeNear(<InkStroke>[a, b, hi], 120, 190)?.id, b.id);
      expect(strokeNear(<InkStroke>[a, b, hi], 120, 150), isNull); // 형광펜만 가까우면 없다
      expect(strokeNear(<InkStroke>[a, b], 400, 400), isNull);
    });

    test('말한 글에서 일정 찾기: 녹음한 날 기준으로 날짜를 세고, 같은 일정은 한 번만', () {
      final found = findRecSchedules(parser, rec());
      expect(found.length, 2);
      expect(found[0].result.date, DateTime(2026, 12, 23));
      expect(found[0].result.type, EventType.submit);
      expect(found[0].result.subject?.name, '자바프로그래밍');
      expect(found[0].seg, 1);
      expect(found[0].at, 2600);
      expect(found[1].result.date, DateTime(2026, 12, 18, 10));
      expect(found[1].result.type, EventType.exam);
      // 범위 안내("3장부터 5장까지")는 일정이 아니다
      expect(found.any((RecSchedule s) => s.text.contains('3장')), isFalse);
    });

    test('동기화 레코드로 바꾸고 되돌리기: 이 기기에만 있는 값은 가지 않는다', () {
      final r = rec()
        ..path = '/data/audio/r1.m4a'
        ..status = RecStatus.working
        ..jobId = 'job'
        ..summary = '요약';
      final record = recRecord(r);
      expect(record.kind, 'rec');
      expect(record.noteId, 'n1');
      expect(record.data.containsKey('path'), isFalse);
      expect(record.data.containsKey('status'), isFalse);
      final back = NoteRec.fromData(record.id, record.noteId!, record.data)!;
      expect(back.segs.length, 4);
      expect(back.summary, '요약');
      expect(back.path, isNull);
      expect(back.status, RecStatus.done);
      // 다시 레코드로 만들면 지문이 같다(같은 내용을 계속 다시 올리지 않는다)
      expect(recRecord(back).hash, record.hash);
      // 모양이 틀리면 받지 않는다
      expect(NoteRec.fromData('x', 'n1', <String, dynamic>{'at': 'no', 'dur': 1}), isNull);
    });

    test('서버에서 온 내용을 덮어도 이 기기의 녹음 파일과 진행 상태는 남는다', () {
      final mine = NoteRec(id: 'r1', noteUid: 'n1', at: at, dur: 1000, path: '/a.m4a', status: RecStatus.working, jobId: 'j');
      mine.takeShared(NoteRec(id: 'r1', noteUid: 'n1', at: at, dur: 2000, title: '새 제목'));
      expect(mine.path, '/a.m4a');
      expect(mine.status, RecStatus.working);
      expect(mine.title, '새 제목');
      mine.status = RecStatus.idle;
      mine.takeShared(NoteRec(id: 'r1', noteUid: 'n1', at: at, dur: 2000, segs: const <RecSeg>[RecSeg(0, 1, '글')]));
      expect(mine.status, RecStatus.done);
      expect(mine.segs.length, 1);
      // 글이 있는 기록에 글 없는 내용이 와도 글을 잃지 않는다
      mine.takeShared(NoteRec(id: 'r1', noteUid: 'n1', at: at, dur: 2000));
      expect(mine.segs.length, 1);
    });

    test('글 전체와 길이', () {
      expect(recPlainText(rec()).split('\n').length, 4);
      expect(recPlainText(rec(), withTime: true), startsWith('[0:00] 오늘은'));
      expect(durationFromSegs(rec().segs, 1000), 64000);
    });

    test('AI 요약 응답 읽기: 항목으로 맞추고, 원문보다 길게 지어낸 것은 버린다', () {
      final original = '오늘은 스택과 큐를 배웁니다. 다음 주 수요일까지 자바 과제 제출하세요. 중간고사 범위는 3장부터 5장까지입니다.';
      final ok = LlmService.parseSpeechResponse('{"title": "스택과 큐", "summary": "- 스택과 큐\\n[일정] 다음 주 수요일 자바 과제\\n\\n- 중간고사 3~5장"}', original)!;
      expect(ok.$1, '스택과 큐');
      expect(ok.$2.split('\n'), <String>['- 스택과 큐', '- [일정] 다음 주 수요일 자바 과제', '- 중간고사 3~5장']);
      expect(LlmService.parseSpeechResponse('{"title": "x"}', original), isNull);
      expect(LlmService.parseSpeechResponse('{"summary": "${'가' * 600}"}', original), isNull);
      expect(LlmService.parseSpeechResponse('글', original), isNull);
    });

    test('녹음에서 찾기: 제목, 요약, 말한 마디', () {
      final r = rec()..summary = '- 스택과 큐의 차이\n- [일정] 과제 제출';
      expect(recMatch(<NoteRec>[r], '중간고사'), '중간고사 범위는 3장부터 5장까지입니다.');
      expect(recMatch(<NoteRec>[r], '차이'), '- 스택과 큐의 차이');
      expect(recMatch(<NoteRec>[r], '녹음'), '녹음');
      expect(recMatch(<NoteRec>[r], '없는말'), isNull);
      expect(recMatch(null, '큐'), isNull);
      expect(recMatch(<NoteRec>[r], '  '), isNull);
    });

    test('노트에 넣을 글 나누기: 띄어쓰기에서 끊고, 항목이 넘어가면 들여 쓴다', () {
      expect(wrapForNote('짧은 글'), <String>['짧은 글']);
      final long = wrapForNote('- 다음 주 수요일까지 자바 과제를 제출하고 발표 자료도 같이 올립니다', width: 20);
      expect(long.length, greaterThan(1));
      expect(long.first.startsWith('- '), isTrue);
      expect(long[1].startsWith('  '), isTrue);
      expect(long.every((String l) => l.length <= 22), isTrue);
      expect(long.join(' ').replaceAll(RegExp(r'\s+'), ' '), '- 다음 주 수요일까지 자바 과제를 제출하고 발표 자료도 같이 올립니다');
      expect(wrapForNote('가' * 50, width: 20).length, 3); // 띄어쓰기가 없으면 글자 수로
      expect(wrapForNote('첫 줄\n\n둘째 줄'), <String>['첫 줄', '둘째 줄']);
    });

    test('노트 맨 아래에 붙이기: 있던 내용과 한 줄 띄우고, 줄 번호가 겹치지 않는다', () {
      final note = Note(rowHeight: 64);
      note.strokes.add(InkStroke(<InkPoint>[InkPoint(10, 200, 1), InkPoint(60, 240, 2)])); // 4번째 줄쯤까지 필기
      note.lines[1] = NoteLine('손글씨에서 나온 줄');
      final rows = appendTextToNote(note, <String>['요약 첫 줄', '', '요약 둘째 줄']);
      expect(rows.length, 2);
      expect(rows.toSet().length, 2);
      final first = note.lines[rows[0]]!, second = note.lines[rows[1]]!;
      expect(first.typed && second.typed, isTrue);
      expect(first.y! > 240 + 64, isTrue); // 필기 아래로 한 줄 띄움
      expect(second.y! - first.y!, 64);
      expect(first.manual, isTrue);
      expect(note.lines[1]!.text, '손글씨에서 나온 줄'); // 있던 줄은 그대로
      // 빈 노트면 위쪽부터
      final empty = Note(rowHeight: 64);
      appendTextToNote(empty, <String>['첫 줄']);
      expect(empty.lines.values.single.y! < 128, isTrue);
    });
  });
}
