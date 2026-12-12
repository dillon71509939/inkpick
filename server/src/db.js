// 저장소. SQLite 파일 하나에 모든 것을 둔다(Node에 들어 있는 node:sqlite를 쓴다).
//
// 서버는 노트의 속을 모른다. 앱과 웹이 보내는 "레코드"를 번호(seq)를 매겨 보관할 뿐이다.
//   레코드 = (kind, id) 로 구분되는 한 조각.  예) 노트 한 개, 획 한 개, 글 한 줄, 폴더 한 개
//   seq    = 서버가 받은 순서대로 매기는 번호. 기기는 "나는 N번까지 받았다"만 기억하면
//            그 뒤에 바뀐 것만 받아 갈 수 있다(끊겼다 다시 붙어도 빠진 것이 없다).
import { DatabaseSync } from 'node:sqlite';

/** 받을 수 있는 레코드 종류 */
export const KINDS = new Set(['note', 'stroke', 'line', 'folder', 'event', 'slot']);

export function openDb(path) {
  const db = new DatabaseSync(path);
  db.exec(`
    PRAGMA journal_mode = WAL;      -- 쓰는 중에도 읽을 수 있고, 갑자기 꺼져도 파일이 깨지지 않는다
    PRAGMA synchronous = NORMAL;
    PRAGMA foreign_keys = ON;

    CREATE TABLE IF NOT EXISTS user (
      id          INTEGER PRIMARY KEY AUTOINCREMENT,
      google_sub  TEXT UNIQUE,          -- 구글이 주는 사용자 고유 번호
      email       TEXT NOT NULL DEFAULT '',
      name        TEXT NOT NULL DEFAULT '',
      picture     TEXT NOT NULL DEFAULT '',
      created_at  INTEGER NOT NULL
    );

    CREATE TABLE IF NOT EXISTS record (
      owner_id    INTEGER NOT NULL REFERENCES user(id),
      kind        TEXT NOT NULL,
      id          TEXT NOT NULL,
      note_id     TEXT,                 -- 획·줄이 속한 노트(노트를 통째로 다룰 때 쓴다)
      data        TEXT NOT NULL,        -- 내용(JSON 글자열). 서버는 해석하지 않는다
      deleted     INTEGER NOT NULL DEFAULT 0,
      seq         INTEGER NOT NULL UNIQUE,
      updated_at  INTEGER NOT NULL,
      device      TEXT NOT NULL DEFAULT '',
      PRIMARY KEY (owner_id, kind, id)
    );
    CREATE INDEX IF NOT EXISTS record_owner_seq ON record(owner_id, seq);
    CREATE INDEX IF NOT EXISTS record_note ON record(owner_id, note_id);

    CREATE TABLE IF NOT EXISTS counter (name TEXT PRIMARY KEY, value INTEGER NOT NULL);
    INSERT OR IGNORE INTO counter(name, value) VALUES ('seq', 0);
  `);
  return new Store(db);
}

export class Store {
  constructor(db) {
    this.db = db;
    this.q = {
      userBySub: db.prepare('SELECT * FROM user WHERE google_sub = ?'),
      userById: db.prepare('SELECT * FROM user WHERE id = ?'),
      insertUser: db.prepare('INSERT INTO user(google_sub, email, name, picture, created_at) VALUES (?, ?, ?, ?, ?)'),
      updateUser: db.prepare('UPDATE user SET email = ?, name = ?, picture = ? WHERE id = ?'),
      nextSeq: db.prepare("UPDATE counter SET value = value + 1 WHERE name = 'seq' RETURNING value"),
      latest: db.prepare('SELECT COALESCE(MAX(seq), 0) AS latest FROM record WHERE owner_id = ?'),
      get: db.prepare('SELECT * FROM record WHERE owner_id = ? AND kind = ? AND id = ?'),
      upsert: db.prepare(`
        INSERT INTO record(owner_id, kind, id, note_id, data, deleted, seq, updated_at, device)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(owner_id, kind, id) DO UPDATE SET
          note_id = excluded.note_id, data = excluded.data, deleted = excluded.deleted,
          seq = excluded.seq, updated_at = excluded.updated_at, device = excluded.device`),
      since: db.prepare('SELECT * FROM record WHERE owner_id = ? AND seq > ? ORDER BY seq LIMIT ?'),
    };
  }

  close() {
    this.db.close();
  }

  /** 구글 계정으로 사용자를 찾거나 만든다. */
  upsertUser({ sub, email = '', name = '', picture = '' }) {
    const found = this.q.userBySub.get(sub);
    if (found) {
      this.q.updateUser.run(email, name, picture, found.id);
      return { ...found, email, name, picture };
    }
    const r = this.q.insertUser.run(sub, email, name, picture, Date.now());
    return this.q.userById.get(Number(r.lastInsertRowid));
  }

  user(id) {
    return this.q.userById.get(id);
  }

  latest(ownerId) {
    return this.q.latest.get(ownerId).latest;
  }

  /**
   * 레코드 여러 개를 한 번에 저장한다. 전부 저장되거나 하나도 저장되지 않는다(중간에 꺼져도 반쪽이 남지 않는다).
   * 같은 (kind, id)가 이미 있으면 덮어쓴다: 나중에 도착한 것이 이긴다.
   * 돌려주는 값: 각 레코드에 매긴 번호.
   */
  push(ownerId, records, device = '') {
    const applied = [];
    this.db.exec('BEGIN IMMEDIATE');
    try {
      const now = Date.now();
      for (const r of records) {
        const old = this.q.get.get(ownerId, r.kind, r.id);
        const data = JSON.stringify(r.data ?? {});
        const deleted = r.deleted ? 1 : 0;
        // 내용이 그대로면 번호를 새로 매기지 않는다(같은 것을 두 번 보내도 다른 기기가 다시 받지 않는다)
        if (old && old.data === data && old.deleted === deleted && (old.note_id ?? null) === (r.noteId ?? null)) {
          applied.push({ kind: r.kind, id: r.id, seq: old.seq });
          continue;
        }
        const seq = this.q.nextSeq.get().value;
        this.q.upsert.run(ownerId, r.kind, r.id, r.noteId ?? null, data, deleted, seq, now, device);
        applied.push({ kind: r.kind, id: r.id, seq });
      }
      this.db.exec('COMMIT');
    } catch (e) {
      this.db.exec('ROLLBACK');
      throw e;
    }
    return applied;
  }

  /** [since]번 뒤에 바뀐 레코드를 번호 순서로. 지워진 것도 "지워졌다"는 표시로 온다. */
  pull(ownerId, since, limit = 500) {
    const rows = this.q.since.all(ownerId, since, limit + 1);
    const more = rows.length > limit;
    const records = rows.slice(0, limit).map((r) => ({
      kind: r.kind,
      id: r.id,
      noteId: r.note_id,
      data: JSON.parse(r.data),
      deleted: r.deleted === 1,
      seq: r.seq,
      updatedAt: r.updated_at,
      device: r.device,
    }));
    return { records, more, latest: this.latest(ownerId) };
  }
}
