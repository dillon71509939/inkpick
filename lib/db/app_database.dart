// sqflite 로컬 DB. 서버 없음 — 모든 데이터는 기기 안에만 저장한다.
import 'package:sqflite/sqflite.dart';

import '../models/models.dart';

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
      version: 4,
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
      },
      onCreate: (Database d, int version) async {
        await d.execute('CREATE TABLE settings (name TEXT PRIMARY KEY, value TEXT)');
        await d.execute('''
          CREATE TABLE subject (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            aliases TEXT NOT NULL DEFAULT '[]',
            color INTEGER NOT NULL)''');
        await d.execute('''
          CREATE TABLE note (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT NOT NULL DEFAULT '',
            strokes TEXT NOT NULL DEFAULT '[]',
            lines TEXT NOT NULL DEFAULT '{}',
            text TEXT NOT NULL DEFAULT '',
            subject_id INTEGER,
            row_height REAL NOT NULL DEFAULT 64,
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
      },
    );
    _db = opened;
    return opened;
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
      return newId;
    }
    await d.update('subject', row, where: 'id = ?', whereArgs: [id]);
    return id;
  }

  Future<void> deleteSubject(int id) async {
    final d = await db;
    await d.delete('subject', where: 'id = ?', whereArgs: [id]);
    await d.update('note', {'subject_id': null}, where: 'subject_id = ?', whereArgs: [id]);
    await d.update('event', {'subject_id': null}, where: 'subject_id = ?', whereArgs: [id]);
    await d.delete('class_slot', where: 'subject_id = ?', whereArgs: [id]);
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
  }

  Future<void> restoreNotes(Iterable<int> ids) async {
    final d = await db;
    final batch = d.batch();
    for (final id in ids) {
      batch.update('note', {'deleted_at': null}, where: 'id = ?', whereArgs: [id]);
    }
    await batch.commit(noResult: true);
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
      return newId;
    }
    await d.update('note', row, where: 'id = ?', whereArgs: [id]);
    return id;
  }

  /// 즐겨찾기만 바꾼다(수정 시각은 그대로 둔다).
  Future<void> setFavorite(int id, bool favorite) async {
    final d = await db;
    await d.update('note', {'fav': favorite ? 1 : 0}, where: 'id = ?', whereArgs: [id]);
  }

  /// 노트를 완전히 지운다(되살릴 수 없다). 보통은 [trashNotes]를 쓴다.
  Future<void> deleteNote(int id) async {
    final d = await db;
    await d.delete('note', where: 'id = ?', whereArgs: [id]);
    await d.delete('suggestion_log', where: 'note_id = ?', whereArgs: [id]);
    await d.update('event', {'note_id': null}, where: 'note_id = ?', whereArgs: [id]);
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
