// 저장소. SQLite 파일 하나에 모든 것을 둔다(Node에 들어 있는 node:sqlite를 쓴다).
//
// 서버는 노트의 속을 모른다. 앱과 웹이 보내는 "레코드"를 번호(seq)를 매겨 보관할 뿐이다.
//   레코드 = (kind, id) 로 구분되는 한 조각.  예) 노트 한 개, 획 한 개, 글 한 줄, 폴더 한 개
//   seq    = 서버가 받은 순서대로 매기는 번호. 기기는 "나는 N번까지 받았다"만 기억하면
//            그 뒤에 바뀐 것만 받아 갈 수 있다(끊겼다 다시 붙어도 빠진 것이 없다).
import { DatabaseSync } from 'node:sqlite';

/** 받을 수 있는 레코드 종류 */
export const KINDS = new Set(['note', 'stroke', 'line', 'folder', 'event', 'slot']);

/** 한 사람이 쓸 수 있는 양을 넘었을 때 */
export class QuotaError extends Error {}
/** 가입할 수 있는 사람 수를 넘었을 때 */
export class UserLimitError extends Error {}

export function openDb(path, limits = {}) {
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

    -- 사용자마다 지금 쓰고 있는 양(지우지 않은 레코드의 내용 길이 합)
    CREATE TABLE IF NOT EXISTS usage (owner_id INTEGER PRIMARY KEY REFERENCES user(id), bytes INTEGER NOT NULL);

    CREATE TABLE IF NOT EXISTS counter (name TEXT PRIMARY KEY, value INTEGER NOT NULL);
    INSERT OR IGNORE INTO counter(name, value) VALUES ('seq', 0);
  `);
  return new Store(db, limits);
}

export class Store {
  /**
   * @param {object} limits
   * @param {number} [limits.quotaBytes] 한 사람이 쓸 수 있는 양. 0이면 제한 없음
   * @param {number} [limits.maxUsers]   가입할 수 있는 사람 수. 0이면 제한 없음
   */
  constructor(db, { quotaBytes = 0, maxUsers = 0 } = {}) {
    this.db = db;
    this.quotaBytes = quotaBytes;
    this.maxUsers = maxUsers;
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
      userCount: db.prepare('SELECT COUNT(*) AS n FROM user'),
      usage: db.prepare('SELECT bytes FROM usage WHERE owner_id = ?'),
      usageScan: db.prepare('SELECT COALESCE(SUM(LENGTH(data)), 0) AS bytes FROM record WHERE owner_id = ? AND deleted = 0'),
      setUsage: db.prepare('INSERT INTO usage(owner_id, bytes) VALUES (?, ?) ON CONFLICT(owner_id) DO UPDATE SET bytes = excluded.bytes'),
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
    if (this.maxUsers > 0 && this.q.userCount.get().n >= this.maxUsers) {
      throw new UserLimitError('지금은 새로 가입할 수 없습니다. 가입 인원이 가득 찼습니다.');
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

  /** 이 사람이 지금 쓰고 있는 양(바이트에 가까운 글자 수). 기록이 없으면 한 번 세어서 적어 둔다. */
  usage(ownerId) {
    const row = this.q.usage.get(ownerId);
    if (row) return row.bytes;
    const bytes = this.q.usageScan.get(ownerId).bytes;
    this.q.setUsage.run(ownerId, bytes);
    return bytes;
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
      const before = this.usage(ownerId);
      let used = before;
      for (const r of records) {
        const old = this.q.get.get(ownerId, r.kind, r.id);
        const deleted = r.deleted ? 1 : 0;
        // 지운 레코드는 내용을 비운다(자리를 돌려준다). "지워졌다"는 표시만 남는다
        const data = deleted ? '{}' : JSON.stringify(r.data ?? {});
        // 내용이 그대로면 번호를 새로 매기지 않는다(같은 것을 두 번 보내도 다른 기기가 다시 받지 않는다)
        if (old && old.data === data && old.deleted === deleted && (old.note_id ?? null) === (r.noteId ?? null)) {
          applied.push({ kind: r.kind, id: r.id, seq: old.seq });
          continue;
        }
        used += (deleted ? 0 : data.length) - (old && old.deleted === 0 ? old.data.length : 0);
        const seq = this.q.nextSeq.get().value;
        this.q.upsert.run(ownerId, r.kind, r.id, r.noteId ?? null, data, deleted, seq, now, device);
        applied.push({ kind: r.kind, id: r.id, seq });
      }
      // 늘어나는 저장만 막는다. 지우거나 줄이는 것은 가득 찬 뒤에도 된다(그래야 자리를 비울 수 있다)
      if (this.quotaBytes > 0 && used > this.quotaBytes && used > before) {
        throw new QuotaError('저장 공간이 가득 찼습니다. 필요 없는 노트를 지운 뒤 다시 시도해 주세요.');
      }
      if (used !== before) this.q.setUsage.run(ownerId, Math.max(0, used));
      this.db.exec('COMMIT');
    } catch (e) {
      this.db.exec('ROLLBACK');
      throw e;
    }
    return applied;
  }

  /**
   * 계정 삭제: 이 사람의 레코드, 사용량 기록, 계정 정보를 모두 지운다. 되돌릴 수 없다.
   * 같은 구글 계정으로 다시 로그인하면 빈 새 계정이 만들어진다.
   */
  deleteUser(ownerId) {
    this.db.exec('BEGIN IMMEDIATE');
    try {
      this.db.prepare('DELETE FROM record WHERE owner_id = ?').run(ownerId);
      this.db.prepare('DELETE FROM usage WHERE owner_id = ?').run(ownerId);
      this.db.prepare('DELETE FROM user WHERE id = ?').run(ownerId);
      this.db.exec('COMMIT');
    } catch (e) {
      this.db.exec('ROLLBACK');
      throw e;
    }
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
