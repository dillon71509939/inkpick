// 동기화의 순수한 부분(화면·DB·네트워크를 모른다). 그래서 테스트하기 쉽다.
//
// 생각하는 방법
//   · 노트 한 개를 여러 "레코드"로 쪼갠다: 노트 정보 1개 + 획마다 1개 + 글 줄마다 1개.
//     이렇게 쪼개면 태블릿에서 획을 긋는 동안 웹에서 다른 획을 그어도 서로 덮어쓰지 않는다.
//   · 레코드마다 내용의 지문을 적어 둔다("그림자"). 지금 지문이 그림자와 다르면 고친 것,
//     그림자에만 있으면 지운 것이다. 이 차이만 서버로 올린다.
//   · 서버에서 받은 레코드는 노트에 그대로 반영한다(나중에 도착한 것이 이긴다).
import 'dart:convert';

import '../models/models.dart';
import '../models/rec.dart';

/// 서버와 주고받는 한 조각.
class SyncRecord {
  final String kind; // note | stroke | line | folder
  final String id;
  final String? noteId; // 획·줄이 속한 노트의 uid
  final Map<String, dynamic> data;
  final bool deleted;
  final int seq; // 서버가 매긴 번호(올릴 때는 0)

  const SyncRecord({
    required this.kind,
    required this.id,
    this.noteId,
    this.data = const <String, dynamic>{},
    this.deleted = false,
    this.seq = 0,
  });

  String get key => '$kind/$id';

  /// 내용의 지문. 같은 내용이면 어느 기기에서 계산해도 같아야 하므로, 모양을 하나로 맞춘 뒤에 계산한다.
  String get hash => fingerprint(jsonEncode(canonical(data)));

  Map<String, dynamic> toJson() => <String, dynamic>{
        'kind': kind,
        'id': id,
        if (noteId != null) 'noteId': noteId,
        if (deleted) 'deleted': true else 'data': data,
      };

  factory SyncRecord.fromJson(Map<String, dynamic> j) => SyncRecord(
        kind: j['kind'] as String,
        id: j['id'] as String,
        noteId: j['noteId'] as String?,
        data: Map<String, dynamic>.from((j['data'] as Map?) ?? const <String, dynamic>{}),
        deleted: j['deleted'] == true,
        seq: (j['seq'] as num?)?.toInt() ?? 0,
      );
}

/// 값의 모양을 하나로 맞춘다: 이름표(키)는 가나다순으로, 3.0 같은 수는 3으로.
/// 서버(자바스크립트)는 3.0을 3으로 돌려주고, 웹과 앱은 키를 적는 순서가 다를 수 있다.
/// 맞추지 않으면 내용이 같은데도 지문이 달라져 같은 것을 계속 다시 올리게 된다.
Object? canonical(Object? v) {
  if (v is double && v.isFinite && v == v.truncateToDouble()) return v.toInt();
  if (v is List) return <Object?>[for (final e in v) canonical(e)];
  if (v is Map) {
    final keys = <String>[for (final k in v.keys) k as String]..sort();
    return <String, Object?>{for (final k in keys) k: canonical(v[k])};
  }
  return v;
}

/// 줄 레코드의 id: "노트uid:줄번호"
String lineRecordId(String noteUid, int row) => '$noteUid:$row';

int? rowOfLineRecord(String id) => int.tryParse(id.substring(id.lastIndexOf(':') + 1));

Map<String, dynamic> _lineData(NoteLine l) => <String, dynamic>{
      't': l.text,
      'm': l.manual ? 1 : 0,
      if (l.raw != null) 'r': l.raw,
      if (l.typed) 'x': (l.x! * 10).round() / 10,
      if (l.typed) 'y': (l.y! * 10).round() / 10,
    };

NoteLine _lineOf(Map<String, dynamic> d) => NoteLine(
      (d['t'] as String?) ?? '',
      manual: d['m'] == 1,
      raw: d['r'] as String?,
      x: (d['x'] as num?)?.toDouble(),
      y: (d['y'] as num?)?.toDouble(),
    );

/// 폴더(과목) 하나를 레코드로.
SyncRecord folderRecord(Subject s) => SyncRecord(
      kind: 'folder',
      id: s.uid,
      data: <String, dynamic>{'name': s.name, 'aliases': s.aliases, 'color': s.color},
    );

/// 녹음 기록 하나를 레코드로(글로 바뀐 결과와 제목·요약만. 녹음 파일은 가지 않는다).
SyncRecord recRecord(NoteRec r) => SyncRecord(kind: 'rec', id: r.id, noteId: r.noteUid, data: r.toData());

/// 노트 하나를 레코드들로. [folderUid]는 이 노트가 든 폴더의 uid(없으면 null).
/// 아무것도 없는 새 노트(획도 글도 제목도 없음)는 올리지 않는다.
List<SyncRecord> noteRecords(Note n, String? folderUid) {
  if (n.isBlank && n.title.trim().isEmpty) return const <SyncRecord>[];
  final trashed = n.deletedAt;
  return <SyncRecord>[
    SyncRecord(
      kind: 'note',
      id: n.uid,
      data: <String, dynamic>{
        'title': n.title,
        'rowHeight': n.rowHeight,
        if (n.paper != 'lined') 'paper': n.paper, // 기본(줄)이면 적지 않는다(예전 노트의 내용이 달라지지 않게)
        if (folderUid != null) 'subject': folderUid,
        if (n.favorite) 'fav': true,
        if (n.doc.isNotEmpty) 'doc': n.doc,
        if (n.summary.isNotEmpty) 'summary': n.summary,
        'createdAt': n.createdAt.millisecondsSinceEpoch,
        'updatedAt': n.updatedAt.millisecondsSinceEpoch,
        if (trashed != null) 'trashedAt': trashed.millisecondsSinceEpoch,
      },
    ),
    for (final s in n.strokes) SyncRecord(kind: 'stroke', id: s.id, noteId: n.uid, data: s.toData()),
    for (final e in n.lines.entries)
      SyncRecord(kind: 'line', id: lineRecordId(n.uid, e.key), noteId: n.uid, data: _lineData(e.value)),
  ];
}

/// 지금 기기에 있는 레코드와 그림자를 견주어, 서버로 올릴 것을 고른다.
/// 돌려주는 것: 새로 생겼거나 고친 레코드 + 지운 레코드("지워졌다" 표시).
List<SyncRecord> changesToPush(
  List<SyncRecord> local,
  Map<String, ({String hash, String? noteUid})> shadow,
) {
  final out = <SyncRecord>[];
  final seen = <String>{};
  for (final r in local) {
    seen.add(r.key);
    if (shadow[r.key]?.hash != r.hash) out.add(r);
  }
  for (final e in shadow.entries) {
    if (seen.contains(e.key)) continue;
    final cut = e.key.indexOf('/');
    out.add(SyncRecord(
      kind: e.key.substring(0, cut),
      id: e.key.substring(cut + 1),
      noteId: e.value.noteUid,
      deleted: true,
    ));
  }
  // 노트 정보가 획·줄보다 먼저 가게 한다(받는 쪽이 노트를 먼저 만들 수 있게)
  int order(SyncRecord r) => r.kind == 'folder' ? 0 : (r.kind == 'note' ? 1 : 2);
  out.sort((SyncRecord a, SyncRecord b) => order(a).compareTo(order(b)));
  return out;
}

/// 서버에서 받은 레코드 하나를 노트에 반영한다. 노트가 바뀌었으면 true.
/// [folderIdOf]는 폴더 uid → 이 기기의 폴더 번호.
bool applyToNote(Note n, SyncRecord r, int? Function(String uid) folderIdOf) {
  switch (r.kind) {
    case 'note':
      if (r.deleted) return false; // 노트를 지우는 일은 부르는 쪽이 한다
      final d = r.data;
      n.title = (d['title'] as String?) ?? '';
      n.rowHeight = (d['rowHeight'] as num?)?.toDouble() ?? n.rowHeight;
      n.paper = (d['paper'] as String?) ?? 'lined';
      final folder = d['subject'] as String?;
      n.subjectId = folder == null ? null : folderIdOf(folder);
      n.favorite = d['fav'] == true;
      n.doc = (d['doc'] as String?) ?? '';
      n.summary = (d['summary'] as String?) ?? '';
      final created = (d['createdAt'] as num?)?.toInt();
      final updated = (d['updatedAt'] as num?)?.toInt();
      final trashed = (d['trashedAt'] as num?)?.toInt();
      if (created != null) n.createdAt = DateTime.fromMillisecondsSinceEpoch(created);
      if (updated != null) n.updatedAt = DateTime.fromMillisecondsSinceEpoch(updated);
      n.deletedAt = trashed == null ? null : DateTime.fromMillisecondsSinceEpoch(trashed);
      return true;
    case 'stroke':
      final at = n.strokes.indexWhere((InkStroke s) => s.id == r.id);
      if (r.deleted) {
        if (at < 0) return false;
        n.strokes.removeAt(at);
        return true;
      }
      if (at >= 0) return false; // 획은 한 번 그으면 바뀌지 않는다: 이미 있으면 그대로다
      n.strokes.add(InkStroke.fromJson(<String, dynamic>{...r.data, 'i': r.id}));
      return true;
    case 'line':
      final row = rowOfLineRecord(r.id);
      if (row == null) return false;
      if (r.deleted) return n.lines.remove(row) != null;
      n.lines[row] = _lineOf(r.data);
      return true;
  }
  return false;
}

/// 서버에서 온 획 때문에 다시 인식해야 하는 줄이 있는가를 보려고, 글이 없는 손글씨 줄을 찾는다.
/// [rowOf]는 획이 놓인 줄 번호를 알려 준다(형광펜·그림 획은 음수).
Set<int> rowsWithoutText(Note n, int Function(InkStroke s) rowOf) {
  final rows = <int>{};
  for (final s in n.strokes) {
    if (s.isHighlighter) continue;
    final row = rowOf(s);
    if (row < 0) continue;
    if ((n.lines[row]?.text.trim() ?? '').isEmpty) rows.add(row);
  }
  return rows;
}
