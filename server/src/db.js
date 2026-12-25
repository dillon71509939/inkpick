// 저장소. SQLite 파일 하나에 모든 것을 둔다(Node에 들어 있는 node:sqlite를 쓴다).
//
// 서버는 노트의 속을 모른다. 앱과 웹이 보내는 "레코드"를 번호(seq)를 매겨 보관할 뿐이다.
//   레코드 = (kind, id) 로 구분되는 한 조각.  예) 노트 한 개, 획 한 개, 글 한 줄, 폴더 한 개
//   seq    = 서버가 받은 순서대로 매기는 번호. 기기는 "나는 N번까지 받았다"만 기억하면
//            그 뒤에 바뀐 것만 받아 갈 수 있다(끊겼다 다시 붙어도 빠진 것이 없다).
import { DatabaseSync } from 'node:sqlite';

/** 받을 수 있는 레코드 종류 */
export const KINDS = new Set(['note', 'stroke', 'line', 'image', 'rec', 'folder', 'event', 'slot']);
/** 노트에 딸린 레코드(노트와 같이 공유되고, 노트가 지워지면 같이 지워진다) */
export const NOTE_PARTS = new Set(['stroke', 'line', 'image', 'rec']);
/** 나중에 생긴 종류. 이것을 안다고 밝힌(caps) 앱·웹에만 준다: 모르는 앱은 "없는 것"으로 착각해 지워 달라고 하기 때문이다 */
export const OPTIONAL_KINDS = ['image', 'rec'];

/** 한 번의 받기 응답에 담을 레코드 내용의 최대 크기(그림이 많아도 응답이 지나치게 커지지 않게). */
export const MAX_PULL_BYTES = 6 * 1024 * 1024;

/** 한 노트를 같이 쓸 수 있는 사람 수(주인 제외) */
export const MAX_MEMBERS = 20;
/** 한 사람이 공유받을 수 있는 노트 수(모르는 사람이 초대를 마구 보내 목록을 채우는 것을 막는다) */
export const MAX_MEMBERSHIPS = 200;

/**
 * 두 사람이 같은 글 줄을 동시에 고쳤을 때 합친다(3방향 병합).
 *   base   두 사람이 고치기 전에 보던 글
 *   theirs 서버에 먼저 도착한 글
 *   mine   지금 도착한 글
 * 각자 고친 곳을 "어디부터 어디까지를 무엇으로 바꿨다" 한 덩어리로 보고,
 * 두 덩어리가 겹치지 않으면 둘 다 넣는다. 같은 자리에 둘 다 끼워 넣었으면 먼저 온 것 뒤에 붙인다.
 * 같은 글자들을 서로 다르게 고쳤을 때만 나중에 온 것이 이긴다.
 */
export function merge3(base, theirs, mine) {
  if (theirs === base || theirs === mine) return mine;
  if (mine === base) return theirs;
  const span = (next) => {
    let p = 0;
    while (p < base.length && p < next.length && base[p] === next[p]) p++;
    let q = 0;
    while (q < base.length - p && q < next.length - p && base[base.length - 1 - q] === next[next.length - 1 - q]) q++;
    return { start: p, end: base.length - q, text: next.slice(p, next.length - q) };
  };
  const a = span(theirs);
  const b = span(mine);
  const join = (x, y) => base.slice(0, x.start) + x.text + base.slice(x.end, y.start) + y.text + base.slice(y.end);
  if (a.end <= b.start) return join(a, b);
  if (b.end <= a.start) return join(b, a);
  return mine;
}

/** 한 사람이 쓸 수 있는 양을 넘었을 때 */
/** 시각(ms) → 'YYYY-MM' (한국 시간 기준으로 달을 나눈다) */
/** 한국 날짜 'YYYY-MM-DD' */
export const dayOf = (ms = Date.now()) => new Date(ms + 9 * 3600_000).toISOString().slice(0, 10);
export const monthOf = (ms = Date.now()) => new Date(ms + 9 * 3600_000).toISOString().slice(0, 7);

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

    -- 노트 공유. 공유한 노트의 레코드는 계속 주인의 것으로 저장되고, 여기 적힌 사람들도 읽고 쓸 수 있게 된다.
    -- share: 노트마다 초대 링크 하나(켜고 끌 수 있다).  member: 그 노트를 같이 쓰는 사람(이메일로 구분)
    CREATE TABLE IF NOT EXISTS share (
      owner_id   INTEGER NOT NULL REFERENCES user(id),
      note_id    TEXT NOT NULL,
      token      TEXT NOT NULL UNIQUE,   -- 링크에 들어가는 긴 무작위 글자
      link_on    INTEGER NOT NULL DEFAULT 0,
      link_role  TEXT NOT NULL DEFAULT 'edit',
      PRIMARY KEY (owner_id, note_id)
    );
    CREATE TABLE IF NOT EXISTS member (
      owner_id   INTEGER NOT NULL REFERENCES user(id),
      note_id    TEXT NOT NULL,
      email      TEXT NOT NULL,          -- 소문자. 아직 가입하지 않은 사람도 초대할 수 있게 번호가 아니라 이메일로 적는다
      role       TEXT NOT NULL,          -- 'edit' | 'view'
      via        TEXT NOT NULL,          -- 'link'(링크로 들어옴) | 'invite'(주인이 이메일로 초대)
      added_at   INTEGER NOT NULL,
      PRIMARY KEY (owner_id, note_id, email)
    );
    CREATE INDEX IF NOT EXISTS member_email ON member(email);

    -- 녹음을 글로 바꾸는 작업. 녹음 파일은 저장하지 않는다. 결과 글도 받아 간 뒤 하루가 지나면 지운다
    CREATE TABLE IF NOT EXISTS stt_job (
      id           TEXT PRIMARY KEY,
      owner_id     INTEGER NOT NULL REFERENCES user(id),
      status       TEXT NOT NULL,          -- 'working' | 'done' | 'error'
      seconds      INTEGER NOT NULL,       -- 녹음 길이(쓴 시간으로 센다)
      provider     TEXT NOT NULL DEFAULT '',
      provider_id  TEXT NOT NULL DEFAULT '',
      result       TEXT NOT NULL DEFAULT '',
      error        TEXT NOT NULL DEFAULT '',
      created_at   INTEGER NOT NULL,
      finished_at  INTEGER NOT NULL DEFAULT 0
    );
    CREATE INDEX IF NOT EXISTS stt_job_owner ON stt_job(owner_id, created_at);
    -- 사람마다 달마다 쓴 변환 시간(초)
    CREATE TABLE IF NOT EXISTS llm_usage (
      owner_id INTEGER NOT NULL,
      day TEXT NOT NULL,
      n INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (owner_id, day)
    );
    CREATE TABLE IF NOT EXISTS stt_usage (
      owner_id INTEGER NOT NULL REFERENCES user(id),
      month    TEXT NOT NULL,              -- '2026-12'
      seconds  INTEGER NOT NULL,
      PRIMARY KEY (owner_id, month)
    );

    CREATE TABLE IF NOT EXISTS counter (name TEXT PRIMARY KEY, value INTEGER NOT NULL);
    INSERT OR IGNORE INTO counter(name, value) VALUES ('seq', 0);
  `);
  // 나중에 추가된 열: 예전 DB 파일에는 없으므로 없을 때만 붙인다
  const addColumn = (table, column, definition) => {
    const has = db.prepare(`PRAGMA table_info(${table})`).all().some((c) => c.name === column);
    if (!has) db.exec(`ALTER TABLE ${table} ADD COLUMN ${column} ${definition}`);
  };
  addColumn('user', 'valid_after', 'INTEGER NOT NULL DEFAULT 0'); // 이 시각(초)보다 먼저 만든 로그인 토큰은 받지 않는다
  addColumn('member', 'seen', 'INTEGER NOT NULL DEFAULT 0'); // 초대받은 사람이 노트를 실제로 열어 봤는가
  // 초대를 수락했는가. 이메일 초대는 0으로 시작하고, 수락해야 노트가 보인다(이 열이 생기기 전의 사람들은 수락한 것으로 친다)
  addColumn('member', 'accepted', 'INTEGER NOT NULL DEFAULT 1');
  addColumn('user', 'blocked', 'INTEGER NOT NULL DEFAULT 0'); // 관리자가 막은 계정(로그인은 되지만 아무 요청도 받지 않는다)
  addColumn('user', 'stt_limit_min', 'INTEGER'); // 이 사람만의 한 달 변환 한도(분). 비어 있으면 서버 기본값
  addColumn('user', 'last_seen', 'INTEGER NOT NULL DEFAULT 0'); // 마지막으로 요청이 온 때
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
      setValidAfter: db.prepare('UPDATE user SET valid_after = ? WHERE id = ?'),
      markSeen: db.prepare('UPDATE member SET seen = 1 WHERE owner_id = ? AND note_id = ? AND email = ? AND seen = 0'),
      membershipCount: db.prepare('SELECT COUNT(*) AS n FROM member WHERE email = ?'),
      // 내 것 + 나와 공유된 노트의 레코드(노트 자체, 그 노트의 획과 줄)
      since: db.prepare(`
        SELECT r.* FROM record r
        WHERE r.seq > ?2 AND (r.owner_id = ?1 OR EXISTS (
          SELECT 1 FROM member m WHERE m.email = ?3 AND m.accepted = 1 AND m.owner_id = r.owner_id
            AND ((r.kind = 'note' AND r.id = m.note_id) OR r.note_id = m.note_id)))
        ORDER BY r.seq LIMIT ?4`),
      latestShared: db.prepare(`
        SELECT COALESCE(MAX(r.seq), 0) AS latest FROM record r JOIN member m
          ON m.owner_id = r.owner_id AND ((r.kind = 'note' AND r.id = m.note_id) OR r.note_id = m.note_id)
        WHERE m.email = ? AND m.accepted = 1`),
      userByEmail: db.prepare("SELECT * FROM user WHERE LOWER(email) = ? AND email != '' ORDER BY id LIMIT 1"),
      share: db.prepare('SELECT * FROM share WHERE owner_id = ? AND note_id = ?'),
      shareByToken: db.prepare('SELECT * FROM share WHERE token = ?'),
      putShare: db.prepare(`
        INSERT INTO share(owner_id, note_id, token, link_on, link_role) VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(owner_id, note_id) DO UPDATE SET token = excluded.token, link_on = excluded.link_on, link_role = excluded.link_role`),
      members: db.prepare('SELECT * FROM member WHERE owner_id = ? AND note_id = ? ORDER BY added_at'),
      member: db.prepare('SELECT * FROM member WHERE owner_id = ? AND note_id = ? AND email = ?'),
      membershipsOf: db.prepare('SELECT * FROM member WHERE email = ? AND accepted = 1 ORDER BY added_at'),
      membershipFor: db.prepare('SELECT * FROM member WHERE email = ? AND note_id = ? AND accepted = 1 ORDER BY added_at LIMIT 1'),
      invitesOf: db.prepare('SELECT * FROM member WHERE email = ? AND accepted = 0 ORDER BY added_at'),
      inviteFor: db.prepare('SELECT * FROM member WHERE email = ? AND note_id = ? AND accepted = 0 ORDER BY added_at LIMIT 1'),
      accept: db.prepare('UPDATE member SET accepted = 1, seen = 1 WHERE owner_id = ? AND note_id = ? AND email = ?'),
      putMember: db.prepare(`
        INSERT INTO member(owner_id, note_id, email, role, via, added_at, seen, accepted) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(owner_id, note_id, email) DO UPDATE SET role = excluded.role`),
      dropMember: db.prepare('DELETE FROM member WHERE owner_id = ? AND note_id = ? AND email = ?'),
      sharedByMe: db.prepare(`
        SELECT s.note_id, s.link_on, (SELECT COUNT(*) FROM member m WHERE m.owner_id = s.owner_id AND m.note_id = s.note_id) AS members
        FROM share s WHERE s.owner_id = ?`),
      noteRecords: db.prepare("SELECT kind, id FROM record WHERE owner_id = ?1 AND ((kind = 'note' AND id = ?2) OR note_id = ?2)"),
      bump: db.prepare('UPDATE record SET seq = ? WHERE owner_id = ? AND kind = ? AND id = ?'),
    };
  }

  close() {
    this.db.close();
  }

  /** [skip]에 든 종류를 뺀 받기 쿼리(조합마다 한 번만 만든다). 종류 이름은 코드에 적힌 것만 들어온다. */
  sinceQuery(skip) {
    const key = skip.join(',');
    this.sinceCache ??= new Map();
    if (!this.sinceCache.has(key)) {
      const not = skip.length ? `AND r.kind NOT IN (${skip.map((k) => `'${k}'`).join(',')})` : '';
      this.sinceCache.set(
        key,
        this.db.prepare(`
          SELECT r.* FROM record r
          WHERE r.seq > ?2 ${not} AND (r.owner_id = ?1 OR EXISTS (
            SELECT 1 FROM member m WHERE m.email = ?3 AND m.accepted = 1 AND m.owner_id = r.owner_id
              AND ((r.kind = 'note' AND r.id = m.note_id) OR r.note_id = m.note_id)))
          ORDER BY r.seq LIMIT ?4`),
      );
    }
    return this.sinceCache.get(key);
  }

  // ------------------------------------------------------------ 녹음 변환
  sttUsed(ownerId, month) {
    return this.db.prepare('SELECT seconds FROM stt_usage WHERE owner_id = ? AND month = ?').get(ownerId, month)?.seconds ?? 0;
  }

  /** 그날(한국 날짜) AI를 부른 횟수 */
  llmUsed(ownerId, day) {
    return this.db.prepare('SELECT n FROM llm_usage WHERE owner_id = ? AND day = ?').get(ownerId, day)?.n ?? 0;
  }

  llmAdd(ownerId, day, n = 1) {
    this.db
      .prepare('INSERT INTO llm_usage(owner_id, day, n) VALUES (?, ?, MAX(0, ?)) ON CONFLICT(owner_id, day) DO UPDATE SET n = MAX(0, n + ?)')
      .run(ownerId, day, n, n);
    // 지난 기록은 쌓아 두지 않는다(한 달 넘은 것은 지운다)
    this.db.prepare('DELETE FROM llm_usage WHERE day < ?').run(dayOf(Date.now() - 31 * 86400_000));
  }

  sttAdd(ownerId, month, seconds) {
    this.db
      .prepare('INSERT INTO stt_usage(owner_id, month, seconds) VALUES (?, ?, MAX(0, ?)) ON CONFLICT(owner_id, month) DO UPDATE SET seconds = MAX(0, seconds + ?)')
      .run(ownerId, month, seconds, seconds);
  }

  sttCreate({ id, ownerId, seconds, provider }) {
    this.db.prepare("INSERT INTO stt_job(id, owner_id, status, seconds, provider, created_at) VALUES (?, ?, 'working', ?, ?, ?)").run(id, ownerId, seconds, provider, Date.now());
  }

  sttJob(id) {
    return this.db.prepare('SELECT * FROM stt_job WHERE id = ?').get(id);
  }

  sttSet(id, fields) {
    const names = Object.keys(fields);
    this.db.prepare(`UPDATE stt_job SET ${names.map((n) => `${n} = ?`).join(', ')} WHERE id = ?`).run(...names.map((n) => fields[n]), id);
  }

  sttWorking(ownerId) {
    return this.db.prepare("SELECT COUNT(*) AS n FROM stt_job WHERE owner_id = ? AND status = 'working'").get(ownerId).n;
  }

  /** 오래된 작업 정리: 끝난 지 하루가 지난 결과 글을 지우고, 6시간 넘게 안 끝난 작업은 실패로 닫는다. */
  sttSweep(now = Date.now()) {
    this.db.prepare("UPDATE stt_job SET result = '' WHERE status = 'done' AND result != '' AND finished_at < ?").run(now - 24 * 3600_000);
    const stuck = this.db.prepare("SELECT id, owner_id, seconds, created_at FROM stt_job WHERE status = 'working' AND created_at < ?").all(now - 6 * 3600_000);
    for (const j of stuck) {
      this.sttSet(j.id, { status: 'error', error: '시간이 너무 오래 걸려 멈췄습니다.', finished_at: now });
      this.sttAdd(j.owner_id, monthOf(j.created_at), -j.seconds);
    }
    this.db.prepare('DELETE FROM stt_job WHERE created_at < ?').run(now - 60 * 24 * 3600_000);
    return stuck.length;
  }

  // ------------------------------------------------------------ 관리자
  touch(userId, now = Date.now()) {
    this.db.prepare('UPDATE user SET last_seen = ? WHERE id = ? AND last_seen < ?').run(now, userId, now - 60_000);
  }

  /** 관리자 화면에 보여 줄 전체 현황. 노트 내용은 담지 않는다(수와 크기만). */
  adminOverview(month) {
    const users = this.db
      .prepare(`
        SELECT u.id, u.email, u.name, u.created_at AS createdAt, u.last_seen AS lastSeen, u.blocked, u.stt_limit_min AS sttLimitMin,
          COALESCE((SELECT bytes FROM usage WHERE owner_id = u.id), 0) AS bytes,
          (SELECT COUNT(*) FROM record r WHERE r.owner_id = u.id AND r.kind = 'note' AND r.deleted = 0) AS notes,
          COALESCE((SELECT seconds FROM stt_usage s WHERE s.owner_id = u.id AND s.month = ?), 0) AS sttSeconds,
          COALESCE((SELECT n FROM llm_usage l WHERE l.owner_id = u.id AND l.day = ?), 0) AS llmToday
        FROM user u ORDER BY u.last_seen DESC, u.id DESC LIMIT 1000`)
      .all(month, dayOf())
      .map((u) => ({ ...u, blocked: u.blocked === 1 }));
    const jobs = this.db
      .prepare(`
        SELECT j.id, j.status, j.seconds, j.provider, j.error, j.created_at AS createdAt, j.finished_at AS finishedAt, u.email
        FROM stt_job j JOIN user u ON u.id = j.owner_id ORDER BY j.created_at DESC LIMIT 30`)
      .all();
    const totals = this.db
      .prepare("SELECT (SELECT COUNT(*) FROM user) AS users, (SELECT COUNT(*) FROM record WHERE deleted = 0) AS records, (SELECT COALESCE(SUM(bytes), 0) FROM usage) AS bytes, (SELECT COALESCE(SUM(seconds), 0) FROM stt_usage WHERE month = ?) AS sttSeconds")
      .get(month);
    return { users, jobs, totals };
  }

  adminSetUser(id, { blocked, sttLimitMin }) {
    if (blocked !== undefined) this.db.prepare('UPDATE user SET blocked = ? WHERE id = ?').run(blocked ? 1 : 0, id);
    if (sttLimitMin !== undefined) this.db.prepare('UPDATE user SET stt_limit_min = ? WHERE id = ?').run(sttLimitMin, id);
    return this.user(id);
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

  /** 이 사람이 받을 수 있는 것 가운데 가장 큰 번호(자기 것 + 공유받은 노트). */
  latest(ownerId) {
    const own = this.q.latest.get(ownerId).latest;
    const email = this.emailOf(ownerId);
    return email ? Math.max(own, this.q.latestShared.get(email).latest) : own;
  }

  /** 공유에서 사람을 구분하는 데 쓰는 이메일(소문자). 이메일이 없는 계정은 공유를 쓸 수 없다. */
  emailOf(userId) {
    return (this.q.userById.get(userId)?.email ?? '').trim().toLowerCase();
  }

  userByEmail(email) {
    return this.q.userByEmail.get(String(email).trim().toLowerCase());
  }

  // ------------------------------------------------------------------ 공유
  /** 노트 레코드의 내용(없거나 지워졌으면 null) */
  noteData(ownerId, noteId) {
    const r = this.q.get.get(ownerId, 'note', noteId);
    return r && r.deleted === 0 ? JSON.parse(r.data) : null;
  }

  /**
   * 이 레코드가 지금 어느 노트에 딸려 있는가. 없는 레코드면 undefined, 노트에 딸리지 않았으면 null.
   * 같이 쓰는 사람이 "자기가 들어와 있는 노트의 것"이라고 하면서 주인의 다른 노트에 있는 레코드를 고치지 못하게 할 때 쓴다.
   */
  noteOfRecord(ownerId, kind, id) {
    const r = this.q.get.get(ownerId, kind, id);
    return r ? (r.note_id ?? null) : undefined;
  }

  /** 내 노트가 맞는가(레코드가 있고 지워지지 않았는가) */
  ownsNote(ownerId, noteId) {
    const r = this.q.get.get(ownerId, 'note', noteId);
    return !!r && r.deleted === 0;
  }

  /**
   * 이 사람이 이 노트에 대해 가진 권한. 내 노트면 주인, 공유받았으면 그 권한, 아니면 null.
   * 돌려주는 값: { ownerId, role: 'owner' | 'edit' | 'view' }
   */
  access(userId, noteId) {
    if (this.q.get.get(userId, 'note', noteId)) return { ownerId: userId, role: 'owner' };
    const email = this.emailOf(userId);
    const m = email ? this.q.membershipFor.get(email, noteId) : null;
    return m ? { ownerId: m.owner_id, role: m.role } : null;
  }

  /** 노트의 공유 설정(주인이 본다). 링크를 한 번도 만들지 않았으면 token은 빈 글자. */
  shareInfo(ownerId, noteId) {
    const s = this.q.share.get(ownerId, noteId);
    return {
      link: { on: !!s?.link_on, role: s?.link_role ?? 'edit', token: s?.token ?? '' },
      // 이름은 그 사람이 노트를 실제로 열어 본 뒤에만 보여 준다.
      // 그러지 않으면 아무 이메일이나 초대해 보고 "가입했는지, 이름이 무엇인지"를 알아낼 수 있다
      members: this.q.members.all(ownerId, noteId).map((m) => {
        const u = m.seen ? this.q.userByEmail.get(m.email) : null;
        return { email: m.email, name: u?.name ?? '', role: m.role, via: m.via, joined: !!m.seen, pending: !m.accepted };
      }),
    };
  }

  /** 초대 링크를 켜거나 끄고, 권한을 정한다. [token]을 주면 링크를 새로 만든다(예전 링크는 못 쓰게 된다). */
  setLink(ownerId, noteId, { on, role, token }) {
    const old = this.q.share.get(ownerId, noteId);
    this.q.putShare.run(ownerId, noteId, token ?? old?.token ?? '', on ? 1 : 0, role === 'view' ? 'view' : 'edit');
  }

  shareByToken(token) {
    return this.q.shareByToken.get(token);
  }

  /**
   * 노트에 사람을 넣는다(링크로 들어왔거나, 주인이 이메일로 초대했거나).
   * 새로 들어온 사람이 예전 내용까지 받아 가도록 그 노트의 레코드에 번호를 새로 매긴다
   * (기기는 "N번 뒤"만 받아 가기 때문에, 번호가 예전 것이면 새 사람에게 가지 않는다).
   */
  addMember(ownerId, noteId, email, role, via) {
    const clean = String(email).trim().toLowerCase();
    this.db.exec('BEGIN IMMEDIATE');
    try {
      const had = this.q.member.get(ownerId, noteId, clean);
      if (!had && this.q.members.all(ownerId, noteId).length >= MAX_MEMBERS) {
        throw new Error(`한 노트는 ${MAX_MEMBERS}명까지 같이 쓸 수 있습니다.`);
      }
      if (!had && this.q.membershipCount.get(clean).n >= MAX_MEMBERSHIPS) {
        throw new Error('그 사람은 이미 너무 많은 노트를 공유받고 있습니다.');
      }
      // 링크로 들어온 사람은 스스로 들어온 것이니 바로 수락한 것으로 친다.
      // 이메일 초대는 받은 사람이 수락해야 노트가 보인다(원하지 않는 노트가 목록에 끼어들지 않게)
      const self = via === 'link' ? 1 : 0;
      if (had && !had.accepted && self) this.q.accept.run(ownerId, noteId, clean); // 초대받고 기다리던 사람이 링크로 들어왔다
      this.q.putMember.run(ownerId, noteId, clean, role === 'view' ? 'view' : 'edit', via, Date.now(), self, self);
      if (!this.q.share.get(ownerId, noteId)) this.q.putShare.run(ownerId, noteId, '', 0, 'edit');
      if (self && (!had || !had.accepted)) this.resequence(ownerId, noteId);
      this.db.exec('COMMIT');
      return !had;
    } catch (e) {
      this.db.exec('ROLLBACK');
      throw e;
    }
  }

  /**
   * 받은 초대를 수락한다. 이때부터 노트가 보이고 고칠 수 있다.
   * 돌려주는 값: 수락한 초대의 { ownerId, noteId, role }, 그런 초대가 없으면 null.
   */
  acceptInvite(userId, noteId) {
    const email = this.emailOf(userId);
    const m = email ? this.q.inviteFor.get(email, noteId) : null;
    if (!m) return null;
    this.db.exec('BEGIN IMMEDIATE');
    try {
      this.q.accept.run(m.owner_id, noteId, email);
      this.resequence(m.owner_id, noteId); // 예전 내용까지 받아 가도록 번호를 새로 매긴다
      this.db.exec('COMMIT');
    } catch (e) {
      this.db.exec('ROLLBACK');
      throw e;
    }
    return { ownerId: m.owner_id, noteId, role: m.role };
  }

  /** 받은 초대를 거절한다(명단에서 빠진다). 돌려주는 값: 그 노트 주인의 번호, 그런 초대가 없으면 null. */
  declineInvite(userId, noteId) {
    const email = this.emailOf(userId);
    const m = email ? this.q.inviteFor.get(email, noteId) : null;
    if (!m) return null;
    this.q.dropMember.run(m.owner_id, noteId, email);
    return m.owner_id;
  }

  /** 초대받은 사람이 노트를 실제로 열어 봤다고 적는다(그때부터 주인에게 이름이 보인다). */
  markSeen(userId, ownerId, noteId) {
    const email = this.emailOf(userId);
    if (email) this.q.markSeen.run(ownerId, noteId, email);
  }

  /** 이 사람의 지금까지의 로그인을 모두 무효로 한다(기기를 잃어버렸을 때). [now]는 초 단위 시각. */
  invalidateSessions(userId, now) {
    this.q.setValidAfter.run(now, userId);
  }

  removeMember(ownerId, noteId, email) {
    return this.q.dropMember.run(ownerId, noteId, String(email).trim().toLowerCase()).changes > 0;
  }

  /** 노트 하나의 모든 레코드에 번호를 새로 매긴다(내용은 그대로). 돌려주는 값: 가장 큰 새 번호. */
  resequence(ownerId, noteId) {
    let last = 0;
    for (const r of this.q.noteRecords.all(ownerId, noteId)) {
      last = this.q.nextSeq.get().value;
      this.q.bump.run(last, ownerId, r.kind, r.id);
    }
    return last;
  }

  /** 이 노트를 같이 쓰는 사람들의 사용자 번호(가입한 사람만, 주인 포함). 알림을 보낼 때 쓴다. */
  audience(ownerId, noteId) {
    const ids = new Set([ownerId]);
    for (const m of this.q.members.all(ownerId, noteId)) {
      if (!m.accepted) continue; // 아직 수락하지 않은 사람에게는 알리지 않는다
      const u = this.q.userByEmail.get(m.email);
      if (u) ids.add(u.id);
    }
    return ids;
  }

  /**
   * 기기가 알아야 할 공유 상태 전체(작아서 매번 통째로 준다).
   *   withMe: 내가 공유받은 노트들 — 여기서 빠진 노트는 기기에서 치운다
   *   byMe:   내가 공유한 노트들 — 목록에 "공유 중" 표시
   *   invites: 내가 받고 아직 답하지 않은 초대들 — 수락하기 전에는 노트 내용을 주지 않고 제목만 알려 준다
   */
  shares(userId) {
    const email = this.emailOf(userId);
    const withMe = !email
      ? []
      : this.q.membershipsOf.all(email).map((m) => {
          const o = this.q.userById.get(m.owner_id);
          return { noteId: m.note_id, role: m.role, owner: { name: o?.name ?? '', email: o?.email ?? '' } };
        });
    const byMe = this.q.sharedByMe
      .all(userId)
      .filter((s) => s.members > 0 || s.link_on)
      .map((s) => ({ noteId: s.note_id, members: s.members, link: !!s.link_on }));
    const invites = !email
      ? []
      : this.q.invitesOf.all(email).flatMap((m) => {
          const o = this.q.userById.get(m.owner_id);
          const note = this.noteData(m.owner_id, m.note_id);
          if (!note || !o) return []; // 그 사이 노트나 주인이 없어졌다
          return [{ noteId: m.note_id, role: m.role, title: String(note.title ?? '').slice(0, 80), owner: { name: o.name ?? '', email: o.email ?? '' } }];
        });
    return { withMe, byMe, invites };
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
        let body = r.data ?? {};
        // 글 줄을 두 사람이 동시에 고쳤으면 합친다. 기기는 "고치기 전에 보던 글"(base)을 같이 보낸다
        if (!deleted && r.kind === 'line' && typeof r.base === 'string' && old && old.deleted === 0) {
          const theirs = JSON.parse(old.data).t;
          if (typeof theirs === 'string' && typeof body.t === 'string' && theirs !== r.base) {
            body = { ...body, t: merge3(r.base, theirs, body.t) };
          }
        }
        const data = deleted ? '{}' : JSON.stringify(body);
        // 내용이 그대로면 번호를 새로 매기지 않는다(같은 것을 두 번 보내도 다른 기기가 다시 받지 않는다)
        if (old && old.data === data && old.deleted === deleted && (old.note_id ?? null) === (r.noteId ?? null)) {
          applied.push({ kind: r.kind, id: r.id, seq: old.seq });
          continue;
        }
        used += (deleted ? 0 : data.length) - (old && old.deleted === 0 ? old.data.length : 0);
        const seq = this.q.nextSeq.get().value;
        this.q.upsert.run(ownerId, r.kind, r.id, r.noteId ?? null, data, deleted, seq, now, device);
        applied.push({ kind: r.kind, id: r.id, seq, fresh: true });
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
      this.db.prepare('DELETE FROM stt_job WHERE owner_id = ?').run(ownerId);
      this.db.prepare('DELETE FROM stt_usage WHERE owner_id = ?').run(ownerId);
      this.db.prepare('DELETE FROM llm_usage WHERE owner_id = ?').run(ownerId);
      // 내가 공유한 것, 내가 공유받은 것도 모두 끊는다
      const email = this.emailOf(ownerId);
      this.db.prepare('DELETE FROM member WHERE owner_id = ?').run(ownerId);
      this.db.prepare('DELETE FROM share WHERE owner_id = ?').run(ownerId);
      if (email) this.db.prepare('DELETE FROM member WHERE email = ?').run(email);
      this.db.prepare('DELETE FROM user WHERE id = ?').run(ownerId);
      this.db.exec('COMMIT');
    } catch (e) {
      this.db.exec('ROLLBACK');
      throw e;
    }
  }

  /** [since]번 뒤에 바뀐 레코드를 번호 순서로. 지워진 것도 "지워졌다"는 표시로 온다. */
  pull(ownerId, since, limit = 500, { images = false, recs = false, caps = null } = {}) {
    // 이 앱·웹이 안다고 밝히지 않은 종류는 주지 않는다
    const known = new Set(caps ?? [...(images ? ['image'] : []), ...(recs ? ['rec'] : [])]);
    const skip = OPTIONAL_KINDS.filter((k) => !known.has(k));
    let rows = this.sinceQuery(skip).all(ownerId, since, this.emailOf(ownerId), limit + 1);
    let more = rows.length > limit;
    rows = rows.slice(0, limit);
    // 내용이 너무 크면 앞에서부터 담을 수 있는 만큼만 주고 "더 있다"고 알린다
    let bytes = 0;
    const fit = rows.findIndex((r, i) => (bytes += r.data.length) > MAX_PULL_BYTES && i > 0);
    if (fit > 0) (rows = rows.slice(0, fit)), (more = true);
    const records = rows.map((r) => ({
      kind: r.kind,
      id: r.id,
      noteId: r.note_id,
      data: JSON.parse(r.data),
      deleted: r.deleted === 1,
      seq: r.seq,
      updatedAt: r.updated_at,
      device: r.device,
    }));
    return { records, more, latest: this.latest(ownerId), shares: this.shares(ownerId) };
  }
}
