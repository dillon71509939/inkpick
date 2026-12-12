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
