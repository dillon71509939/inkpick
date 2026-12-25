// HTTP와 WebSocket. 프레임워크 없이 Node의 http와 ws만 쓴다.
//
//   POST /api/auth/google   구글 ID 토큰 → 세션 토큰
//   GET  /api/me            내 정보
//   GET  /api/sync?since=N  N번 뒤에 바뀐 레코드
//   POST /api/sync          레코드 저장 → 같은 계정의 다른 기기에 "바뀌었다"고 알림
//   POST /api/ws-ticket     WebSocket 입장권
//   WS   /ws?ticket=…       서버가 먼저 말할 수 있는 통로. 내용은 싣지 않고 "N번까지 생겼다"만 알린다
//   GET/POST /api/notes/:id/share            공유 설정 보기 / 초대 링크 켜고 끄기
//   POST/DELETE /api/notes/:id/members       이메일로 초대 / 내보내기(본인이 부르면 나가기)
//   POST /api/join                           초대 링크로 들어가기
//   POST /api/invites/:id/accept|decline     이메일로 받은 초대 수락 / 거절
//   그 밖의 주소            public 폴더의 웹페이지
//
// 공유한 노트의 레코드는 계속 주인의 것으로 저장된다. 같이 쓰는 사람이 보낸 레코드는 서버가 주인의 자리에 넣는다.
import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import http from 'node:http';
import { readFile, stat } from 'node:fs/promises';
import { createHash, randomBytes } from 'node:crypto';
import path from 'node:path';
import { WebSocketServer } from 'ws';
import { KINDS, QuotaError, UserLimitError, NOTE_PARTS, OPTIONAL_KINDS, monthOf, dayOf } from './db.js';
import { LLM_TASKS, LlmError } from './llm.js';
import { normalizeSegments } from './stt.js';

const MAX_BODY = 8 * 1024 * 1024; // 요청 하나의 최대 크기
const MAX_SOCKETS_PER_USER = 8; // 한 사람이 동시에 열어 둘 수 있는 연결 수(기기·창)
const MAX_SOCKET_MESSAGES_PER_SECOND = 40; // 연결 하나가 1초에 보낼 수 있는 말(커서 위치)

// 1분 동안 받는 요청 수의 한도. 넘으면 429로 거절한다(비밀번호 맞히기·도배·서버 과부하를 막는다).
//   ip:    로그인 시도와 초대 링크로 들어가기(주소별). 맞혀 보기를 막는다
//   all:   한 주소에서 오는 전체 요청. 학교처럼 여러 사람이 한 주소를 같이 쓰는 곳을 생각해 넉넉히 잡았다
//   user:  로그인한 사람의 보통 요청(저장·받기). 같이 쓰며 빠르게 치는 경우까지 넉넉히 잡았다
//   share: 공유 설정을 바꾸는 요청(초대, 링크, 들어가기, 계정 삭제)
//   stt:   녹음 변환 요청(올리기). 한 번이 크고 돈이 드는 요청이라 따로 센다
const RATE = { ip: 30, all: 6000, user: 1200, share: 60, stt: 6, llm: 40 };

/** 모든 응답에 붙이는 보안 머리말 */
const SECURITY_HEADERS = {
  'x-content-type-options': 'nosniff', // 파일 종류를 브라우저가 멋대로 짐작하지 못하게
  'x-frame-options': 'DENY', // 다른 사이트가 이 페이지를 틀 안에 넣어 클릭을 가로채지 못하게
  'referrer-policy': 'strict-origin-when-cross-origin', // 다른 사이트로 나갈 때 주소의 뒷부분(초대 링크 글자 등)을 넘기지 않는다
  'cross-origin-opener-policy': 'same-origin-allow-popups', // 구글 로그인 창은 허용
  'permissions-policy': 'camera=(), microphone=(self), geolocation=(), payment=()', // 마이크는 이 사이트의 녹음에만
  'strict-transport-security': 'max-age=15552000', // 반년 동안 https로만 접속
};

/**
 * 웹페이지가 불러올 수 있는 것을 정한다(콘텐츠 보안 정책).
 * 스크립트는 이 서버의 파일과 구글 로그인 것만 실행된다. 누가 노트 제목이나 이름에 스크립트를 넣어도 실행되지 않는다.
 */
// Cloudflare가 끼워 넣는 것(방문 통계, 봇 확인)도 허용한다. 페이지 안에 직접 적힌 스크립트는
// 요청마다 새로 만든 표식(nonce)이 붙은 것만 실행된다: Cloudflare는 이 머리말에서 표식을 읽어 자기 스크립트에 붙인다.
const csp = (nonce, host = '') =>
  [
    "default-src 'self'",
    `script-src 'self' 'nonce-${nonce}' https://accounts.google.com/gsi/client https://static.cloudflareinsights.com`,
    "style-src 'self' 'unsafe-inline' https://accounts.google.com/gsi/style",
    "frame-src https://accounts.google.com/gsi/",
    // 실시간 연결은 이 서버로만(다른 곳으로 내용을 흘려보내는 통로가 되지 않게)
    `connect-src 'self'${/^[A-Za-z0-9.-]+(:\d+)?$/.test(host) ? ` wss://${host} ws://${host}` : ''} https://accounts.google.com/gsi/ https://cloudflareinsights.com`,
    "img-src 'self' data: https://*.googleusercontent.com",
    "media-src 'self' blob:", // 올린 녹음 파일을 그 자리에서 들어 보기
    "object-src 'none'",
    "base-uri 'none'",
    "form-action 'self'",
    "frame-ancestors 'none'",
  ].join('; ');
const MAX_RECORDS = 2000; // 한 번에 보낼 수 있는 레코드 수
const MAX_RECORD_BYTES = 512 * 1024; // 레코드 하나의 최대 크기
const ID_RE = /^[A-Za-z0-9_.:-]{1,80}$/;
const EMAIL_RE = /^[^\s@]{1,64}@[^\s@]{1,190}\.[^\s@]{2,}$/;
/** 이메일을 남에게 보여 줄 때: 앞 두 글자만 남긴다(di***@gmail.com). 누구인지 짐작은 되지만 주소를 가져갈 수는 없다 */
export const maskEmail = (email) => {
  const [name, domain] = String(email ?? '').split('@');
  if (!name || !domain) return '';
  return `${name.slice(0, 2)}***@${domain}`;
};
/** 같이 쓰는 사람이 바꿀 수 없는 노트 정보(주인의 정리 방식): 폴더, 즐겨찾기, 휴지통 */
const OWNER_FIELDS = ['subject', 'fav', 'trashedAt'];

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.ico': 'image/x-icon',
  '.webmanifest': 'application/manifest+json',
  '.woff2': 'font/woff2',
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
    if (r.kind === 'image' && !r.deleted) {
      // 그림은 종이 위의 자리와 크기, 그리고 그림 자체(PNG·JPEG·WebP)만 받는다. SVG처럼 코드가 들어갈 수 있는 형식은 받지 않는다
      const d = r.data ?? {};
      const box = [d.x, d.y, d.w, d.h].every((v) => typeof v === 'number' && Number.isFinite(v)) && d.w > 0 && d.h > 0 && d.w <= 8000 && d.h <= 8000;
      if (!r.noteId || !box || typeof d.src !== 'string' || !/^data:image\/(png|jpeg|webp);base64,[A-Za-z0-9+/]+=*$/.test(d.src)) {
        throw new HttpError(400, '그림 레코드가 잘못됐습니다.');
      }
    }
    if (r.kind === 'rec' && !r.deleted) {
      // 녹음 기록: 언제 얼마나 녹음했는지와 변환된 글. 녹음 파일 자체는 서버에 오지 않는다
      const d = r.data ?? {};
      const okNum = (v) => typeof v === 'number' && Number.isFinite(v) && v >= 0;
      const segs = d.segs ?? [];
      const okSegs = Array.isArray(segs) && segs.length <= 5000 && segs.every((g) => g && okNum(g.s) && okNum(g.e) && typeof g.t === 'string' && g.t.length <= 2000);
      if (!r.noteId || !okNum(d.at) || !okNum(d.dur) || !okSegs || (d.title != null && typeof d.title !== 'string') || (d.summary != null && typeof d.summary !== 'string')) {
        throw new HttpError(400, '녹음 레코드가 잘못됐습니다.');
      }
    }
    if (r.base != null && (typeof r.base !== 'string' || r.base.length > MAX_RECORD_BYTES)) {
      throw new HttpError(400, 'base가 잘못됐습니다.');
    }
  }
}

export function createApp({
  store,
  auth,
  publicDir,
  devLogin = false,
  googleClientIds = [],
  version = 'dev',
  log = () => {},
  stt = null, // 녹음을 글로 바꾸는 서비스(없으면 기능이 꺼진다)
  sttLimits = {}, // { monthlyMinutes: 한 사람의 한 달 한도, maxMb: 파일 하나의 크기, maxMinutes: 녹음 하나의 길이 }
  adminEmails = [], // 관리자 화면을 볼 수 있는 계정
  llm = null, // 사용자를 대신해 AI를 부르는 호출기(없으면 기능 꺼짐). src/llm.js
  llmDaily = 300, // 한 사람이 하루에 부를 수 있는 횟수
  appRelease = {}, // { repo: 'owner/name', token? } 앱의 새 버전을 알려 줄 때 볼 깃허브 저장소. token이 있으면(비공개 저장소) 설치 파일을 서버가 받아서 건넨다
  fetchImpl = fetch,
}) {
  const sttMonthly = (sttLimits.monthlyMinutes ?? 180) * 60;
  const sttMaxBytes = (sttLimits.maxMb ?? 60) * 1024 * 1024;
  const sttMaxSeconds = (sttLimits.maxMinutes ?? 180) * 60;
  const admins = new Set(adminEmails.map((e) => String(e).trim().toLowerCase()).filter(Boolean));
  const isAdmin = (user) => !!user.email && admins.has(user.email.toLowerCase());
  const startedAt = Date.now();
  // 개발용 로그인은 이름만 대면 누구로든 들어갈 수 있다. 구글 로그인이 설정된 서버(운영)에서는 실수로 켜도 무시한다
  if (devLogin && googleClientIds.length > 0) {
    log('경고: 구글 로그인이 설정된 서버에서는 DEV_LOGIN을 무시합니다.');
    devLogin = false;
  }
  /** 사용자 번호 → 열려 있는 연결들 */
  const sockets = new Map();

  // ---- 요청 수 제한: 열쇠(주소나 사용자)마다 이번 1분 동안 몇 번 왔는지 센다
  const hits = new Map(); // 열쇠 → { count, resetAt }
  function limit(key, max) {
    const now = Date.now();
    let h = hits.get(key);
    if (!h || h.resetAt <= now) hits.set(key, (h = { count: 0, resetAt: now + 60_000 }));
    h.count++;
    if (h.count > max) {
      const e = new HttpError(429, '요청이 너무 많습니다. 잠시 뒤에 다시 해 주세요.');
      e.retryAfter = Math.ceil((h.resetAt - now) / 1000);
      throw e;
    }
  }
  const sweep = setInterval(() => {
    const now = Date.now();
    for (const [k, h] of hits) if (h.resetAt <= now) hits.delete(k);
  }, 60_000);
  sweep.unref();

  /** 요청을 보낸 주소. Cloudflare 터널 뒤에서는 연결 주소가 터널이므로 Cloudflare가 적어 준 값을 쓴다 */
  const ipOf = (req) => String(req.headers['cf-connecting-ip'] ?? req.socket.remoteAddress ?? '').slice(0, 64);

  /** "주인번호:노트id" → 그 노트를 지금 열어 보고 있는 연결들(누가 보고 있는지, 커서가 어디 있는지 전할 때 쓴다) */
  const rooms = new Map();
  let nextConnection = 1;

  function notify(userId, latest, device) {
    const set = sockets.get(userId);
    if (!set) return;
    const message = JSON.stringify({ type: 'changed', latest, device });
    for (const ws of set) {
      if (ws.readyState === ws.OPEN) ws.send(message);
    }
  }

  /** 공유 상태가 바뀐 사람에게 "다시 받아 가라"고 알린다(번호는 그대로일 수 있으므로 따로 알린다). */
  function notifyShares(userId) {
    for (const ws of sockets.get(userId) ?? []) {
      if (ws.readyState === ws.OPEN) ws.send(JSON.stringify({ type: 'shares' }));
    }
  }

  /** 같은 노트를 보고 있는 다른 연결들에게 말을 전한다. */
  function relay(ws, message) {
    const text = JSON.stringify(message);
    for (const other of rooms.get(ws.room) ?? []) {
      if (other !== ws && other.readyState === other.OPEN) other.send(text);
    }
  }

  function leaveRoom(ws) {
    if (!ws.room) return;
    relay(ws, { type: 'presence', note: ws.roomNote, id: ws.connection, gone: true });
    const set = rooms.get(ws.room);
    set?.delete(ws);
    if (set && set.size === 0) rooms.delete(ws.room);
    ws.room = null;
    ws.roomNote = null;
  }

  /**
   * 기기가 WebSocket으로 보내는 말. 저장할 것은 여기로 오지 않는다(저장은 POST /api/sync로만).
   *   { type: 'presence', note, x, y, typing }  내가 이 노트를 보고 있고, 커서가 여기 있다
   *   { type: 'presence', note: null }           노트를 닫았다
   */
  function onSocketMessage(ws, raw) {
    let m;
    try {
      m = JSON.parse(raw.toString());
    } catch {
      return;
    }
    if (m?.type !== 'presence') return;
    // 1초에 보낼 수 있는 말의 수를 넘으면 버린다(커서 도배)
    const second = Math.floor(Date.now() / 1000);
    if (ws.second !== second) (ws.second = second), (ws.count = 0);
    if (++ws.count > MAX_SOCKET_MESSAGES_PER_SECOND) return;
    const note = typeof m.note === 'string' && ID_RE.test(m.note) ? m.note : null;
    if (note !== ws.roomNote) {
      leaveRoom(ws);
      const access = note ? store.access(ws.userId, note) : null;
      if (!access) return; // 볼 수 없는 노트의 방에는 들어가지 못한다
      ws.room = `${access.ownerId}:${note}`;
      ws.roomNote = note;
      if (access.role !== 'owner') store.markSeen(ws.userId, access.ownerId, note); // 초대받은 노트를 열어 봤다
      let set = rooms.get(ws.room);
      if (!set) rooms.set(ws.room, (set = new Set()));
      // 먼저 와 있던 사람들을 새로 온 사람에게 알려 준다
      for (const other of set) {
        if (other.last) ws.send(JSON.stringify(other.last));
      }
      set.add(ws);
    }
    if (!ws.room) return;
    const num = (v) => (typeof v === 'number' && Number.isFinite(v) ? Math.round(v * 10) / 10 : null);
    const user = store.user(ws.userId);
    ws.last = {
      type: 'presence',
      note,
      id: ws.connection,
      // 같은 노트를 보는 사람끼리도 이메일 주소는 가려서 전한다(링크로 들어온 모르는 사람일 수 있다)
      user: { name: user?.name ?? '', email: maskEmail(user?.email) },
      x: num(m.x),
      y: num(m.y),
      typing: m.typing === true,
    };
    relay(ws, ws.last);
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
    let body;
    try {
      body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
    } catch {
      throw new HttpError(400, 'JSON이 아닙니다.');
    }
    // 객체가 아닌 것(null, 숫자, 배열)을 보내 서버 코드를 넘어뜨리지 못하게
    if (!body || typeof body !== 'object' || Array.isArray(body)) throw new HttpError(400, 'JSON 객체를 보내야 합니다.');
    return body;
  }

  function send(res, status, body) {
    const text = JSON.stringify(body);
    res.writeHead(status, {
      ...SECURITY_HEADERS,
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
    const session = await auth.inspect(token);
    const user = session == null ? null : store.user(session.id);
    // "모든 기기에서 로그아웃"을 누른 뒤에는 그 전에 만든 토큰을 받지 않는다
    if (!user || session.iat < (user.valid_after ?? 0)) throw new HttpError(401, '로그인이 필요합니다.');
    if (user.blocked === 1) throw new HttpError(403, '이 계정은 관리자가 사용을 멈춰 두었습니다.');
    limit(`user:${user.id}`, RATE.user);
    store.touch(user.id);
    return user;
  }

  const publicUser = (u) => ({ id: u.id, email: u.email, name: u.name, picture: u.picture });

  // ---------------------------------------------------------------- 녹음을 글로
  const sttLimitOf = (user) => (user.stt_limit_min != null ? user.stt_limit_min * 60 : sttMonthly);
  const sttInfo = (user) => ({
    enabled: !!stt,
    usedSeconds: store.sttUsed(user.id, monthOf()),
    limitSeconds: sttLimitOf(user),
    maxBytes: sttMaxBytes,
    maxSeconds: sttMaxSeconds,
  });
  const llmInfo = (user) => ({ enabled: !!llm, usedToday: store.llmUsed(user.id, dayOf()), dailyLimit: llmDaily });

  // 앱의 최신 버전. 깃허브에 너무 자주 묻지 않게 10분 동안 기억해 둔다(못 읽으면 지난 답을 준다)
  const releaseRepo = /^[\w.-]+\/[\w.-]+$/.test(appRelease.repo ?? '') ? appRelease.repo : '';
  const releaseToken = String(appRelease.token ?? '').trim();
  const ghHeaders = { 'user-agent': 'inkpick-server', ...(releaseToken ? { authorization: `Bearer ${releaseToken}` } : {}) };
  let appAssetId = 0; // 설치 파일의 깃허브 번호(서버가 대신 받아 건넬 때 쓴다)
  let apkStreams = 0; // 지금 건네고 있는 수
  let appLatest = { version: '', url: '', size: 0, notes: '' };
  let appLatestAt = 0;
  let appLatestBusy = null;
  async function latestApp() {
    if (!releaseRepo) return appLatest;
    if (Date.now() - appLatestAt < 600_000) return appLatest;
    appLatestBusy ??= (async () => {
      try {
        const r = await fetchImpl(`https://api.github.com/repos/${releaseRepo}/releases/latest`, {
          headers: { accept: 'application/vnd.github+json', ...ghHeaders },
          signal: AbortSignal.timeout(8000),
        });
        if (r.ok) {
          const j = await r.json();
          // 릴리스에 파일이 여럿이면 배포용(-nokey.apk)을 고른다. 시험용 파일은 알려 주지 않는다
          const assets = (j.assets ?? []).filter((a) => /\.apk$/i.test(a?.name ?? '') && !/test/i.test(a.name));
          const apk = assets.find((a) => /-nokey\.apk$/i.test(a.name)) ?? assets[0];
          const version = String(j.tag_name ?? '').replace(/^v/, '');
          // 받는 주소는 이 저장소의 릴리스 파일일 때만 알려 준다
          const okUrl = apk && String(apk.browser_download_url).startsWith(`https://github.com/${releaseRepo}/releases/download/`);
          if (/^\d+\.\d+\.\d+$/.test(version) && okUrl) {
            appAssetId = Number(apk.id) || 0;
            // 비공개 저장소면 앱이 깃허브에서 직접 받을 수 없으므로 이 서버의 주소를 알려 준다
            const url = releaseToken && appAssetId ? `/api/app/apk/${version}` : apk.browser_download_url;
            appLatest = { version, url, size: Number(apk.size) || 0, notes: String(j.body ?? '').slice(0, 600) };
          }
        }
      } catch {
        // 깃허브에 못 닿으면 지난 답을 그대로 쓴다
      }
      appLatestAt = Date.now();
      appLatestBusy = null;
    })();
    await appLatestBusy;
    return appLatest;
  }

  const AUDIO_TYPES = { 'audio/mp4': 'm4a', 'audio/m4a': 'm4a', 'audio/x-m4a': 'm4a', 'audio/aac': 'aac', 'audio/mpeg': 'mp3', 'audio/mp3': 'mp3', 'audio/wav': 'wav', 'audio/x-wav': 'wav', 'audio/flac': 'flac', 'audio/ogg': 'ogg', 'audio/webm': 'webm', 'video/mp4': 'mp4' };
  let sttUploading = 0; // 지금 받고 있는 녹음 파일 수
  const sttRunning = new Set(); // 지금 결과를 기다리고 있는 작업 번호

  async function readRaw(req, max) {
    const declared = Number(req.headers['content-length'] ?? 0);
    if (declared > max) throw new HttpError(413, `파일이 너무 큽니다. ${Math.floor(max / 1024 / 1024)}MB까지 올릴 수 있습니다.`);
    const chunks = [];
    let size = 0;
    for await (const chunk of req) {
      size += chunk.length;
      if (size > max) throw new HttpError(413, `파일이 너무 큽니다. ${Math.floor(max / 1024 / 1024)}MB까지 올릴 수 있습니다.`);
      chunks.push(chunk);
    }
    return Buffer.concat(chunks);
  }

  /** 작업을 끝낸다. 실패면 쓴 시간을 돌려준다. */
  let closed = false; // 서버가 내려가는 중이면 남은 작업은 건드리지 않는다(다시 켜지면 이어서 기다린다)
  function finishStt(job, { segments, error }) {
    sttRunning.delete(job.id);
    if (closed) return;
    if (error) {
      store.sttSet(job.id, { status: 'error', error: String(error).slice(0, 300), finished_at: Date.now() });
      store.sttAdd(job.owner_id, monthOf(job.created_at), -job.seconds);
      log('녹음 변환 실패:', job.id, String(error).slice(0, 300));
    } else {
      store.sttSet(job.id, { status: 'done', result: JSON.stringify(normalizeSegments(segments)), finished_at: Date.now() });
    }
    notifyUser(job.owner_id, { type: 'stt', id: job.id });
  }

  /** 바깥 서비스에 결과를 물어 가며 기다린다. 서버가 다시 켜진 뒤에도 작업 번호만 있으면 이어서 기다릴 수 있다. */
  function watchStt(job) {
    if (!stt || sttRunning.has(job.id) || !job.provider_id) return;
    sttRunning.add(job.id);
    const tick = async () => {
      if (closed) return;
      try {
        const segments = await stt.poll(job.provider_id);
        if (segments) return finishStt(job, { segments });
        if (Date.now() - job.created_at > 3 * 3600_000) return finishStt(job, { error: '시간이 너무 오래 걸려 멈췄습니다.' });
      } catch (e) {
        return finishStt(job, { error: e.message });
      }
      setTimeout(tick, stt.pollEveryMs).unref();
    };
    setTimeout(tick, stt.pollEveryMs).unref();
  }

  const sttSweep = setInterval(() => store.sttSweep(), 30 * 60_000);
  sttSweep.unref();

  function notifyUser(userId, message) {
    const text = JSON.stringify(message);
    for (const ws of sockets.get(userId) ?? []) if (ws.readyState === ws.OPEN) ws.send(text);
  }

  async function api(req, res, url) {
    const route = `${req.method} ${url.pathname}`;
    const ip = ipOf(req);
    limit(`all:${ip}`, RATE.all); // 한 주소에서 오는 전체 요청
    // 로그인 시도와 초대 링크로 들어가기는 주소별로 더 빡빡하게(맞혀 보기 방지)
    if (url.pathname.startsWith('/api/auth/') || url.pathname === '/api/join') limit(`ip:${ip}`, RATE.ip);

    // version: 지금 돌고 있는 서버가 어느 커밋으로 만든 것인지. 새 버전이 실제로 올라갔는지 볼 때 쓴다
    if (route === 'GET /api/health') return send(res, 200, { ok: true, version });

    // 앱이 "새 버전이 나왔나"를 묻는다. 깃허브의 최신 릴리스를 10분에 한 번만 읽어 두고 알려 준다
    if (route === 'GET /api/app/latest') return send(res, 200, await latestApp());

    // 비공개 저장소일 때: 설치 파일을 서버가 깃허브에서 받아 그대로 흘려 준다(서버에 저장하지 않는다)
    const apkRoute = /^\/api\/app\/apk\/(\d+\.\d+\.\d+)$/.exec(url.pathname);
    if (apkRoute && req.method === 'GET') {
      if (!releaseToken) throw new HttpError(404, '없는 주소입니다.');
      limit(`apk:${ip}`, 6);
      const latest = await latestApp();
      if (apkRoute[1] !== latest.version || !appAssetId) throw new HttpError(404, '그 버전의 설치 파일이 없습니다.');
      if (apkStreams >= 4) throw new HttpError(503, '지금 받는 사람이 많습니다. 잠시 뒤에 다시 해 주세요.');
      apkStreams++;
      try {
        const r = await fetchImpl(`https://api.github.com/repos/${releaseRepo}/releases/assets/${appAssetId}`, {
          headers: { accept: 'application/octet-stream', ...ghHeaders },
          signal: AbortSignal.timeout(15 * 60_000),
        });
        if (!r.ok || !r.body) throw new HttpError(502, '설치 파일을 가져오지 못했습니다.');
        res.writeHead(200, {
          ...SECURITY_HEADERS,
          'content-type': 'application/vnd.android.package-archive',
          'content-disposition': `attachment; filename="inkpick-v${latest.version}.apk"`,
          ...(latest.size ? { 'content-length': String(latest.size) } : {}),
          'cache-control': 'no-store',
        });
        await pipeline(Readable.fromWeb(r.body), res);
      } catch (e) {
        if (e instanceof HttpError) throw e;
        if (!res.headersSent) throw new HttpError(502, '설치 파일을 가져오지 못했습니다.');
        res.destroy(); // 보내던 중에 끊겼다
      } finally {
        apkStreams--;
      }
      return;
    }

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
        stt: sttInfo(user),
        llm: llmInfo(user),
        ...(isAdmin(user) ? { admin: true } : {}),
      });
    }

    if (route === 'GET /api/sync') {
      const user = await requireUser(req);
      const since = Math.max(0, Number.parseInt(url.searchParams.get('since') ?? '0', 10) || 0);
      const limit = Math.min(2000, Math.max(1, Number.parseInt(url.searchParams.get('limit') ?? '500', 10) || 500));
      // caps=image: 그림을 다룰 줄 아는 앱·웹이라는 표시. 없으면 그림 레코드는 주지 않는다
      const caps = (url.searchParams.get('caps') ?? '').split(',').filter((c) => OPTIONAL_KINDS.includes(c));
      return send(res, 200, store.pull(user.id, since, limit, { caps }));
    }

    if (route === 'POST /api/sync') {
      const user = await requireUser(req);
      const body = await readJson(req);
      // 그림을 모르는 예전 앱이 보낸 그림 레코드(주로 "지웠다")는 받지 않는다: 모르는 것을 없는 것으로 착각해 지우는 일을 막는다
      // (녹음 기록도 같다. 안다고 밝힌 종류만 받는다)
      const known = new Set(Array.isArray(body.caps) ? body.caps : []);
      if (Array.isArray(body.records)) body.records = body.records.filter((r) => !OPTIONAL_KINDS.includes(r?.kind) || known.has(r.kind));
      validateRecords(body.records);
      const device = String(body.device ?? '').slice(0, 60);

      // 레코드마다 누구의 자리에 저장할지 정한다. 보통은 내 자리, 공유받은 노트의 것은 주인의 자리.
      const groups = new Map(); // 주인 번호 → 레코드들
      const touched = new Map(); // "주인:노트" → [주인, 노트]  (알릴 사람을 찾을 때 쓴다)
      const refused = [];
      const accessCache = new Map();
      // 같이 쓰는 사람이 노트를 통째로 지우려는 묶음: 노트 삭제와 함께 온 그 노트의 획·줄 삭제도 받지 않는다
      // (공유를 모르는 예전 앱에서 공유받은 노트를 지우면 주인의 내용이 지워질 수 있어서 막는다)
      const wiping = new Set(body.records.filter((r) => r.kind === 'note' && r.deleted).map((r) => r.id));
      for (const r of body.records) {
        const noteId = r.kind === 'note' ? r.id : NOTE_PARTS.has(r.kind) ? (r.noteId ?? null) : null;
        let ownerId = user.id;
        let record = r;
        if (noteId) {
          if (!accessCache.has(noteId)) accessCache.set(noteId, store.access(user.id, noteId));
          const access = accessCache.get(noteId);
          if (access && access.role !== 'owner') {
            // 보기 권한이면 받지 않는다. 같이 쓰는 사람은 노트를 지우거나 주인의 정리 방식을 바꿀 수 없다
            if (access.role === 'view' || (r.deleted && wiping.has(noteId))) {
              refused.push({ kind: r.kind, id: r.id });
              continue;
            }
            // 주인이 이미 지운 노트에는 더 쓰지 못한다(지워진 노트에 내용을 쌓아 주인의 자리를 채우는 일을 막는다)
            if (!store.ownsNote(access.ownerId, noteId)) {
              refused.push({ kind: r.kind, id: r.id });
              continue;
            }
            // 같은 번호의 레코드가 주인의 다른 노트에 이미 있으면 받지 않는다.
            // 받으면 "들어와 있는 노트의 것"이라고 속여 주인의 다른 노트에 있는 획·줄·그림을 고치거나 지울 수 있다
            if (r.kind !== 'note') {
              const home = store.noteOfRecord(access.ownerId, r.kind, r.id);
              if (home !== undefined && home !== noteId) {
                refused.push({ kind: r.kind, id: r.id });
                continue;
              }
            }
            ownerId = access.ownerId;
            if (r.kind === 'note') {
              const current = store.noteData(ownerId, r.id) ?? {};
              const data = { ...(r.data ?? {}) };
              for (const f of OWNER_FIELDS) {
                if (f in current) data[f] = current[f];
                else delete data[f];
              }
              record = { ...r, data };
            }
          }
          touched.set(`${ownerId}:${noteId}`, [ownerId, noteId]);
        }
        if (!groups.has(ownerId)) groups.set(ownerId, []);
        groups.get(ownerId).push(record);
      }

      const applied = [];
      let top = 0;
      for (const [ownerId, records] of groups) {
        for (const a of store.push(ownerId, records, device)) {
          applied.push(a);
          if (a.fresh) top = Math.max(top, a.seq);
        }
      }
      // 저장이 끝난 뒤에만 알린다: 나(다른 기기)와, 바뀐 노트를 같이 쓰는 사람들
      if (top > 0) {
        const audience = new Set([user.id]);
        for (const [ownerId, noteId] of touched.values()) {
          for (const id of store.audience(ownerId, noteId)) audience.add(id);
        }
        for (const id of audience) notify(id, top, device);
      }
      return send(res, 200, { applied: applied.map(({ fresh, ...a }) => a), latest: store.latest(user.id), refused });
    }

    // ---------------------------------------------------------------- AI 대신 불러 주기
    // 로그인한 사람은 자기 키 없이도 AI 교정·정리·요약을 쓸 수 있다. 키는 서버에만 있다.
    if (route === 'GET /api/llm') {
      const user = await requireUser(req);
      return send(res, 200, llmInfo(user));
    }
    if (route === 'POST /api/llm') {
      const user = await requireUser(req);
      if (!llm) throw new HttpError(503, '이 서버에는 AI가 켜져 있지 않습니다.');
      limit(`llm:${user.id}`, RATE.llm);
      const { task, text } = await readJson(req);
      if (!LLM_TASKS.includes(task)) throw new HttpError(400, 'task가 잘못됐습니다.');
      if (typeof text !== 'string' || !text.trim() || text.length > 80_000) throw new HttpError(400, 'text가 잘못됐습니다.');
      const day = dayOf();
      if (store.llmUsed(user.id, day) >= llmDaily) throw new HttpError(429, `오늘 쓸 수 있는 AI 횟수(${llmDaily}번)를 다 썼습니다. 내일 다시 쓰거나 설정에 내 키를 넣어 주세요.`);
      store.llmAdd(user.id, day, 1);
      try {
        // 보낸 글과 받은 글은 서버에 남기지 않는다(기록에도 적지 않는다)
        return send(res, 200, { text: await llm.generate(task, text) });
      } catch (e) {
        store.llmAdd(user.id, day, -1); // 실패한 것은 세지 않는다
        if (e instanceof LlmError) throw new HttpError(e.status, e.message);
        throw e;
      }
    }

    // ---------------------------------------------------------------- 녹음을 글로
    if (route === 'GET /api/stt') {
      const user = await requireUser(req);
      return send(res, 200, sttInfo(user));
    }

    // 녹음 파일을 그대로(본문 전체가 파일) 올린다. 서버는 파일을 저장하지 않고 변환 서비스로 넘긴 뒤 버린다.
    // 바로 작업 번호를 돌려주고, 결과는 GET /api/stt/번호 로 받아 간다(긴 녹음은 몇 분 걸린다).
    if (route === 'POST /api/stt') {
      const user = await requireUser(req);
      if (!stt) throw new HttpError(503, '이 서버에는 녹음 변환이 켜져 있지 않습니다.');
      limit(`stt:${user.id}`, RATE.stt);
      const type = String(req.headers['content-type'] ?? '').split(';')[0].trim().toLowerCase();
      const ext = AUDIO_TYPES[type];
      if (!ext) throw new HttpError(415, '녹음 파일(m4a, mp3, wav 등)만 올릴 수 있습니다.');
      if (store.sttWorking(user.id) >= 2) throw new HttpError(429, '변환 중인 녹음이 있습니다. 끝난 뒤에 다시 해 주세요.');
      // 파일을 통째로 메모리에 올려 두고 넘기므로, 한꺼번에 받는 수를 서버 전체에서 묶어 둔다
      // (받는 동안과 바깥 서비스로 넘기는 동안 메모리를 쓴다. 컨테이너 메모리 한도 안에 들도록 둘까지만)
      if (sttUploading >= 2) throw new HttpError(503, '지금 변환 요청이 많습니다. 잠시 뒤에 다시 해 주세요.');
      sttUploading++;
      let handedOver = false;
      try {
      const bytes = await readRaw(req, sttMaxBytes);
      if (bytes.length < 1000) throw new HttpError(400, '녹음이 너무 짧습니다.');
      // 길이는 보낸 쪽이 알려 준다. 속일 수 없게, 파일 크기로 봐서 말이 안 되게 짧으면 크기로 어림한 값을 쓴다
      const claimed = Math.round(Number(url.searchParams.get('seconds')) || 0);
      const seconds = Math.max(claimed, Math.ceil((bytes.length * 8) / 256_000), 1);
      if (seconds > sttMaxSeconds) throw new HttpError(413, `녹음 하나는 ${Math.floor(sttMaxSeconds / 60)}분까지 바꿀 수 있습니다.`);
      const month = monthOf();
      const left = sttLimitOf(user) - store.sttUsed(user.id, month);
      if (seconds > left) {
        throw new HttpError(402, `이번 달 변환 한도를 넘습니다. 남은 시간 ${Math.max(0, Math.floor(left / 60))}분, 이 녹음 ${Math.ceil(seconds / 60)}분.`);
      }
      const keywords = (url.searchParams.get('kw') ?? '')
        .split(',')
        .map((k) => k.trim())
        .filter((k) => /^[가-힣A-Za-z0-9 ]{2,20}$/.test(k))
        .slice(0, 50);
      const id = randomBytes(12).toString('hex');
      store.sttCreate({ id, ownerId: user.id, seconds, provider: stt.name });
      store.sttAdd(user.id, month, seconds);
      const job = store.sttJob(id);
      sttRunning.add(id);
      // 여기서부터는 기다리지 않고 돌려준다. 접수가 끝나면 결과를 물어 가며 기다린다
      stt
        .submit({ bytes, mime: type, name: `rec.${ext}` }, { keywords })
        .then((r) => {
          if (closed) return;
          if (r.segments) return finishStt(job, { segments: r.segments });
          store.sttSet(id, { provider_id: r.id });
          sttRunning.delete(id);
          watchStt({ ...job, provider_id: r.id });
        })
        .catch((e) => finishStt(job, { error: e.message }))
        .finally(() => sttUploading--);
      handedOver = true;
      return send(res, 200, { id, seconds });
      } finally {
        if (!handedOver) sttUploading--;
      }
    }

    const sttRoute = /^\/api\/stt\/([a-f0-9]{24})$/.exec(url.pathname);
    if (sttRoute && req.method === 'GET') {
      const user = await requireUser(req);
      const job = store.sttJob(sttRoute[1]);
      // 남의 작업은 없는 것과 같은 답을 준다
      if (!job || job.owner_id !== user.id) throw new HttpError(404, '그런 변환 작업이 없습니다.');
      if (job.status === 'working') {
        watchStt(job); // 서버가 다시 켜진 뒤라면 여기서 이어서 기다린다
        return send(res, 200, { status: 'working', seconds: job.seconds });
      }
      // 실패한 까닭은 바깥 서비스가 준 글이라 그대로 내보내지 않는다(자세한 것은 서버 기록과 관리자 화면에만 남긴다)
      if (job.status === 'error') {
        const ours = /^(시간이 너무 오래|빈 녹음)/.test(job.error ?? '');
        return send(res, 200, { status: 'error', error: ours ? job.error : '글로 바꾸지 못했습니다. 잠시 뒤에 다시 해 주세요. 쓴 시간은 돌려 드렸습니다.' });
      }
      if (!job.result) return send(res, 200, { status: 'error', error: '결과를 보관하는 기간(하루)이 지났습니다. 다시 변환해 주세요.' });
      return send(res, 200, { status: 'done', seconds: job.seconds, segments: JSON.parse(job.result) });
    }

    // ---------------------------------------------------------------- 관리자
    if (url.pathname.startsWith('/api/admin/')) {
      const user = await requireUser(req);
      // 관리자가 아니면 이 주소가 있는지도 알려 주지 않는다
      if (!isAdmin(user)) throw new HttpError(404, '없는 주소입니다.');
      if (route === 'GET /api/admin/overview') {
        return send(res, 200, {
          ...store.adminOverview(monthOf()),
          server: {
            version,
            startedAt,
            month: monthOf(),
            quotaBytes: store.quotaBytes,
            maxUsers: store.maxUsers,
            llm: { enabled: !!llm, model: llm?.model() ?? '', daily: llmDaily },
            stt: { enabled: !!stt, provider: stt?.name ?? '', monthlySeconds: sttMonthly, maxBytes: sttMaxBytes, maxSeconds: sttMaxSeconds },
            online: [...sockets.entries()].filter(([, set]) => set.size > 0).length,
            googleLogin: googleClientIds.length > 0,
            devLogin,
          },
        });
      }
      const userRoute = /^\/api\/admin\/users\/(\d{1,9})$/.exec(url.pathname);
      if (userRoute && req.method === 'POST') {
        const target = store.user(Number(userRoute[1]));
        if (!target) throw new HttpError(404, '그런 사용자가 없습니다.');
        const body = await readJson(req);
        const change = {};
        if (typeof body.blocked === 'boolean') {
          if (target.id === user.id) throw new HttpError(400, '자기 계정은 막을 수 없습니다.');
          change.blocked = body.blocked;
        }
        if (body.sttLimitMin === null) change.sttLimitMin = null;
        else if (Number.isInteger(body.sttLimitMin) && body.sttLimitMin >= 0 && body.sttLimitMin <= 100_000) change.sttLimitMin = body.sttLimitMin;
        store.adminSetUser(target.id, change);
        if (change.blocked) {
          for (const ws of sockets.get(target.id) ?? []) ws.close(4001, 'blocked');
          sockets.delete(target.id);
        }
        log('관리자 변경:', user.id, '→', target.id, JSON.stringify(change));
        return send(res, 200, { ok: true });
      }
      throw new HttpError(404, '없는 주소입니다.');
    }

    // ---------------------------------------------------------------- 공유
    const noteRoute = /^\/api\/notes\/([A-Za-z0-9_.:-]{1,80})\/(share|members)$/.exec(url.pathname);
    if (noteRoute) {
      const user = await requireUser(req);
      if (req.method !== 'GET') limit(`share:${user.id}`, RATE.share);
      const [, noteId, what] = noteRoute;
      const access = store.access(user.id, noteId);
      if (!access) throw new HttpError(404, '없는 노트이거나 볼 수 없는 노트입니다.');
      const isOwner = access.role === 'owner';
      const myEmail = store.emailOf(user.id);
      const info = () => {
        const s = store.shareInfo(access.ownerId, noteId);
        const owner = store.user(access.ownerId);
        // 링크 글자는 주인에게만 보여 준다
        if (isOwner) return { role: access.role, owner: { name: owner?.name ?? '', email: owner?.email ?? '' }, link: s.link, members: s.members };
        // 주인이 아닌 사람에게는: 링크 글자를 주지 않고, 다른 사람의 이메일은 가리고, 아직 수락하지 않은 초대는 보여 주지 않는다
        return {
          role: access.role,
          owner: { name: owner?.name ?? '', email: maskEmail(owner?.email) },
          link: { on: s.link.on, role: s.link.role },
          members: s.members.filter((m) => m.email === myEmail || !m.pending).map((m) => (m.email === myEmail ? m : { ...m, email: maskEmail(m.email) })),
        };
      };

      if (what === 'share' && req.method === 'GET') return send(res, 200, info());

      // 초대 링크 켜기·끄기·권한·새로 만들기
      if (what === 'share' && req.method === 'POST') {
        if (!isOwner) throw new HttpError(403, '노트의 주인만 바꿀 수 있습니다.');
        if (!myEmail) throw new HttpError(400, '이메일이 없는 계정은 공유를 쓸 수 없습니다.');
        const { on, role, renew } = await readJson(req);
        const current = store.shareInfo(user.id, noteId).link;
        const turnOn = on ?? current.on;
        store.setLink(user.id, noteId, {
          on: turnOn,
          role: role ?? current.role,
          // 처음 켜거나 "새 링크"를 누르면 새 글자를 만든다. 예전 링크로는 더 들어올 수 없다
          token: renew || (turnOn && !current.token) ? randomBytes(24).toString('base64url') : undefined,
        });
        notifyShares(user.id);
        return send(res, 200, info());
      }

      // 이메일로 초대(주인만). 메일은 보내지 않는다: 그 이메일의 구글 계정으로 로그인하면 노트가 보인다
      if (what === 'members' && req.method === 'POST') {
        if (!isOwner) throw new HttpError(403, '노트의 주인만 초대할 수 있습니다.');
        if (!myEmail) throw new HttpError(400, '이메일이 없는 계정은 공유를 쓸 수 없습니다.');
        const { email, role } = await readJson(req);
        const clean = String(email ?? '').trim().toLowerCase();
        if (!EMAIL_RE.test(clean)) throw new HttpError(400, '이메일 주소를 확인해 주세요.');
        if (clean === myEmail) throw new HttpError(400, '자기 자신은 초대할 수 없습니다.');
        try {
          store.addMember(user.id, noteId, clean, role, 'invite');
        } catch (e) {
          throw new HttpError(400, e.message);
        }
        // 받은 사람에게 "초대가 왔다"고 알린다. 수락하기 전에는 노트 내용이 가지 않는다
        const invited = store.userByEmail(clean);
        if (invited) notifyShares(invited.id);
        notifyShares(user.id);
        return send(res, 200, info());
      }

      // 내보내기(주인) 또는 나가기(본인)
      if (what === 'members' && req.method === 'DELETE') {
        const { email } = await readJson(req);
        const clean = String(email ?? '').trim().toLowerCase();
        if (!isOwner && clean !== myEmail) throw new HttpError(403, '노트의 주인만 다른 사람을 내보낼 수 있습니다.');
        store.removeMember(access.ownerId, noteId, clean);
        const gone = store.userByEmail(clean);
        if (gone) {
          notifyShares(gone.id);
          // 그 노트를 보고 있던 연결은 방에서 내보낸다
          for (const ws of sockets.get(gone.id) ?? []) {
            if (ws.room === `${access.ownerId}:${noteId}`) leaveRoom(ws);
          }
        }
        notifyShares(access.ownerId);
        return send(res, 200, isOwner ? info() : { ok: true });
      }
      throw new HttpError(404, '없는 주소입니다.');
    }

    // 이메일로 받은 초대에 답하기. 수락해야 노트가 보인다
    const inviteRoute = /^\/api\/invites\/([A-Za-z0-9_.:-]{1,80})\/(accept|decline)$/.exec(url.pathname);
    if (inviteRoute && req.method === 'POST') {
      const user = await requireUser(req);
      limit(`share:${user.id}`, RATE.share);
      const [, noteId, answer] = inviteRoute;
      if (answer === 'accept') {
        const done = store.acceptInvite(user.id, noteId);
        if (!done) throw new HttpError(404, '그런 초대가 없습니다. 주인이 취소했을 수 있습니다.');
        notify(user.id, store.latest(user.id), '');
        notifyShares(done.ownerId);
        return send(res, 200, { noteId, role: done.role });
      }
      const ownerId = store.declineInvite(user.id, noteId);
      if (ownerId == null) throw new HttpError(404, '그런 초대가 없습니다. 주인이 취소했을 수 있습니다.');
      notifyShares(ownerId);
      notifyShares(user.id);
      return send(res, 200, { ok: true });
    }

    // 초대 링크로 들어가기. 로그인한 사람만, 링크가 켜져 있을 때만
    if (route === 'POST /api/join') {
      const user = await requireUser(req);
      limit(`share:${user.id}`, RATE.share);
      const { token } = await readJson(req);
      const share = typeof token === 'string' && token.length >= 16 ? store.shareByToken(token) : null;
      if (!share || !share.link_on || !store.ownsNote(share.owner_id, share.note_id)) {
        throw new HttpError(404, '쓸 수 없는 초대 링크입니다. 꺼졌거나 새 링크로 바뀌었을 수 있습니다.');
      }
      if (share.owner_id === user.id) return send(res, 200, { noteId: share.note_id, role: 'owner' });
      const email = store.emailOf(user.id);
      if (!email) throw new HttpError(400, '이메일이 없는 계정은 공유를 쓸 수 없습니다.');
      const existing = store.access(user.id, share.note_id);
      if (existing?.ownerId === share.owner_id) return send(res, 200, { noteId: share.note_id, role: existing.role }); // 이미 들어와 있다(권한은 그대로)
      try {
        store.addMember(share.owner_id, share.note_id, email, share.link_role, 'link');
      } catch (e) {
        throw new HttpError(400, e.message);
      }
      notify(user.id, store.latest(user.id), '');
      notifyShares(share.owner_id);
      return send(res, 200, { noteId: share.note_id, role: share.link_role });
    }

    if (route === 'POST /api/ws-ticket') {
      const user = await requireUser(req);
      // 토큰이 오래됐으면 새 토큰도 같이 준다(받은 쪽이 바꿔 저장한다). 그래서 쓰는 동안에는 로그인이 풀리지 않는다
      const fresh = await auth.renew((req.headers.authorization ?? '').slice(7));
      return send(res, 200, { ticket: auth.ticket(user.id), ...(fresh ? { token: fresh } : {}) });
    }

    // 계정 삭제: 서버에 있는 이 사람의 모든 것을 지운다. 실수로 부르지 않게 본인 이메일을 같이 보내야 한다
    // 모든 기기에서 로그아웃: 지금까지 만든 토큰을 모두 못 쓰게 한다(폰을 잃어버렸을 때)
    if (route === 'POST /api/logout-all') {
      const user = await requireUser(req);
      limit(`share:${user.id}`, RATE.share);
      store.invalidateSessions(user.id, Math.floor(Date.now() / 1000) + 1);
      for (const ws of sockets.get(user.id) ?? []) ws.close(4001, 'signed out');
      sockets.delete(user.id);
      return send(res, 200, { ok: true });
    }

    if (route === 'DELETE /api/me') {
      const user = await requireUser(req);
      limit(`share:${user.id}`, RATE.share);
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
    let rel;
    try {
      rel = decodeURIComponent(url.pathname);
    } catch {
      throw new HttpError(404, '없는 주소입니다.'); // 깨진 주소
    }
    if (rel.includes('\0')) throw new HttpError(404, '없는 주소입니다.');
    if (rel.endsWith('/')) rel += 'index.html';
    const file = path.join(publicDir, path.normalize(rel));
    if (!file.startsWith(path.resolve(publicDir) + path.sep)) throw new HttpError(404, '없는 주소입니다.'); // 폴더 밖으로 나가지 못하게
    try {
      if (!(await stat(file)).isFile()) throw new Error('not a file');
      let body = await readFile(file);
      const isPage = path.extname(file) === '.html';
      if (isPage) body = Buffer.from(await withVersions(body.toString('utf8')));
      res.writeHead(200, {
        ...SECURITY_HEADERS,
        ...(isPage ? { 'content-security-policy': csp(randomBytes(16).toString('base64'), String(req.headers.host ?? '')) } : {}),
        'content-type': MIME[path.extname(file)] ?? 'application/octet-stream',
        // 페이지는 매번 새로 받고, 지문이 붙은 파일(?v=…)은 내용이 바뀌면 주소가 바뀌니 오래 보관해도 된다
        // 글꼴 파일은 이름이 바뀌지 않는 한 내용도 같으므로 한 달 보관한다
        'cache-control': isPage ? 'no-store' : url.searchParams.has('v') ? 'public, max-age=31536000, immutable' : path.extname(file) === '.woff2' ? 'public, max-age=2592000' : 'no-cache',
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
      if (status === 429 && !res.headersSent) res.setHeader('retry-after', String(e.retryAfter ?? 60));
      if (!res.headersSent) send(res, status, { error: status === 500 ? '서버 오류입니다.' : e.message });
      else res.end();
    }
  });

  server.on('close', () => {
    closed = true;
    clearInterval(sttSweep);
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
      // 한 사람이 연결을 끝없이 열어 서버 메모리를 채우지 못하게: 한도를 넘으면 가장 오래된 것을 닫는다
      while (set.size >= MAX_SOCKETS_PER_USER) {
        const oldest = set.values().next().value;
        set.delete(oldest);
        oldest.close(4002, 'too many connections');
      }
      set.add(ws);
      ws.isAlive = true;
      ws.userId = userId;
      ws.connection = nextConnection++;
      ws.on('pong', () => (ws.isAlive = true));
      ws.on('message', (raw) => onSocketMessage(ws, raw)); // 저장할 것은 오지 않는다. "보고 있다"는 말만 온다
      ws.on('close', () => {
        leaveRoom(ws);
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
