import 'dart:convert';
// sqflite 로컬 DB. 모든 데이터는 먼저 기기 안에 저장한다. 로그인하면 동기화가 이 DB와 서버를 맞춘다(services/sync_service.dart).
import 'package:sqflite/sqflite.dart';

import '../models/models.dart';
import '../models/rec.dart';

class AppDatabase {
  AppDatabase._();
  static final AppDatabase instance = AppDatabase._();

  Database? _db;

  Future<Database> get db async {
    final existing = _db;
    if (existing != null) return existing;
    final dir = await getDatabasesPath();
    final opened = await openDatabase(
      '$dir/inkpick_v2.db',
      version: 8,
      onUpgrade: (Database d, int oldVersion, int newVersion) async {
        // 1 → 2 (v1.0): 정리 문서, 일정 완료 표시, 일정이 나온 줄 번호
        if (oldVersion < 2) {
          await d.execute("ALTER TABLE note ADD COLUMN doc TEXT NOT NULL DEFAULT ''");
          await d.execute('ALTER TABLE event ADD COLUMN done INTEGER NOT NULL DEFAULT 0');
          await d.execute('ALTER TABLE event ADD COLUMN source_row INTEGER');
        }
        // 2 → 3 (v1.2): 즐겨찾기, 한 줄 요약
        if (oldVersion < 3) {
          await d.execute('ALTER TABLE note ADD COLUMN fav INTEGER NOT NULL DEFAULT 0');
          await d.execute("ALTER TABLE note ADD COLUMN summary TEXT NOT NULL DEFAULT ''");
        }
        // 3 → 4 (v1.6): 휴지통, 시간표
        if (oldVersion < 4) {
          await d.execute('ALTER TABLE note ADD COLUMN deleted_at INTEGER');
          await d.execute('''
            CREATE TABLE IF NOT EXISTS class_slot (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              subject_id INTEGER NOT NULL,
              weekday INTEGER NOT NULL,
              start_min INTEGER NOT NULL,
              end_min INTEGER NOT NULL,
              room TEXT NOT NULL DEFAULT '')''');
        }
        // 4 → 5 (v1.7): 동기화. 노트와 폴더에 기기끼리 통하는 고유 id를 주고, 서버에 올린 상태를 적어 두는 표를 만든다
        if (oldVersion < 5) {
          await d.execute('ALTER TABLE note ADD COLUMN uid TEXT');
          await d.execute('ALTER TABLE subject ADD COLUMN uid TEXT');
          for (final table in <String>['note', 'subject']) {
            for (final r in await d.query(table, columns: <String>['id'])) {
              await d.update(table, <String, Object?>{'uid': newUid()}, where: 'id = ?', whereArgs: <Object?>[r['id']]);
            }
          }
          await d.execute(_createShadow);
        }
        // 5 → 6 (v1.8): 노트마다 종이 모양(줄/모눈/무지)
        if (oldVersion < 6) {
          await d.execute("ALTER TABLE note ADD COLUMN paper TEXT NOT NULL DEFAULT 'lined'");
        }
        // 6 → 7 (v1.10): 노트에 붙인 그림
        if (oldVersion < 7) {
          await d.execute(_createImages);
        }
        // 7 → 8 (v1.11): 녹음 기록
        if (oldVersion < 8) {
          await d.execute(_createRecs);
        }
      },
      onCreate: (Database d, int version) async {
        await d.execute('CREATE TABLE settings (name TEXT PRIMARY KEY, value TEXT)');
        await d.execute('''
          CREATE TABLE subject (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            uid TEXT,
            name TEXT NOT NULL,
            aliases TEXT NOT NULL DEFAULT '[]',
            color INTEGER NOT NULL)''');
        await d.execute('''
          CREATE TABLE note (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            uid TEXT,
            title TEXT NOT NULL DEFAULT '',
            strokes TEXT NOT NULL DEFAULT '[]',
            lines TEXT NOT NULL DEFAULT '{}',
            text TEXT NOT NULL DEFAULT '',
            subject_id INTEGER,
            row_height REAL NOT NULL DEFAULT 64,
            paper TEXT NOT NULL DEFAULT 'lined',
            doc TEXT NOT NULL DEFAULT '',
            summary TEXT NOT NULL DEFAULT '',
            fav INTEGER NOT NULL DEFAULT 0,
            deleted_at INTEGER,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL)''');
        await d.execute('''
          CREATE TABLE event (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            note_id INTEGER,
            subject_id INTEGER,
            type TEXT NOT NULL,
            date INTEGER NOT NULL,
            has_time INTEGER NOT NULL DEFAULT 0,
            title TEXT NOT NULL,
            source_line TEXT NOT NULL DEFAULT '',
            source_row INTEGER,
            done INTEGER NOT NULL DEFAULT 0,
            calendar_event_id TEXT)''');
        await d.execute('''
          CREATE TABLE IF NOT EXISTS class_slot (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            subject_id INTEGER NOT NULL,
            weekday INTEGER NOT NULL,
            start_min INTEGER NOT NULL,
            end_min INTEGER NOT NULL,
            room TEXT NOT NULL DEFAULT '')''');
        await d.execute('''
          CREATE TABLE suggestion_log (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            note_id INTEGER NOT NULL,
            line_no INTEGER NOT NULL,
            signature TEXT NOT NULL,
            line_text TEXT NOT NULL,
            accepted INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL)''');
        await d.execute(_createShadow);
        await d.execute(_createImages);
        await d.execute(_createRecs);
      },
    );
    _db = opened;
    return opened;
  }

  /// 서버에 마지막으로 올렸거나 서버에서 받은 레코드의 지문. 지금 내용과 다르면 "고쳤다", 여기에만 있으면 "지웠다"는 뜻이다.
  static const String _createShadow = '''
    CREATE TABLE IF NOT EXISTS sync_shadow (
      kind TEXT NOT NULL,
      id TEXT NOT NULL,
      note_uid TEXT,
      hash TEXT NOT NULL,
      PRIMARY KEY (kind, id))''';

  /// 노트에 붙인 그림. 그림 데이터가 커서 노트 표와 따로 둔다(한 줄이 너무 크면 안드로이드가 읽지 못한다).
  /// 지금은 서버에서 받아 보여 주기만 한다(앱에서 그림을 넣거나 고치지 않는다).
  static const String _createImages = '''
    CREATE TABLE IF NOT EXISTS note_image (
      id TEXT PRIMARY KEY,
      note_uid TEXT NOT NULL,
      x REAL NOT NULL,
      y REAL NOT NULL,
      w REAL NOT NULL,
      h REAL NOT NULL,
      src TEXT NOT NULL)''';

  /// [noteUid] 노트에 붙은 그림들
  /// 녹음 기록. 글로 바뀐 결과(segs)는 길 수 있어서 노트 표와 따로 둔다. path·status·job_id·error는 이 기기에서만 쓴다.
  static const String _createRecs = '''
    CREATE TABLE IF NOT EXISTS note_rec (
      id TEXT PRIMARY KEY,
      note_uid TEXT NOT NULL,
      at INTEGER NOT NULL,
      dur INTEGER NOT NULL,
      title TEXT NOT NULL DEFAULT '',
      segs TEXT NOT NULL DEFAULT '[]',
      summary TEXT NOT NULL DEFAULT '',
      path TEXT,
      status TEXT NOT NULL DEFAULT 'idle',
      job_id TEXT,
      error TEXT)''';

  static NoteRec _recOf(Map<String, Object?> row) {
    final segs = <RecSeg>[];
    try {
      for (final j in jsonDecode((row['segs'] as String?) ?? '[]') as List) {
        final g = RecSeg.fromJson(j);
        if (g != null) segs.add(g);
      }
    } catch (_) {
      // 깨진 값이면 글 없이 연다
    }
    return NoteRec(
      id: row['id'] as String,
      noteUid: row['note_uid'] as String,
      at: row['at'] as int,
      dur: row['dur'] as int,
      title: (row['title'] as String?) ?? '',
      summary: (row['summary'] as String?) ?? '',
      segs: segs,
      path: row['path'] as String?,
      status: RecStatus.values.firstWhere((RecStatus v) => v.name == row['status'], orElse: () => RecStatus.idle),
      jobId: row['job_id'] as String?,
      error: row['error'] as String?,
    );
  }

  /// 이 노트의 녹음들(오래된 것부터). 글이 길어 한 번에 읽으면 안드로이드의 한도(약 2MB)를 넘을 수 있어 하나씩 읽는다.
  Future<List<NoteRec>> recsOf(String noteUid) async {
    final d = await db;
    final ids = await d.query('note_rec', columns: <String>['id'], where: 'note_uid = ?', whereArgs: <Object>[noteUid], orderBy: 'at');
    return _readRecs(d, ids);
  }

  /// 모든 녹음 기록(동기화할 때 쓴다).
  Future<List<NoteRec>> allRecs() async {
    final d = await db;
    return _readRecs(d, await d.query('note_rec', columns: <String>['id'], orderBy: 'at'));
  }

  Future<List<NoteRec>> _readRecs(Database d, List<Map<String, Object?>> ids) async {
    final out = <NoteRec>[];
    for (final row in ids) {
      final rows = await d.query('note_rec', where: 'id = ?', whereArgs: <Object?>[row['id']]);
      if (rows.isNotEmpty) out.add(_recOf(rows.first));
    }
    return out;
  }

  Future<NoteRec?> rec(String id) async {
    final d = await db;
    final rows = await d.query('note_rec', where: 'id = ?', whereArgs: <Object>[id]);
    return rows.isEmpty ? null : _recOf(rows.first);
  }

  /// [notify]가 false면 "기기에서 바뀌었다"고 알리지 않는다(서버에서 받은 것을 적을 때).
  Future<void> putRec(NoteRec r, {bool notify = true}) async {
    final d = await db;
    await d.insert(
      'note_rec',
      <String, Object?>{
        'id': r.id,
        'note_uid': r.noteUid,
        'at': r.at,
        'dur': r.dur,
        'title': r.title,
        'segs': jsonEncode(<Map<String, dynamic>>[for (final g in r.segs) g.toJson()]),
        'summary': r.summary,
        'path': r.path,
        'status': r.status.name,
        'job_id': r.jobId,
        'error': r.error,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    if (notify) _changed();
  }

  /// 녹음 기록을 지운다. 지운 기록들의 녹음 파일 경로를 돌려준다(파일은 부른 쪽이 지운다).
  Future<List<String>> deleteRecs({String? id, String? noteUid, bool notify = true}) async {
    final d = await db;
    final where = id != null ? 'id = ?' : 'note_uid = ?';
    final args = <Object?>[id ?? noteUid];
    final rows = await d.query('note_rec', columns: <String>['path'], where: where, whereArgs: args);
    await d.delete('note_rec', where: where, whereArgs: args);
    if (notify && rows.isNotEmpty) _changed();
    return <String>[
      for (final r in rows)
        if (r['path'] is String && (r['path'] as String).isNotEmpty) r['path'] as String
    ];
  }

  /// 녹음 파일 경로 전부(주인 없는 파일을 치울 때 견주어 본다).
  Future<Set<String>> recPaths() async {
    final d = await db;
    return <String>{
      for (final r in await d.query('note_rec', columns: <String>['path']))
        if (r['path'] is String) r['path'] as String
    };
  }

  Future<List<NoteImage>> imagesOf(String noteUid) async {
    final d = await db;
    final out = <NoteImage>[];
    // 한 번에 하나씩 읽는다: 그림 여러 개를 한 번에 읽으면 읽기 창(2MB)을 넘을 수 있다
    final ids = await d.query('note_image', columns: ['id'], where: 'note_uid = ?', whereArgs: [noteUid], orderBy: 'rowid');
    for (final row in ids) {
      final r = await d.query('note_image', where: 'id = ?', whereArgs: [row['id']]);
      if (r.isEmpty) continue;
      final m = r.first;
      out.add(NoteImage(
        id: m['id'] as String,
        x: (m['x'] as num).toDouble(),
        y: (m['y'] as num).toDouble(),
        w: (m['w'] as num).toDouble(),
        h: (m['h'] as num).toDouble(),
        src: m['src'] as String,
      ));
    }
    return out;
  }

  /// 서버에서 받은 그림을 넣거나 고친다.
  Future<void> putImage(String noteUid, NoteImage im) async {
    final d = await db;
    await d.insert(
      'note_image',
      {'id': im.id, 'note_uid': noteUid, 'x': im.x, 'y': im.y, 'w': im.w, 'h': im.h, 'src': im.src},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// 그림 하나([id]) 또는 한 노트의 그림 전부([noteUid])를 지운다.
  Future<void> deleteImages({String? id, String? noteUid}) async {
    final d = await db;
    if (id != null) await d.delete('note_image', where: 'id = ?', whereArgs: [id]);
    if (noteUid != null) await d.delete('note_image', where: 'note_uid = ?', whereArgs: [noteUid]);
  }

  /// DB가 바뀔 때 불린다(동기화가 "올릴 것이 생겼다"를 알게 하는 통로). 동기화 자신이 쓸 때는 부르지 않는다.
  void Function()? onLocalChange;

  void _changed() => onLocalChange?.call();

  // ---------------------------------------------------------------- 동기화용
  /// 휴지통에 있는 것까지 모든 노트
  Future<List<Note>> allNotes() async {
    final d = await db;
    return [for (final r in await d.query('note')) Note.fromRow(r)];
  }

  Future<Note?> noteByUid(String uid) async {
    final d = await db;
    final rows = await d.query('note', where: 'uid = ?', whereArgs: [uid], limit: 1);
    return rows.isEmpty ? null : Note.fromRow(rows.first);
  }

  /// 동기화가 서버에서 받은 것을 적을 때 쓴다: [onLocalChange]를 부르지 않는다(받은 것을 다시 올리려 들지 않게).
  Future<void> saveFromSync(Note n) async {
    final d = await db;
    final row = n.toRow()..remove('id');
    final id = n.id;
    if (id == null) {
      n.id = await d.insert('note', row);
    } else {
      await d.update('note', row, where: 'id = ?', whereArgs: [id]);
    }
  }

  Future<void> saveSubjectFromSync(Subject s) async {
    final d = await db;
    final row = s.toRow()..remove('id');
    final id = s.id;
    if (id == null) {
      s.id = await d.insert('subject', row);
    } else {
      await d.update('subject', row, where: 'id = ?', whereArgs: [id]);
    }
  }

  Future<void> deleteFromSync({int? noteId, int? subjectId}) async {
    final keep = onLocalChange;
    onLocalChange = null;
    try {
      if (noteId != null) await deleteNote(noteId);
      if (subjectId != null) await deleteSubject(subjectId);
    } finally {
      onLocalChange = keep;
    }
  }

  /// (종류, id) → 지문
  Future<Map<String, ({String hash, String? noteUid})>> shadow() async {
    final d = await db;
    return {
      for (final r in await d.query('sync_shadow'))
        '${r['kind']}/${r['id']}': (hash: r['hash'] as String, noteUid: r['note_uid'] as String?)
    };
  }

  /// 지문을 고친다. [set]은 넣거나 바꿀 것, [remove]는 지울 것("종류/id").
  Future<void> updateShadow({
    List<({String kind, String id, String? noteUid, String hash})> set = const [],
    List<String> remove = const [],
  }) async {
    if (set.isEmpty && remove.isEmpty) return;
    final d = await db;
    final batch = d.batch();
    for (final s in set) {
      batch.insert(
        'sync_shadow',
        {'kind': s.kind, 'id': s.id, 'note_uid': s.noteUid, 'hash': s.hash},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    for (final key in remove) {
      final cut = key.indexOf('/');
      batch.delete('sync_shadow', where: 'kind = ? AND id = ?', whereArgs: [key.substring(0, cut), key.substring(cut + 1)]);
    }
    await batch.commit(noResult: true);
  }

  /// 로그아웃할 때: 다음에 다른 계정으로 들어오면 처음부터 맞추게 한다.
  Future<void> clearShadow() async {
    final d = await db;
    await d.delete('sync_shadow');
  }

  // ---------------------------------------------------------------- 설정
  Future<String?> getSetting(String key) async {
    final d = await db;
    final rows = await d.query('settings', where: 'name = ?', whereArgs: [key], limit: 1);
    if (rows.isEmpty) return null;
    return rows.first['value'] as String?;
  }

  Future<void> setSetting(String key, String value) async {
    final d = await db;
    await d.insert('settings', {'name': key, 'value': value}, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<Semester?> getSemester() async {
    final v = await getSetting('semester_start');
    if (v == null) return null;
    final parsed = DateTime.tryParse(v);
    if (parsed == null) return null;
    return Semester(startDate: parsed);
  }

  Future<void> setSemester(DateTime start) async {
    final d = DateTime(start.year, start.month, start.day);
    await setSetting('semester_start', d.toIso8601String());
  }

  // ---------------------------------------------------------------- 과목
  Future<List<Subject>> subjects() async {
    final d = await db;
    final rows = await d.query('subject', orderBy: 'id');
    return [for (final r in rows) Subject.fromRow(r)];
  }

  Future<int> upsertSubject(Subject s) async {
    final d = await db;
    final row = s.toRow()..remove('id');
    final id = s.id;
    if (id == null) {
      final newId = await d.insert('subject', row);
      s.id = newId;
      _changed();
      return newId;
    }
    await d.update('subject', row, where: 'id = ?', whereArgs: [id]);
    _changed();
    return id;
  }

  Future<void> deleteSubject(int id) async {
    final d = await db;
    await d.delete('subject', where: 'id = ?', whereArgs: [id]);
    await d.update('note', {'subject_id': null}, where: 'subject_id = ?', whereArgs: [id]);
    await d.update('event', {'subject_id': null}, where: 'subject_id = ?', whereArgs: [id]);
    await d.delete('class_slot', where: 'subject_id = ?', whereArgs: [id]);
    _changed();
  }

  Future<void> addAlias(int subjectId, String alias) async {
    final a = alias.trim();
    if (a.length < 2) return;
    final all = await subjects();
    for (final s in all) {
      if (s.name == a || s.aliases.contains(a)) return; // 이미 어딘가에 등록된 낱말
    }
    for (final s in all) {
      if (s.id == subjectId) {
        s.aliases.add(a);
        await upsertSubject(s);
        return;
      }
    }
  }

  // ---------------------------------------------------------------- 노트
  /// 휴지통에 없는 노트 전부
  Future<List<Note>> notes() async {
    final d = await db;
    final rows = await d.query('note', where: 'deleted_at IS NULL', orderBy: 'updated_at DESC');
    return [for (final r in rows) Note.fromRow(r)];
  }

  /// 휴지통에 있는 노트(최근에 넣은 것 먼저)
  Future<List<Note>> trashedNotes() async {
    final d = await db;
    final rows = await d.query('note', where: 'deleted_at IS NOT NULL', orderBy: 'deleted_at DESC');
    return [for (final r in rows) Note.fromRow(r)];
  }

  /// 노트를 휴지통에 넣는다. 30일 동안 되살릴 수 있다.
  Future<void> trashNotes(Iterable<int> ids) async {
    final d = await db;
    final now = DateTime.now().millisecondsSinceEpoch;
    final batch = d.batch();
    for (final id in ids) {
      batch.update('note', {'deleted_at': now}, where: 'id = ?', whereArgs: [id]);
    }
    await batch.commit(noResult: true);
    _changed();
  }

  Future<void> restoreNotes(Iterable<int> ids) async {
    final d = await db;
    final batch = d.batch();
    for (final id in ids) {
      batch.update('note', {'deleted_at': null}, where: 'id = ?', whereArgs: [id]);
    }
    await batch.commit(noResult: true);
    _changed();
  }

  /// 휴지통에 넣은 지 [days]일이 지난 노트를 완전히 지운다. 지운 개수를 돌려준다.
  Future<int> purgeTrash({int days = 30}) async {
    final d = await db;
    final limit = DateTime.now().subtract(Duration(days: days)).millisecondsSinceEpoch;
    final rows = await d.query('note', columns: ['id'], where: 'deleted_at IS NOT NULL AND deleted_at < ?', whereArgs: [limit]);
    for (final r in rows) {
      await deleteNote((r['id'] as num).toInt());
    }
    return rows.length;
  }

  /// 여러 노트를 한 폴더(과목)로 옮긴다. [subjectId]가 null이면 미분류로.
  Future<void> moveNotes(Iterable<int> ids, int? subjectId) async {
    final d = await db;
    final batch = d.batch();
    for (final id in ids) {
      batch.update('note', {'subject_id': subjectId}, where: 'id = ?', whereArgs: [id]);
    }
    await batch.commit(noResult: true);
    _changed();
  }

  // ---------------------------------------------------------------- 시간표
  Future<List<ClassSlot>> classSlots() async {
    final d = await db;
    final rows = await d.query('class_slot', orderBy: 'weekday, start_min');
    return [for (final r in rows) ClassSlot.fromRow(r)];
  }

  Future<int> upsertClassSlot(ClassSlot s) async {
    final d = await db;
    final row = s.toRow()..remove('id');
    final id = s.id;
    if (id == null) {
      final newId = await d.insert('class_slot', row);
      s.id = newId;
      return newId;
    }
    await d.update('class_slot', row, where: 'id = ?', whereArgs: [id]);
    return id;
  }

  Future<void> deleteClassSlot(int id) async {
    final d = await db;
    await d.delete('class_slot', where: 'id = ?', whereArgs: [id]);
  }

  Future<Note?> note(int id) async {
    final d = await db;
    final rows = await d.query('note', where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) return null;
    return Note.fromRow(rows.first);
  }

  Future<int> upsertNote(Note n) async {
    final d = await db;
    final row = n.toRow()..remove('id');
    final id = n.id;
    if (id == null) {
      final newId = await d.insert('note', row);
      n.id = newId;
      _changed();
      return newId;
    }
    await d.update('note', row, where: 'id = ?', whereArgs: [id]);
    _changed();
    return id;
  }

  /// 즐겨찾기만 바꾼다(수정 시각은 그대로 둔다).
  Future<void> setFavorite(int id, bool favorite) async {
    final d = await db;
    await d.update('note', {'fav': favorite ? 1 : 0}, where: 'id = ?', whereArgs: [id]);
    _changed();
  }

  /// 노트를 완전히 지운다(되살릴 수 없다). 보통은 [trashNotes]를 쓴다.
  Future<void> deleteNote(int id) async {
    final d = await db;
    // 이 노트의 녹음 기록도 같이 지운다(녹음 파일은 다음에 앱을 켤 때 주인 없는 파일로 치워진다)
    final uid = await d.query('note', columns: <String>['uid'], where: 'id = ?', whereArgs: [id]);
    if (uid.isNotEmpty && uid.first['uid'] is String) {
      await d.delete('note_rec', where: 'note_uid = ?', whereArgs: <Object?>[uid.first['uid']]);
    }
    await d.delete('note', where: 'id = ?', whereArgs: [id]);
    await d.delete('suggestion_log', where: 'note_id = ?', whereArgs: [id]);
    await d.update('event', {'note_id': null}, where: 'note_id = ?', whereArgs: [id]);
    _changed();
  }

  // ---------------------------------------------------------------- 일정
  Future<List<ScheduleEvent>> events() async {
    final d = await db;
    final rows = await d.query('event', orderBy: 'date');
    return [for (final r in rows) ScheduleEvent.fromRow(r)];
  }

  Future<List<ScheduleEvent>> eventsForNote(int noteId) async {
    final d = await db;
    final rows = await d.query('event', where: 'note_id = ?', whereArgs: [noteId], orderBy: 'date');
    return [for (final r in rows) ScheduleEvent.fromRow(r)];
  }

  /// 노트 id → 그 노트에서 등록된 일정 수
  Future<Map<int, int>> eventCounts() async {
    final d = await db;
    final rows =
        await d.rawQuery('SELECT note_id, COUNT(*) AS c FROM event WHERE note_id IS NOT NULL GROUP BY note_id');
    final out = <int, int>{};
    for (final r in rows) {
      out[(r['note_id'] as num).toInt()] = (r['c'] as num).toInt();
    }
    return out;
  }

  Future<int> upsertEvent(ScheduleEvent e) async {
    final d = await db;
    final row = e.toRow()..remove('id');
    final id = e.id;
    if (id == null) {
      final newId = await d.insert('event', row);
      e.id = newId;
      return newId;
    }
    await d.update('event', row, where: 'id = ?', whereArgs: [id]);
    return id;
  }

  Future<void> deleteEvent(int id) async {
    final d = await db;
    await d.delete('event', where: 'id = ?', whereArgs: [id]);
  }

  // ---------------------------------------------------------------- 제안 기록
  Future<bool> suggestionShown(int noteId, int row, String signature) async {
    final d = await db;
    final rows = await d.query(
      'suggestion_log',
      where: 'note_id = ? AND line_no = ? AND signature = ?',
      whereArgs: [noteId, row, signature],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  /// 어떤 줄에서 일정을 물어봤던 기록을 지운다(그 줄을 지웠을 때).
  Future<void> forgetSuggestions(int noteId, int row) async {
    final d = await db;
    await d.delete('suggestion_log', where: 'note_id = ? AND line_no = ?', whereArgs: [noteId, row]);
  }

  Future<void> logSuggestion(int noteId, int row, String signature, String lineText) async {
    final d = await db;
    await d.insert('suggestion_log', {
      'note_id': noteId,
      'line_no': row,
      'signature': signature,
      'line_text': lineText,
      'accepted': 0,
      'created_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  Future<void> markAccepted(int noteId, int row, String signature) async {
    final d = await db;
    await d.update(
      'suggestion_log',
      {'accepted': 1},
      where: 'note_id = ? AND line_no = ? AND signature = ?',
      whereArgs: [noteId, row, signature],
    );
  }

  /// (제안한 횟수, 수락한 횟수) — 발표용 통계
  Future<(int, int)> suggestionStats() async {
    final d = await db;
    // 'skip|', 'ask|'로 시작하는 기록은 확인이 필요한 일정의 처리 기록이라 세지 않는다
    final rows = await d.rawQuery(
      "SELECT COUNT(*) AS n, COALESCE(SUM(accepted), 0) AS a FROM suggestion_log "
      "WHERE signature NOT LIKE 'skip|%' AND signature NOT LIKE 'ask|%'",
    );
    if (rows.isEmpty) return (0, 0);
    return ((rows.first['n'] as num).toInt(), (rows.first['a'] as num).toInt());
  }
}
