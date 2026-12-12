// 동기화의 순수한 부분 테스트: 노트를 레코드로 쪼개기, 달라진 것 고르기, 받은 것을 노트에 반영하기.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpick/models/models.dart';
import 'package:inkpick/sync/sync_records.dart';

InkStroke stroke(double x, {String? id, int color = 0xFF1A1A1A, int? row}) => InkStroke(
      <InkPoint>[InkPoint(x, 10, 1000), InkPoint(x + 20, 30, 1040)],
      id: id,
      color: color,
      row: row,
    );

Note sample() {
  final n = Note(uid: 'n1', title: '자바 3주차', rowHeight: 64, createdAt: DateTime(2026, 12, 1), updatedAt: DateTime(2026, 12, 2));
  n.strokes.addAll(<InkStroke>[stroke(10, id: 's1', row: 0), stroke(50, id: 's2', row: 0)]);
  n.lines[0] = NoteLine('스택은 후입선출', raw: '스택은 후입선촐');
  n.lines[3] = NoteLine('키보드로 쓴 줄', manual: true, x: 40, y: 200);
  return n;
}

Map<String, ({String hash, String? noteUid})> shadowOf(List<SyncRecord> records) => <String, ({String hash, String? noteUid})>{
      for (final r in records) r.key: (hash: r.hash, noteUid: r.noteId)
    };

/// 서버를 한 번 거친 것처럼: JSON으로 바꿨다가 되읽는다(자바스크립트는 64.0을 64로 돌려준다)
SyncRecord throughServer(SyncRecord r) {
  final text = jsonEncode(r.toJson()).replaceAllMapped(RegExp(r'(\d)\.0(?=[,\]}])'), (Match m) => m[1]!);
  return SyncRecord.fromJson(Map<String, dynamic>.from(jsonDecode(text) as Map));
}

void main() {
  group('노트를 레코드로', () {
    test('노트 정보 1개 + 획마다 1개 + 줄마다 1개', () {
      final r = noteRecords(sample(), 'f1');
      expect(<String>[for (final x in r) x.key], <String>['note/n1', 'stroke/s1', 'stroke/s2', 'line/n1:0', 'line/n1:3']);
      expect(r[0].data['subject'], 'f1');
      expect(r[1].noteId, 'n1');
      expect(r[1].data.containsKey('i'), isFalse); // id는 레코드의 이름으로 따로 간다
      expect(r[4].data['x'], 40.0);
    });

    test('아무것도 없는 새 노트는 올리지 않는다', () {
      expect(noteRecords(Note(), null), isEmpty);
      expect(noteRecords(Note(title: '제목만'), null).length, 1);
    });

    test('휴지통에 넣은 노트는 trashedAt으로 간다', () {
      final n = sample()..deletedAt = DateTime(2026, 12, 5);
      expect(noteRecords(n, null).first.data['trashedAt'], DateTime(2026, 12, 5).millisecondsSinceEpoch);
    });
  });

  group('지문', () {
    test('서버를 거쳐 와도(64.0 → 64), 이름표 순서가 달라도 같은 내용이면 같다', () {
      for (final r in noteRecords(sample(), 'f1')) {
        expect(throughServer(r).hash, r.hash);
      }
      const a = SyncRecord(kind: 'note', id: 'x', data: <String, dynamic>{'title': 't', 'rowHeight': 64});
      const b = SyncRecord(kind: 'note', id: 'x', data: <String, dynamic>{'rowHeight': 64.0, 'title': 't'});
      expect(a.hash, b.hash);
      const c = SyncRecord(kind: 'note', id: 'x', data: <String, dynamic>{'title': 't2', 'rowHeight': 64});
      expect(a.hash == c.hash, isFalse);
    });

    test('예전 버전의 획(id 없음)은 다시 읽어도 같은 id를 받는다', () {
      final old = <String, dynamic>{'c': 4279900698, 'w': 3.0, 't0': 5, 'p': <Object?>[<num>[1, 2, 0], <num>[3, 4, 9]]};
      final a = InkStroke.fromJson(old).id;
      expect(InkStroke.fromJson(Map<String, dynamic>.from(jsonDecode(jsonEncode(old)) as Map)).id, a);
      expect(a.startsWith('s'), isTrue);
      // 한 번 저장하면 그 id가 그대로 남는다
      expect(InkStroke.fromJson(InkStroke.fromJson(old).toJson()).id, a);
      expect(stroke(1).id == stroke(1).id, isFalse); // 새로 그은 획은 저마다 다른 id
    });
  });

  group('올릴 것 고르기', () {
    test('처음에는 전부, 그 뒤에는 달라진 것만', () {
      final n = sample();
      final first = changesToPush(noteRecords(n, null), <String, ({String hash, String? noteUid})>{});
      expect(first.length, 5);
      expect(first.first.kind, 'note'); // 노트 정보가 먼저 간다
      final shadow = shadowOf(first);
      expect(changesToPush(noteRecords(n, null), shadow), isEmpty);

      n.strokes.add(stroke(90, id: 's3'));
      n.lines[0] = NoteLine('스택은 LIFO');
      n.strokes.removeWhere((InkStroke s) => s.id == 's1');
      n.lines.remove(3);
      final second = changesToPush(noteRecords(n, null), shadow);
      expect(<String>{for (final r in second) '${r.key}${r.deleted ? ' 삭제' : ''}'},
          <String>{'stroke/s3', 'line/n1:0', 'stroke/s1 삭제', 'line/n1:3 삭제'});
      expect(second.firstWhere((SyncRecord r) => r.id == 's1').noteId, 'n1'); // 지운 것도 어느 노트 것인지 안다
    });

    test('노트를 완전히 지우면 그 노트의 레코드가 모두 삭제로 올라간다', () {
      final shadow = shadowOf(noteRecords(sample(), null));
      final out = changesToPush(<SyncRecord>[], shadow);
      expect(out.length, 5);
      expect(out.every((SyncRecord r) => r.deleted), isTrue);
    });
  });

  group('받은 것을 노트에 반영', () {
    test('다른 기기의 노트를 그대로 되살린다', () {
      final from = sample()..favorite = true;
      final to = Note(uid: 'n1');
      for (final r in noteRecords(from, 'f1')) {
        applyToNote(to, throughServer(r), (String uid) => uid == 'f1' ? 7 : null);
      }
      expect(to.title, '자바 3주차');
      expect(to.subjectId, 7);
      expect(to.favorite, isTrue);
      expect(to.createdAt, DateTime(2026, 12, 1));
      expect(<String>[for (final s in to.strokes) s.id], <String>['s1', 's2']);
      expect(to.strokes.first.points.length, 2);
      expect(to.strokes.first.row, 0);
      expect(to.lines[0]!.text, '스택은 후입선출');
      expect(to.lines[0]!.raw, '스택은 후입선촐');
      expect(to.lines[3]!.typed, isTrue);
      // 되살린 노트를 다시 쪼개면 원래와 같은 지문이 나온다(같은 것을 또 올리지 않는다)
      expect(changesToPush(noteRecords(to, 'f1'), shadowOf(noteRecords(from, 'f1'))), isEmpty);
    });

    test('획 추가·삭제, 줄 고치기·삭제, 웹에서 휴지통으로', () {
      final n = sample();
      // 웹에서 그은 획: 줄 번호가 없다
      const web = SyncRecord(kind: 'stroke', id: 'w1', noteId: 'n1', data: <String, dynamic>{
        'c': 4279900698, 'w': 3, 't0': 100, 'p': <Object?>[<num>[5, 70, 0], <num>[30, 90, 12]],
      });
      expect(applyToNote(n, web, (_) => null), isTrue);
      expect(applyToNote(n, web, (_) => null), isFalse); // 두 번 와도 한 번만
      expect(n.strokes.last.id, 'w1');
      expect(n.strokes.last.row, isNull);
      expect(applyToNote(n, const SyncRecord(kind: 'stroke', id: 's1', noteId: 'n1', deleted: true), (_) => null), isTrue);
      expect(<String>[for (final s in n.strokes) s.id], <String>['s2', 'w1']);
      applyToNote(n, const SyncRecord(kind: 'line', id: 'n1:0', noteId: 'n1', data: <String, dynamic>{'t': '고친 글', 'm': 1}), (_) => null);
      expect(n.lines[0]!.text, '고친 글');
      expect(n.lines[0]!.manual, isTrue);
      applyToNote(n, const SyncRecord(kind: 'line', id: 'n1:3', noteId: 'n1', deleted: true), (_) => null);
      expect(n.lines.containsKey(3), isFalse);
      applyToNote(n, const SyncRecord(kind: 'note', id: 'n1', data: <String, dynamic>{'title': '웹 제목', 'trashedAt': 1797000000000}), (_) => null);
      expect(n.title, '웹 제목');
      expect(n.deletedAt, isNotNull);
    });

    test('글이 없는 손글씨 줄을 찾는다(웹에서 그은 글씨를 앱이 인식하려고)', () {
      final n = sample();
      n.strokes.add(stroke(10, id: 'w1', row: 2));
      n.strokes.add(stroke(10, id: 'h1', row: 5, color: 0x73FFE100)); // 형광펜은 글씨가 아니다
      expect(rowsWithoutText(n, (InkStroke s) => s.row ?? -1), <int>{2});
    });
  });

  test('폴더 레코드', () {
    final r = folderRecord(Subject(uid: 'f1', name: '자바프로그래밍', aliases: <String>['자바'], color: 0xFF2E75B6));
    expect(r.key, 'folder/f1');
    expect(r.data['name'], '자바프로그래밍');
    expect(throughServer(r).hash, r.hash);
  });
}
