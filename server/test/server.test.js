// 서버를 실제로 띄워 놓고 앱 두 대인 것처럼 요청해 본다.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import WebSocket from 'ws';
import { openDb } from '../src/db.js';
import { Auth } from '../src/auth.js';
import { createApp } from '../src/app.js';

const SECRET = 'test-secret-test-secret-test-secret-1234';

function start(dbPath, extra = {}, limits = {}) {
  const store = openDb(dbPath, limits);
  const auth = new Auth({
    secret: SECRET,
    // 구글 확인을 흉내 낸다: "good:이름" 꼴만 통과
    verifyGoogle: async (t) => {
      if (!t.startsWith('good-token-for-testing:')) throw new Error('bad token');
      const name = t.split(':')[1];
      return { sub: `g-${name}`, email: `${name}@example.com`, name };
    },
  });
  const server = createApp({ store, auth, devLogin: false, googleClientIds: ['web-client-id'], ...extra });
  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => {
      const base = `http://127.0.0.1:${server.address().port}`;
      resolve({
        base,
        store,
        auth,
        stop: () => new Promise((r) => server.close(() => (store.close(), r()))),
      });
    });
    server.closeAllConnections && server.on('close', () => {});
  });
}

async function call(base, method, url, { token, body } = {}) {
  const res = await fetch(base + url, {
    method,
    headers: { ...(token ? { authorization: `Bearer ${token}` } : {}), 'content-type': 'application/json' },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  return { status: res.status, json: await res.json() };
}

const login = async (base, name) =>
  (await call(base, 'POST', '/api/auth/google', { body: { idToken: `good-token-for-testing:${name}` } })).json.token;

async function openSocket(base, token) {
  const { json } = await call(base, 'POST', '/api/ws-ticket', { token });
  const ws = new WebSocket(base.replace('http', 'ws') + `/ws?ticket=${json.ticket}`);
  const messages = [];
  const waiters = [];
  ws.on('message', (m) => {
    const msg = JSON.parse(m.toString());
    const w = waiters.shift();
    if (w) w(msg);
    else messages.push(msg);
  });
  await new Promise((resolve, reject) => (ws.once('open', resolve), ws.once('error', reject)));
  const next = () => (messages.length ? Promise.resolve(messages.shift()) : new Promise((r) => waiters.push(r)));
  return { ws, next, ticket: json.ticket };
}

const stroke = (id, noteId, x) => ({ kind: 'stroke', id, noteId, data: { p: [x, 1, 0, x + 5, 9, 12], c: 4279308561, w: 3 } });

test('로그인: 구글 토큰이 맞아야 하고, 토큰 없이는 아무것도 못 한다', async () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'ink-'));
  const s = await start(path.join(dir, 'a.db'));
  try {
    assert.equal((await call(s.base, 'POST', '/api/auth/google', { body: { idToken: 'forged-token-forged-token' } })).status, 401);
    assert.equal((await call(s.base, 'GET', '/api/sync?since=0')).status, 401);
    assert.equal((await call(s.base, 'GET', '/api/sync?since=0', { token: 'not-a-token' })).status, 401);
    assert.equal((await call(s.base, 'POST', '/api/auth/dev', { body: { name: 'x' } })).status, 404); // 개발 로그인은 꺼져 있다
    const token = await login(s.base, 'dillon');
    const me = await call(s.base, 'GET', '/api/me', { token });
    assert.equal(me.status, 200);
    assert.equal(me.json.user.email, 'dillon@example.com');
    // 같은 구글 계정으로 다시 로그인하면 같은 사용자다
    const again = await call(s.base, 'GET', '/api/me', { token: await login(s.base, 'dillon') });
    assert.equal(again.json.user.id, me.json.user.id);
  } finally {
    await s.stop();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('동기화: 한 기기가 올린 것을 다른 기기가 번호 뒤부터 받아 간다', async () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'ink-'));
  const s = await start(path.join(dir, 'a.db'));
  try {
    const token = await login(s.base, 'dillon');
    const first = await call(s.base, 'POST', '/api/sync', {
      token,
      body: {
        device: 'tablet',
        records: [{ kind: 'note', id: 'n1', data: { title: '자바 3주차' } }, stroke('s1', 'n1', 10), stroke('s2', 'n1', 40)],
      },
    });
    assert.equal(first.status, 200);
    assert.deepEqual(first.json.applied.map((a) => a.seq), [1, 2, 3]);

    // 웹이 처음 연다: 전부 받는다
    const all = await call(s.base, 'GET', '/api/sync?since=0', { token });
    assert.equal(all.json.records.length, 3);
    assert.equal(all.json.records[0].data.title, '자바 3주차');
    assert.equal(all.json.latest, 3);

    // 웹이 획 하나를 지우고 글 한 줄을 더한다
    await call(s.base, 'POST', '/api/sync', {
      token,
      body: { device: 'web', records: [{ kind: 'stroke', id: 's1', noteId: 'n1', deleted: true }, { kind: 'line', id: 'n1:0', noteId: 'n1', data: { t: '스택은 후입선출' } }] },
    });
    // 태블릿은 3번까지 받았으니 그 뒤만 받는다
    const diff = await call(s.base, 'GET', '/api/sync?since=3', { token });
    assert.deepEqual(diff.json.records.map((r) => [r.kind, r.id, r.deleted, r.device]), [
      ['stroke', 's1', true, 'web'],
      ['line', 'n1:0', false, 'web'],
    ]);

    // 같은 것을 또 보내도 번호가 늘지 않는다(끊겨서 다시 보낸 경우)
    const repeat = await call(s.base, 'POST', '/api/sync', { token, body: { device: 'web', records: [{ kind: 'line', id: 'n1:0', noteId: 'n1', data: { t: '스택은 후입선출' } }] } });
    assert.equal(repeat.json.latest, 5);

    // 여러 번에 나눠 받기
    const page = await call(s.base, 'GET', '/api/sync?since=0&limit=2', { token });
    assert.equal(page.json.records.length, 2);
    assert.equal(page.json.more, true);
  } finally {
    await s.stop();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('남의 노트는 보이지 않고, 같은 id를 써도 섞이지 않는다', async () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'ink-'));
  const s = await start(path.join(dir, 'a.db'));
  try {
    const a = await login(s.base, 'dillon');
    const b = await login(s.base, 'other');
    await call(s.base, 'POST', '/api/sync', { token: a, body: { records: [{ kind: 'note', id: 'n1', data: { title: '내 노트' } }] } });
    await call(s.base, 'POST', '/api/sync', { token: b, body: { records: [{ kind: 'note', id: 'n1', data: { title: '남의 노트' } }] } });
    const mine = await call(s.base, 'GET', '/api/sync?since=0', { token: a });
    assert.deepEqual(mine.json.records.map((r) => r.data.title), ['내 노트']);
  } finally {
    await s.stop();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('잘못된 요청은 저장하지 않는다', async () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'ink-'));
  const s = await start(path.join(dir, 'a.db'));
  try {
    const token = await login(s.base, 'dillon');
    const bad = [
      { records: 'x' },
      { records: [{ kind: 'secret', id: 'a', data: {} }] },
      { records: [{ kind: 'note', id: '../etc', data: {} }] },
      { records: [{ kind: 'note', id: 'ok', data: [1, 2] }] },
      { records: [{ kind: 'note', id: 'ok', data: {} }, { kind: 'note', id: '', data: {} }] }, // 하나라도 틀리면 전부 거절
    ];
    for (const body of bad) assert.equal((await call(s.base, 'POST', '/api/sync', { token, body })).status, 400);
    assert.equal((await call(s.base, 'GET', '/api/sync?since=0', { token })).json.records.length, 0);
  } finally {
    await s.stop();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('실시간: 한 기기가 저장하면 다른 기기에 바로 알림이 간다', async () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'ink-'));
  const s = await start(path.join(dir, 'a.db'));
  try {
    const token = await login(s.base, 'dillon');
    const other = await login(s.base, 'other');
    const web = await openSocket(s.base, token);
    const stranger = await openSocket(s.base, other);
    assert.deepEqual(await web.next(), { type: 'hello', latest: 0 });
    await stranger.next();

    await call(s.base, 'POST', '/api/sync', { token, body: { device: 'tablet', records: [stroke('s1', 'n1', 1)] } });
    assert.deepEqual(await web.next(), { type: 'changed', latest: 1, device: 'tablet' });

    // 남에게는 알림이 가지 않는다
    let leaked = false;
    stranger.ws.on('message', () => (leaked = true));
    await new Promise((r) => setTimeout(r, 150));
    assert.equal(leaked, false);

    // 입장권은 한 번만 쓸 수 있고, 없으면 붙지 못한다
    for (const ticket of [web.ticket, 'nope']) {
      const ws = new WebSocket(s.base.replace('http', 'ws') + `/ws?ticket=${ticket}`);
      const result = await new Promise((r) => (ws.once('open', () => r('open')), ws.once('error', () => r('refused'))));
      assert.equal(result, 'refused');
    }
    web.ws.close();
    stranger.ws.close();
  } finally {
    await s.stop();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('서버를 껐다 켜도 남아 있고, 꺼져 있던 동안 빠진 것을 따라잡는다', async () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'ink-'));
  const file = path.join(dir, 'a.db');
  try {
    let s = await start(file);
    let token = await login(s.base, 'dillon');
    await call(s.base, 'POST', '/api/sync', { token, body: { records: [{ kind: 'note', id: 'n1', data: { title: '꺼지기 전' } }, stroke('s1', 'n1', 1)] } });
    await s.stop();

    s = await start(file); // 다시 켠다
    const sameToken = await call(s.base, 'GET', '/api/sync?since=0', { token }); // 예전 토큰도 그대로 통한다
    assert.equal(sameToken.status, 200);
    assert.equal(sameToken.json.records.length, 2);
    await call(s.base, 'POST', '/api/sync', { token, body: { records: [stroke('s2', 'n1', 30)] } });
    const ws = await openSocket(s.base, token);
    assert.deepEqual(await ws.next(), { type: 'hello', latest: 3 }); // 붙자마자 "3번까지 있다"
    const diff = await call(s.base, 'GET', '/api/sync?since=2', { token });
    assert.deepEqual(diff.json.records.map((r) => r.id), ['s2']); // 번호가 이어지고 겹치지 않는다
    ws.ws.close();
    await s.stop();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('용량 제한: 가득 차면 더 못 올리고, 지우면 다시 올릴 수 있다', async () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'ink-'));
  const s = await start(path.join(dir, 'a.db'), {}, { quotaBytes: 3000 });
  try {
    const token = await login(s.base, 'dillon');
    const other = await login(s.base, 'other');
    const big = (id) => ({ kind: 'stroke', id, noteId: 'n1', data: { p: 'x'.repeat(1200) } });
    assert.equal((await call(s.base, 'POST', '/api/sync', { token, body: { records: [big('a'), big('b')] } })).status, 200);
    const full = await call(s.base, 'POST', '/api/sync', { token, body: { records: [big('c')] } });
    assert.equal(full.status, 507);
    assert.match(full.json.error, /저장 공간/);
    // 거절된 것은 하나도 저장되지 않았다
    assert.equal((await call(s.base, 'GET', '/api/sync?since=0', { token })).json.records.length, 2);
    const me = await call(s.base, 'GET', '/api/me', { token });
    assert.equal(me.json.usage.quota, 3000);
    assert.ok(me.json.usage.used > 2400 && me.json.usage.used <= 3000);
    // 남의 용량과는 상관없다
    assert.equal((await call(s.base, 'POST', '/api/sync', { token: other, body: { records: [big('a')] } })).status, 200);
    // 하나 지우면 자리가 나서 다시 올릴 수 있다
    assert.equal((await call(s.base, 'POST', '/api/sync', { token, body: { records: [{ kind: 'stroke', id: 'a', noteId: 'n1', deleted: true }] } })).status, 200);
    assert.equal((await call(s.base, 'POST', '/api/sync', { token, body: { records: [big('c')] } })).status, 200);
  } finally {
    await s.stop();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('가입 인원 제한: 가득 차면 새 계정은 못 들어오고, 있던 계정은 그대로 로그인된다', async () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'ink-'));
  const s = await start(path.join(dir, 'a.db'), {}, { maxUsers: 2 });
  try {
    await login(s.base, 'one');
    await login(s.base, 'two');
    const third = await call(s.base, 'POST', '/api/auth/google', { body: { idToken: 'good-token-for-testing:three' } });
    assert.equal(third.status, 403);
    assert.match(third.json.error, /가입/);
    const again = await call(s.base, 'POST', '/api/auth/google', { body: { idToken: 'good-token-for-testing:one' } });
    assert.equal(again.status, 200);
  } finally {
    await s.stop();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('웹페이지: CSS·JS 주소에 내용 지문이 붙어, 새 버전을 올리면 예전 파일이 섞이지 않는다', async () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'ink-'));
  const s = await start(path.join(dir, 'a.db'), { publicDir: path.join(import.meta.dirname, '..', 'public') });
  try {
    const page = await fetch(s.base + '/');
    assert.equal(page.headers.get('cache-control'), 'no-store');
    const html = await page.text();
    const css = html.match(/href="(style\.css\?v=[0-9a-f]{10})"/);
    const js = html.match(/src="(app\.js\?v=[0-9a-f]{10})"/);
    assert.ok(css && js, '지문이 붙은 주소가 있어야 한다');
    const res = await fetch(`${s.base}/${css[1]}`);
    assert.equal(res.status, 200);
    assert.match(res.headers.get('cache-control'), /immutable/);
    assert.match(await res.text(), /\[hidden\]/);
    // 폴더 밖의 파일은 주지 않는다
    assert.equal((await fetch(s.base + '/..%2f..%2fpackage.json')).status, 404);
  } finally {
    await s.stop();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('계정 삭제: 확인 이메일이 맞아야 지워지고, 지운 뒤에는 토큰도 노트도 남지 않는다', async () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'inkpick-'));
  const s = await start(path.join(dir, 'db.sqlite'));
  try {
    const a = (await call(s.base, 'POST', '/api/auth/google', { body: { idToken: 'good-token-for-testing:ann' } })).json;
    const b = (await call(s.base, 'POST', '/api/auth/google', { body: { idToken: 'good-token-for-testing:bob' } })).json;
    const note = (id) => ({ kind: 'note', id, data: { title: id } });
    await call(s.base, 'POST', '/api/sync', { token: a.token, body: { device: 'd', records: [note('n1')] } });
    await call(s.base, 'POST', '/api/sync', { token: b.token, body: { device: 'd', records: [note('n2')] } });

    // 확인 글이 틀리면 지우지 않는다
    assert.equal((await call(s.base, 'DELETE', '/api/me', { token: a.token, body: { confirm: 'wrong' } })).status, 400);
    assert.equal((await call(s.base, 'GET', '/api/sync?since=0', { token: a.token })).json.records.length, 1);

    assert.equal((await call(s.base, 'DELETE', '/api/me', { token: a.token, body: { confirm: 'ann@example.com' } })).status, 200);
    assert.equal((await call(s.base, 'GET', '/api/me', { token: a.token })).status, 401); // 예전 토큰은 더 못 쓴다
    // 다른 사람의 것은 그대로다
    assert.equal((await call(s.base, 'GET', '/api/sync?since=0', { token: b.token })).json.records.length, 1);
    // 같은 구글 계정으로 다시 들어오면 빈 계정이다
    const again = (await call(s.base, 'POST', '/api/auth/google', { body: { idToken: 'good-token-for-testing:ann' } })).json;
    assert.equal((await call(s.base, 'GET', '/api/sync?since=0', { token: again.token })).json.records.length, 0);
  } finally {
    await s.stop();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('로그인 연장: 오래된 토큰으로 연결하면 새 토큰을 같이 받고, 방금 만든 토큰은 그대로 쓴다', async () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'inkpick-'));
  const s = await start(path.join(dir, 'db.sqlite'));
  try {
    const a = (await call(s.base, 'POST', '/api/auth/google', { body: { idToken: 'good-token-for-testing:ann' } })).json;
    const first = (await call(s.base, 'POST', '/api/ws-ticket', { token: a.token })).json;
    assert.ok(first.ticket);
    assert.equal(first.token, undefined); // 방금 만든 토큰은 바꾸지 않는다

    s.auth.renewAfterSeconds = -1; // "하루가 지난 것"으로 친다
    const later = (await call(s.base, 'POST', '/api/ws-ticket', { token: a.token })).json;
    assert.ok(later.token);
    assert.equal((await call(s.base, 'GET', '/api/me', { token: later.token })).status, 200);
  } finally {
    await s.stop();
    rmSync(dir, { recursive: true, force: true });
  }
});

// ---------------------------------------------------------------------------- 공유
import { merge3 } from '../src/db.js';

async function withServer(fn) {
  const dir = mkdtempSync(path.join(tmpdir(), 'inkpick-'));
  const s = await start(path.join(dir, 'db.sqlite'));
  try {
    await fn(s);
  } finally {
    await s.stop();
    rmSync(dir, { recursive: true, force: true });
  }
}
const noteRec = (id, data = {}) => ({ kind: 'note', id, data: { title: id, ...data } });
const lineRec = (noteId, row, t, base) => ({ kind: 'line', id: `${noteId}:${row}`, noteId, data: { t, m: true }, ...(base === undefined ? {} : { base }) });
const pushAs = (s, token, records) => call(s.base, 'POST', '/api/sync', { token, body: { device: 'd', records } });
const pullAs = async (s, token, since = 0) => (await call(s.base, 'GET', `/api/sync?since=${since}&limit=2000`, { token })).json;

test('글 줄 합치기: 서로 다른 곳을 고치면 둘 다 남고, 같은 곳이면 나중 것이 이긴다', () => {
  assert.equal(merge3('자바 시험', '자바 시험 3장', '12/10 자바 시험'), '12/10 자바 시험 3장');
  assert.equal(merge3('abc', 'aXbc', 'abYc'), 'aXbYc');
  assert.equal(merge3('', '안녕', '하세요'), '안녕하세요'); // 빈 줄에 둘 다 썼으면 먼저 온 것 뒤에 붙인다
  assert.equal(merge3('abc', 'abc', 'abd'), 'abd'); // 한쪽만 고쳤다
  assert.equal(merge3('abc', 'axc', 'abc'), 'axc');
  assert.equal(merge3('abc', 'aXc', 'aYc'), 'aYc'); // 같은 글자를 다르게 고쳤다
  assert.equal(merge3('abc', 'abd', 'abd'), 'abd');
});

test('공유(링크): 링크로 들어온 사람이 예전 내용까지 받고, 같이 고친 것이 주인의 노트에 들어간다', async () => {
  await withServer(async (s) => {
    const ann = await login(s.base, 'ann');
    const bob = await login(s.base, 'bob');
    await pushAs(s, ann, [noteRec('n1', { fav: true, subject: 'f1' }), stroke('s1', 'n1', 10), noteRec('n2')]);

    // 공유하기 전에는 bob에게 아무것도 가지 않는다
    const before = await pullAs(s, bob);
    assert.equal(before.records.length, 0);
    assert.equal((await call(s.base, 'GET', '/api/notes/n1/share', { token: bob })).status, 404);

    // 링크를 켠다. 주인만 켤 수 있다
    const link = (await call(s.base, 'POST', '/api/notes/n1/share', { token: ann, body: { on: true, role: 'edit' } })).json.link;
    assert.ok(link.token.length >= 16);
    assert.equal((await call(s.base, 'POST', '/api/join', { token: bob, body: { token: 'x'.repeat(32) } })).status, 404);
    const joined = await call(s.base, 'POST', '/api/join', { token: bob, body: { token: link.token } });
    assert.deepEqual(joined.json, { noteId: 'n1', role: 'edit' });

    // bob은 이미 번호를 지나친 상태(since가 큼)여도 예전 내용을 받는다. 공유하지 않은 n2는 오지 않는다
    const got = await pullAs(s, bob, before.latest);
    assert.deepEqual(got.records.map((r) => `${r.kind}:${r.id}`).sort(), ['note:n1', 'stroke:s1']);
    assert.deepEqual(got.shares.withMe, [{ noteId: 'n1', role: 'edit', owner: { name: 'ann', email: 'ann@example.com' } }]);
    assert.deepEqual((await pullAs(s, ann)).shares.byMe, [{ noteId: 'n1', members: 1, link: true }]);

    // bob이 획을 긋고 제목을 고친다. 폴더·즐겨찾기·휴지통은 주인의 것 그대로다
    const pushed = await pushAs(s, bob, [stroke('s2', 'n1', 50), noteRec('n1', { title: '같이 쓰는 노트', fav: false, trashedAt: 123 })]);
    assert.equal(pushed.status, 200);
    const annSees = await pullAs(s, ann);
    assert.ok(annSees.records.some((r) => r.id === 's2' && !r.deleted));
    const n1 = annSees.records.find((r) => r.kind === 'note' && r.id === 'n1').data;
    assert.equal(n1.title, '같이 쓰는 노트');
    assert.equal(n1.fav, true);
    assert.equal(n1.subject, 'f1');
    assert.equal('trashedAt' in n1, false);

    // bob은 노트를 지울 수 없다. 자기 노트는 그대로 자기 자리에 저장된다
    const del = await pushAs(s, bob, [{ kind: 'note', id: 'n1', deleted: true }, noteRec('mine')]);
    assert.deepEqual(del.json.refused, [{ kind: 'note', id: 'n1' }]);
    // 노트 삭제와 함께 온 획 삭제도 받지 않는다. 그냥 지우개로 지운 것(획만 삭제)은 받는다
    await pushAs(s, bob, [{ kind: 'note', id: 'n1', deleted: true }, { kind: 'stroke', id: 's1', noteId: 'n1', deleted: true }]);
    assert.ok((await pullAs(s, ann)).records.some((r) => r.id === 's1' && !r.deleted));
    await pushAs(s, bob, [{ kind: 'stroke', id: 's2', noteId: 'n1', deleted: true }]);
    assert.ok((await pullAs(s, ann)).records.some((r) => r.id === 's2' && r.deleted));
    assert.ok((await pullAs(s, ann)).records.some((r) => r.kind === 'note' && r.id === 'n1' && !r.deleted));
    assert.equal((await pullAs(s, ann)).records.some((r) => r.id === 'mine'), false);

    // 주인이 내보내면 더 받지 못하고, 보낸 것은 자기 자리에 떨어진다(주인의 노트는 건드리지 못한다)
    await call(s.base, 'DELETE', '/api/notes/n1/members', { token: ann, body: { email: 'bob@example.com' } });
    assert.deepEqual((await pullAs(s, bob)).shares.withMe, []);
    assert.equal((await pullAs(s, bob)).records.some((r) => r.id === 's1'), false);
    await pushAs(s, bob, [stroke('s3', 'n1', 90)]);
    assert.equal((await pullAs(s, ann)).records.some((r) => r.id === 's3'), false);

    // 링크를 끄면 그 링크로 다시 들어올 수 없다
    await call(s.base, 'POST', '/api/notes/n1/share', { token: ann, body: { on: false } });
    assert.equal((await call(s.base, 'POST', '/api/join', { token: bob, body: { token: link.token } })).status, 404);
    // 새 링크를 만들면 예전 링크는 죽는다
    const renewed = (await call(s.base, 'POST', '/api/notes/n1/share', { token: ann, body: { on: true, renew: true } })).json.link;
    assert.notEqual(renewed.token, link.token);
    assert.equal((await call(s.base, 'POST', '/api/join', { token: bob, body: { token: link.token } })).status, 404);
  });
});

test('공유(이메일 초대): 받은 사람이 수락해야 노트가 보이고, 거절할 수 있고, 보기 권한은 고치지 못한다', async () => {
  await withServer(async (s) => {
    const ann = await login(s.base, 'ann');
    await pushAs(s, ann, [noteRec('n1'), stroke('s1', 'n1', 10)]);
    // 주인이 아니면 초대할 수 없고, 이상한 이메일과 자기 자신은 안 된다
    assert.equal((await call(s.base, 'POST', '/api/notes/n1/members', { token: ann, body: { email: 'nope' } })).status, 400);
    assert.equal((await call(s.base, 'POST', '/api/notes/n1/members', { token: ann, body: { email: 'ann@example.com' } })).status, 400);
    const invited = await call(s.base, 'POST', '/api/notes/n1/members', { token: ann, body: { email: ' Cara@Example.com ', role: 'view' } });
    assert.deepEqual(invited.json.members, [{ email: 'cara@example.com', name: '', role: 'view', via: 'invite', joined: false, pending: true }]);

    // cara가 나중에 가입하면 초대가 와 있다. 수락하기 전에는 제목만 보이고 노트 내용은 오지 않는다
    const cara = await login(s.base, 'cara');
    const before = await pullAs(s, cara);
    assert.equal(before.records.length, 0);
    assert.deepEqual(before.shares.withMe, []);
    assert.deepEqual(before.shares.invites, [{ noteId: 'n1', role: 'view', title: 'n1', owner: { name: 'ann', email: 'ann@example.com' } }]);
    // 수락 전에는 공유 설정을 볼 수 없다
    assert.equal((await call(s.base, 'GET', '/api/notes/n1/share', { token: cara })).status, 404);
    // 남의 초대는 수락할 수 없다
    const eve = await login(s.base, 'eve');
    assert.equal((await call(s.base, 'POST', '/api/invites/n1/accept', { token: eve })).status, 404);
    // 수락하면 노트가 보인다
    assert.deepEqual((await call(s.base, 'POST', '/api/invites/n1/accept', { token: cara })).json, { noteId: 'n1', role: 'view' });
    assert.equal((await call(s.base, 'POST', '/api/invites/n1/accept', { token: cara })).status, 404); // 두 번은 안 된다
    const got = await pullAs(s, cara, before.latest);
    assert.deepEqual(got.shares.invites, []);
    assert.deepEqual(got.records.map((r) => r.id).sort(), ['n1', 's1']);
    assert.equal(got.shares.withMe[0].role, 'view');
    assert.equal((await call(s.base, 'POST', '/api/notes/n1/members', { token: cara, body: { email: 'x@example.com' } })).status, 403);

    // 보기 권한: 보낸 것이 받아들여지지 않는다
    const tried = await pushAs(s, cara, [stroke('s9', 'n1', 70)]);
    assert.deepEqual(tried.json.refused, [{ kind: 'stroke', id: 's9' }]);
    assert.equal((await pullAs(s, ann)).records.some((r) => r.id === 's9'), false);

    // 권한을 편집으로 올리면 된다
    await call(s.base, 'POST', '/api/notes/n1/members', { token: ann, body: { email: 'cara@example.com', role: 'edit' } });
    await pushAs(s, cara, [stroke('s9', 'n1', 70)]);
    assert.ok((await pullAs(s, ann)).records.some((r) => r.id === 's9'));

    // 스스로 나갈 수 있다. 남을 내보낼 수는 없다
    assert.equal((await call(s.base, 'DELETE', '/api/notes/n1/members', { token: cara, body: { email: 'someone@example.com' } })).status, 403);
    assert.equal((await call(s.base, 'DELETE', '/api/notes/n1/members', { token: cara, body: { email: 'cara@example.com' } })).status, 200);
    assert.deepEqual((await pullAs(s, cara)).shares.withMe, []);

    // 거절: 명단에서 빠지고 노트는 끝내 오지 않는다
    await call(s.base, 'POST', '/api/notes/n1/members', { token: ann, body: { email: 'eve@example.com' } });
    assert.equal((await pullAs(s, eve)).shares.invites.length, 1);
    assert.equal((await call(s.base, 'POST', '/api/invites/n1/decline', { token: eve })).status, 200);
    assert.deepEqual((await pullAs(s, eve)).shares.invites, []);
    assert.equal((await pullAs(s, eve)).records.length, 0);
    assert.equal((await call(s.base, 'GET', '/api/notes/n1/share', { token: ann })).json.members.some((m) => m.email === 'eve@example.com'), false);
    // 주인이 초대를 취소하면(내보내기) 받은 쪽의 초대도 사라진다
    await call(s.base, 'POST', '/api/notes/n1/members', { token: ann, body: { email: 'eve@example.com' } });
    await call(s.base, 'DELETE', '/api/notes/n1/members', { token: ann, body: { email: 'eve@example.com' } });
    assert.deepEqual((await pullAs(s, eve)).shares.invites, []);
  });
});

test('공유: 같은 글 줄을 둘이 동시에 고치면 합쳐지고, 고친 것이 서로에게 바로 알려진다', async () => {
  await withServer(async (s) => {
    const ann = await login(s.base, 'ann');
    const bob = await login(s.base, 'bob');
    await pushAs(s, ann, [noteRec('n1'), lineRec('n1', 3, '자바 시험')]);
    await call(s.base, 'POST', '/api/notes/n1/members', { token: ann, body: { email: 'bob@example.com' } });
    await call(s.base, 'POST', '/api/invites/n1/accept', { token: bob });

    const a = await openSocket(s.base, ann);
    const b = await openSocket(s.base, bob);
    await a.next(); // hello
    await b.next();

    // 둘 다 "자바 시험"을 보고 고쳤다: ann은 뒤에, bob은 앞에
    await pushAs(s, ann, [lineRec('n1', 3, '자바 시험 3장', '자바 시험')]);
    assert.equal((await b.next()).type, 'changed'); // bob에게 알림
    await pushAs(s, bob, [lineRec('n1', 3, '12/10 자바 시험', '자바 시험')]);
    assert.equal((await a.next()).type, 'changed'); // ann에게 알림
    const line = (await pullAs(s, ann)).records.find((r) => r.kind === 'line');
    assert.equal(line.data.t, '12/10 자바 시험 3장');
    assert.equal((await pullAs(s, bob)).records.find((r) => r.kind === 'line').data.t, '12/10 자바 시험 3장');

    // base를 보내지 않는 예전 앱은 지금처럼 나중 것이 이긴다
    await pushAs(s, ann, [lineRec('n1', 3, '덮어씀')]);
    assert.equal((await pullAs(s, bob)).records.find((r) => r.kind === 'line').data.t, '덮어씀');
    a.ws.close();
    b.ws.close();
  });
});

test('접속 표시: 같은 노트를 보는 사람끼리만 커서가 전해지고, 볼 수 없는 노트의 방에는 못 들어간다', async () => {
  await withServer(async (s) => {
    const ann = await login(s.base, 'ann');
    const bob = await login(s.base, 'bob');
    const eve = await login(s.base, 'eve');
    await pushAs(s, ann, [noteRec('n1')]);
    await call(s.base, 'POST', '/api/notes/n1/members', { token: ann, body: { email: 'bob@example.com' } });
    await call(s.base, 'POST', '/api/invites/n1/accept', { token: bob });
    const a = await openSocket(s.base, ann);
    const b = await openSocket(s.base, bob);
    const e = await openSocket(s.base, eve);
    await Promise.all([a.next(), b.next(), e.next()]); // hello
    // 초대하면서 bob에게 간 알림은 흘려보낸다
    const say = (sock, m) => sock.ws.send(JSON.stringify({ type: 'presence', ...m }));

    say(a, { note: 'n1', x: 10, y: 20 });
    say(e, { note: 'n1', x: 1, y: 1 }); // 볼 수 없는 사람
    await new Promise((r) => setTimeout(r, 50));
    say(b, { note: 'n1', x: 30.26, y: 40, typing: true });
    // bob은 들어오자마자 먼저 와 있던 ann을 본다
    const seen = await b.next();
    assert.equal(seen.type, 'presence');
    assert.equal(seen.user.name, 'ann');
    assert.equal(seen.x, 10);
    // ann은 bob의 커서를 본다
    const cursor = await a.next();
    assert.deepEqual([cursor.user.email, cursor.x, cursor.y, cursor.typing], ['bo***@example.com', 30.3, 40, true]);
    // bob이 노트를 닫으면 ann에게 "나갔다"가 간다
    say(b, { note: null });
    const gone = await a.next();
    assert.equal(gone.gone, true);
    assert.equal(gone.id, cursor.id);
    // eve에게는 아무것도 가지 않았다
    let leaked = false;
    e.ws.on('message', () => (leaked = true));
    say(a, { note: 'n1', x: 11, y: 21 });
    await new Promise((r) => setTimeout(r, 80));
    assert.equal(leaked, false);
    for (const x of [a, b, e]) x.ws.close();
  });
});

test('계정을 지우면 공유한 것과 공유받은 것이 모두 끊긴다', async () => {
  await withServer(async (s) => {
    const ann = await login(s.base, 'ann');
    const bob = await login(s.base, 'bob');
    await pushAs(s, ann, [noteRec('n1')]);
    await pushAs(s, bob, [noteRec('b1')]);
    await call(s.base, 'POST', '/api/notes/n1/members', { token: ann, body: { email: 'bob@example.com' } });
    await call(s.base, 'POST', '/api/notes/b1/members', { token: bob, body: { email: 'ann@example.com' } });
    await call(s.base, 'POST', '/api/invites/n1/accept', { token: bob });
    await call(s.base, 'POST', '/api/invites/b1/accept', { token: ann });
    await call(s.base, 'DELETE', '/api/me', { token: ann, body: { confirm: 'ann@example.com' } });
    const left = await pullAs(s, bob);
    assert.deepEqual(left.shares, { withMe: [], byMe: [], invites: [] });
    assert.deepEqual(left.records.map((r) => r.id), ['b1']);
    // 같은 이메일로 다시 가입해도 예전 공유가 살아나지 않는다
    const again = await login(s.base, 'ann');
    assert.equal((await pullAs(s, again)).records.length, 0);
  });
});

// ---------------------------------------------------------------------------- 보안
test('보안 머리말: 페이지에는 콘텐츠 보안 정책이, 모든 응답에는 기본 머리말이 붙는다', async () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'inkpick-'));
  const s = await start(path.join(dir, 'db.sqlite'), { publicDir: new URL('../public', import.meta.url).pathname });
  try {
    const page = await fetch(s.base + '/');
    assert.match(page.headers.get('content-security-policy'), /script-src 'self' 'nonce-[A-Za-z0-9+\/=]{20,}' https:\/\/accounts\.google\.com\/gsi\/client/);
    // 표식(nonce)은 요청마다 다르다
    assert.notEqual(page.headers.get('content-security-policy'), (await fetch(s.base + '/')).headers.get('content-security-policy'));
    assert.match(page.headers.get('content-security-policy'), /frame-ancestors 'none'/);
    assert.equal(page.headers.get('x-frame-options'), 'DENY');
    assert.equal(page.headers.get('x-content-type-options'), 'nosniff');
    const api = await fetch(s.base + '/api/health');
    assert.equal(api.headers.get('x-content-type-options'), 'nosniff');
    assert.equal(api.headers.get('referrer-policy'), 'strict-origin-when-cross-origin');
    // 폴더 밖의 파일과 깨진 주소는 없는 주소다
    assert.equal((await fetch(s.base + '/..%2f..%2fpackage.json')).status, 404);
    assert.equal((await fetch(s.base + '/%E0%A4%A')).status, 404);
  } finally {
    await s.stop();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('요청 수 제한: 로그인 시도를 1분에 30번 넘게 하면 거절한다', async () => {
  await withServer(async (s) => {
    let last;
    for (let i = 0; i < 31; i++) last = await call(s.base, 'POST', '/api/auth/google', { body: { idToken: 'bad-token-that-is-long-enough' } });
    assert.equal(last.status, 429);
    assert.match(last.json.error, /요청이 너무 많습니다/);
    // 다른 주소(Cloudflare가 알려 준 값)에서 온 것은 따로 센다
    const other = await fetch(s.base + '/api/auth/google', {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'cf-connecting-ip': '203.0.113.9' },
      body: JSON.stringify({ idToken: 'bad-token-that-is-long-enough' }),
    });
    assert.equal(other.status, 401);
  });
});

test('객체가 아닌 JSON을 보내도 서버가 넘어지지 않는다', async () => {
  await withServer(async (s) => {
    const ann = await login(s.base, 'ann');
    for (const body of ['null', '3', '[]', '"x"']) {
      const r = await fetch(s.base + '/api/join', { method: 'POST', headers: { authorization: 'Bearer ' + ann, 'content-type': 'application/json' }, body });
      assert.equal(r.status, 400);
    }
  });
});

test('모든 기기에서 로그아웃: 그 전에 만든 토큰은 못 쓰고, 다시 로그인하면 된다', async () => {
  await withServer(async (s) => {
    const old = await login(s.base, 'ann');
    await pushAs(s, old, [noteRec('n1')]);
    assert.equal((await call(s.base, 'POST', '/api/logout-all', { token: old })).status, 200);
    assert.equal((await call(s.base, 'GET', '/api/me', { token: old })).status, 401);
    await new Promise((r) => setTimeout(r, 2100)); // 토큰의 시각은 초 단위다
    const fresh = await login(s.base, 'ann');
    assert.equal((await pullAs(s, fresh)).records.length, 1); // 노트는 그대로
  });
});

test('이메일 초대로는 상대가 가입했는지, 이름이 무엇인지 알 수 없다(수락한 뒤에만 보인다)', async () => {
  await withServer(async (s) => {
    const ann = await login(s.base, 'ann');
    const bob = await login(s.base, 'bob'); // bob은 이미 가입해 있다
    await pushAs(s, ann, [noteRec('n1')]);
    const invited = (await call(s.base, 'POST', '/api/notes/n1/members', { token: ann, body: { email: 'bob@example.com' } })).json;
    assert.deepEqual(invited.members, [{ email: 'bob@example.com', name: '', role: 'edit', via: 'invite', joined: false, pending: true }]);
    // bob이 초대를 수락하면 그때부터 이름이 보인다
    await call(s.base, 'POST', '/api/invites/n1/accept', { token: bob });
    const after = (await call(s.base, 'GET', '/api/notes/n1/share', { token: ann })).json;
    assert.deepEqual(after.members, [{ email: 'bob@example.com', name: 'bob', role: 'edit', via: 'invite', joined: true, pending: false }]);
  });
});

test('구글이 확인하지 않은 이메일은 받지 않는다', async () => {
  const { Auth } = await import('../src/auth.js');
  const { SignJWT, generateKeyPair, exportJWK } = await import('jose');
  // 구글인 척하는 서명 키를 만들어, 서버가 구글의 공개 키 대신 이것을 보게 한다
  const { publicKey, privateKey } = await generateKeyPair('RS256');
  const jwk = { ...(await exportJWK(publicKey)), kid: 'k1', alg: 'RS256', use: 'sig' };
  const auth = new Auth({ secret: 'x'.repeat(40), googleClientIds: ['client-1'] });
  auth.jwks = async () => (await import('jose')).importJWK(jwk, 'RS256');
  const token = (claims, aud = 'client-1') =>
    new SignJWT(claims).setProtectedHeader({ alg: 'RS256', kid: 'k1' }).setIssuer('https://accounts.google.com').setAudience(aud).setSubject('g-1').setIssuedAt().setExpirationTime('5m').sign(privateKey);
  assert.equal((await auth.verifyGoogle(await token({ email: 'a@example.com', email_verified: true }))).email, 'a@example.com');
  assert.equal((await auth.verifyGoogle(await token({ email: 'victim@example.com', email_verified: false }))).email, '');
  assert.equal((await auth.verifyGoogle(await token({ email: 'victim@example.com' }))).email, '');
  // 다른 서비스용으로 발급된 토큰은 받지 않는다
  await assert.rejects(async () => auth.verifyGoogle(await token({ email: 'a@example.com', email_verified: true }, 'someone-else')));
});

test('그림: 붙여 넣은 그림이 저장되고, 그림을 모르는 예전 앱은 받지도 지우지도 못한다', async () => {
  const s = await start(path.join(mkdtempSync(path.join(tmpdir(), 'ink-')), 'a.db'));
  try {
    const token = await login(s.base, 'dillon');
    const src = 'data:image/png;base64,' + Buffer.from('not-a-real-picture-but-shaped-like-one').toString('base64');
    const image = (id, extra = {}) => ({ kind: 'image', id, noteId: 'n1', data: { x: 40, y: 120, w: 320, h: 180, src, ...extra } });
    const web = { device: 'web', caps: ['image'] };
    await call(s.base, 'POST', '/api/sync', { token, body: { ...web, records: [{ kind: 'note', id: 'n1', data: { title: '그림 노트' } }, image('i1')] } });

    // 그림을 아는 쪽은 받는다
    const full = await call(s.base, 'GET', '/api/sync?since=0&caps=image', { token });
    assert.deepEqual(full.json.records.map((r) => r.kind), ['note', 'image']);
    assert.equal(full.json.records[1].data.src, src);
    // 예전 앱(caps 없음)은 그림을 받지 않는다
    const old = await call(s.base, 'GET', '/api/sync?since=0', { token });
    assert.deepEqual(old.json.records.map((r) => r.kind), ['note']);
    // 예전 앱이 "그림을 지웠다"고 보내도 받지 않는다
    await call(s.base, 'POST', '/api/sync', { token, body: { device: 'old-app', records: [{ kind: 'image', id: 'i1', noteId: 'n1', deleted: true }] } });
    const still = await call(s.base, 'GET', '/api/sync?since=0&caps=image', { token });
    assert.equal(still.json.records.filter((r) => r.kind === 'image' && !r.deleted).length, 1);
    // 옮기기(같은 id로 다시 보냄)와 지우기는 그림을 아는 쪽이 한다
    await call(s.base, 'POST', '/api/sync', { token, body: { ...web, records: [image('i1', { x: 200 })] } });
    assert.equal((await call(s.base, 'GET', '/api/sync?since=0&caps=image', { token })).json.records.find((r) => r.kind === 'image').data.x, 200);
    await call(s.base, 'POST', '/api/sync', { token, body: { ...web, records: [{ kind: 'image', id: 'i1', noteId: 'n1', deleted: true }] } });
    assert.equal((await call(s.base, 'GET', '/api/sync?since=0&caps=image', { token })).json.records.find((r) => r.kind === 'image').deleted, true);

    // 그림이 아닌 것은 받지 않는다: SVG, 주소, 크기 없음
    const bad = [
      image('b1', { src: 'data:image/svg+xml;base64,PHN2Zz48L3N2Zz4=' }),
      image('b2', { src: 'https://example.com/a.png' }),
      image('b3', { w: 0 }),
      { kind: 'image', id: 'b4', data: { x: 0, y: 0, w: 10, h: 10, src } }, // 어느 노트의 것인지 없음
    ];
    for (const r of bad) assert.equal((await call(s.base, 'POST', '/api/sync', { token, body: { ...web, records: [r] } })).status, 400);

    // 공유받은 사람: 편집 권한이면 그림을 넣을 수 있고, 보기 권한이면 못 넣는다
    const guest = await login(s.base, 'taesin');
    const link = (await call(s.base, 'POST', '/api/notes/n1/share', { token, body: { on: true, role: 'view' } })).json.link;
    assert.equal((await call(s.base, 'POST', '/api/join', { token: guest, body: { token: link.token } })).status, 200);
    const refused = await call(s.base, 'POST', '/api/sync', { token: guest, body: { ...web, records: [image('g1')] } });
    assert.equal(refused.json.refused?.length, 1);
  } finally {
    await s.stop();
  }
});

// ------------------------------------------------------------------ 녹음을 글로, 관리자
import { createStt, normalizeSegments } from '../src/stt.js';

async function waitJob(base, token, id) {
  for (let i = 0; i < 100; i++) {
    const r = await call(base, 'GET', `/api/stt/${id}`, { token });
    if (r.json.status !== 'working') return r.json;
    await new Promise((r) => setTimeout(r, 20));
  }
  throw new Error('변환이 끝나지 않았습니다');
}
const sendAudio = (base, token, bytes, query = 'seconds=60', type = 'audio/mp4') =>
  fetch(`${base}/api/stt?${query}`, { method: 'POST', headers: { authorization: `Bearer ${token}`, 'content-type': type }, body: bytes }).then(async (r) => ({ status: r.status, json: await r.json() }));

test('녹음 변환: 올리면 작업 번호를 받고, 끝나면 글을 받는다. 남의 작업은 못 본다', async () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'inkpick-stt-'));
  const s = await start(path.join(dir, 'a.db'), { stt: createStt({ env: { STT_PROVIDER: 'mock' } }), sttLimits: { monthlyMinutes: 3, maxMb: 1, maxMinutes: 10 } });
  try {
    const a = (await call(s.base, 'POST', '/api/auth/google', { body: { idToken: 'good-token-for-testing:stta' } })).json.token;
    const b = (await call(s.base, 'POST', '/api/auth/google', { body: { idToken: 'good-token-for-testing:sttb' } })).json.token;
    const info = await call(s.base, 'GET', '/api/stt', { token: a });
    assert.equal(info.json.enabled, true);
    assert.equal(info.json.limitSeconds, 180);
    const audio = Buffer.alloc(4000, 7);
    const sent = await sendAudio(s.base, a, audio);
    assert.equal(sent.status, 200);
    assert.match(sent.json.id, /^[a-f0-9]{24}$/);
    const done = await waitJob(s.base, a, sent.json.id);
    assert.equal(done.status, 'done');
    assert.equal(done.segments.length, 3);
    assert.match(done.segments[1].t, /자바 과제/);
    // 남의 작업은 없는 것과 같다
    assert.equal((await call(s.base, 'GET', `/api/stt/${sent.json.id}`, { token: b })).status, 404);
    // 쓴 시간이 쌓인다
    assert.equal((await call(s.base, 'GET', '/api/stt', { token: a })).json.usedSeconds, 60);
    // 한도를 넘으면 받지 않는다(남은 2분, 요청 3분)
    const over = await sendAudio(s.base, a, audio, 'seconds=180');
    assert.equal(over.status, 402);
    // 길이를 속여도 파일 크기로 어림한 값보다 줄지 않는다: 1MB에 가까운 파일은 0초가 될 수 없다
    const big = await sendAudio(s.base, b, Buffer.alloc(900_000, 1), 'seconds=0');
    assert.equal(big.status, 200);
    assert.ok(big.json.seconds >= 28);
    await waitJob(s.base, b, big.json.id);
    // 녹음이 아닌 것, 너무 큰 것, 로그인 없는 요청
    assert.equal((await sendAudio(s.base, a, audio, 'seconds=10', 'text/html')).status, 415);
    assert.equal((await sendAudio(s.base, a, Buffer.alloc(1_200_000, 1), 'seconds=10')).status, 413);
    assert.equal((await sendAudio(s.base, 'nope', audio)).status, 401);
  } finally {
    await s.stop();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('녹음 변환: 서비스가 실패하면 쓴 시간을 돌려주고, 꺼져 있으면 503', async () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'inkpick-stt2-'));
  const failing = { name: 'x', pollEveryMs: 10, submit: async () => { throw new Error('바깥 서비스 오류'); }, poll: async () => null };
  const s = await start(path.join(dir, 'a.db'), { stt: failing });
  const off = await start(path.join(dir, 'b.db'));
  try {
    const a = (await call(s.base, 'POST', '/api/auth/google', { body: { idToken: 'good-token-for-testing:sttc' } })).json.token;
    const sent = await sendAudio(s.base, a, Buffer.alloc(4000, 7));
    const done = await waitJob(s.base, a, sent.json.id);
    assert.equal(done.status, 'error');
    assert.equal((await call(s.base, 'GET', '/api/stt', { token: a })).json.usedSeconds, 0);
    const c = (await call(off.base, 'POST', '/api/auth/google', { body: { idToken: 'good-token-for-testing:sttd' } })).json.token;
    assert.equal((await call(off.base, 'GET', '/api/stt', { token: c })).json.enabled, false);
    assert.equal((await sendAudio(off.base, c, Buffer.alloc(4000, 7))).status, 503);
  } finally {
    await s.stop();
    await off.stop();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('녹음 기록 레코드: 안다고 밝힌 앱·웹에만 주고받는다', async () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'inkpick-rec-'));
  const s = await start(path.join(dir, 'a.db'));
  try {
    const a = (await call(s.base, 'POST', '/api/auth/google', { body: { idToken: 'good-token-for-testing:reca' } })).json.token;
    const rec = { kind: 'rec', id: 'r1', noteId: 'n1', data: { at: 1000, dur: 9000, title: '녹음 1', segs: [{ s: 0, e: 2400, t: '안녕하세요' }] } };
    await call(s.base, 'POST', '/api/sync', { token: a, body: { device: 'new', caps: ['image', 'rec'], records: [{ kind: 'note', id: 'n1', data: { title: 't' } }, rec] } });
    const withCap = await call(s.base, 'GET', '/api/sync?since=0&caps=image,rec', { token: a });
    assert.equal(withCap.json.records.filter((r) => r.kind === 'rec').length, 1);
    const without = await call(s.base, 'GET', '/api/sync?since=0&caps=image', { token: a });
    assert.equal(without.json.records.filter((r) => r.kind === 'rec').length, 0);
    // 모르는 앱이 "지웠다"고 보내도 지워지지 않는다
    await call(s.base, 'POST', '/api/sync', { token: a, body: { device: 'old', caps: ['image'], records: [{ kind: 'rec', id: 'r1', noteId: 'n1', deleted: true }] } });
    const again = await call(s.base, 'GET', '/api/sync?since=0&caps=rec', { token: a });
    assert.equal(again.json.records.filter((r) => r.kind === 'rec' && !r.deleted).length, 1);
    // 모양이 틀린 것은 받지 않는다
    const bad = await call(s.base, 'POST', '/api/sync', { token: a, body: { device: 'new', caps: ['rec'], records: [{ kind: 'rec', id: 'r2', noteId: 'n1', data: { at: 1, dur: 2, segs: [{ s: 'x', e: 1, t: 'a' }] } }] } });
    assert.equal(bad.status, 400);
  } finally {
    await s.stop();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('관리자: 정해 둔 계정만 현황을 보고, 계정을 막고, 변환 한도를 바꾼다', async () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'inkpick-adm-'));
  const s = await start(path.join(dir, 'a.db'), { adminEmails: ['Boss@Example.com'], stt: createStt({ env: { STT_PROVIDER: 'mock' } }) });
  try {
    const boss = (await call(s.base, 'POST', '/api/auth/google', { body: { idToken: 'good-token-for-testing:boss' } })).json;
    const kim = (await call(s.base, 'POST', '/api/auth/google', { body: { idToken: 'good-token-for-testing:kim' } })).json;
    await call(s.base, 'POST', '/api/sync', { token: kim.token, body: { device: 'd', records: [{ kind: 'note', id: 'n1', data: { title: '비밀 노트' } }] } });
    assert.equal((await call(s.base, 'GET', '/api/me', { token: boss.token })).json.admin, true);
    assert.equal((await call(s.base, 'GET', '/api/me', { token: kim.token })).json.admin, undefined);
    // 관리자가 아니면 없는 주소
    assert.equal((await call(s.base, 'GET', '/api/admin/overview', { token: kim.token })).status, 404);
    assert.equal((await call(s.base, 'GET', '/api/admin/overview')).status, 401);
    const view = await call(s.base, 'GET', '/api/admin/overview', { token: boss.token });
    assert.equal(view.status, 200);
    assert.equal(view.json.totals.users, 2);
    const row = view.json.users.find((u) => u.email === 'kim@example.com');
    assert.equal(row.notes, 1);
    assert.equal(JSON.stringify(view.json).includes('비밀 노트'), false); // 노트 내용은 관리자에게도 주지 않는다
    // 한도 바꾸기
    await call(s.base, 'POST', `/api/admin/users/${kim.user.id}`, { token: boss.token, body: { sttLimitMin: 1 } });
    assert.equal((await call(s.base, 'GET', '/api/stt', { token: kim.token })).json.limitSeconds, 60);
    // 막기: 그 계정의 요청은 403
    await call(s.base, 'POST', `/api/admin/users/${kim.user.id}`, { token: boss.token, body: { blocked: true } });
    assert.equal((await call(s.base, 'GET', '/api/me', { token: kim.token })).status, 403);
    await call(s.base, 'POST', `/api/admin/users/${kim.user.id}`, { token: boss.token, body: { blocked: false } });
    assert.equal((await call(s.base, 'GET', '/api/me', { token: kim.token })).status, 200);
    // 자기 자신은 못 막는다. 관리자가 아닌 사람은 바꾸지 못한다
    assert.equal((await call(s.base, 'POST', `/api/admin/users/${boss.user.id}`, { token: boss.token, body: { blocked: true } })).status, 400);
    assert.equal((await call(s.base, 'POST', `/api/admin/users/${boss.user.id}`, { token: kim.token, body: { blocked: true } })).status, 404);
  } finally {
    await s.stop();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('변환 결과 다듬기', () => {
  const out = normalizeSegments([{ s: 500, e: 100, t: '  둘  ' }, { s: 0, e: 400, t: '하나', sp: 1 }, { s: 1, e: 2, t: '   ' }, null]);
  assert.deepEqual(out, [{ s: 0, e: 400, t: '하나', sp: 1 }, { s: 500, e: 500, t: '둘' }]);
});

test('AI 대신 부르기: 로그인해야 하고, 정해진 일만 하고, 하루 횟수를 센다. 실패는 세지 않는다', async () => {
  const { createLlm, PROMPTS, textOf } = await import('../src/llm.js');
  const seen = [];
  let mode = 'ok';
  const llm = createLlm({
    env: { GEMINI_API_KEY: 'k'.repeat(30) },
    fetchImpl: async (url, init) => {
      seen.push({ url, key: init.headers['x-goog-api-key'], body: JSON.parse(init.body) });
      if (mode === 'down') return new Response('{"error":{"message":"SECRET detail from provider"}}', { status: 400 });
      return new Response(JSON.stringify({ candidates: [{ content: { parts: [{ text: '{"lines":[]}' }] } }] }), { status: 200 });
    },
  });
  const s = await start(':memory:', { llm, llmDaily: 2 });
  try {
    assert.equal((await call(s.base, 'POST', '/api/llm', { body: { task: 'lines', text: 'x' } })).status, 401);
    const a = await login(s.base, 'llma');
    assert.deepEqual((await call(s.base, 'GET', '/api/llm', { token: a })).json, { enabled: true, usedToday: 0, dailyLimit: 2 });
    assert.equal((await call(s.base, 'POST', '/api/llm', { token: a, body: { task: 'anything', text: 'x' } })).status, 400);
    assert.equal((await call(s.base, 'POST', '/api/llm', { token: a, body: { task: 'lines', text: '' } })).status, 400);
    const ok = await call(s.base, 'POST', '/api/llm', { token: a, body: { task: 'lines', text: '내일 자바 과제' } });
    assert.equal(ok.status, 200);
    assert.equal(ok.json.text, '{"lines":[]}');
    // 지시문은 서버 것, 키는 주소가 아니라 머리말에
    assert.equal(seen[0].body.systemInstruction.parts[0].text, PROMPTS.lines);
    assert.equal(seen[0].key.length, 30);
    assert.ok(!seen[0].url.includes('kkkk'));
    // 실패: 바깥 서비스의 글은 내보내지 않고, 횟수도 세지 않는다
    mode = 'down';
    const bad = await call(s.base, 'POST', '/api/llm', { token: a, body: { task: 'doc', text: '글' } });
    assert.equal(bad.status, 502);
    assert.ok(!JSON.stringify(bad.json).includes('SECRET'));
    assert.equal((await call(s.base, 'GET', '/api/llm', { token: a })).json.usedToday, 1);
    mode = 'ok';
    assert.equal((await call(s.base, 'POST', '/api/llm', { token: a, body: { task: 'speech', text: '녹음 글' } })).status, 200);
    assert.equal((await call(s.base, 'POST', '/api/llm', { token: a, body: { task: 'doc', text: '글' } })).status, 429); // 하루 2번
    assert.equal(textOf({ candidates: [] }), null);
  } finally {
    await s.stop();
  }
  // 키가 없는 서버
  assert.equal(createLlm({ env: {} }), null);
  const off = await start(':memory:');
  try {
    const b = await login(off.base, 'llmb');
    assert.equal((await call(off.base, 'GET', '/api/llm', { token: b })).json.enabled, false);
    assert.equal((await call(off.base, 'POST', '/api/llm', { token: b, body: { task: 'lines', text: 'x' } })).status, 503);
  } finally {
    await off.stop();
  }
});

test('AI 지시문이 앱의 것과 같다', async () => {
  const { readFileSync, existsSync } = await import('node:fs');
  const dart = new URL('../../lib/services/llm_service.dart', import.meta.url);
  if (!existsSync(dart)) return; // 서버만 따로 받은 경우
  const { PROMPTS } = await import('../src/llm.js');
  const src = readFileSync(dart, 'utf8');
  for (const [name, key] of [['lineSystem', 'lines'], ['docSystem', 'doc'], ['speechSystem', 'speech']]) {
    const m = new RegExp(`static const String ${name} = \'\'\'\\n([\\s\\S]*?)\'\'\';`).exec(src);
    assert.ok(m, name);
    assert.equal(PROMPTS[key], m[1].replaceAll('\\\\', '\\'), `${name}: server/src/prompts.json을 다시 만들어야 합니다`);
  }
});

test('앱 새 버전 알림: 깃허브의 최신 릴리스를 읽어 두고, 이 저장소의 파일 주소만 알려 준다', async () => {
  let calls = 0;
  let asset = 'https://github.com/team/app/releases/download/v1.12.0/app-v1.12.0-nokey.apk';
  const fetchImpl = async () => {
    calls++;
    return new Response(JSON.stringify({ tag_name: 'v1.12.0', body: '바뀐 것', assets: [{ name: 'app.apk', size: 123, browser_download_url: asset }] }), { status: 200 });
  };
  const s = await start(':memory:', { appRelease: { repo: 'team/app' }, fetchImpl });
  try {
    const r = await call(s.base, 'GET', '/api/app/latest');
    assert.deepEqual(r.json, { version: '1.12.0', url: asset, size: 123, notes: '바뀐 것' });
    await call(s.base, 'GET', '/api/app/latest');
    assert.equal(calls, 1); // 10분 동안은 다시 묻지 않는다
  } finally {
    await s.stop();
  }
  asset = 'https://evil.example/app.apk';
  const t = await start(':memory:', { appRelease: { repo: 'team/app' }, fetchImpl });
  try {
    assert.equal((await call(t.base, 'GET', '/api/app/latest')).json.url, ''); // 다른 곳의 주소는 알려 주지 않는다
  } finally {
    await t.stop();
  }
});

test('비공개 저장소: 설치 파일을 서버가 받아 건넨다. 토큰은 깃허브에만 가고 앱에는 서버 주소를 알려 준다', async () => {
  const seen = [];
  const bytes = Buffer.alloc(5000, 7);
  const fetchImpl = async (url, init) => {
    seen.push({ url, auth: init.headers.authorization, accept: init.headers.accept });
    if (url.endsWith('/releases/latest')) {
      return new Response(JSON.stringify({ tag_name: 'v1.12.1', body: '', assets: [{ id: 77, name: 'a.apk', size: bytes.length, browser_download_url: 'https://github.com/team/app/releases/download/v1.12.1/a.apk' }] }), { status: 200 });
    }
    return new Response(bytes, { status: 200 });
  };
  const s = await start(':memory:', { appRelease: { repo: 'team/app', token: 'ghp_secret_token' }, fetchImpl });
  try {
    const latest = (await call(s.base, 'GET', '/api/app/latest')).json;
    assert.equal(latest.url, '/api/app/apk/1.12.1');
    assert.ok(!JSON.stringify(latest).includes('ghp_'));
    const r = await fetch(s.base + latest.url);
    assert.equal(r.status, 200);
    assert.equal(r.headers.get('content-type'), 'application/vnd.android.package-archive');
    assert.equal((await r.arrayBuffer()).byteLength, bytes.length);
    assert.equal(seen.at(-1).url, 'https://api.github.com/repos/team/app/releases/assets/77');
    assert.equal(seen.at(-1).auth, 'Bearer ghp_secret_token');
    assert.equal((await fetch(s.base + '/api/app/apk/9.9.9')).status, 404); // 최신이 아닌 버전은 없다
  } finally {
    await s.stop();
  }
  // 토큰이 없는 서버(공개 저장소)에는 이 주소가 없다
  const open = await start(':memory:', { appRelease: { repo: 'team/app' }, fetchImpl });
  try {
    assert.equal((await fetch(open.base + '/api/app/apk/1.12.1')).status, 404);
  } finally {
    await open.stop();
  }
});

test('릴리스에 파일이 여럿이면 배포용만 알려 준다(시험용은 건너뛴다)', async () => {
  const base = 'https://github.com/team/app/releases/download/v2.0.0/';
  const fetchImpl = async () =>
    new Response(JSON.stringify({ tag_name: 'v2.0.0', assets: [
      { id: 1, name: 'app-v2.0.0-release-test.apk', size: 1, browser_download_url: base + 'app-v2.0.0-release-test.apk' },
      { id: 2, name: 'app-v2.0.0-nokey.apk', size: 2, browser_download_url: base + 'app-v2.0.0-nokey.apk' },
    ] }), { status: 200 });
  const s = await start(':memory:', { appRelease: { repo: 'team/app' }, fetchImpl });
  try {
    assert.equal((await call(s.base, 'GET', '/api/app/latest')).json.url, base + 'app-v2.0.0-nokey.apk');
  } finally {
    await s.stop();
  }
});

test('DB 백업: 하루에 한 벌, 오래된 것은 지운다. 뜬 파일은 그대로 열린다', async () => {
  const { backupNow, toPrune } = await import('../src/backup.js');
  const { mkdtempSync, readdirSync } = await import('node:fs');
  const os = await import('node:os');
  const path = await import('node:path');
  const dir = mkdtempSync(path.join(os.tmpdir(), 'inkpick-bk-'));
  const store = openDb(path.join(dir, 'live.db'));
  const u = store.upsertUser({ sub: 'g:bk', email: 'bk@x.y', name: 'B' });
  store.push(u.id, [{ kind: 'note', id: 'n1', data: { title: '백업할 노트' } }]);
  const bdir = path.join(dir, 'backup');
  const made = backupNow(store.db, bdir, { keep: 2, now: new Date('2026-12-24T03:00:00Z') });
  assert.ok(made.endsWith('inkpick-2026-12-24.db'));
  assert.equal(backupNow(store.db, bdir, { keep: 2, now: new Date('2026-12-24T09:00:00Z') }), null); // 같은 날은 다시 뜨지 않는다
  backupNow(store.db, bdir, { keep: 2, now: new Date('2026-12-25T03:00:00Z') });
  backupNow(store.db, bdir, { keep: 2, now: new Date('2026-12-26T03:00:00Z') });
  assert.deepEqual(readdirSync(bdir).sort(), ['inkpick-2026-12-25.db', 'inkpick-2026-12-26.db']);
  const copy = openDb(path.join(bdir, 'inkpick-2026-12-26.db'));
  assert.equal(copy.pull(u.id, 0, 10).records[0].data.title, '백업할 노트');
  assert.deepEqual(toPrune(['a.txt', 'inkpick-2026-01-02.db', 'inkpick-2026-01-01.db'], 1), ['inkpick-2026-01-01.db']);
});

test('보안: 같이 쓰는 사람이 주인의 다른 노트에 있는 레코드를 고치거나 지울 수 없다', async () => {
  const s = await start(':memory:');
  try {
    const owner = await login(s.base, 'own9');
    const guest = await login(s.base, 'gst9');
    const push = (token, records) => call(s.base, 'POST', '/api/sync', { token, body: { device: 'd', caps: ['image', 'rec'], records } });
    await push(owner, [
      { kind: 'note', id: 'shared1', data: { title: '같이 쓰는 노트' } },
      { kind: 'note', id: 'private1', data: { title: '혼자 쓰는 노트' } },
      { kind: 'stroke', id: 'secretstroke', noteId: 'private1', data: { p: [1, 2, 3] } },
      { kind: 'line', id: 'secretline', noteId: 'private1', data: { t: '비밀 글' } },
      { kind: 'stroke', id: 'sharedstroke', noteId: 'shared1', data: { p: [4, 5, 6] } },
    ]);
    const link = (await call(s.base, 'POST', '/api/notes/shared1/share', { token: owner, body: { on: true, role: 'edit' } })).json.link.token;
    assert.equal((await call(s.base, 'POST', '/api/join', { token: guest, body: { token: link } })).status, 200);

    // 공유받은 노트의 것이라고 하면서, 주인의 다른 노트에 있는 레코드 번호를 댄다
    const attack = await push(guest, [
      { kind: 'stroke', id: 'secretstroke', noteId: 'shared1', deleted: true },
      { kind: 'line', id: 'secretline', noteId: 'shared1', data: { t: '바꿔치기' } },
      { kind: 'stroke', id: 'sharedstroke', noteId: 'shared1', data: { p: [7, 8, 9] } }, // 이것은 정상
      { kind: 'stroke', id: 'newstroke', noteId: 'shared1', data: { p: [0] } }, // 이것도 정상
    ]);
    assert.equal(attack.status, 200);
    assert.deepEqual(attack.json.refused.map((r) => r.id).sort(), ['secretline', 'secretstroke']);
    const mine = (await call(s.base, 'GET', '/api/sync?since=0', { token: owner })).json.records;
    const by = (id) => mine.find((r) => r.id === id);
    assert.equal(by('secretstroke').deleted, false);
    assert.equal(by('secretstroke').noteId, 'private1');
    assert.equal(by('secretline').data.t, '비밀 글');
    assert.deepEqual(by('sharedstroke').data.p, [7, 8, 9]);
    assert.ok(by('newstroke'));

    // 주인이 노트를 지운 뒤에는 같이 쓰던 사람이 더 쓰지 못한다
    await push(owner, [{ kind: 'note', id: 'shared1', deleted: true }]);
    const late = await push(guest, [{ kind: 'stroke', id: 'late1', noteId: 'shared1', data: { p: [1] } }]);
    assert.ok(late.json.refused.some((r) => r.id === 'late1') || !(await call(s.base, 'GET', '/api/sync?since=0', { token: owner })).json.records.some((r) => r.id === 'late1'));
  } finally {
    await s.stop();
  }
});

test('보안: 주인이 아닌 사람에게는 다른 사람의 이메일을 가리고, 수락 전 초대와 링크 글자를 보여 주지 않는다', async () => {
  const { maskEmail } = await import('../src/app.js');
  assert.equal(maskEmail('dillon@example.com'), 'di***@example.com');
  assert.equal(maskEmail(''), '');
  const s = await start(':memory:');
  try {
    const owner = await login(s.base, 'ownm');
    const guest = await login(s.base, 'gstm');
    await call(s.base, 'POST', '/api/sync', { token: owner, body: { device: 'd', records: [{ kind: 'note', id: 'nm1', data: { title: 't' } }] } });
    const link = (await call(s.base, 'POST', '/api/notes/nm1/share', { token: owner, body: { on: true, role: 'view' } })).json.link.token;
    await call(s.base, 'POST', '/api/notes/nm1/members', { token: owner, body: { email: 'pending.person@example.com', role: 'edit' } });
    await call(s.base, 'POST', '/api/join', { token: guest, body: { token: link } });
    const seen = (await call(s.base, 'GET', '/api/notes/nm1/share', { token: guest })).json;
    const text = JSON.stringify(seen);
    assert.ok(!text.includes(link));
    assert.ok(!text.includes('pending.person'));
    assert.ok(!text.includes('ownm@example.com'));
    assert.ok(text.includes('gstm@example.com')); // 자기 이메일은 그대로(나가기에 쓴다)
    assert.equal(seen.owner.email, 'ow***@example.com');
    // 주인은 전부 본다
    const full = (await call(s.base, 'GET', '/api/notes/nm1/share', { token: owner })).json;
    assert.ok(JSON.stringify(full).includes('pending.person@example.com'));
    assert.equal(full.link.token, link);
  } finally {
    await s.stop();
  }
});
