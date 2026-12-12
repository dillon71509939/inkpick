// HTTP와 WebSocket. 프레임워크 없이 Node의 http와 ws만 쓴다.
//
//   POST /api/auth/google   구글 ID 토큰 → 세션 토큰
//   GET  /api/me            내 정보
//   GET  /api/sync?since=N  N번 뒤에 바뀐 레코드
//   POST /api/sync          레코드 저장 → 같은 계정의 다른 기기에 "바뀌었다"고 알림
//   POST /api/ws-ticket     WebSocket 입장권
//   WS   /ws?ticket=…       서버가 먼저 말할 수 있는 통로. 내용은 싣지 않고 "N번까지 생겼다"만 알린다
//   그 밖의 주소            public 폴더의 웹페이지
import http from 'node:http';
import { readFile, stat } from 'node:fs/promises';
import { createHash } from 'node:crypto';
import path from 'node:path';
import { WebSocketServer } from 'ws';
import { KINDS, QuotaError, UserLimitError } from './db.js';

const MAX_BODY = 8 * 1024 * 1024; // 요청 하나의 최대 크기
const MAX_RECORDS = 2000; // 한 번에 보낼 수 있는 레코드 수
const MAX_RECORD_BYTES = 512 * 1024; // 레코드 하나의 최대 크기
const ID_RE = /^[A-Za-z0-9_.:-]{1,80}$/;

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.ico': 'image/x-icon',
  '.webmanifest': 'application/manifest+json',
};

class HttpError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

/** 보낸 레코드가 받을 수 있는 모양인지 본다. 아니면 이유를 담아 던진다. */
export function validateRecords(records) {
  if (!Array.isArray(records)) throw new HttpError(400, 'records는 배열이어야 합니다.');
  if (records.length > MAX_RECORDS) throw new HttpError(413, `한 번에 ${MAX_RECORDS}개까지 보낼 수 있습니다.`);
  for (const r of records) {
    if (!r || typeof r !== 'object') throw new HttpError(400, '레코드 모양이 잘못됐습니다.');
    if (!KINDS.has(r.kind)) throw new HttpError(400, `모르는 종류입니다: ${String(r.kind).slice(0, 20)}`);
    if (typeof r.id !== 'string' || !ID_RE.test(r.id)) throw new HttpError(400, 'id가 잘못됐습니다.');
    if (r.noteId != null && (typeof r.noteId !== 'string' || !ID_RE.test(r.noteId))) {
      throw new HttpError(400, 'noteId가 잘못됐습니다.');
    }
    if (r.data != null && (typeof r.data !== 'object' || Array.isArray(r.data))) {
      throw new HttpError(400, 'data는 객체여야 합니다.');
    }
    if (JSON.stringify(r.data ?? {}).length > MAX_RECORD_BYTES) throw new HttpError(413, '레코드 하나가 너무 큽니다.');
  }
}

export function createApp({ store, auth, publicDir, devLogin = false, googleClientIds = [], version = 'dev', log = () => {} }) {
  /** 사용자 번호 → 열려 있는 연결들 */
  const sockets = new Map();

  function notify(userId, latest, device) {
    const set = sockets.get(userId);
    if (!set) return;
    const message = JSON.stringify({ type: 'changed', latest, device });
    for (const ws of set) {
      if (ws.readyState === ws.OPEN) ws.send(message);
    }
  }

  async function readJson(req) {
    const chunks = [];
    let size = 0;
    for await (const chunk of req) {
      size += chunk.length;
      if (size > MAX_BODY) throw new HttpError(413, '요청이 너무 큽니다.');
      chunks.push(chunk);
    }
    if (size === 0) return {};
    try {
      return JSON.parse(Buffer.concat(chunks).toString('utf8'));
    } catch {
      throw new HttpError(400, 'JSON이 아닙니다.');
    }
  }

  function send(res, status, body) {
    const text = JSON.stringify(body);
    res.writeHead(status, {
      'content-type': 'application/json; charset=utf-8',
      'cache-control': 'no-store',
      'content-length': Buffer.byteLength(text),
    });
    res.end(text);
  }

  /** 요청에 붙은 세션 토큰으로 사용자를 찾는다. 없으면 401. */
  async function requireUser(req) {
    const header = req.headers.authorization ?? '';
    const token = header.startsWith('Bearer ') ? header.slice(7) : '';
    const userId = await auth.check(token);
    const user = userId == null ? null : store.user(userId);
    if (!user) throw new HttpError(401, '로그인이 필요합니다.');
    return user;
  }

  const publicUser = (u) => ({ id: u.id, email: u.email, name: u.name, picture: u.picture });

  async function api(req, res, url) {
    const route = `${req.method} ${url.pathname}`;

    // version: 지금 돌고 있는 서버가 어느 커밋으로 만든 것인지. 새 버전이 실제로 올라갔는지 볼 때 쓴다
    if (route === 'GET /api/health') return send(res, 200, { ok: true, version });

    // 웹페이지가 구글 로그인 버튼을 그리는 데 필요한 값(비밀이 아니다)
    if (route === 'GET /api/config') return send(res, 200, { googleClientId: googleClientIds[0] ?? '', devLogin });

    if (route === 'POST /api/auth/google') {
      const { idToken } = await readJson(req);
      if (typeof idToken !== 'string' || idToken.length < 20) throw new HttpError(400, 'idToken이 없습니다.');
      let profile;
      try {
        profile = await auth.verifyGoogle(idToken);
      } catch (e) {
        log('구글 토큰 확인 실패:', e.message);
        throw new HttpError(401, '구글 로그인을 확인하지 못했습니다.');
      }
      const user = store.upsertUser(profile); // 처음 온 구글 계정이면 여기서 가입된다
      return send(res, 200, { token: await auth.issue(user.id), user: publicUser(user) });
    }

    // 개발·시험용 로그인. 운영에서는 꺼 둔다(DEV_LOGIN을 주지 않으면 없는 주소가 된다).
    if (route === 'POST /api/auth/dev' && devLogin) {
      const { name } = await readJson(req);
      const clean = String(name ?? 'dev').slice(0, 40);
      const user = store.upsertUser({ sub: `dev:${clean}`, email: `${clean}@dev.local`, name: clean });
      return send(res, 200, { token: await auth.issue(user.id), user: publicUser(user) });
    }

    if (route === 'GET /api/me') {
      const user = await requireUser(req);
      return send(res, 200, {
        user: publicUser(user),
        latest: store.latest(user.id),
        usage: { used: store.usage(user.id), quota: store.quotaBytes },
      });
    }

    if (route === 'GET /api/sync') {
      const user = await requireUser(req);
      const since = Math.max(0, Number.parseInt(url.searchParams.get('since') ?? '0', 10) || 0);
      const limit = Math.min(2000, Math.max(1, Number.parseInt(url.searchParams.get('limit') ?? '500', 10) || 500));
      return send(res, 200, store.pull(user.id, since, limit));
    }

    if (route === 'POST /api/sync') {
      const user = await requireUser(req);
      const body = await readJson(req);
      validateRecords(body.records);
      const device = String(body.device ?? '').slice(0, 60);
      const before = store.latest(user.id);
      const applied = store.push(user.id, body.records, device); // 저장이 끝난 뒤에만 답하고 알린다
      const latest = store.latest(user.id);
      if (latest !== before) notify(user.id, latest, device);
      return send(res, 200, { applied, latest });
    }

    if (route === 'POST /api/ws-ticket') {
      const user = await requireUser(req);
      // 토큰이 오래됐으면 새 토큰도 같이 준다(받은 쪽이 바꿔 저장한다). 그래서 쓰는 동안에는 로그인이 풀리지 않는다
      const fresh = await auth.renew((req.headers.authorization ?? '').slice(7));
      return send(res, 200, { ticket: auth.ticket(user.id), ...(fresh ? { token: fresh } : {}) });
    }

    // 계정 삭제: 서버에 있는 이 사람의 모든 것을 지운다. 실수로 부르지 않게 본인 이메일을 같이 보내야 한다
    if (route === 'DELETE /api/me') {
      const user = await requireUser(req);
      const { confirm } = await readJson(req);
      if (String(confirm ?? '') !== (user.email || user.name)) {
        throw new HttpError(400, '확인용 이메일이 맞지 않습니다.');
      }
      store.deleteUser(user.id);
      for (const ws of sockets.get(user.id) ?? []) ws.close(4001, 'account deleted');
      sockets.delete(user.id);
      log('계정 삭제:', user.id);
      return send(res, 200, { ok: true });
    }

    throw new HttpError(404, '없는 주소입니다.');
  }

  /**
   * index.html 안의 style.css, app.js, icon.svg 주소 뒤에 파일 내용의 지문(?v=…)을 붙인다.
   * 앞단(Cloudflare)과 브라우저가 CSS·JS를 몇 시간씩 보관하기 때문에, 주소가 그대로면 새 버전을 올려도
   * 예전 CSS·JS가 새 HTML과 섞여 화면이 깨진다. 내용이 바뀌면 주소가 바뀌게 해서 항상 새것을 받게 한다.
   */
  async function withVersions(html) {
    let out = html;
    for (const name of ['style.css', 'app.js', 'icon.svg']) {
      try {
        const hash = createHash('sha1').update(await readFile(path.join(publicDir, name))).digest('hex').slice(0, 10);
        out = out.replaceAll(`"${name}"`, `"${name}?v=${hash}"`);
      } catch {
        // 파일이 없으면 그대로 둔다
      }
    }
    return out;
  }

  async function staticFile(req, res, url) {
    if (!publicDir || (req.method !== 'GET' && req.method !== 'HEAD')) throw new HttpError(404, '없는 주소입니다.');
    let rel = decodeURIComponent(url.pathname);
    if (rel.endsWith('/')) rel += 'index.html';
    const file = path.join(publicDir, path.normalize(rel));
    if (!file.startsWith(path.resolve(publicDir) + path.sep)) throw new HttpError(404, '없는 주소입니다.'); // 폴더 밖으로 나가지 못하게
    try {
      if (!(await stat(file)).isFile()) throw new Error('not a file');
      let body = await readFile(file);
      const isPage = path.extname(file) === '.html';
      if (isPage) body = Buffer.from(await withVersions(body.toString('utf8')));
      res.writeHead(200, {
        'content-type': MIME[path.extname(file)] ?? 'application/octet-stream',
        // 페이지는 매번 새로 받고, 지문이 붙은 파일(?v=…)은 내용이 바뀌면 주소가 바뀌니 오래 보관해도 된다
        'cache-control': isPage ? 'no-store' : url.searchParams.has('v') ? 'public, max-age=31536000, immutable' : 'no-cache',
        'x-content-type-options': 'nosniff',
      });
      res.end(req.method === 'HEAD' ? undefined : body);
    } catch {
      throw new HttpError(404, '없는 주소입니다.');
    }
  }

  const server = http.createServer(async (req, res) => {
    const url = new URL(req.url ?? '/', 'http://localhost');
    try {
      if (url.pathname.startsWith('/api/')) await api(req, res, url);
      else await staticFile(req, res, url);
    } catch (e) {
      // 507: 저장 공간 부족, 403: 가입 인원 초과
      const status = e instanceof HttpError ? e.status : e instanceof QuotaError ? 507 : e instanceof UserLimitError ? 403 : 500;
      if (status === 500) log('오류:', e);
      if (!res.headersSent) send(res, status, { error: status === 500 ? '서버 오류입니다.' : e.message });
      else res.end();
    }
  });

  // ---- WebSocket: 입장권을 확인한 연결만 받는다
  const wss = new WebSocketServer({ noServer: true, maxPayload: 4096 });
  server.on('upgrade', (req, socket, head) => {
    const url = new URL(req.url ?? '/', 'http://localhost');
    const userId = url.pathname === '/ws' ? auth.useTicket(url.searchParams.get('ticket') ?? '') : null;
    if (userId == null) {
      socket.write('HTTP/1.1 401 Unauthorized\r\n\r\n');
      socket.destroy();
      return;
    }
    wss.handleUpgrade(req, socket, head, (ws) => {
      let set = sockets.get(userId);
      if (!set) sockets.set(userId, (set = new Set()));
      set.add(ws);
      ws.isAlive = true;
      ws.on('pong', () => (ws.isAlive = true));
      ws.on('message', () => {}); // 기기가 보내는 말은 쓰지 않는다(저장은 POST /api/sync로만)
      ws.on('close', () => {
        set.delete(ws);
        if (set.size === 0) sockets.delete(userId);
      });
      ws.on('error', () => ws.terminate());
      // 붙자마자 지금 번호를 알려 준다: 끊겨 있던 동안 빠진 것이 있으면 기기가 바로 받아 간다
      ws.send(JSON.stringify({ type: 'hello', latest: store.latest(userId) }));
    });
  });

  // 30초마다 살아 있는지 물어본다. 대답이 없는 연결은 정리한다(터널이 조용한 연결을 끊는 것도 막는다)
  const heartbeat = setInterval(() => {
    for (const ws of wss.clients) {
      if (!ws.isAlive) {
        ws.terminate();
        continue;
      }
      ws.isAlive = false;
      ws.ping();
    }
  }, 30_000);
  heartbeat.unref();

  server.on('close', () => {
    clearInterval(heartbeat);
    for (const ws of wss.clients) ws.terminate();
  });

  return server;
}
