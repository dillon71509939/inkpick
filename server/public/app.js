// 잉크픽 웹. 앱과 같은 서버를 들여다보는 또 하나의 창문이다.
//
// 흐름
//   1) 로그인해서 세션 토큰을 받는다.
//   2) 서버에서 레코드(노트, 획, 줄)를 받아 메모리에 둔다.           ← pull
//   3) 여기서 고친 것은 먼저 화면에 반영하고, 줄을 세워 서버로 보낸다.  ← push
//   4) WebSocket으로 "바뀌었다"는 알림이 오면 그 뒤 번호만 다시 받는다.
//
// 레코드의 내용(data)은 앱이 노트를 저장하는 모양과 같다.
//   note   { title, rowHeight, paper, subject(폴더 id), fav, doc, summary, createdAt, updatedAt, trashedAt }
//   folder { name, aliases, color }
//   stroke { c: 색(ARGB 정수), w: 굵기, t0: 시작 시각, r: 줄 번호(없어도 됨), p: [[x, y, 지난 시간], …] }
//   line   { t: 글, m: 사람이 고쳤는가(1/0), r: 고치기 전 인식 결과, x, y: 키보드로 쓴 줄의 자리 }

const $ = (id) => document.getElementById(id);
// 앱과 같은 색, 같은 굵기, 같은 종이 모양
const PEN_COLORS = [0xff1a1a1a, 0xff1f5fbf, 0xffc0392b, 0xff1e8a4c, 0xffe07b28, 0xff7a4fb5, 0xffd6408a, 0xff6b7280];
const HIGHLIGHTER_COLORS = [0x73ffe100, 0x735fe07a, 0x73ff7db6, 0x7362bbff, 0x73ffab45];
const PEN_WIDTHS = [[1.4, '매우 가늘게'], [2.2, '가늘게'], [3, '보통'], [4.5, '굵게'], [6.5, '매우 굵게']];
const PAPER_KINDS = [['lined', '줄'], ['lined_narrow', '좁은 줄'], ['lined_wide', '넓은 줄'], ['grid', '격자'],
  ['grid_narrow', '좁은 격자'], ['grid_wide', '넓은 격자'], ['dots', '점'], ['plain', '빈 페이지']];
const DRAWING_ROW = -1; // 글씨가 아닌 획(형광펜)의 줄 번호. 앱과 같은 약속
const DEVICE = 'web-' + Math.random().toString(36).slice(2, 8);

const state = {
  token: localStorage.getItem('inkpick.token') || '',
  user: null,
  since: 0,
  notes: new Map(), // id → data
  folders: new Map(), // id → data
  strokes: new Map(), // 노트 id → Map(획 id → data)
  lines: new Map(), // 노트 id → Map(줄 번호 → data)
  queue: [], // 서버로 보낼 레코드
  pending: new Set(), // 보내는 중인 레코드의 "kind/id" (서버에서 온 예전 값이 덮지 못하게)
  current: null, // 열려 있는 노트 id
  tool: 'pen',
  penColor: PEN_COLORS[0],
  hlColor: HIGHLIGHTER_COLORS[0],
  penWidth: Number(localStorage.getItem('inkpick.penWidth')) || 3,
  drawing: null, // 긋고 있는 획
  query: '',
  images: new Map(), // 노트 id → (그림 id → { x, y, w, h, src })
  recs: new Map(), // 노트 id → (녹음 id → { at, dur, title, segs, summary })
  extent: { w: 0, h: 0 }, // 끝까지 밀어서 더 펼친 종이 크기(이 노트를 보는 동안만)
  zoom: 1, // 종이를 보는 배율(0.25~4). 좌표는 늘 종이 기준이라 필기와 동기화에는 영향이 없다
  docTab: 'text', // 문서 칸에서 보는 것: 글(text) 또는 앱이 만든 AI 정리본(ai)
  sel: { lines: new Set(), strokes: new Set(), images: new Set() }, // 선택 도구로 고른 글 줄(줄 번호), 획(id), 그림(id)
  drag: null, // 끌고 있는 것: { kind: 'move' | 'marquee', … }
  doc: (() => { try { return (localStorage.getItem('inkpick.doc') ?? (innerWidth > 1080 ? '1' : '0')) === '1'; } catch { return false; } })(), // 문서를 옆에 펼쳤는가
  filter: 'all', // all | fav | trash | folder:<id>
  undo: [], // 되돌릴 수 있는 일들: { noteId, added: [[id, data]], removed: [[id, data]] }
  redo: [],
  erasing: null, // 지우개를 한 번 대고 지운 획들(뗄 때 한 묶음으로 되돌리기에 넣는다)
  sharedWithMe: new Map(), // 노트 id → { role: 'edit' | 'view', owner: { name, email } }  (남이 나와 공유한 노트)
  sharedByMe: new Map(), // 노트 id → { members, link }  (내가 공유한 노트)
  invites: [], // 받고 아직 답하지 않은 초대 { noteId, role, title, owner }
  lineBase: new Map(), // 줄 레코드 id → 서버가 마지막으로 알던 글(둘이 같은 줄을 고쳤을 때 합치는 기준)
  acked: new Map(), // "kind/id" → 내가 보낸 것에 서버가 매긴 번호(그보다 예전 값이 늦게 도착하면 버린다)
  peers: new Map(), // 연결 번호 → 같은 노트를 보고 있는 사람 { note, user, x, y, typing }
};

/** 이 노트에서 내 권한: 'owner' | 'edit' | 'view' */
const roleOf = (id) => state.sharedWithMe.get(id)?.role ?? 'owner';
const canEdit = (id) => roleOf(id) !== 'view' && !state.notes.get(id)?.trashedAt;

/**
 * 두 사람이 같은 글 줄을 동시에 고쳤을 때 합친다. 서버(src/db.js)의 merge3와 같은 규칙이다.
 * base: 고치기 전 글, theirs: 상대가 고친 글, mine: 내가 고친 글.
 * 서로 다른 곳을 고쳤으면 둘 다 넣고, 같은 글자를 다르게 고쳤을 때만 내 것이 이긴다.
 */
function merge3(base, theirs, mine) {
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

// ------------------------------------------------------------------ 서버와 말하기
async function api(method, url, body) {
  const res = await fetch(url, {
    method,
    headers: { 'content-type': 'application/json', ...(state.token ? { authorization: `Bearer ${state.token}` } : {}) },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const json = await res.json().catch(() => ({}));
  if (res.status === 401 && state.token) logout();
  if (!res.ok) throw new Error(json.error || `요청 실패 (${res.status})`);
  return json;
}

function setSync(stateName, text) {
  $('sync-state').dataset.state = stateName;
  $('sync-state').textContent = text;
}

const newId = () => crypto.randomUUID().replaceAll('-', '');

/** 고친 것을 줄 세운다. 같은 레코드가 이미 줄에 있으면 새것으로 바꾼다. */
function enqueue(record) {
  const key = `${record.kind}/${record.id}`;
  const at = state.queue.findIndex((r) => `${r.kind}/${r.id}` === key);
  if (at >= 0) state.queue[at] = record;
  else state.queue.push(record);
  state.pending.add(key);
  schedulePush();
}

let pushTimer = null;
let pushing = false;
function schedulePush(delay = 250) {
  clearTimeout(pushTimer);
  pushTimer = setTimeout(push, delay);
}

async function push() {
  if (pushing || state.queue.length === 0) return;
  pushing = true;
  // 한 번에 500개까지, 그림이 섞여 있으면 합쳐서 4MB쯤까지만 보낸다(요청 크기 제한)
  let bytes = 0;
  const batch = [];
  for (const r of state.queue.slice(0, 500)) {
    bytes += r.data?.src?.length ?? 200;
    if (batch.length && bytes > 4_000_000) break;
    batch.push(r);
  }
  try {
    // 글 줄은 "서버가 마지막으로 알던 글"(base)을 같이 보낸다. 그 사이 다른 사람이 고쳤으면 서버가 둘을 합친다
    const records = batch.map((r) => (r.kind === 'line' && !r.deleted ? { ...r, base: state.lineBase.get(r.id) ?? '' } : r));
    const { applied } = await api('POST', '/api/sync', { device: DEVICE, caps: ['image', 'rec'], records });
    for (const a of applied ?? []) state.acked.set(`${a.kind}/${a.id}`, a.seq);
    for (const r of batch) {
      // 이제 서버는 내가 보낸 글까지 알고 있다
      if (r.kind === 'line') r.deleted ? state.lineBase.delete(r.id) : state.lineBase.set(r.id, r.data.t ?? '');
    }
    // 보내는 동안 같은 레코드를 또 고쳤으면 그것은 줄에 남긴다
    state.queue = state.queue.filter((r) => !batch.includes(r));
    for (const r of batch) {
      const key = `${r.kind}/${r.id}`;
      if (!state.queue.some((q) => `${q.kind}/${q.id}` === key)) state.pending.delete(key);
    }
    setSync('ok', '저장됨');
    // 글 줄은 서버가 다른 사람의 것과 합쳤을 수 있으니 결과를 받아 온다
    if (batch.some((r) => r.kind === 'line')) pull();
  } catch (e) {
    const full = e.message.includes('저장 공간');
    setSync('off', full ? '저장 공간이 가득 참' : '저장 대기 중');
    $('sync-state').title = e.message;
    schedulePush(full ? 30000 : 3000); // 끊겼으면 조금 뒤에 다시. 가득 찼으면 천천히(노트를 지우면 풀린다)
  } finally {
    pushing = false;
    if (state.queue.length) schedulePush();
  }
}

let pullWork = null; // 받는 중이면 그 일의 약속
let pullAgain = false;
/**
 * 서버에서 새로 생긴 것을 받아 온다. 이미 받는 중이면 끝난 뒤 한 번 더 받는다.
 * 돌려주는 약속은 "그 사이 요청된 것까지 모두 받았을 때" 끝난다(초대를 수락한 뒤 노트가 왔는지 기다릴 때 쓴다).
 */
function pull() {
  if (pullWork) {
    pullAgain = true;
    return pullWork;
  }
  pullWork = (async () => {
    do {
      pullAgain = false;
      await pullOnce();
    } while (pullAgain);
  })().finally(() => (pullWork = null));
  return pullWork;
}

async function pullOnce() {
  try {
    for (;;) {
      const { records, more, shares } = await api('GET', `/api/sync?since=${state.since}&limit=1000&caps=image,rec`);
      for (const r of records) {
        applyRemote(r);
        state.since = Math.max(state.since, r.seq);
      }
      if (shares) applyShares(shares);
      if (!more) break;
    }
    setSync('ok', state.queue.length ? '저장 중' : '저장됨');
    renderList();
    renderNote();
  } catch (e) {
    setSync('off', '연결 끊김');
  }
}

/** 공유 상태를 반영한다. 더는 공유받지 않는 노트는 화면에서 치운다. */
function applyShares(shares) {
  const withMe = new Map(shares.withMe.map((s) => [s.noteId, s]));
  for (const id of state.sharedWithMe.keys()) {
    if (withMe.has(id)) continue;
    state.notes.delete(id);
    state.strokes.delete(id);
    state.lines.delete(id);
    state.images.delete(id);
    state.recs.delete(id);
    state.queue = state.queue.filter((r) => r.id !== id && r.noteId !== id); // 보내려던 것도 버린다
    if (state.current === id) {
      state.current = null;
      $('app').dataset.view = 'list';
      $('share').close();
      setTimeout(() => alert('이 노트의 공유가 끝났습니다.'), 0);
    }
  }
  state.sharedWithMe = withMe;
  state.sharedByMe = new Map(shares.byMe.map((s) => [s.noteId, s]));
  state.invites = shares.invites ?? [];
  renderInvites();
}

/** 받은 초대를 목록 위에 보여 준다. 수락해야 노트가 목록에 들어온다. */
function renderInvites() {
  $('invites').replaceChildren(
    ...state.invites.map((inv) => {
      const card = document.createElement('div');
      card.className = 'invite';
      const who = document.createElement('span');
      who.textContent = `${inv.owner.name || inv.owner.email}님의 초대 · ${inv.role === 'view' ? '보기만' : '편집'}`;
      const title = document.createElement('b');
      title.textContent = inv.title || '(제목 없음)';
      const row = document.createElement('div');
      row.className = 'row';
      const answer = (label, what, primary) => {
        const b = document.createElement('button');
        b.textContent = label;
        if (primary) b.className = 'primary';
        b.onclick = async () => {
          for (const x of row.children) x.disabled = true;
          try {
            await api('POST', `/api/invites/${inv.noteId}/${what}`);
            await pull();
            if (what === 'accept' && state.notes.has(inv.noteId)) openNote(inv.noteId);
          } catch (e) {
            alert(e.message);
            await pull(); // 주인이 그 사이 취소했으면 목록에서 사라진다
          }
        };
        return b;
      };
      row.append(answer('수락', 'accept', true), answer('거절', 'decline', false));
      card.append(who, title, row);
      return card;
    }),
  );
}

/** 서버에서 온 레코드 하나를 메모리에 반영한다. */
function applyRemote(r) {
  if (state.pending.has(`${r.kind}/${r.id}`)) return; // 내가 방금 고친 것이 곧 올라간다
  if (r.seq < (state.acked.get(`${r.kind}/${r.id}`) ?? 0)) return; // 내가 보낸 것보다 예전 값이 늦게 왔다
  if (r.kind === 'note') {
    if (r.deleted) {
      state.notes.delete(r.id);
      state.strokes.delete(r.id);
      state.lines.delete(r.id);
      state.images.delete(r.id);
      state.recs.delete(r.id);
      if (state.current === r.id) state.current = null;
    } else state.notes.set(r.id, r.data);
  } else if (r.kind === 'folder') {
    if (r.deleted) state.folders.delete(r.id);
    else state.folders.set(r.id, r.data);
  } else if (r.kind === 'stroke' && r.noteId) {
    const map = bucket(state.strokes, r.noteId);
    if (r.deleted) map.delete(r.id);
    else map.set(r.id, r.data);
  } else if (r.kind === 'image' && r.noteId) {
    const map = bucket(state.images, r.noteId);
    if (r.deleted) map.delete(r.id);
    else if (isImageData(r.data)) map.set(r.id, r.data);
  } else if (r.kind === 'rec' && r.noteId) {
    const map = bucket(state.recs, r.noteId);
    if (r.deleted) map.delete(r.id);
    else if (r.data && Array.isArray(r.data.segs)) map.set(r.id, r.data);
  } else if (r.kind === 'line' && r.noteId) {
    const map = bucket(state.lines, r.noteId);
    const row = Number(r.id.slice(r.id.lastIndexOf(':') + 1));
    const before = state.lineBase.get(r.id) ?? '';
    if (r.deleted) {
      map.delete(row);
      state.lineBase.delete(r.id);
    } else {
      map.set(row, r.data);
      state.lineBase.set(r.id, r.data.t ?? '');
      if (r.noteId === state.current) rebaseTyping(row, before, r.data.t ?? '');
    }
  }
}

function bucket(map, key) {
  let inner = map.get(key);
  if (!inner) map.set(key, (inner = new Map()));
  return inner;
}

let socket = null;
let retry = 0;
async function connect() {
  try {
    const { ticket, token } = await api('POST', '/api/ws-ticket');
    if (token) {
      // 서버가 로그인을 연장해 줬다: 새 토큰으로 바꿔 둔다(쓰는 동안에는 로그인이 풀리지 않는다)
      state.token = token;
      localStorage.setItem('inkpick.token', token);
    }
    const ws = new WebSocket(`${location.protocol === 'https:' ? 'wss' : 'ws'}://${location.host}/ws?ticket=${ticket}`);
    socket = ws;
    ws.onopen = () => {
      retry = 0;
      sendPresence(true); // 다시 붙었으면 지금 보고 있는 노트를 다시 알린다
    };
    ws.onmessage = (e) => {
      const msg = JSON.parse(e.data);
      if (msg.type === 'presence') return void onPresence(msg);
      if (msg.type === 'stt') return void checkRecJobs(); // 맡긴 녹음 변환이 끝났다
      if (msg.type === 'shares') return void pull(); // 초대받았거나, 내보내졌거나, 누가 들어왔다
      if (msg.latest > state.since && msg.device !== DEVICE) pull();
      else if (msg.type === 'hello') pull();
    };
    ws.onclose = () => {
      state.peers.clear();
      renderPeers();
      if (socket !== ws || !state.token) return;
      setSync('off', '다시 연결 중');
      setTimeout(connect, Math.min(15000, 1000 * 2 ** retry++)); // 점점 간격을 늘려 다시 붙는다
    };
  } catch (e) {
    if (state.token) setTimeout(connect, Math.min(15000, 1000 * 2 ** retry++));
  }
}

// ------------------------------------------------------------------ 로그인
async function boot() {
  const config = await api('GET', '/api/config').catch(() => ({}));
  if (state.token) {
    try {
      const me = await api('GET', '/api/me');
      return enter(me.user);
    } catch {
      /* 토큰이 만료됐다: 아래에서 로그인 화면을 보인다 */
    }
  }
  $('login').hidden = false;
  if (config.devLogin) {
    $('dev-login').hidden = false;
    $('dev-login').onsubmit = async (e) => {
      e.preventDefault();
      await signIn('/api/auth/dev', { name: $('dev-name').value });
    };
  }
  if (config.googleClientId) {
    const script = document.createElement('script');
    script.src = 'https://accounts.google.com/gsi/client';
    script.onload = () => {
      google.accounts.id.initialize({
        client_id: config.googleClientId,
        callback: (res) => signIn('/api/auth/google', { idToken: res.credential }),
      });
      google.accounts.id.renderButton($('google-button'), { theme: 'outline', size: 'large', locale: 'ko' });
    };
    script.onerror = () => ($('login-error').textContent = '구글 로그인 버튼을 불러오지 못했습니다.');
    document.head.append(script);
  } else if (!config.devLogin) {
    $('login-error').textContent = '서버에 구글 로그인이 아직 설정되지 않았습니다.';
  }
}

async function signIn(url, body) {
  $('login-error').textContent = '';
  try {
    const { token, user } = await api('POST', url, body);
    state.token = token;
    localStorage.setItem('inkpick.token', token);
    enter(user);
  } catch (e) {
    $('login-error').textContent = e.message;
  }
}

// 초대 링크(/?join=…)로 왔으면 그 글자를 기억해 두고 주소창에서는 지운다(로그인하는 동안에도 잃지 않게)
{
  const token = new URLSearchParams(location.search).get('join');
  if (token) {
    sessionStorage.setItem('inkpick.join', token);
    history.replaceState(null, '', location.pathname);
  }
}

/** 이름의 첫 글자(동그란 표시에 쓴다). */
const initialOf = (user) => [...(user?.name || user?.email || '?').trim()][0]?.toUpperCase() ?? '?';

async function enter(user) {
  state.user = user;
  $('login').hidden = true;
  $('app').hidden = false;
  $('who').textContent = user.email || '';
  $('who-name').textContent = user.name || (user.email || '').split('@')[0];
  $('avatar').textContent = initialOf(user);
  connect();
  loadSttInfo();
  watchRecJobs();
  const token = sessionStorage.getItem('inkpick.join');
  sessionStorage.removeItem('inkpick.join');
  if (!token) return void pull();
  try {
    const { noteId } = await api('POST', '/api/join', { token });
    await pull();
    if (state.notes.has(noteId)) openNote(noteId);
  } catch (e) {
    await pull();
    alert(e.message);
  }
}

function logout() {
  state.token = '';
  localStorage.removeItem('inkpick.token');
  socket?.close();
  location.reload();
}

// ------------------------------------------------------------------ 노트 목록
/** 지금 고른 보기(전체·즐겨찾기·폴더·휴지통)에 드는 노트들 */
function shownNotes() {
  const f = state.filter;
  return [...state.notes.entries()].filter(([id, n]) => {
    if (f === 'trash') return !!n.trashedAt && !state.sharedWithMe.has(id);
    if (n.trashedAt) return false;
    if (f === 'shared') return state.sharedWithMe.has(id) || state.sharedByMe.has(id);
    if (f === 'fav') return !!n.fav;
    if (f === 'none') return !n.subject || !state.folders.has(n.subject);
    if (f.startsWith('folder:')) return n.subject === f.slice(7);
    return true;
  });
}

/** select에 고를 것들을 채운다. 내용이 그대로면 건드리지 않는다(펼쳐 놓은 목록이 닫히지 않게). */
function fillSelect(el, options, value) {
  const key = JSON.stringify(options);
  if (el.dataset.key !== key) {
    el.dataset.key = key;
    el.replaceChildren(...options.map(([v, label]) => new Option(label, v)));
  }
  el.value = value;
  if (el.value !== value) el.value = options[0]?.[0] ?? '';
}

const folderList = () => [...state.folders.entries()].sort((a, b) => (a[1].name || '').localeCompare(b[1].name || '', 'ko'));

const NAV_ICONS = {
  all: '<rect x="5" y="3.5" width="14" height="17" rx="2.5"/><path d="M9 8.5h6M9 12h6M9 15.5h3.5"/>',
  fav: '<path d="M12 4l2.4 5 5.4.7-4 3.8 1 5.4L12 16.3 7.2 18.9l1-5.4-4-3.8 5.4-.7z"/>',
  shared: '<circle cx="9" cy="9" r="3"/><path d="M3.5 19a5.5 5.5 0 0111 0"/><circle cx="17" cy="10" r="2.3"/><path d="M16 14.6a4.4 4.4 0 014.6 4.4"/>',
  none: '<path d="M4 7.5a2 2 0 012-2h3.5l2 2H18a2 2 0 012 2V17a2 2 0 01-2 2H6a2 2 0 01-2-2z" stroke-dasharray="2.5 2.5"/>',
  trash: '<path d="M5 7h14M10 7V5h4v2M7 7l1 12h8l1-12"/>',
};

/** 왼쪽 길잡이: 전체·즐겨찾기·공유·폴더·휴지통. 고른 것은 형광펜을 그은 것처럼 보인다. */
function renderFilter() {
  const live = [...state.notes.entries()].filter(([, n]) => !n.trashedAt);
  const count = (test) => live.filter(([id, n]) => test(n, id)).length;
  const shared = (n, id) => state.sharedWithMe.has(id) || state.sharedByMe.has(id);
  const items = [
    ['all', '모든 노트', count(() => true)],
    ['fav', '즐겨찾기', count((n) => n.fav)],
    ['shared', '공유 노트', count(shared)],
    null,
    ...folderList().map(([id, f]) => [`folder:${id}`, f.name || '(이름 없음)', count((n) => n.subject === id), f.color]),
    ['none', '폴더 없음', count((n) => !n.subject || !state.folders.has(n.subject))],
    null,
    ['trash', '휴지통', [...state.notes.entries()].filter(([id, n]) => n.trashedAt && !state.sharedWithMe.has(id)).length],
  ];
  if (!items.some((it) => it && it[0] === state.filter)) state.filter = 'all'; // 보던 폴더가 지워졌다
  $('filters').replaceChildren(
    ...items.map((it) => {
      const li = document.createElement('li');
      if (!it) return (li.className = 'sep'), li;
      const [value, label, n, color] = it;
      const b = document.createElement('button');
      b.dataset.filter = value;
      b.setAttribute('aria-current', String(value === state.filter));
      if (value.startsWith('folder:')) {
        const dot = document.createElement('span');
        dot.className = 'dot';
        if (color) dot.style.background = css((color | 0xff000000) >>> 0);
        b.append(dot);
      }
      const icon = NAV_ICONS[value.startsWith('folder:') ? '' : value];
      if (icon) b.insertAdjacentHTML('beforeend', `<svg viewBox="0 0 24 24" aria-hidden="true">${icon}</svg>`); // 아이콘은 코드에 적어 둔 그림만 쓴다
      const name = document.createElement('span');
      name.className = 'name';
      name.textContent = label;
      const c = document.createElement('span');
      c.className = 'count';
      c.textContent = n || '';
      b.append(name, c);
      b.onclick = () => ((state.filter = value), renderList());
      li.append(b);
      return li;
    }),
  );
  $('list-title').replaceChildren(items.find((it) => it && it[0] === state.filter)[1]);
}

function noteText(id) {
  const lines = state.lines.get(id);
  if (!lines) return '';
  return [...lines.entries()].sort((a, b) => a[0] - b[0]).map(([, l]) => (l.t || '').trim()).filter(Boolean).join(' ');
}

/** 이 노트의 녹음에서 한 말(제목, 요약, 글). 찾기에서 녹음 내용으로도 노트를 찾게 한다. */
function recText(id) {
  const recs = state.recs.get(id);
  if (!recs?.size) return '';
  return [...recs.values()].map((r) => `${r.title || ''} ${r.summary || ''} ${(r.segs || []).map((g) => g.t).join(' ')}`).join(' ');
}

/** [text]에서 [q]가 나온 곳을 형광펜으로 칠해 [el]에 넣는다. 글은 항상 글자로만 넣는다(HTML로 해석하지 않는다). */
function putMarked(el, text, q) {
  const at = q ? text.toLowerCase().indexOf(q) : -1;
  if (at < 0) return void el.append(text);
  const start = Math.max(0, at - 14);
  const mark = document.createElement('mark');
  mark.textContent = text.slice(at, at + q.length);
  el.append((start ? '…' : '') + text.slice(start, at), mark, text.slice(at + q.length));
}

/** 목록에 넣을 작은 종이 그림. 필기와 글 줄의 모양만 보인다. 내용이 그대로면 다시 그리지 않는다. */
const thumbs = new Map();
function thumbOf(id, note) {
  const strokes = state.strokes.get(id);
  const lines = state.lines.get(id);
  const key = [isDark() ? 'd' : 'l', strokes?.size || 0, [...(strokes?.keys() || [])].pop() || '', lines?.size || 0, note.rowHeight || 64, note.updatedAt || 0, state.images.get(id)?.size || 0].join(':');
  const had = thumbs.get(id);
  if (had?.key === key) return had.canvas;
  const W = 46, H = 60, ratio = 2;
  const canvas = had?.canvas || document.createElement('canvas');
  canvas.className = 'thumb';
  canvas.width = W * ratio;
  canvas.height = H * ratio;
  canvas.setAttribute('aria-hidden', 'true');
  const c = canvas.getContext('2d');
  const scale = (W / 620) * ratio; // 종이의 왼쪽 위 620px쯤을 담는다
  c.setTransform(1, 0, 0, 1, 0, 0);
  c.clearRect(0, 0, canvas.width, canvas.height);
  c.setTransform(scale, 0, 0, scale, 0, 0);
  c.lineCap = c.lineJoin = 'round';
  for (const st of strokes?.values() || []) {
    if (!st.p?.length) continue;
    c.strokeStyle = ink(st.c);
    c.lineWidth = Math.max(st.w, 1.2 / scale);
    c.beginPath();
    c.moveTo(st.p[0][0], st.p[0][1]);
    for (let i = 1; i < st.p.length; i += 2) c.lineTo(st.p[i][0], st.p[i][1]);
    c.stroke();
  }
  // 그림은 자리만 옅게
  c.fillStyle = '#cfd8e6';
  for (const im of state.images.get(id)?.values() || []) c.fillRect(im.x, im.y, im.w, im.h);
  // 키보드로 쓴 줄은 글자 대신 막대로
  c.fillStyle = '#9aa5b8';
  for (const l of lines?.values() || []) {
    if (l.x == null || l.y == null || !(l.t || '').trim()) continue;
    c.fillRect(l.x, l.y + 8, Math.min(520, 60 + l.t.length * 14), 14);
  }
  thumbs.set(id, { key, canvas });
  return canvas;
}

function renderList() {
  renderFilter();
  const q = state.query.trim().toLowerCase();
  const list = shownNotes()
    .filter(([id, n]) => !q || (n.title || '').toLowerCase().includes(q) || noteText(id).toLowerCase().includes(q) || recText(id).toLowerCase().includes(q))
    .sort((a, b) => (b[1].updatedAt || 0) - (a[1].updatedAt || 0));
  const small = document.createElement('small');
  small.textContent = q ? `"${state.query.trim()}" ${list.length}개` : `${list.length}개`;
  $('list-title').append(small);
  $('list-empty').hidden = list.length > 0;
  $('list-empty').textContent = q
    ? '찾는 글이 든 노트가 없습니다. 제목과 문서의 글에서 찾습니다.'
    : state.filter === 'trash' ? '휴지통이 비어 있습니다.'
    : state.filter === 'all' ? '아직 노트가 없습니다. 왼쪽 위의 "새 노트"로 시작하세요.'
    : '여기에는 아직 노트가 없습니다.';
  const ul = $('notes');
  // 고친 날로 묶는다: 오늘, 어제, 지난 7일, 그 전. 찾는 중에는 묶지 않는다
  const day0 = new Date().setHours(0, 0, 0, 0);
  const bucketOf = (t) => (!t ? '이전' : t >= day0 ? '오늘' : t >= day0 - 864e5 ? '어제' : t >= day0 - 6 * 864e5 ? '지난 7일' : '이전');
  let lastBucket = null;
  ul.replaceChildren(
    ...list.flatMap(([id, n]) => {
      const out = [];
      const when = q ? null : bucketOf(n.updatedAt);
      if (when && when !== lastBucket && list.length > 3) {
        const head = document.createElement('li');
        head.className = 'when';
        head.textContent = when;
        out.push(head);
      }
      lastBucket = when;
      const li = document.createElement('li');
      const button = document.createElement('button');
      button.setAttribute('aria-current', String(id === state.current));
      const t = document.createElement('span');
      t.className = 't';
      if (n.fav) {
        const star = document.createElement('span');
        star.className = 'star';
        star.textContent = '★';
        star.setAttribute('aria-label', '즐겨찾기');
        t.append(star);
      }
      putMarked(t, n.title || '제목 없는 노트', q);
      const s = document.createElement('span');
      s.className = 's';
      const body = (n.summary || noteText(id)).replace(/(^|\s)(#{1,3}|[-*>]|\[[ xX]\])(?=\s)/g, '$1').replace(/\*\*|`/g, '').trim();
      putMarked(s, body || (state.strokes.get(id)?.size ? '손으로 쓴 필기' : '빈 노트'), q);
      const m = document.createElement('span');
      m.className = 'm';
      m.append(n.updatedAt ? new Date(n.updatedAt).toLocaleDateString('ko-KR', { month: 'long', day: 'numeric' }) : '');
      if (state.sharedWithMe.has(id) || state.sharedByMe.has(id)) {
        const badge = document.createElement('span');
        badge.className = 'badge';
        badge.textContent = state.sharedWithMe.has(id) ? '공유받음' : '공유 중';
        m.append(badge);
      }
      const recCount = state.recs.get(id)?.size ?? 0;
      if (recCount) {
        // 녹음이 있는 노트 표시
        const tag = document.createElement('span');
        tag.className = 'tag';
        tag.title = `녹음 ${recCount}개`;
        tag.insertAdjacentHTML('beforeend', '<svg viewBox="0 0 24 24" aria-hidden="true"><rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5 11a7 7 0 0014 0M12 18v3"/></svg>'); // 코드에 적어 둔 그림
        tag.append(String(recCount));
        m.append(tag);
      }
      button.append(thumbOf(id, n), t, s, m);
      button.onclick = () => openNote(id);
      // 노트마다의 메뉴: … 단추를 누르거나 노트를 오른쪽 단추로 누른다
      const more = document.createElement('button');
      more.className = 'more';
      more.textContent = '⋯';
      more.setAttribute('aria-label', `${n.title || '제목 없는 노트'} 메뉴`);
      more.title = '노트 메뉴 (오른쪽 단추로 눌러도 됩니다)';
      more.onclick = (e) => {
        const r = more.getBoundingClientRect();
        showNoteMenu(id, r.left, r.bottom + 4);
        e.stopPropagation();
      };
      li.oncontextmenu = (e) => {
        e.preventDefault();
        showNoteMenu(id, e.clientX, e.clientY);
      };
      li.append(button, more);
      out.push(li);
      return out;
    }),
  );
}

function openNote(id) {
  state.current = id;
  clearSel();
  state.drag = null;
  $('app').dataset.view = id ? 'note' : 'list';
  state.peers.clear();
  renderPeers();
  sendPresence(true);
  renderList();
  renderNote(true);
}

/** 노트의 정보(제목 등)를 고치고 서버로 보낸다. 고친 시각도 같이 바꾼다. */
function touchNote(id, change = {}) {
  const note = { ...(state.notes.get(id) || {}), ...change, updatedAt: Date.now() };
  state.notes.set(id, note);
  enqueue({ kind: 'note', id, data: note });
  renderList();
  if (id === state.current) renderMeta();
}

// ------------------------------------------------------------------ 종이 그리기
const paper = $('paper');
const ctx = paper.getContext('2d');
const rowHeightOf = (id) => state.notes.get(id)?.rowHeight || 64;
const css = (argb) => `rgba(${(argb >> 16) & 255},${(argb >> 8) & 255},${argb & 255},${((argb >>> 24) & 255) / 255})`;
const isHighlighter = (s) => ((s.c >>> 24) & 255) < 255;
/** 지금 어두운 화면인가(설정에서 골랐거나, 자동이고 기기가 어두운 모드) */
const isDark = () => {
  const t = document.documentElement.dataset.theme;
  return t === 'dark' || (t !== 'light' && matchMedia('(prefers-color-scheme: dark)').matches);
};
/**
 * 화면에 그릴 때의 획 색. 어두운 화면에서는 종이도 어두우므로 검정에 가까운 펜은 밝게 바꿔 그린다.
 * 저장된 색은 그대로다(밝은 화면이나 앱에서는 원래 검정으로 보인다). 앱의 노트 다크 모드와 같은 방식.
 */
const ink = (argb) => {
  if (!isDark() || ((argb >>> 24) & 255) < 255) return css(argb);
  const r = (argb >> 16) & 255, g = (argb >> 8) & 255, b = argb & 255;
  return 0.299 * r + 0.587 * g + 0.114 * b < 70 ? '#e8ecf4' : css(argb);
};
const PAPER = () => (isDark() ? { bg: '#161b23', rule: '#2a3342', dot: '#3b4658', hold: '#252d3a' } : { bg: '#fcfcf8', rule: '#dde3ea', dot: '#b9c2cf', hold: '#e9edf3' });

function renderNote(resetScroll = false) {
  const id = state.current;
  const note = id ? state.notes.get(id) : null;
  $('empty').hidden = !!note;
  $('note').hidden = !note;
  for (const d of [$('more'), $('new-menu')]) d.open = false;
  if (!note) return;
  if (document.activeElement !== $('title')) $('title').value = note.title || '';
  // 휴지통의 노트는 보기만 하고, 되살린 뒤에 고친다
  $('note').dataset.trashed = String(!!note.trashedAt);
  $('trash-bar').hidden = !note.trashedAt;
  // 공유받은 노트: 폴더·즐겨찾기·삭제는 주인의 것이라 숨기고, 보기 권한이면 도구도 숨긴다
  const guest = state.sharedWithMe.get(id);
  $('note').dataset.guest = String(!!guest);
  $('note').dataset.readonly = String(!canEdit(id));
  $('shared-bar').hidden = !guest;
  if (guest) {
    $('shared-bar').textContent = `${guest.owner.name || guest.owner.email}님이 공유한 노트 · ${guest.role === 'view' ? '보기만 할 수 있습니다' : '같이 고칠 수 있습니다'}`;
  }
  $('open-share').hidden = !!note.trashedAt;
  $('title').readOnly = !canEdit(id);
  $('fav').textContent = note.fav ? '★' : '☆';
  $('fav').setAttribute('aria-pressed', String(!!note.fav));
  fillSelect($('folder'), [['', '폴더 없음'], ...folderList().map(([fid, f]) => [fid, f.name || '(이름 없음)'])], note.subject || '');
  fillSelect($('paper-kind'), PAPER_KINDS, note.paper || 'lined');
  renderMeta();
  $('note').dataset.doc = String(state.doc);
  $('toggle-doc').setAttribute('aria-pressed', String(state.doc));
  renderUndo();
  drawPaper();
  renderTyped();
  renderLines();
  if (resetScroll) {
    state.extent = { w: 0, h: 0 };
    $('paper-wrap').scrollTo(0, 0);
    drawPaper();
  }
}

/** 제목 아래의 정보 줄: 폴더, 고친 때, 글과 그림의 양, 공유 상태. */
function renderMeta() {
  const id = state.current;
  const note = state.notes.get(id);
  if (!note) return;
  const chip = (text, on = false) => {
    const s = document.createElement('span');
    s.textContent = text;
    if (on) s.className = 'on';
    return s;
  };
  const out = [];
  const folder = state.folders.get(note.subject);
  if (folder) out.push(chip(folder.name || '폴더'));
  if (note.updatedAt) out.push(chip(`${new Date(note.updatedAt).toLocaleString('ko-KR', { month: 'long', day: 'numeric', hour: 'numeric', minute: '2-digit' })} 수정`));
  const lines = [...(state.lines.get(id)?.values() || [])].filter((l) => (l.t || '').trim()).length;
  if (lines) out.push(chip(`글 ${lines}줄`));
  const pics = state.images.get(id)?.size || 0;
  if (pics) out.push(chip(`그림 ${pics}장`));
  const mine = state.sharedByMe.get(id);
  if (state.sharedWithMe.has(id)) out.push(chip('공유받은 노트', true));
  else if (mine) out.push(chip(mine.members ? `${mine.members}명과 공유 중` : '링크 공유 중', true));
  $('meta').replaceChildren(...out);
}

function drawPaper() {
  const id = state.current;
  if (!id) return;
  const wrap = $('paper-wrap');
  const rowH = rowHeightOf(id);
  const strokes = [...(state.strokes.get(id)?.values() || [])];
  if (state.drawing) strokes.push(state.drawing);
  // 종이 크기: 필기가 있는 곳보다 넉넉하게, 화면보다 작지 않게
  let maxX = 0;
  let maxY = 0;
  for (const s of strokes) for (const p of s.p) (maxX = Math.max(maxX, p[0])), (maxY = Math.max(maxY, p[1]));
  for (const l of state.lines.get(id)?.values() || []) if (l.y != null) maxY = Math.max(maxY, l.y);
  for (const im of state.images.get(id)?.values() || []) (maxX = Math.max(maxX, im.x + im.w)), (maxY = Math.max(maxY, im.y + im.h));
  // 종이 크기: 쓴 곳, 보이는 곳(줄여 보면 그만큼 넓다), 끝까지 밀어서 펼친 곳 가운데 가장 큰 것
  const z = state.zoom;
  const ext = state.extent;
  const width = Math.max(Math.ceil(wrap.clientWidth / z), Math.ceil(maxX + 80), ext.w);
  const height = Math.max(Math.ceil(wrap.clientHeight / z), Math.ceil(maxY / rowH + 6) * rowH, ext.h);
  const stage = $('zoom-stage');
  stage.style.width = width + 'px';
  stage.style.height = height + 'px';
  stage.style.transform = z === 1 ? '' : `scale(${z})`;
  $('zoom-box').style.width = Math.max(wrap.clientWidth, Math.floor(width * z)) + 'px';
  $('zoom-box').style.height = Math.max(wrap.clientHeight, Math.floor(height * z)) + 'px';
  // 그림판은 보이는 곳만큼만 만든다. 스크롤한 만큼 밀고 배율만큼 키워서 그 자리의 종이를 그린다
  const dpr = window.devicePixelRatio || 1;
  const vw = wrap.clientWidth, vh = wrap.clientHeight;
  if (paper.width !== Math.round(vw * dpr) || paper.height !== Math.round(vh * dpr)) {
    paper.width = Math.round(vw * dpr);
    paper.height = Math.round(vh * dpr);
    paper.style.width = vw + 'px';
    paper.style.height = vh + 'px';
  }
  const sx = wrap.scrollLeft, sy = wrap.scrollTop;
  ctx.setTransform(dpr * z, 0, 0, dpr * z, -sx * dpr, -sy * dpr);
  // 지금 보이는 종이의 범위(종이 좌표)
  const vx0 = sx / z, vy0 = sy / z, vx1 = (sx + vw) / z, vy1 = (sy + vh) / z;
  const paperColors = PAPER();
  ctx.fillStyle = paperColors.bg;
  ctx.fillRect(vx0, vy0, vx1 - vx0, vy1 - vy0);
  ctx.strokeStyle = paperColors.rule;
  ctx.lineWidth = 1 / z; // 줄여도 키워도 화면에서는 한 줄 굵기
  // 종이 모양(앱과 같은 이름): 줄·좁은 줄·넓은 줄 / 격자·좁은 격자·넓은 격자 / 점 / 빈 페이지
  const kind = state.notes.get(state.current)?.paper || 'lined';
  const hLines = (gap) => {
    for (let y = Math.max(gap, Math.floor(vy0 / gap) * gap); y < vy1; y += gap) (ctx.moveTo(vx0, y + 0.5), ctx.lineTo(vx1, y + 0.5));
  };
  const vLines = (gap) => {
    for (let x = Math.max(gap, Math.floor(vx0 / gap) * gap); x < vx1; x += gap) (ctx.moveTo(x + 0.5, vy0), ctx.lineTo(x + 0.5, vy1));
  };
  ctx.beginPath();
  if (kind === 'lined') hLines(rowH);
  else if (kind === 'lined_narrow') hLines(rowH / 2);
  else if (kind === 'lined_wide') hLines(rowH * 2);
  else if (kind === 'grid') (hLines(rowH / 2), vLines(rowH / 2));
  else if (kind === 'grid_narrow') (hLines(rowH / 4), vLines(rowH / 4));
  else if (kind === 'grid_wide') (hLines(rowH), vLines(rowH));
  ctx.stroke();
  if (kind === 'dots') {
    ctx.fillStyle = paperColors.dot;
    const gap = rowH / 2;
    if (z >= 0.4) for (let y = Math.max(gap, Math.floor(vy0 / gap) * gap); y < vy1; y += gap) for (let x = Math.max(gap, Math.floor(vx0 / gap) * gap); x < vx1; x += gap) ctx.fillRect(x - 1, y - 1, 2, 2);
  }
  // 끌어 옮기는 중인 획은 옮겨질 자리에 흐리게 그린다
  const [mdx, mdy] = dragDelta();
  // 그림은 종이 바로 위, 필기 아래에 놓인다
  for (const [iid, im] of state.images.get(id) || []) {
    const el = pictureOf(iid, im.src);
    const moving = state.sel.images.has(iid) && (mdx || mdy);
    const box = state.drag?.kind === 'resize' && state.drag.id === iid ? state.drag.now : im;
    if (el.complete && el.naturalWidth) {
      ctx.globalAlpha = moving ? 0.6 : 1;
      ctx.drawImage(el, box.x + (moving ? mdx : 0), box.y + (moving ? mdy : 0), box.w, box.h);
      ctx.globalAlpha = 1;
    } else {
      ctx.fillStyle = paperColors.hold; // 아직 읽는 중이면 자리만 표시
      ctx.fillRect(box.x, box.y, box.w, box.h);
    }
  }
  const all = state.strokes.get(id);
  movingStrokes = mdx || mdy ? { set: new Set([...state.sel.strokes].map((sid) => all?.get(sid)).filter(Boolean)), dx: mdx, dy: mdy } : null;
  // 형광펜을 먼저(글씨 아래에), 그 위에 펜
  for (const s of strokes) if (isHighlighter(s)) drawStroke(s);
  for (const s of strokes) if (!isHighlighter(s)) drawStroke(s);
  movingStrokes = null;
}

let movingStrokes = null; // 끄는 중인 획들과 그 거리: { set, dx, dy }
function drawStroke(s) {
  if (movingStrokes?.set.has(s)) {
    const { dx, dy } = movingStrokes;
    const held = movingStrokes;
    movingStrokes = null;
    ctx.save();
    ctx.translate(dx, dy);
    ctx.globalAlpha = 0.6;
    drawStroke(s);
    ctx.restore();
    movingStrokes = held;
    return;
  }
  const p = s.p;
  if (!p.length) return;
  ctx.strokeStyle = ctx.fillStyle = ink(s.c);
  ctx.lineWidth = s.w;
  ctx.lineCap = isHighlighter(s) ? 'butt' : 'round';
  ctx.lineJoin = 'round';
  if (p.length === 1) {
    ctx.beginPath();
    ctx.arc(p[0][0], p[0][1], s.w / 2, 0, Math.PI * 2);
    ctx.fill();
    return;
  }
  // 점 사이를 곡선으로 이어 부드럽게 보이게 한다
  ctx.beginPath();
  ctx.moveTo(p[0][0], p[0][1]);
  for (let i = 1; i < p.length - 1; i++) {
    ctx.quadraticCurveTo(p[i][0], p[i][1], (p[i][0] + p[i + 1][0]) / 2, (p[i][1] + p[i + 1][1]) / 2);
  }
  ctx.lineTo(p[p.length - 1][0], p[p.length - 1][1]);
  ctx.stroke();
}

// ------------------------------------------------------------------ 펜, 형광펜, 지우개
function pointOf(e) {
  const box = $('zoom-stage').getBoundingClientRect(); // 종이 전체가 화면에 놓인 자리(확대·축소와 스크롤이 들어가 있다)
  const z = state.zoom;
  return [Math.round(((e.clientX - box.left) / z) * 10) / 10, Math.round(((e.clientY - box.top) / z) * 10) / 10];
}

paper.addEventListener('pointerdown', (e) => {
  if (!state.current || e.button > 0) return;
  if (!canEdit(state.current)) return; // 휴지통의 노트와 보기 권한인 노트는 보기만 한다
  const [x, y] = pointOf(e);
  if (state.tool === 'text') {
    e.preventDefault(); // 종이가 초점을 가져가서 방금 만든 입력 칸이 바로 닫히지 않게
    return void startTyping(x, y);
  }
  paper.setPointerCapture(e.pointerId);
  if (state.tool === 'select') {
    // 고른 것 위에서 누르면 옮기기, 글 줄이나 획을 누르면 그것을 골라 바로 옮기기, 빈 곳이면 상자를 그려 여러 개 고르기
    document.activeElement?.blur?.();
    // 그림 하나만 골라 둔 상태에서 오른쪽 아래 모서리를 잡으면 크기 바꾸기
    const sole = soleImage();
    if (sole && Math.abs(x - (sole[1].x + sole[1].w)) <= 16 && Math.abs(y - (sole[1].y + sole[1].h)) <= 16) {
      state.drag = { kind: 'resize', id: sole[0], from: sole[1], now: sole[1] };
      return void renderSel();
    }
    const row = hitLine(x, y);
    const sid = row == null ? hitStroke(x, y) : null;
    const pid = row == null && !sid ? hitImage(x, y) : null;
    const b = selBounds();
    const onSel = (row != null && state.sel.lines.has(row)) || (sid && state.sel.strokes.has(sid)) || (pid && state.sel.images.has(pid)) || (b && x >= b.x0 && x <= b.x1 && y >= b.y0 && y <= b.y1);
    if (!onSel) {
      if (!e.shiftKey) clearSel();
      if (row != null) state.sel.lines.add(row);
      else if (sid) state.sel.strokes.add(sid);
      else if (pid) state.sel.images.add(pid);
    }
    state.drag = onSel || row != null || sid || pid ? { kind: 'move', x0: x, y0: y, dx: 0, dy: 0 } : { kind: 'marquee', x0: x, y0: y, x1: x, y1: y, keep: e.shiftKey };
    renderSel();
    return void drawPaper();
  }
  if (state.tool === 'eraser') {
    state.erasing = [];
    return void eraseAt(x, y);
  }
  const hl = state.tool === 'highlighter';
  state.drawing = {
    c: hl ? state.hlColor : state.penColor,
    w: hl ? 18 : state.penWidth,
    t0: Date.now(),
    ...(hl ? { r: DRAWING_ROW } : {}),
    p: [[x, y, 0]],
  };
});

paper.addEventListener('pointermove', (e) => {
  const [cx, cy] = pointOf(e);
  moveCursor(cx, cy); // 같이 보는 사람들에게 내 커서 자리를 알린다
  if (!paper.hasPointerCapture(e.pointerId)) return;
  if (state.drag) {
    if (state.drag.kind === 'move') (state.drag.dx = cx - state.drag.x0), (state.drag.dy = cy - state.drag.y0);
    else if (state.drag.kind === 'resize') {
      // 가로세로 비율을 지키며 키우거나 줄인다
      const f = state.drag.from;
      const k = Math.max(40 / f.w, 40 / f.h, Math.min(8000 / f.w, Math.max((cx - f.x) / f.w, (cy - f.y) / f.h)));
      state.drag.now = { ...f, w: round1(f.w * k), h: round1(f.h * k) };
    } else (state.drag.x1 = cx), (state.drag.y1 = cy);
    renderSel();
    return void drawPaper();
  }
  // 브라우저가 한 화면 사이에 모아 둔 점까지 다 받아야 빠르게 쓴 글씨가 각지지 않는다
  for (const ev of e.getCoalescedEvents?.() ?? [e]) {
    const [x, y] = pointOf(ev);
    if (state.tool === 'eraser') eraseAt(x, y);
    else if (state.drawing) state.drawing.p.push([x, y, Date.now() - state.drawing.t0]);
  }
  if (state.drawing) drawPaper();
});

function endStroke(e) {
  if (!paper.hasPointerCapture(e.pointerId)) return;
  paper.releasePointerCapture(e.pointerId);
  if (state.drag) return void finishDrag();
  const stroke = state.drawing;
  state.drawing = null;
  if (state.erasing) {
    // 지우개를 한 번 대고 지운 것들은 한 묶음으로 되돌린다
    if (state.erasing.length) remember({ noteId: state.current, added: [], removed: state.erasing });
    state.erasing = null;
  }
  if (!stroke) return;
  const id = newId();
  remember({ noteId: state.current, added: [[id, stroke]], removed: [] });
  bucket(state.strokes, state.current).set(id, stroke);
  enqueue({ kind: 'stroke', id, noteId: state.current, data: stroke });
  touchNote(state.current);
  drawPaper();
}
paper.addEventListener('pointerup', endStroke);
paper.addEventListener('pointercancel', endStroke);

/** (x, y) 가까이를 지나는 획을 지운다(획 단위 지우개). */
function eraseAt(x, y) {
  const map = state.strokes.get(state.current);
  if (!map) return;
  let erased = false;
  for (const [id, s] of map) {
    const reach = 8 + s.w / 2;
    if (s.p.some((p) => Math.abs(p[0] - x) <= reach && Math.abs(p[1] - y) <= reach)) {
      map.delete(id);
      enqueue({ kind: 'stroke', id, noteId: state.current, deleted: true });
      state.erasing?.push([id, s]);
      erased = true;
    }
  }
  if (erased) {
    touchNote(state.current);
    drawPaper();
  }
}

// ------------------------------------------------------------------ 그림(붙여넣기, 끌어다 놓기, 파일 고르기)
const MAX_IMAGE_CHARS = 340_000; // 그림 하나의 최대 크기(글자 수). 서버의 레코드 한도(512KB)보다 넉넉히 작게

/** 서버나 다른 사람에게서 온 그림 정보가 쓸 수 있는 모양인가. 그림 형식(PNG·JPEG·WebP)만 받는다. */
function isImageData(d) {
  return !!d && [d.x, d.y, d.w, d.h].every(Number.isFinite) && d.w > 0 && d.h > 0 && typeof d.src === 'string' && /^data:image\/(png|jpeg|webp);base64,/.test(d.src);
}

/** 그림을 그릴 수 있게 읽어 둔 것. 다 읽으면 종이를 다시 그린다. */
const pictures = new Map(); // 그림 id → <img>
function pictureOf(id, src) {
  let el = pictures.get(id);
  if (!el || el.dataset.src !== src) {
    el = new Image();
    el.dataset.src = src;
    el.onload = () => drawPaper();
    el.src = src;
    pictures.set(id, el);
  }
  return el;
}

/** 그림 하나의 상태를 바꾸고 서버로 보낸다. [data]가 null이면 지운다. */
function applyImage(noteId, id, data) {
  const map = bucket(state.images, noteId);
  if (data) map.set(id, data);
  else map.delete(id);
  enqueue(data ? { kind: 'image', id, noteId, data } : { kind: 'image', id, noteId, deleted: true });
}

/** 그림들을 넣거나 고치고, 되돌릴 수 있게 기억한다. [changes]는 [id, 전, 후] 목록. */
function putImages(noteId, changes) {
  for (const [id, , after] of changes) applyImage(noteId, id, after);
  remember({ noteId, added: [], removed: [], im: changes });
  touchNote(noteId);
  renderSel();
  drawPaper();
}

/**
 * 그림 파일을 노트에 넣는다. 너무 크면 줄여서 넣는다(가로세로 1600px까지, 그래도 크면 더 줄인다).
 * [at]은 종이에서의 자리. 없으면 지금 보이는 곳의 왼쪽 위.
 */
async function addImageFile(file, at) {
  const noteId = state.current;
  if (!noteId || !canEdit(noteId) || !file?.type?.startsWith('image/')) return;
  let bitmap;
  try {
    bitmap = await createImageBitmap(file);
  } catch {
    return void setSync('error', '그림을 읽지 못했습니다');
  }
  let scale = Math.min(1, 1600 / Math.max(bitmap.width, bitmap.height));
  let src = '';
  for (let i = 0; i < 8; i++) {
    const c = document.createElement('canvas');
    c.width = Math.max(1, Math.round(bitmap.width * scale));
    c.height = Math.max(1, Math.round(bitmap.height * scale));
    const g = c.getContext('2d');
    g.fillStyle = '#fff'; // 투명한 곳은 흰색으로(JPEG에는 투명이 없다)
    g.fillRect(0, 0, c.width, c.height);
    g.drawImage(bitmap, 0, 0, c.width, c.height);
    src = c.toDataURL('image/jpeg', i < 2 ? 0.85 : 0.75);
    if (src.length <= MAX_IMAGE_CHARS) break;
    scale *= 0.78;
  }
  if (src.length > MAX_IMAGE_CHARS || noteId !== state.current) return void setSync('error', '그림이 너무 큽니다');
  const wrap = $('paper-wrap');
  const w = Math.min(bitmap.width, Math.max(160, (wrap.clientWidth / state.zoom) * 0.6), 720);
  const data = {
    x: round1(at ? at[0] : wrap.scrollLeft / state.zoom + 40),
    y: round1(at ? at[1] : wrap.scrollTop / state.zoom + 40),
    w: round1(w),
    h: round1((w * bitmap.height) / bitmap.width),
    src,
  };
  const id = newId();
  // 넣자마자 옮기고 크기를 바꿀 수 있게 고르기 도구로 바꾸고 그 그림을 골라 둔다
  setTool('select');
  clearSel();
  state.sel.images.add(id);
  putImages(noteId, [[id, null, data]]);
}

// Ctrl+V: 클립보드에 그림이 있으면 지금 연 노트에 넣는다(글을 치던 중이어도 그림이면 그림으로 넣는다)
document.addEventListener('paste', (e) => {
  if (!state.current || e.target.closest?.('dialog, #title, #search')) return;
  const files = [...(e.clipboardData?.items || [])].filter((it) => it.kind === 'file' && it.type.startsWith('image/')).map((it) => it.getAsFile());
  if (!files.length) return;
  e.preventDefault();
  for (const f of files) addImageFile(f);
});
// 그림 파일을 종이 위로 끌어다 놓기
$('paper-wrap').addEventListener('dragover', (e) => {
  if ([...(e.dataTransfer?.types || [])].includes('Files')) e.preventDefault();
});
$('paper-wrap').addEventListener('drop', (e) => {
  const files = [...(e.dataTransfer?.files || [])].filter((f) => f.type.startsWith('image/'));
  if (!files.length) return;
  e.preventDefault();
  const box = $('zoom-stage').getBoundingClientRect();
  files.forEach((f, i) => addImageFile(f, [(e.clientX - box.left) / state.zoom + i * 24, (e.clientY - box.top) / state.zoom + i * 24]));
});
$('add-image').onclick = () => $('image-file').click();
$('image-file').onchange = (e) => {
  for (const f of e.target.files) addImageFile(f);
  e.target.value = '';
};

// ------------------------------------------------------------------ 고르기, 끌어 옮기기
const round1 = (v) => Math.round(v * 10) / 10;

function clearSel() {
  state.sel.lines.clear();
  state.sel.strokes.clear();
  state.sel.images.clear();
}

/** (x, y)에 있는 그림의 id(겹치면 나중에 넣은 것). 없으면 null. */
function hitImage(x, y) {
  let hit = null;
  for (const [id, im] of state.images.get(state.current) || []) if (x >= im.x && x <= im.x + im.w && y >= im.y && y <= im.y + im.h) hit = id;
  return hit;
}

/** 그림 하나만 골랐을 때 그 그림(크기를 바꿀 수 있는 상태). 아니면 null. */
function soleImage() {
  if (state.sel.images.size !== 1 || state.sel.lines.size || state.sel.strokes.size) return null;
  const id = [...state.sel.images][0];
  const im = state.images.get(state.current)?.get(id);
  return im ? [id, im] : null;
}

/** (x, y)에 있는 키보드 줄의 번호. 없으면 null. */
function hitLine(x, y) {
  for (const box of $('typed').children) {
    if (x >= box.offsetLeft && x <= box.offsetLeft + box.offsetWidth && y >= box.offsetTop && y <= box.offsetTop + box.offsetHeight) return Number(box.dataset.row);
  }
  return null;
}

/** (x, y) 가까이를 지나는 획의 id. 없으면 null. */
function hitStroke(x, y) {
  for (const [id, s] of state.strokes.get(state.current) || []) {
    const reach = 8 + s.w / 2;
    if (s.p.some((p) => Math.abs(p[0] - x) <= reach && Math.abs(p[1] - y) <= reach)) return id;
  }
  return null;
}

/** 고른 것들을 다 감싸는 네모(종이 좌표). 고른 것이 없으면 null. */
function selBounds() {
  let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
  const grow = (ax, ay, bx, by) => ((x0 = Math.min(x0, ax)), (y0 = Math.min(y0, ay)), (x1 = Math.max(x1, bx)), (y1 = Math.max(y1, by)));
  const strokes = state.strokes.get(state.current);
  for (const id of state.sel.strokes) {
    const s = strokes?.get(id);
    if (!s) continue;
    for (const p of s.p) grow(p[0] - s.w / 2, p[1] - s.w / 2, p[0] + s.w / 2, p[1] + s.w / 2);
  }
  for (const box of $('typed').children) {
    if (state.sel.lines.has(Number(box.dataset.row))) grow(box.offsetLeft, box.offsetTop, box.offsetLeft + box.offsetWidth, box.offsetTop + box.offsetHeight);
  }
  for (const id of state.sel.images) {
    const im = state.drag?.kind === 'resize' && state.drag.id === id ? state.drag.now : state.images.get(state.current)?.get(id);
    if (im) grow(im.x, im.y, im.x + im.w, im.y + im.h);
  }
  return x0 === Infinity ? null : { x0, y0, x1, y1 };
}

/** 지금 끌고 있는 거리. 글 줄이 섞여 있으면 위아래는 줄 높이 단위로 맞춘다(글이 줄 위에 앉게). 종이 밖으로는 못 나간다. */
function dragDelta() {
  const d = state.drag;
  if (d?.kind !== 'move') return [0, 0];
  const rowH = rowHeightOf(state.current);
  const snap = state.sel.lines.size > 0;
  const b = selBounds();
  let dx = d.dx, dy = snap ? Math.round(d.dy / rowH) * rowH : d.dy;
  if (b) {
    dx = Math.max(dx, -b.x0);
    dy = Math.max(dy, snap ? -Math.floor(b.y0 / rowH) * rowH : -b.y0);
  }
  return [round1(dx), round1(dy)];
}

/** 고른 표시(테두리)와 끄는 중의 자리, 고르는 상자를 화면에 반영한다. */
function renderSel() {
  const [dx, dy] = dragDelta();
  for (const box of $('typed').children) {
    const on = state.sel.lines.has(Number(box.dataset.row));
    box.classList.toggle('sel', on);
    box.style.transform = on && (dx || dy) ? `translate(${dx}px, ${dy}px)` : '';
  }
  let frame = $('sel-frame');
  if (!frame) {
    frame = document.createElement('div');
    frame.id = 'sel-frame';
    $('zoom-stage').append(frame);
  }
  const d = state.drag;
  const b = d?.kind === 'marquee' ? { x0: Math.min(d.x0, d.x1), y0: Math.min(d.y0, d.y1), x1: Math.max(d.x0, d.x1), y1: Math.max(d.y0, d.y1) } : selBounds();
  frame.hidden = !b || state.tool !== 'select' && d?.kind !== 'move';
  frame.dataset.kind = d?.kind === 'marquee' ? 'marquee' : 'sel';
  frame.dataset.resize = String(!!soleImage() && d?.kind !== 'move' && d?.kind !== 'marquee'); // 모서리 손잡이를 보일지
  if (b) {
    const pad = d?.kind === 'marquee' ? 0 : 5;
    frame.style.left = b.x0 - pad + (d?.kind === 'move' ? dx : 0) + 'px';
    frame.style.top = b.y0 - pad + (d?.kind === 'move' ? dy : 0) + 'px';
    frame.style.width = b.x1 - b.x0 + pad * 2 + 'px';
    frame.style.height = b.y1 - b.y0 + pad * 2 + 'px';
  }
}

/** 끌기를 끝낸다: 상자였으면 그 안의 것을 고르고, 옮기기였으면 실제로 옮긴다. */
function finishDrag() {
  const d = state.drag;
  if (!d) return;
  if (d.kind === 'marquee') {
    const x0 = Math.min(d.x0, d.x1), x1 = Math.max(d.x0, d.x1), y0 = Math.min(d.y0, d.y1), y1 = Math.max(d.y0, d.y1);
    if (!d.keep) clearSel();
    if (x1 - x0 > 3 || y1 - y0 > 3) {
      for (const box of $('typed').children) {
        if (box.offsetLeft < x1 && box.offsetLeft + box.offsetWidth > x0 && box.offsetTop < y1 && box.offsetTop + box.offsetHeight > y0) state.sel.lines.add(Number(box.dataset.row));
      }
      for (const [id, s] of state.strokes.get(state.current) || []) {
        if (s.p.some((p) => p[0] >= x0 && p[0] <= x1 && p[1] >= y0 && p[1] <= y1)) state.sel.strokes.add(id);
      }
      for (const [id, im] of state.images.get(state.current) || []) {
        if (im.x < x1 && im.x + im.w > x0 && im.y < y1 && im.y + im.h > y0) state.sel.images.add(id);
      }
    }
    state.drag = null;
  } else if (d.kind === 'resize') {
    state.drag = null;
    if (d.now !== d.from) putImages(state.current, [[d.id, d.from, d.now]]);
  } else {
    const [dx, dy] = dragDelta();
    state.drag = null;
    if (dx || dy) moveSelection(dx, dy);
  }
  renderSel();
  drawPaper();
}

/**
 * 고른 글 줄과 획을 (dx, dy)만큼 옮긴다. [remove]면 옮기지 않고 지운다.
 * 획은 "추가와 삭제"만 있는 레코드라서, 옮긴 획은 새 id로 다시 만들고 옛것을 지운다.
 * 글 줄은 줄 번호가 id라서, 다른 줄로 가면 옛 줄을 지우고 새 줄을 만든다.
 */
function moveSelection(dx, dy, remove = false) {
  const noteId = state.current;
  if (!noteId || !canEdit(noteId)) return;
  const rowH = rowHeightOf(noteId);
  const strokes = bucket(state.strokes, noteId);
  const lines = bucket(state.lines, noteId);
  const edit = { noteId, added: [], removed: [], lb: [], la: [] };
  const nextStrokes = new Set();
  for (const id of state.sel.strokes) {
    const old = strokes.get(id);
    if (!old) continue;
    strokes.delete(id);
    enqueue({ kind: 'stroke', id, noteId, deleted: true });
    edit.removed.push([id, old]);
    if (remove) continue;
    // 위아래로 옮긴 글씨는 어느 줄의 글씨인지 다시 정해야 하므로 줄 번호(r)를 뗀다. 형광펜 표시는 그대로 둔다
    const { r, ...rest } = old;
    const moved = { ...rest, ...(r === DRAWING_ROW || !dy ? (r == null ? {} : { r }) : {}), p: old.p.map(([x, y, t]) => [round1(x + dx), round1(y + dy), t]) };
    const nid = newId();
    strokes.set(nid, moved);
    enqueue({ kind: 'stroke', id: nid, noteId, data: moved });
    edit.added.push([nid, moved]);
    nextStrokes.add(nid);
  }
  // 글 줄: 먼저 다 들어내고, 위에서부터 새 자리에 놓는다(서로 자리를 바꿔도 겹치지 않게)
  const picked = [...state.sel.lines].filter((row) => lines.get(row)?.x != null).map((row) => [row, lines.get(row)]);
  for (const [row, data] of picked) (lines.delete(row), edit.lb.push([row, data]));
  const nextLines = new Set();
  if (!remove) {
    for (const [row, data] of picked.sort((a, b) => a[1].y - b[1].y)) {
      const moved = { ...data, x: round1(data.x + dx), y: round1(data.y + dy) };
      let to = dy ? Math.max(0, Math.floor((moved.y + rowH * 0.25) / rowH)) : row;
      while (lines.has(to)) to++;
      lines.set(to, moved);
      edit.la.push([to, moved]);
      nextLines.add(to);
    }
  }
  for (const [row] of edit.lb) if (!nextLines.has(row)) enqueue({ kind: 'line', id: `${noteId}:${row}`, noteId, deleted: true });
  for (const [row, data] of edit.la) enqueue({ kind: 'line', id: `${noteId}:${row}`, noteId, data });
  // 그림: id는 그대로 두고 자리만 바꾼다(지우면 "지웠다"를 보낸다)
  const imgs = bucket(state.images, noteId);
  edit.im = [];
  for (const id of state.sel.images) {
    const old = imgs.get(id);
    if (!old) continue;
    const next = remove ? null : { ...old, x: round1(old.x + dx), y: round1(old.y + dy) };
    applyImage(noteId, id, next);
    edit.im.push([id, old, next]);
  }
  if (remove) state.sel.images.clear();
  if (!edit.removed.length && !edit.lb.length && !edit.im.length) return;
  state.sel.strokes = nextStrokes;
  state.sel.lines = nextLines;
  remember(edit);
  touchNote(noteId);
  renderTyped();
  renderLines();
  drawPaper();
}

// ------------------------------------------------------------------ 실행 취소·다시 실행(획, 그리고 옮기거나 지운 글 줄)
function remember(edit) {
  state.undo.push(edit);
  if (state.undo.length > 200) state.undo.shift();
  state.redo = [];
  renderUndo();
}

function renderUndo() {
  $('undo').disabled = !state.undo.some((e) => e.noteId === state.current);
  $('redo').disabled = !state.redo.some((e) => e.noteId === state.current);
}

/** 이 노트에서 한 마지막 일을 되돌리거나(back=true) 다시 한다. */
function stepHistory(back) {
  const from = back ? state.undo : state.redo;
  const to = back ? state.redo : state.undo;
  const at = from.findLastIndex((e) => e.noteId === state.current);
  if (at < 0) return;
  const [edit] = from.splice(at, 1);
  const map = bucket(state.strokes, edit.noteId);
  const put = back ? edit.removed : edit.added; // 다시 생길 획
  const drop = back ? edit.added : edit.removed; // 없어질 획
  for (const [id] of drop) {
    map.delete(id);
    enqueue({ kind: 'stroke', id, noteId: edit.noteId, deleted: true });
  }
  for (const [id, data] of put) {
    map.set(id, data);
    enqueue({ kind: 'stroke', id, noteId: edit.noteId, data });
  }
  // 그림을 넣거나 옮기거나 지운 것도 같이 되돌린다
  for (const [id, before, after] of edit.im || []) applyImage(edit.noteId, id, back ? before : after);
  if (edit.lb) {
    // 옮기거나 지운 글 줄도 같이 되돌린다
    const lines = bucket(state.lines, edit.noteId);
    const lput = back ? edit.lb : edit.la;
    const ldrop = back ? edit.la : edit.lb;
    const kept = new Set(lput.map(([row]) => row));
    for (const [row] of ldrop) {
      lines.delete(row);
      if (!kept.has(row)) enqueue({ kind: 'line', id: `${edit.noteId}:${row}`, noteId: edit.noteId, deleted: true });
    }
    for (const [row, data] of lput) {
      lines.set(row, data);
      enqueue({ kind: 'line', id: `${edit.noteId}:${row}`, noteId: edit.noteId, data });
    }
    clearSel();
    renderTyped();
    renderLines();
  }
  to.push(edit);
  touchNote(edit.noteId);
  renderUndo();
  drawPaper();
}

// ------------------------------------------------------------------ 키보드로 쓴 줄
function renderTyped() {
  const layer = $('typed');
  const focused = document.activeElement;
  const editing = focused?.classList?.contains('box') && layer.contains(focused) ? focused : null;
  const lines = state.lines.get(state.current) || new Map();
  const rowH = rowHeightOf(state.current);
  for (const box of [...layer.children]) if (box !== editing) box.remove();
  for (const [row, l] of lines) {
    if (l.x == null || l.y == null) continue;
    if (editing && Number(editing.dataset.row) === row) continue;
    layer.append(typedBox(row, l.x, l.y, l.t || '', rowH));
  }
  renderSel();
}

function typedBox(row, x, y, text, rowH) {
  const box = document.createElement('div');
  box.className = 'box';
  box.contentEditable = canEdit(state.current) ? 'plaintext-only' : 'false';
  box.spellcheck = false;
  box.dataset.row = row;
  box.style.left = x + 'px';
  box.style.top = y + 'px';
  box.style.fontSize = Math.round(rowH * 0.4) + 'px';
  box.style.minHeight = Math.round(rowH * 0.5) + 'px';
  // 고치지 않을 때는 서식을 입혀 보여 주고(# 제목, [ ] 할 일 …), 고칠 때는 쓴 그대로 보여 준다
  box.dataset.raw = text;
  if (text) mdRender(box, text, (next) => setLineText(state.current, row, next));
  box.setAttribute('aria-label', '키보드로 쓴 줄');
  let timer = null;
  // 누르고 끌면 옮기고, 그냥 누르면 고친다. (할 일의 네모는 자기가 먼저 처리해서 여기까지 오지 않는다)
  box.addEventListener('pointerdown', (e) => {
    if (e.button > 0 || document.activeElement === box || !canEdit(state.current)) return;
    e.preventDefault(); // 누르자마자 고치기로 들어가지 않게
    box.setPointerCapture(e.pointerId);
    const x0 = e.clientX, y0 = e.clientY;
    const plain = box.className === 'box' && !box.childElementCount;
    let moved = false;
    const move = (ev) => {
      const dx = (ev.clientX - x0) / state.zoom, dy = (ev.clientY - y0) / state.zoom;
      if (!moved && Math.hypot(dx, dy) * state.zoom < 6) return;
      if (!moved) {
        moved = true;
        document.activeElement?.blur?.();
        // 고른 것들 가운데 하나를 끌면 다 같이, 아니면 이 줄만 옮긴다
        if (!state.sel.lines.has(row)) (clearSel(), state.sel.lines.add(row));
        state.drag = { kind: 'move', dx: 0, dy: 0 };
      }
      state.drag.dx = dx;
      state.drag.dy = dy;
      renderSel();
      drawPaper();
    };
    const up = (ev) => {
      box.removeEventListener('pointermove', move);
      box.removeEventListener('pointerup', up);
      box.removeEventListener('pointercancel', up);
      if (moved) {
        finishDrag();
        // 고르기 도구가 아니면 옮긴 뒤 고른 표시를 남기지 않는다
        if (state.tool !== 'select') (clearSel(), renderSel());
        return;
      }
      box.focus();
      // 서식 없는 줄이면 누른 자리에 커서를 둔다
      const at = plain ? document.caretRangeFromPoint?.(ev.clientX, ev.clientY) : null;
      if (at && box.contains(at.startContainer)) getSelection().collapse(at.startContainer, at.startOffset);
    };
    box.addEventListener('pointermove', move);
    box.addEventListener('pointerup', up);
    box.addEventListener('pointercancel', up);
  });
  box.addEventListener('keydown', (e) => {
    if (e.isComposing) return; // 한글을 조합하는 중의 엔터는 글자 확정이다
    if (e.key === 'Escape') {
      e.preventDefault();
      box.blur();
    } else if (e.key === 'Enter') {
      // 엔터: 이 줄을 끝내고 바로 아래 줄로. 목록이나 할 일을 쓰던 중이면 같은 기호로, 번호 목록이면 다음 번호로 이어 쓴다
      e.preventDefault();
      const raw = box.textContent;
      const next = nextListLead(raw);
      const top = parseFloat(box.style.top);
      box.blur();
      if (raw.trim() && !next?.empty) startTyping(x, top + rowH * 1.25, next?.lead || '');
    }
  });
  // 치는 동안에도 잠깐씩 저장해서 같이 보는 사람에게 바로 보이게 한다
  box.addEventListener('input', () => {
    clearTimeout(timer);
    timer = setTimeout(() => saveTyped(box, x, false), 400);
  });
  box.addEventListener('compositionstart', () => (box.dataset.composing = '1'));
  box.addEventListener('compositionend', () => {
    delete box.dataset.composing;
    // 조합하는 동안 미뤄 둔 다른 사람의 고침을 이제 반영한다
    if (box.dataset.waiting != null) {
      const [before, server] = JSON.parse(box.dataset.waiting);
      delete box.dataset.waiting;
      rebaseTyping(Number(box.dataset.row), before, server);
    }
  });
  box.addEventListener('focus', () => {
    // 서식을 입혀 보여 주던 줄이면 쓴 그대로(기호가 보이게) 바꾸고 커서를 끝에 둔다
    if (box.className !== 'box' || box.childElementCount) {
      box.className = 'box';
      box.textContent = box.dataset.raw || '';
      if (box.firstChild) getSelection().collapse(box.firstChild, box.firstChild.length);
    }
    sendPresence(true);
  });
  box.addEventListener('blur', () => {
    clearTimeout(timer);
    saveTyped(box, x, true);
    sendPresence(true);
  });
  return box;
}

/**
 * 한 줄을 보고 다음 줄을 무엇으로 시작할지 알려 준다(앱의 util/list_continue.dart와 같은 규칙).
 * "1. 사과" → "2. ", "- 사과" → "- ", "[x] 사과" → "[ ] ". 목록이 아니면 null. empty는 기호만 있고 내용이 없는 줄.
 */
function nextListLead(line) {
  let m;
  if ((m = /^(\s*)(\d{1,3})([.)])\s+(.*)$/.exec(line))) return { lead: `${m[1]}${Number(m[2]) + 1}${m[3]} `, empty: !m[4].trim() };
  if ((m = /^(\s*)((?:[-*]\s+)?)\[[ xX]\]\s+(.*)$/.exec(line))) return { lead: `${m[1]}${m[2]}[ ] `, empty: !m[3].trim() };
  if ((m = /^(\s*)([-*•])\s+(.*)$/.exec(line))) return { lead: `${m[1]}${m[2]} `, empty: !m[3].trim() };
  return null;
}

function startTyping(x, y, lead = '') {
  const rowH = rowHeightOf(state.current);
  const lines = bucket(state.lines, state.current);
  let row = Math.max(0, Math.floor(y / rowH)); // 그 자리의 줄 번호. 이미 쓰는 번호면 아래의 빈 번호
  while (lines.has(row)) row++;
  const box = typedBox(row, x, Math.round(y - rowH * 0.25), '', rowH);
  $('typed').append(box);
  // 바로 초점을 준다(늦게 주면 빨리 친 첫 글자를 놓친다). 브라우저가 초점을 도로 가져간 경우에만 한 번 더 준다
  const focus = () => {
    if (document.activeElement === box || !box.isConnected) return;
    box.focus();
    if (lead && !box.textContent) {
      box.textContent = lead;
      getSelection().collapse(box.firstChild, lead.length);
    }
  };
  focus();
  setTimeout(focus, 0);
}

/** 입력 칸의 글을 저장한다. [done]이면 입력을 끝낸 것(칸을 다시 그린다), 아니면 치는 중의 중간 저장. */
function saveTyped(box, x, done) {
  const noteId = state.current;
  if (!noteId || !box.isConnected) return;
  const row = Number(box.dataset.row);
  const raw = box.textContent.replace(/\n/g, ' ');
  // 기호만 있고 내용이 없는 줄(엔터로 이어 쓰다 만 "- ")은 빈 줄로 본다
  const text = done ? (/^(?:[-*]\s*)?(?:\[[ xX]\])?$|^\d{1,3}[.)]$/.test(raw.trim()) ? '' : raw.trim()) : raw;
  const lines = bucket(state.lines, noteId);
  const id = `${noteId}:${row}`;
  const old = lines.get(row);
  const top = parseFloat(box.style.top);
  if (!text.trim()) {
    // 비웠으면 줄을 지운다. 치는 중에는 지우지 않는다(다 지우고 새로 쓰는 중일 수 있다)
    if (done && old) {
      lines.delete(row);
      enqueue({ kind: 'line', id, noteId, deleted: true });
      touchNote(noteId);
    }
  } else if (!old || old.t !== text) {
    const data = { t: text, m: 1, x, y: top };
    lines.set(row, data);
    enqueue({ kind: 'line', id, noteId, data });
    touchNote(noteId);
  }
  if (done) renderTyped();
  renderLines();
}

/**
 * 내가 고치고 있는 줄을 다른 사람이 고쳤을 때: 내 입력 칸의 글에 그 사람의 고침을 합쳐 넣는다.
 * [before]는 그 고침이 오기 전에 서버가 알던 글, [server]는 지금 서버의 글.
 */
function rebaseTyping(row, before, server) {
  const box = $('typed').querySelector(`.box[data-row="${row}"]`);
  if (!box || document.activeElement !== box) return; // 고치는 중이 아니면 renderTyped가 새 글로 다시 그린다
  if (box.dataset.composing) {
    // 한글을 조합하는 중에 글을 바꾸면 조합이 깨진다. 끝난 뒤에 한다
    const first = box.dataset.waiting ? JSON.parse(box.dataset.waiting)[0] : before;
    box.dataset.waiting = JSON.stringify([first, server]);
    return;
  }
  const mine = box.textContent;
  const merged = merge3(before, server, mine);
  if (merged === mine) return;
  // 커서가 제자리에 있도록: 바뀐 곳이 커서 앞이면 그만큼 민다
  const sel = getSelection();
  const caret = sel.rangeCount && box.contains(sel.anchorNode) ? sel.anchorOffset : mine.length;
  let p = 0;
  while (p < mine.length && p < merged.length && mine[p] === merged[p]) p++;
  const next = caret <= p ? caret : Math.max(p, caret + merged.length - mine.length);
  box.textContent = merged;
  if (box.firstChild) sel.collapse(box.firstChild, Math.min(next, merged.length));
}

// ------------------------------------------------------------------ 글 줄의 간단한 서식(마크다운의 일부)
/** 한 줄이 어떤 줄인지 본다: 제목(#), 할 일([ ]), 목록(-), 인용(>), 보통 글. */
function mdParse(text) {
  const t = text.trim();
  let m;
  if ((m = /^(#{1,3})\s+(.+)$/.exec(t))) return { kind: 'h' + m[1].length, body: m[2] };
  if ((m = /^(?:[-*]\s+)?\[([ xX])\]\s*(.*)$/.exec(t))) return { kind: 'check', done: m[1] !== ' ', body: m[2] };
  if ((m = /^[-*•]\s+(.+)$/.exec(t))) return { kind: 'bullet', body: m[1] };
  if ((m = /^(\d{1,3})[.)]\s+(.+)$/.exec(t))) return { kind: 'num', n: m[1], body: m[2] };
  if ((m = /^>\s?(.+)$/.exec(t))) return { kind: 'quote', body: m[1] };
  return { kind: 'p', body: t };
}

/** 날짜로 보이는 말. 웹은 표시만 하고, 일정으로 넣는 일은 앱이 한다. */
const DATE_WORDS = /(\d{1,2}\s*월\s*\d{1,2}\s*일|(?<![\d.])(?:1[0-2]|0?[1-9])\/(?:3[01]|[12]\d|0?[1-9])(?![\d/])|(?:이번|다음|담|다다음)\s*주\s*[월화수목금토일](?:요일)?|[월화수목금토일]요일|오늘|내일|모레)/g;

/** 줄 안의 **굵게**, `코드`, 날짜를 꾸며 [el]에 넣는다. 전부 DOM으로 만든다(글을 HTML로 해석하지 않는다). */
function mdInline(el, text, dates) {
  for (const part of text.split(/(\*\*[^*]+\*\*|`[^`]+`)/)) {
    if (!part) continue;
    if (part.startsWith('**') && part.length > 4) {
      const b = document.createElement('strong');
      b.textContent = part.slice(2, -2);
      el.append(b);
    } else if (part.startsWith('`') && part.length > 2) {
      const c = document.createElement('code');
      c.className = 'md-code';
      c.textContent = part.slice(1, -1);
      el.append(c);
    } else if (dates) {
      for (const piece of part.split(DATE_WORDS)) {
        if (!piece) continue;
        DATE_WORDS.lastIndex = 0;
        if (DATE_WORDS.test(piece) && piece.match(DATE_WORDS)?.[0] === piece) {
          const mark = document.createElement('mark');
          mark.textContent = piece;
          el.append(mark);
        } else el.append(piece);
      }
      DATE_WORDS.lastIndex = 0;
    } else el.append(part);
  }
}

/** [el]에 한 줄을 서식을 입혀 그린다. [onToggle]이 있으면 할 일의 네모를 눌러 끝냄/안 끝냄을 바꿀 수 있다. */
function mdRender(el, text, onToggle, dates = false) {
  const { kind, done, body, n } = mdParse(text);
  el.replaceChildren();
  if (kind === 'p') return void mdInline(el, body, dates);
  el.classList.add(kind === 'check' ? 'md-todo' : 'md-' + kind);
  if (kind === 'check') {
    el.classList.toggle('md-done', done);
    const check = document.createElement('span');
    check.className = 'md-check';
    check.setAttribute('role', 'checkbox');
    check.setAttribute('aria-checked', String(done));
    check.textContent = done ? '✓' : '';
    if (onToggle) {
      // pointerdown에서 처리: 글 상자가 고치기 상태로 들어가기 전에 가로챈다
      check.addEventListener('pointerdown', (e) => {
        e.preventDefault();
        e.stopPropagation();
        onToggle(text.replace(/\[([ xX])\]/, (_, c) => (c === ' ' ? '[x]' : '[ ]')));
      });
    }
    el.append(check);
  }
  if (kind === 'num') {
    const num = document.createElement('span');
    num.className = 'md-n';
    num.textContent = n + '.';
    el.append(num);
  }
  const span = document.createElement('span');
  span.className = 'md-text';
  mdInline(span, body, dates);
  el.append(span);
}

/** 줄의 글만 바꾼다(할 일 체크처럼 화면에서 바로 고칠 때). 자리와 그 밖의 정보는 그대로 둔다. */
function setLineText(noteId, row, text) {
  if (!canEdit(noteId)) return;
  const lines = bucket(state.lines, noteId);
  const old = lines.get(row);
  if (!old || old.t === text) return;
  const data = { ...old, t: text, m: 1 };
  lines.set(row, data);
  enqueue({ kind: 'line', id: `${noteId}:${row}`, noteId, data });
  touchNote(noteId);
  renderTyped();
  renderLines();
}

/** 이 노트의 글 줄을 위에서 아래 순서로. */
function sortedLines(id) {
  const rowH = rowHeightOf(id);
  return [...(state.lines.get(id)?.entries() || [])]
    .filter(([, l]) => (l.t || '').trim())
    .sort((a, b) => (a[1].y ?? a[0] * rowH) - (b[1].y ?? b[0] * rowH));
}

/** 노트를 마크다운 글로. 복사와 내려받기에 쓴다. */
function noteMarkdown(id) {
  const title = state.notes.get(id)?.title?.trim();
  return [title ? `# ${title}\n` : null, ...sortedLines(id).map(([, l]) => l.t.trim())].filter((x) => x != null).join('\n') + '\n';
}

/** 문서: 손글씨가 글로 바뀐 줄과 키보드로 친 줄을 한 장의 글로 보여 준다. 줄을 누르면 종이의 그 자리로 간다. */
function renderLines() {
  const id = state.current;
  if (!id) return;
  const lines = sortedLines(id);
  const rowH = rowHeightOf(id);
  // 앱에서 "AI로 정리"한 노트면 한 줄 요약과 정리본이 같이 온다. 웹은 AI를 돌리지 않고 그 결과를 보여 준다
  const note = state.notes.get(id) || {};
  const summary = (note.summary || '').trim();
  const tidy = (note.doc || '').trim();
  $('doc-summary').hidden = !summary;
  if (summary) {
    const label = document.createElement('b');
    label.textContent = 'AI 한 줄 요약';
    $('doc-summary').replaceChildren(label, summary);
  }
  if (!tidy && state.docTab === 'ai') state.docTab = 'text';
  const ai = state.docTab === 'ai';
  const rec = state.docTab === 'rec';
  const recCount = state.recs.get(id)?.size ?? 0;
  for (const b of $('doc-tabs').children) {
    b.setAttribute('aria-pressed', String(b.dataset.doc === state.docTab));
    if (b.dataset.doc === 'ai') b.hidden = !tidy;
    if (b.dataset.doc === 'rec') b.textContent = recCount ? `녹음 ${recCount}` : '녹음';
  }
  $('doc-summary').hidden = !summary || rec;
  $('doc-copy').hidden = $('doc-save').hidden = rec;
  $('doc-rec').hidden = !rec;
  if (rec) {
    $('doc-body').hidden = $('doc-ai').hidden = $('doc-empty').hidden = true;
    $('events').hidden = true; // 날짜 모음은 글 탭의 것
    return void renderRecs();
  }
  $('doc-body').hidden = ai;
  $('doc-ai').hidden = !ai;
  if (ai) {
    $('doc-ai').replaceChildren(
      ...tidy.split('\n').map((line) => {
        const div = document.createElement('div');
        if (line.trim()) mdRender(div, line, null, false);
        else div.className = 'gapline';
        return div;
      }),
    );
  }
  $('doc-empty').hidden = lines.length > 0 || ai;
  $('doc-body').replaceChildren(
    ...lines.map(([row, l]) => {
      const div = document.createElement('div');
      div.dataset.row = row;
      mdRender(div, l.t, canEdit(id) ? (next) => setLineText(id, row, next) : null, !/^#{1,3}\s/.test(l.t.trim()));
      div.onclick = () => {
        const y = l.y ?? row * rowH;
        $('paper-wrap').scrollTo({ top: Math.max(0, (y - rowH * 2) * state.zoom), behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth' });
        const box = $('typed').querySelector(`.box[data-row="${row}"]`);
        if (box) (box.classList.add('flash'), setTimeout(() => box.classList.remove('flash'), 900));
      };
      return div;
    }),
  );
  // 날짜가 든 줄을 따로 모아 보여 준다
  const found = [];
  for (const [, l] of lines) {
    const { kind, body } = mdParse(l.t);
    if (kind[0] === 'h') continue; // 제목("오늘 배운 것")은 일정이 아니다
    const hit = body.match(DATE_WORDS);
    if (hit) found.push([hit[0], body.replace(/\*\*|`/g, '')]);
  }
  $('events').hidden = !found.length;
  $('event-list').replaceChildren(
    ...found.slice(0, 12).map(([when, text]) => {
      const li = document.createElement('li');
      const w = document.createElement('span');
      w.className = 'when';
      w.textContent = when.replace(/\s+/g, ' ');
      const t = document.createElement('span');
      t.textContent = text;
      li.append(w, t);
      return li;
    }),
  );
}

// ------------------------------------------------------------------ 같이 보는 사람(접속 표시와 커서)
const PEER_COLORS = ['#d6408a', '#1f5fbf', '#1e8a4c', '#e07b28', '#7a4fb5', '#c0392b', '#0f8b8d', '#6b7280'];
function peerColor(user) {
  let h = 0;
  for (const ch of user.email || user.name || '') h = (h * 31 + ch.charCodeAt(0)) >>> 0;
  return PEER_COLORS[h % PEER_COLORS.length];
}

let presenceTimer = null;
let lastCursor = [null, null];
/** 서버에 "나는 이 노트를 보고 있고 커서가 여기 있다"고 알린다. [now]가 아니면 잦은 전송을 0.06초에 한 번으로 줄인다. */
function sendPresence(now = false) {
  const send = () => {
    presenceTimer = null;
    if (socket?.readyState !== WebSocket.OPEN) return;
    const typing = !!document.activeElement?.classList?.contains('box');
    socket.send(JSON.stringify({ type: 'presence', note: state.current, x: lastCursor[0], y: lastCursor[1], typing }));
  };
  if (now) {
    clearTimeout(presenceTimer);
    return void send();
  }
  if (!presenceTimer) presenceTimer = setTimeout(send, 60);
}

function moveCursor(x, y) {
  lastCursor = [x, y];
  sendPresence();
}
paper.addEventListener('pointerleave', () => {
  lastCursor = [null, null];
  sendPresence();
});

function onPresence(msg) {
  if (msg.gone || msg.note !== state.current) state.peers.delete(msg.id);
  else state.peers.set(msg.id, msg);
  renderPeers();
}

function renderPeers() {
  const peers = [...state.peers.entries()];
  // 위쪽의 동그라미: 한 사람이 창을 여러 개 열었으면 하나로 보인다
  const seen = new Map();
  for (const [, p] of peers) seen.set(p.user.email || p.user.name, p.user);
  $('peers').replaceChildren(
    ...[...seen.values()].map((user) => {
      const el = document.createElement('span');
      el.className = 'peer';
      el.style.background = peerColor(user);
      el.textContent = (user.name || user.email || '?').slice(0, 1).toUpperCase();
      el.title = `${user.name || user.email} — 지금 보고 있음`;
      return el;
    }),
  );
  // 종이 위의 커서
  const layer = $('cursors');
  const keep = new Set();
  for (const [id, p] of peers) {
    if (p.x == null || p.y == null) continue;
    keep.add(String(id));
    let el = layer.querySelector(`[data-id="${id}"]`);
    if (!el) {
      el = document.createElement('div');
      el.className = 'cursor';
      el.dataset.id = id;
      const color = peerColor(p.user);
      el.innerHTML = `<svg width="16" height="18" viewBox="0 0 16 18"><path d="M1 1l5.2 15 2.3-6.2 6.2-2.3z" fill="${color}" stroke="#fff" stroke-width="1.2"/></svg><span style="background:${color}"></span>`;
      layer.append(el);
    }
    el.querySelector('span').textContent = (p.user.name || p.user.email || '') + (p.typing ? ' · 입력 중' : '');
    el.style.transform = `translate(${p.x}px, ${p.y}px)`;
  }
  for (const el of [...layer.children]) if (!keep.has(el.dataset.id)) el.remove();
}

// ------------------------------------------------------------------ 공유 창
const linkUrl = (token) => `${location.origin}/?join=${token}`;

async function shareCall(method, what, body) {
  $('share-error').textContent = '';
  try {
    renderShare(await api(method, `/api/notes/${state.current}/${what}`, body));
  } catch (e) {
    $('share-error').textContent = e.message;
  }
}

function renderShare(info) {
  const owner = info.role === 'owner';
  $('share-owner').hidden = !owner;
  $('share-guest').hidden = owner;
  if (owner) {
    $('link-on').checked = info.link.on;
    $('link-box').hidden = !info.link.on;
    $('link-role').value = info.link.role;
    $('link-url').value = info.link.token ? linkUrl(info.link.token) : '';
  } else {
    $('share-guest-text').textContent = `${info.owner.name || info.owner.email}님의 노트입니다. 내 권한: ${info.role === 'view' ? '보기만' : '편집'}`;
  }
  const me = (state.user?.email || '').toLowerCase();
  const row = (who, sub, ...controls) => {
    const li = document.createElement('li');
    const span = document.createElement('span');
    span.className = 'who';
    span.textContent = who;
    const small = document.createElement('small');
    small.textContent = sub;
    span.append(small);
    li.append(span, ...controls);
    return li;
  };
  $('members').replaceChildren(
    row(info.owner.name || info.owner.email, `${info.owner.email} · 주인`),
    ...info.members.map((m) => {
      const sub = `${m.email}${m.email === me ? ' (나)' : ''}${m.pending ? ' · 수락을 기다리는 중' : ''}`;
      if (!owner) return row(m.name || m.email, `${sub} · ${m.role === 'view' ? '보기만' : '편집'}`);
      const role = document.createElement('select');
      role.setAttribute('aria-label', `${m.email}의 권한`);
      role.append(new Option('편집', 'edit'), new Option('보기만', 'view'));
      role.value = m.role;
      role.onchange = () => shareCall('POST', 'members', { email: m.email, role: role.value });
      const out = document.createElement('button');
      out.className = 'link danger';
      out.textContent = m.pending ? '초대 취소' : '내보내기';
      out.onclick = () => shareCall('DELETE', 'members', { email: m.email });
      return row(m.name || m.email, sub, role, out);
    }),
  );
  pull(); // 목록의 "공유 중" 표시를 맞춘다
}

$('open-share').onclick = async () => {
  if (!state.current) return;
  $('share-error').textContent = '';
  // 방금 만든 노트면 서버에 올라간 뒤에 공유 설정을 연다
  if (state.queue.length) await push();
  $('members').replaceChildren();
  $('share').showModal();
  shareCall('GET', 'share');
};
$('link-on').onchange = (e) => shareCall('POST', 'share', { on: e.target.checked, role: $('link-role').value });
$('link-role').onchange = (e) => shareCall('POST', 'share', { on: true, role: e.target.value });
$('link-renew').onclick = () => confirm('새 링크를 만들까요? 예전 링크로는 더 들어올 수 없게 됩니다.') && shareCall('POST', 'share', { on: true, renew: true });
$('link-copy').onclick = async () => {
  try {
    await navigator.clipboard.writeText($('link-url').value);
    $('link-copy').textContent = '복사됨';
  } catch {
    $('link-url').select(); // 복사가 막힌 브라우저에서는 골라 놓기만 한다
  }
  setTimeout(() => ($('link-copy').textContent = '복사'), 1500);
};
$('invite').onsubmit = async (e) => {
  e.preventDefault();
  await shareCall('POST', 'members', { email: $('invite-email').value, role: $('invite-role').value });
  if (!$('share-error').textContent) $('invite-email').value = '';
};
$('share-leave').onclick = async () => {
  if (!confirm('이 노트에서 나갈까요? 내 목록에서 사라집니다. 주인의 노트는 그대로 남습니다.')) return;
  try {
    await api('DELETE', `/api/notes/${state.current}/members`, { email: state.user.email });
    $('share').close();
    await pull();
  } catch (e) {
    $('share-error').textContent = e.message;
  }
};

// ------------------------------------------------------------------ 버튼들
function renderColors() {
  const hl = state.tool === 'highlighter';
  const colors = hl ? HIGHLIGHTER_COLORS : PEN_COLORS;
  const current = hl ? state.hlColor : state.penColor;
  $('colors').hidden = state.tool === 'eraser' || state.tool === 'text' || state.tool === 'select';
  $('widths').hidden = state.tool !== 'pen';
  $('gap-style').hidden = $('colors').hidden;
  for (const b of $('widths').children) b.setAttribute('aria-pressed', String(Number(b.dataset.w) === state.penWidth));
  $('colors').replaceChildren(
    ...colors.map((c, i) => {
      const b = document.createElement('button');
      b.style.background = ink((c | 0xff000000) >>> 0); // 어두운 화면에서는 검정 펜이 실제로 그려지는 밝은 색으로 보인다
      b.setAttribute('aria-pressed', String(c === current));
      b.setAttribute('aria-label', `색 ${i + 1}`);
      b.onclick = () => {
        if (hl) state.hlColor = c;
        else state.penColor = c;
        renderColors();
      };
      return b;
    }),
  );
}

function setTool(tool) {
  if (tool !== 'select') clearSel();
  state.tool = tool;
  for (const o of document.querySelectorAll('#tools [data-tool]')) o.setAttribute('aria-pressed', String(o.dataset.tool === tool));
  $('paper-wrap').dataset.tool = tool;
  renderColors();
  renderSel();
}
for (const b of document.querySelectorAll('#tools [data-tool]')) b.onclick = () => setTool(b.dataset.tool);

// 새 노트의 서식: 종이 모양과, 미리 적어 둘 줄(줄 번호와 글). 글은 보통의 "키보드로 쓴 줄"이라 앱에서도 그대로 보인다.
const TEMPLATES = [
  { id: 'blank', name: '빈 노트', hint: '줄 종이 한 장', paper: 'lined', sheet: ['', '', '', ''], lines: [] },
  { id: 'lecture', name: '강의 노트', hint: '배운 것, 과제, 질문', paper: 'lined', title: () => `강의 노트 ${today()}`, sheet: ['h', '', '', 'h', 'c'],
    lines: [[0, '# 오늘 배운 것'], [1, '- 핵심 내용'], [5, '## 과제와 시험'], [6, '[ ] 과제 이름과 마감일'], [9, '## 질문']] },
  { id: 'meeting', name: '회의록', hint: '안건, 정한 것, 맡은 일', paper: 'lined', title: () => `회의록 ${today()}`, sheet: ['h', '', 'h', '', 'c'],
    lines: [[0, '# 안건'], [1, '- 첫 번째 안건'], [4, '## 정한 것'], [5, '- 결정한 내용'], [8, '## 맡은 일'], [9, '[ ] 할 일, 맡은 사람, 기한']] },
  { id: 'todo', name: '할 일', hint: '오늘과 이번 주', paper: 'dots', title: () => `할 일 ${today()}`, sheet: ['h', 'c', 'c', 'c'],
    lines: [[0, '# 오늘'], [1, '[ ] 가장 먼저 할 일'], [2, '[ ] 그다음 할 일'], [5, '## 이번 주'], [6, '[ ] 이번 주 안에 할 일']] },
  { id: 'week', name: '주간 계획', hint: '월요일부터 금요일', paper: 'grid', title: () => `주간 계획 ${today()}`, sheet: ['h', '', 'h', '', 'h'],
    lines: [[0, '## 월요일'], [3, '## 화요일'], [6, '## 수요일'], [9, '## 목요일'], [12, '## 금요일']] },
  { id: 'cornell', name: '코넬 노트', hint: '핵심어, 필기, 요약', paper: 'lined', title: () => `코넬 노트 ${today()}`, sheet: ['h', '', '', '', 'h'],
    lines: [[0, '## 핵심어'], [3, '## 필기'], [10, '## 요약'], [11, '> 수업이 끝난 뒤 두세 줄로 줄여 적습니다']] },
];
const today = () => { const d = new Date(); return `${d.getMonth() + 1}월 ${d.getDate()}일`; };

function createNote(templateId = 'blank') {
  const tpl = TEMPLATES.find((t) => t.id === templateId) || TEMPLATES[0];
  const id = newId();
  const now = Date.now();
  const rowH = 64;
  const note = { title: tpl.title?.() || '', rowHeight: rowH, createdAt: now, updatedAt: now };
  if (tpl.paper !== 'lined') note.paper = tpl.paper;
  if (state.filter.startsWith('folder:')) note.subject = state.filter.slice(7); // 폴더를 보던 중이면 그 폴더에
  state.notes.set(id, note);
  enqueue({ kind: 'note', id, data: note });
  const lines = bucket(state.lines, id);
  for (const [row, t] of tpl.lines) {
    const data = { t, m: 1, x: 40, y: Math.round(row * rowH + rowH * 0.46) };
    lines.set(row, data);
    enqueue({ kind: 'line', id: `${id}:${row}`, noteId: id, data });
  }
  if (state.filter === 'trash') state.filter = 'all';
  $('new-menu').open = false;
  openNote(id);
  if (tpl.lines.length) setTool('text');
  else $('title').focus();
}
$('new-note').onclick = () => createNote();

/** 서식 고르는 단추들(작은 종이 그림 + 이름). 새 노트 옆의 메뉴와 빈 화면 두 곳에 놓는다. */
function templateButtons() {
  return TEMPLATES.map((tpl) => {
    const b = document.createElement('button');
    b.className = 'tpl';
    b.dataset.template = tpl.id;
    const sheet = document.createElement('span');
    sheet.className = 'sheet';
    sheet.setAttribute('aria-hidden', 'true');
    for (const kind of tpl.sheet) {
      const i = document.createElement('i');
      if (kind) i.className = kind;
      sheet.append(i);
    }
    const name = document.createElement('b');
    name.textContent = tpl.name;
    const hint = document.createElement('small');
    hint.textContent = tpl.hint;
    b.append(sheet, name, hint);
    b.onclick = () => createNote(tpl.id);
    return b;
  });
}
$('templates').replaceChildren(...templateButtons());
$('starts').replaceChildren(...templateButtons());
// 펼친 메뉴는 바깥을 누르면 닫는다
document.addEventListener('pointerdown', (e) => {
  for (const d of [$('more'), $('new-menu')]) if (d.open && !d.contains(e.target)) d.open = false;
});

let titleTimer = null;
$('title').oninput = () => {
  clearTimeout(titleTimer);
  const id = state.current;
  titleTimer = setTimeout(() => touchNote(id, { title: $('title').value.trim() }), 400); // 글자마다 보내지 않는다
};

/** 즐겨찾기를 켜거나 끈다. */
function toggleFav(id) {
  const note = state.notes.get(id);
  if (!note) return;
  const { fav, ...rest } = note; // 앱과 같게: 즐겨찾기가 아니면 fav를 아예 적지 않는다
  state.notes.set(id, rest);
  touchNote(id, fav ? {} : { fav: true });
  if (id === state.current) renderNote();
}
/** 폴더로 옮긴다. [folderId]가 비어 있으면 폴더에서 뺀다. */
function moveToFolder(id, folderId) {
  const note = state.notes.get(id);
  if (!note) return;
  const { subject, ...rest } = note;
  state.notes.set(id, rest);
  touchNote(id, folderId ? { subject: folderId } : {});
  if (id === state.current) renderNote();
}
function trashNote(id) {
  if (!state.notes.has(id) || !confirm('노트를 휴지통으로 옮길까요? 휴지통에서 30일 안에 되살릴 수 있습니다.')) return;
  touchNote(id, { trashedAt: Date.now() });
  if (id === state.current) openNote(null);
}
function restoreNote(id) {
  const note = state.notes.get(id);
  if (!note) return;
  const { trashedAt, ...rest } = note;
  state.notes.set(id, rest);
  touchNote(id);
  if (id === state.current) renderNote();
}
$('delete-note').onclick = () => state.current && trashNote(state.current);

/** 목록에서 노트 하나에 대해 여는 메뉴. (x, y)는 화면에서의 자리. */
function showNoteMenu(id, x, y) {
  const note = state.notes.get(id);
  const menu = $('note-menu');
  if (!note) return;
  const item = (label, run, opts = {}) => {
    const b = document.createElement('button');
    b.setAttribute('role', 'menuitem');
    if (opts.danger) b.className = 'danger';
    if (opts.checked != null) b.dataset.checked = String(opts.checked);
    b.textContent = label;
    b.onclick = () => {
      menu.hidden = true;
      run();
    };
    return b;
  };
  const head = (text) => {
    const h = document.createElement('h3');
    h.textContent = text;
    return h;
  };
  const items = [item('열기', () => openNote(id))];
  if (state.sharedWithMe.has(id)) {
    // 공유받은 노트는 주인만 정리할 수 있다
  } else if (note.trashedAt) {
    items.push(item('되살리기', () => restoreNote(id)));
  } else {
    items.push(
      item(note.fav ? '즐겨찾기에서 빼기' : '즐겨찾기에 넣기', () => toggleFav(id)),
      item('이름 바꾸기', () => {
        openNote(id);
        $('title').focus();
        $('title').select();
      }),
      item('공유', () => {
        openNote(id);
        $('open-share').click();
      }),
      head('폴더'),
      ...folderList().map(([fid, f]) => item(f.name || '(이름 없음)', () => moveToFolder(id, fid), { checked: note.subject === fid })),
      item('폴더 없음', () => moveToFolder(id, ''), { checked: !note.subject || !state.folders.has(note.subject) }),
      item('휴지통으로 옮기기', () => trashNote(id), { danger: true }),
    );
  }
  menu.replaceChildren(...items);
  menu.hidden = false;
  // 화면 밖으로 나가지 않게 자리를 잡는다
  const w = menu.offsetWidth, h = menu.offsetHeight;
  menu.style.left = Math.max(8, Math.min(x, innerWidth - w - 8)) + 'px';
  menu.style.top = Math.max(8, Math.min(y, innerHeight - h - 8)) + 'px';
  menu.querySelector('button').focus();
}
document.addEventListener('pointerdown', (e) => {
  if (!$('note-menu').hidden && !$('note-menu').contains(e.target)) $('note-menu').hidden = true;
});
$('note-menu').addEventListener('keydown', (e) => {
  const buttons = [...$('note-menu').querySelectorAll('button')];
  const at = buttons.indexOf(document.activeElement);
  if (e.key === 'Escape') $('note-menu').hidden = true;
  else if (e.key === 'ArrowDown') buttons[(at + 1) % buttons.length].focus();
  else if (e.key === 'ArrowUp') buttons[(at - 1 + buttons.length) % buttons.length].focus();
  else return;
  e.preventDefault();
});
$('notes').addEventListener('scroll', () => ($('note-menu').hidden = true));

$('back').onclick = () => openNote(null);
$('search').oninput = (e) => ((state.query = e.target.value), renderList());
$('fav').onclick = () => state.current && toggleFav(state.current);
$('folder').onchange = (e) => state.current && moveToFolder(state.current, e.target.value);
$('paper-kind').onchange = (e) => {
  const note = state.notes.get(state.current);
  if (!note) return;
  const { paper: old, ...rest } = note; // 기본(줄)이면 적지 않는다
  state.notes.set(state.current, rest);
  touchNote(state.current, e.target.value === 'lined' ? {} : { paper: e.target.value });
  drawPaper();
};
$('restore').onclick = () => state.current && restoreNote(state.current);
$('widths').replaceChildren(
  ...PEN_WIDTHS.map(([w, label]) => {
    const b = document.createElement('button');
    b.dataset.w = w;
    b.setAttribute('aria-label', `굵기: ${label}`);
    b.title = label;
    const dot = document.createElement('i');
    dot.style.width = dot.style.height = Math.round(3 + w * 1.9) + 'px';
    b.append(dot);
    b.onclick = () => {
      state.penWidth = w;
      localStorage.setItem('inkpick.penWidth', String(w));
      renderColors();
    };
    return b;
  }),
);
// 문서 펼치기: 고른 것을 이 브라우저에 기억한다
$('toggle-doc').onclick = () => {
  state.doc = !state.doc;
  try { localStorage.setItem('inkpick.doc', state.doc ? '1' : '0'); } catch {}
  renderNote();
};
$('doc-copy').onclick = async () => {
  const b = $('doc-copy');
  try {
    await navigator.clipboard.writeText(noteMarkdown(state.current));
    b.textContent = '복사했습니다';
  } catch {
    b.textContent = '복사하지 못했습니다';
  }
  setTimeout(() => (b.textContent = '복사'), 1500);
};
$('doc-save').onclick = () => {
  const name = (state.notes.get(state.current)?.title || '잉크픽 노트').replace(/[\\/:*?"<>|]/g, ' ').trim();
  const a = document.createElement('a');
  a.href = URL.createObjectURL(new Blob([noteMarkdown(state.current)], { type: 'text/markdown;charset=utf-8' }));
  a.download = `${name}.md`;
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 1000);
};
$('open-help').onclick = () => $('help').showModal();

// ------------------------------------------------------------ 녹음(글로 바뀐 내용 보기, 파일 올려서 바꾸기)
const clock = (ms) => {
  const t = Math.max(0, Math.floor(ms / 1000));
  const h = Math.floor(t / 3600), m = Math.floor((t % 3600) / 60), sec = String(t % 60).padStart(2, '0');
  return h ? `${h}:${String(m).padStart(2, '0')}:${sec}` : `${m}:${sec}`;
};
const recAudio = new Map(); // 녹음 id → 이 브라우저에서 올린 파일의 주소(새로 고치면 사라진다)
const REC_JOBS = 'inkpick.recjobs';
const recJobs = () => { try { return JSON.parse(localStorage.getItem(REC_JOBS) || '[]'); } catch { return []; } };
const saveRecJobs = (jobs) => { try { localStorage.setItem(REC_JOBS, JSON.stringify(jobs)); } catch {} };
let sttInfo = null; // 서버가 알려 준 변환 한도
let recTimer = null;

function el(tag, props = {}, ...children) {
  const node = Object.assign(document.createElement(tag), props);
  node.append(...children);
  return node;
}

function renderRecs() {
  const id = state.current;
  const editable = canEdit(id);
  const recs = [...(state.recs.get(id)?.entries() || [])].sort((a, b) => b[1].at - a[1].at);
  const jobs = recJobs().filter((j) => j.noteId === id);
  $('rec-upload').hidden = !editable || !sttInfo?.enabled;
  if (sttInfo?.enabled) {
    const left = Math.max(0, Math.floor((sttInfo.limitSeconds - sttInfo.usedSeconds) / 60));
    $('rec-quota').textContent = `이번 달 남은 변환 시간 ${left}분 · 파일 하나는 ${Math.floor(sttInfo.maxBytes / 1048576)}MB, ${Math.floor(sttInfo.maxSeconds / 60)}분까지 · 올린 파일은 서버에 남지 않습니다`;
  }
  $('rec-jobs').replaceChildren(
    ...jobs.map((j) => {
      const row = el('div', { className: j.error ? 'rec-job fail' : 'rec-job' });
      if (!j.error) row.append(el('i', { className: 'spin' }));
      row.append(el('span', { textContent: j.error ? `${j.title}: ${j.error}` : `${j.title} · 글로 바꾸는 중입니다. 긴 녹음은 몇 분 걸립니다.` }));
      if (j.error) row.append(el('button', { textContent: '닫기', onclick: () => (saveRecJobs(recJobs().filter((x) => x.id !== j.id)), renderRecs()) }));
      return row;
    }),
  );
  $('rec-empty').hidden = recs.length > 0 || jobs.length > 0;
  const openNow = new Set([...$('rec-list').querySelectorAll('details[open]')].map((d) => d.dataset.id));
  $('rec-list').replaceChildren(
    ...recs.map(([recId, r], index) => {
      const box = el('details', { className: 'rec' });
      box.dataset.id = recId;
      box.open = openNow.has(recId) || (openNow.size === 0 && index === 0);
      const when = new Date(r.at);
      const meta = `${when.getMonth() + 1}/${when.getDate()} ${String(when.getHours()).padStart(2, '0')}:${String(when.getMinutes()).padStart(2, '0')} · ${clock(r.dur)} · ${r.segs.length ? `${r.segs.length}마디` : '글 없음'}`;
      box.append(el('summary', {}, el('b', { textContent: r.title || '녹음' }), el('span', { textContent: meta })));
      const text = () => r.segs.map((g) => `[${clock(g.s)}] ${g.t}`).join('\n');
      const tools = el('div', { className: 'rec-tools' });
      if (r.segs.length) {
        const copy = el('button', { textContent: '글 복사' });
        copy.onclick = async () => {
          try { await navigator.clipboard.writeText(text()); copy.textContent = '복사했습니다'; } catch { copy.textContent = '복사하지 못했습니다'; }
          setTimeout(() => (copy.textContent = '글 복사'), 1500);
        };
        const save = el('button', { textContent: '내려받기' });
        save.onclick = () => {
          const a = el('a', { href: URL.createObjectURL(new Blob([`# ${r.title || '녹음'}\n\n${r.summary ? `${r.summary}\n\n` : ''}${text()}\n`], { type: 'text/plain;charset=utf-8' })) });
          a.download = `${(r.title || '녹음').replace(/[\\/:*?"<>|]/g, ' ').trim()}.txt`;
          a.click();
          setTimeout(() => URL.revokeObjectURL(a.href), 1000);
        };
        tools.append(copy, save);
      }
      if (editable) {
        tools.append(
          el('button', { textContent: '이름 바꾸기', onclick: () => {
            const title = prompt('녹음 이름', r.title || '');
            if (title == null || !title.trim()) return;
            putRec(id, recId, { ...r, title: title.trim().slice(0, 60) });
          } }),
          el('button', { textContent: '지우기', className: 'danger', onclick: () => {
            if (!confirm(`"${r.title || '녹음'}"의 글을 지울까요? 앱에 있는 녹음 파일도 같이 지워집니다. 되돌릴 수 없습니다.`)) return;
            state.recs.get(id)?.delete(recId);
            enqueue({ kind: 'rec', id: recId, noteId: id, deleted: true });
            renderLines();
          } }),
        );
      }
      box.append(tools);
      const src = recAudio.get(recId);
      const audio = src ? el('audio', { controls: true, src, preload: 'metadata' }) : null;
      if (audio) box.append(audio);
      if (r.summary) box.append(el('div', { className: 'rec-sum', textContent: r.summary }));
      const segs = el('div', { className: 'rec-segs' });
      const rows = r.segs.map((g) => {
        const row = el(audio ? 'button' : 'div', { className: 'rec-seg' }, el('time', { textContent: clock(g.s) }), el('span', { textContent: g.sp == null ? g.t : `화자 ${g.sp + 1}  ${g.t}` }));
        if (audio) row.onclick = () => ((audio.currentTime = g.s / 1000), audio.play());
        return row;
      });
      segs.append(...rows);
      if (audio) {
        // 듣는 동안 지금 말하는 마디를 표시한다
        audio.ontimeupdate = () => {
          const ms = audio.currentTime * 1000;
          let now = -1;
          for (let i = 0; i < r.segs.length && r.segs[i].s <= ms; i++) now = i;
          rows.forEach((row, i) => row.classList.toggle('now', i === now));
        };
      }
      box.append(segs);
      return box;
    }),
  );
}

function putRec(noteId, recId, data) {
  bucket(state.recs, noteId).set(recId, data);
  enqueue({ kind: 'rec', id: recId, noteId, data });
  renderLines();
}

async function loadSttInfo() {
  try {
    sttInfo = await api('GET', '/api/stt');
  } catch {
    sttInfo = null;
  }
  if (state.current && state.docTab === 'rec') renderRecs();
}

/** 올릴 파일의 길이(초). 브라우저가 못 읽는 형식이면 0(서버가 크기로 어림한다). */
const audioSeconds = (file) =>
  new Promise((resolve) => {
    const a = new Audio();
    const url = URL.createObjectURL(file);
    const done = (v) => (URL.revokeObjectURL(url), resolve(Number.isFinite(v) && v > 0 ? Math.ceil(v) : 0));
    a.onloadedmetadata = () => done(a.duration);
    a.onerror = () => done(0);
    setTimeout(() => done(0), 8000);
    a.src = url;
  });

$('rec-pick').onclick = () => $('rec-file').click();
$('rec-file').onchange = async () => {
  const file = $('rec-file').files[0];
  $('rec-file').value = '';
  const noteId = state.current;
  if (!file || !noteId || !canEdit(noteId)) return;
  if (sttInfo && file.size > sttInfo.maxBytes) return void alert(`파일이 너무 큽니다. ${Math.floor(sttInfo.maxBytes / 1048576)}MB까지 올릴 수 있습니다.`);
  const seconds = await audioSeconds(file);
  const minutes = Math.max(1, Math.ceil(seconds / 60));
  if (!confirm(`"${file.name}"${seconds ? ` (${minutes}분)` : ''}을 글로 바꿀까요?\n\n녹음은 음성 인식 서비스로 전송되고 서버에는 남지 않습니다. 말한 사람의 허락을 받은 녹음만 올려 주세요.`)) return;
  const b = $('rec-pick');
  b.disabled = true;
  b.textContent = '올리는 중…';
  try {
    // 과목(폴더) 이름을 알려 주면 그 낱말을 더 잘 알아듣는다
    const kw = [...state.folders.values()].map((f) => (f.name || '').trim()).filter(Boolean).slice(0, 50).join(',');
    const res = await fetch(`/api/stt?seconds=${seconds}${kw ? `&kw=${encodeURIComponent(kw)}` : ''}`, {
      method: 'POST',
      headers: { 'content-type': file.type || 'audio/mp4', authorization: `Bearer ${state.token}` },
      body: file,
    });
    const json = await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(json.error || `올리지 못했습니다 (${res.status})`);
    const recId = newId();
    recAudio.set(recId, URL.createObjectURL(file));
    saveRecJobs([...recJobs(), { id: json.id, recId, noteId, title: file.name.replace(/\.[^.]+$/, '').slice(0, 60), at: file.lastModified || Date.now(), dur: seconds * 1000 }]);
    watchRecJobs();
  } catch (e) {
    alert(e.message);
  }
  b.disabled = false;
  b.textContent = '녹음 파일 올려서 글로 바꾸기';
  loadSttInfo();
  renderRecs();
};

/** 맡겨 둔 변환이 끝났는지 묻고, 끝난 것은 녹음 기록으로 만든다. */
let recChecking = false;
async function checkRecJobs() {
  if (recChecking || !state.token) return;
  recChecking = true;
  try {
    for (const j of recJobs()) {
      if (j.error) continue;
      let res;
      try {
        res = await api('GET', `/api/stt/${j.id}`);
      } catch {
        if (Date.now() - (j.since ?? (j.since = Date.now())) < 4 * 3600_000) continue; // 잠깐 안 되는 것이면 다음에 다시 묻는다
        res = { status: 'error', error: '결과를 받지 못했습니다.' };
      }
      if (res.status === 'working') continue;
      const rest = recJobs().filter((x) => x.id !== j.id);
      if (res.status === 'done' && res.segments?.length && state.notes.has(j.noteId) && canEdit(j.noteId)) {
        saveRecJobs(rest);
        const dur = Math.max(j.dur || 0, ...res.segments.map((g) => g.e));
        putRec(j.noteId, j.recId, { at: j.at, dur, title: j.title, summary: '', segs: res.segments });
      } else {
        saveRecJobs([...rest, { ...j, error: res.status === 'done' ? '말소리를 찾지 못했습니다.' : res.error || '글로 바꾸지 못했습니다.' }]);
      }
    }
  } finally {
    recChecking = false;
  }
  if (!recJobs().some((j) => !j.error)) (clearInterval(recTimer), (recTimer = null));
  if (state.current && state.docTab === 'rec') renderRecs();
  loadSttInfo();
}
function watchRecJobs() {
  if (!recTimer && recJobs().some((j) => !j.error)) recTimer = setInterval(checkRecJobs, 5000);
}

// ------------------------------------------------------------ 관리자 창
let adminData = null;
const ago = (ms) => {
  if (!ms) return '-';
  const m = Math.floor((Date.now() - ms) / 60000);
  if (m < 1) return '방금';
  if (m < 60) return `${m}분 전`;
  if (m < 1440) return `${Math.floor(m / 60)}시간 전`;
  return `${Math.floor(m / 1440)}일 전`;
};
function renderAdmin() {
  if (!adminData) return;
  const mb = (n) => `${(n / 1048576).toFixed(n < 10485760 ? 1 : 0)}MB`;
  const { users, jobs, totals, server } = adminData;
  const defaultLimit = Math.round(server.stt.monthlySeconds / 60);
  const stat = (value, label) => el('div', {}, el('b', { textContent: value }), el('span', { textContent: label }));
  $('admin-totals').replaceChildren(
    stat(String(totals.users), '사용자'),
    stat(String(users.filter((u) => Date.now() - (u.lastSeen || 0) < 7 * 86400_000).length), '최근 7일 사용'),
    stat(mb(totals.bytes), '저장 공간'),
    stat(`${Math.round(totals.sttSeconds / 60)}분`, '이번 달 변환'),
    stat(String(server.online), '지금 접속'),
    stat(server.stt.enabled ? '켜짐' : '꺼짐', '음성 인식'),
    stat(server.llm?.enabled ? '켜짐' : '꺼짐', `AI 대신 부르기 · 하루 ${server.llm?.daily ?? 0}번`),
    stat(String(server.version).slice(0, 7), `서버 · ${ago(server.startedAt)} 시작`),
  );
  const q = $('admin-search').value.trim().toLowerCase();
  $('admin-users').tBodies[0].replaceChildren(
    ...users
      .filter((u) => !q || `${u.name} ${u.email}`.toLowerCase().includes(q))
      .map((u) => {
        const limit = u.sttLimitMin ?? defaultLimit;
        const act = el('td');
        const self = u.id === state.user?.id;
        act.append(
          el('button', { textContent: '한도', title: '이 사용자의 한 달 변환 한도(분)를 바꿉니다', onclick: async () => {
            const typed = prompt(`${u.email}의 한 달 변환 한도(분). 비우면 기본값(${defaultLimit}분)으로 돌아갑니다.`, u.sttLimitMin ?? '');
            if (typed == null) return;
            const value = typed.trim() === '' ? null : Number(typed);
            if (value !== null && !(Number.isInteger(value) && value >= 0 && value <= 100000)) return void alert('0 이상의 숫자를 넣어 주세요.');
            await adminSet(u.id, { sttLimitMin: value });
          } }),
        );
        if (!self) {
          act.append(
            el('button', { textContent: u.blocked ? '차단 풀기' : '차단', className: u.blocked ? '' : 'danger', onclick: async () => {
              if (!u.blocked && !confirm(`${u.email} 계정을 차단할까요? 로그인과 동기화가 막힙니다. 노트는 지워지지 않습니다.`)) return;
              await adminSet(u.id, { blocked: !u.blocked });
            } }),
          );
        }
        const tr = el(
          'tr',
          { className: u.blocked ? 'blocked' : '' },
          el('td', {}, u.name || '(이름 없음)', el('small', { textContent: `${u.email}${u.blocked ? ' · 차단됨' : ''}` })),
          el('td', { className: 'num', textContent: String(u.notes) }),
          el('td', { className: 'num', textContent: mb(u.bytes) }),
          el('td', { className: 'num', textContent: `${Math.round(u.sttSeconds / 60)} / ${limit}분` }),
          el('td', { className: 'num', textContent: `${u.llmToday ?? 0}번` }),
          el('td', { textContent: ago(u.lastSeen || u.createdAt) }),
          act,
        );
        return tr;
      }),
  );
  const label = { working: '바꾸는 중', done: '끝남', error: '실패' };
  $('admin-jobs').tBodies[0].replaceChildren(
    ...(jobs.length ? jobs : [null]).map((j) =>
      j
        ? el('tr', {}, el('td', { textContent: ago(j.createdAt) }), el('td', { textContent: j.email }), el('td', { className: 'num', textContent: clock(j.seconds * 1000) }), el('td', { textContent: `${label[j.status] || j.status}${j.error ? ` · ${j.error}` : ''}` }))
        : el('tr', {}, el('td', { colSpan: 4, textContent: '아직 없습니다.' })),
    ),
  );
}
async function loadAdmin() {
  try {
    adminData = await api('GET', '/api/admin/overview');
    renderAdmin();
  } catch (e) {
    alert(`불러오지 못했습니다: ${e.message}`);
  }
}
async function adminSet(id, change) {
  try {
    await api('POST', `/api/admin/users/${id}`, change);
  } catch (e) {
    alert(`바꾸지 못했습니다: ${e.message}`);
  }
  loadAdmin();
}
$('open-admin').onclick = () => ($('settings').close(), $('admin').showModal(), loadAdmin());
$('admin-refresh').onclick = loadAdmin;
$('admin-search').oninput = renderAdmin;
for (const b of $('doc-tabs').children) b.onclick = () => ((state.docTab = b.dataset.doc), renderLines());
// 설명서의 탭: 웹, 앱, 단축키
for (const b of $('guide-tabs').children) {
  b.onclick = () => {
    for (const o of $('guide-tabs').children) o.setAttribute('aria-pressed', String(o === b));
    for (const panel of $('help').querySelectorAll('.guide')) panel.hidden = panel.dataset.guide !== b.dataset.guide;
    $('help').querySelector('.dlg-body').scrollTop = 0;
  };
}
$('settings-guide').onclick = () => ($('settings').close(), $('help').showModal());
$('undo').onclick = () => stepHistory(true);
$('redo').onclick = () => stepHistory(false);
window.addEventListener('keydown', (e) => {
  // 글을 치는 중에는 가로채지 않는다(Ctrl+Z도 그 글의 되돌리기다)
  if (e.target.closest?.('input, select, [contenteditable], dialog') || e.isComposing || $('app').hidden) return;
  const key = e.key.toLowerCase();
  if (e.ctrlKey || e.metaKey) {
    // 종이만 키우고 줄인다(브라우저가 화면 전체를 키우는 것을 대신한다)
    if (state.current && ['=', '+', '-', '_', '0'].includes(e.key)) {
      e.preventDefault();
      return void zoomTo(e.key === '0' ? 1 : (zoomGoal?.z ?? rawZoom) * (e.key === '-' || e.key === '_' ? 1 / 1.25 : 1.25));
    }
    if (key !== 'z') return;
    e.preventDefault();
    return void stepHistory(!e.shiftKey);
  }
  if (e.altKey) return;
  // 글자키. e.code로 본다: 한글 자판 상태여도 같은 자리의 키가 통하게
  // 고른 것이 있으면 Delete로 지우고, Esc로 고르기를 푼다
  if (state.tool === 'select' && (state.sel.lines.size || state.sel.strokes.size || state.sel.images.size)) {
    if (e.key === 'Delete' || e.key === 'Backspace') return void (e.preventDefault(), moveSelection(0, 0, true), renderSel());
    if (e.key === 'Escape') return void (clearSel(), renderSel());
    // 화살표로 조금씩 옮긴다(Shift와 함께면 크게). 글 줄이 섞여 있으면 위아래는 한 줄씩
    const dir = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] }[e.key];
    if (dir) {
      const rowH = rowHeightOf(state.current);
      const step = e.shiftKey ? 40 : 8;
      const dy = dir[1] * (state.sel.lines.size ? rowH : step);
      const b = selBounds();
      e.preventDefault();
      return void (moveSelection(Math.max(dir[0] * step, -(b?.x0 ?? 0)), Math.max(dy, -(b?.y0 ?? 0))), renderSel());
    }
    // 그림 하나를 골랐으면 + − 로 키우고 줄인다
    const sole = soleImage();
    if (sole && ['+', '=', '-', '_'].includes(e.key)) {
      const [iid, im] = sole;
      const k = e.key === '-' || e.key === '_' ? 1 / 1.1 : 1.1;
      const w = Math.min(4000, Math.max(40, im.w * k));
      e.preventDefault();
      return void putImages(state.current, [[iid, im, { ...im, w: round1(w), h: round1((w * im.h) / im.w) }]]);
    }
  }
  const tool = { KeyP: 'pen', KeyH: 'highlighter', KeyE: 'eraser', KeyT: 'text', KeyV: 'select' }[e.code];
  if (tool && state.current && canEdit(state.current)) setTool(tool);
  else if (e.code === 'KeyD' && state.current) $('toggle-doc').click();
  else if (e.code === 'KeyN') createNote();
  else if (e.key === '/') $('search').focus();
  else if (e.key === '?') $('help').showModal();
  else return;
  e.preventDefault();
});

// ------------------------------------------------------------------ 설정 창
function applyTheme(theme) {
  if (theme === 'light' || theme === 'dark') document.documentElement.dataset.theme = theme;
  else delete document.documentElement.dataset.theme;
  repaintForTheme();
}
/** 화면 모드가 바뀌면 종이와 목록의 작은 그림을 새 색으로 다시 그린다. */
function repaintForTheme() {
  if (!state.user) return; // 아직 로그인 전
  renderList();
  if (state.current) renderNote();
}
matchMedia('(prefers-color-scheme: dark)').addEventListener('change', repaintForTheme);
applyTheme(localStorage.getItem('inkpick.theme'));

$('open-settings').onclick = async () => {
  $('account-email').textContent = state.user?.email || '';
  $('account-name').textContent = state.user?.name || (state.user?.email || '').split('@')[0];
  $('settings-avatar').textContent = initialOf(state.user);
  showTheme();
  $('settings').showModal();
  try {
    const me = await api('GET', '/api/me');
    const mb = (n) => (n / 1048576).toFixed(n < 10485760 ? 2 : 0);
    $('admin-entry').hidden = !me.admin;
    const { used, quota } = me.usage;
    $('usage-text').textContent = quota ? `${mb(quota)}MB 가운데 ${mb(used)}MB 사용` : `${mb(used)}MB 사용`;
    $('usage-bar').hidden = !quota;
    $('usage-bar').value = quota ? Math.min(100, (used / quota) * 100) : 0;
  } catch {
    $('usage-text').textContent = '사용량을 불러오지 못했습니다.';
  }
  api('GET', '/api/health').then((h) => ($('server-version').textContent = h.version ? String(h.version).slice(0, 7) : '')).catch(() => {});
};
function showTheme() {
  const now = localStorage.getItem('inkpick.theme') || 'auto';
  for (const b of $('theme').children) b.setAttribute('aria-pressed', String(b.dataset.theme === now));
}
for (const b of $('theme').children) {
  b.onclick = () => {
    if (b.dataset.theme === 'auto') localStorage.removeItem('inkpick.theme');
    else localStorage.setItem('inkpick.theme', b.dataset.theme);
    applyTheme(b.dataset.theme);
    showTheme();
  };
}
$('logout').onclick = logout;
$('logout-all').onclick = async () => {
  if (!confirm('앱과 다른 브라우저를 포함해 모든 기기에서 로그아웃할까요? 노트는 지워지지 않습니다.')) return;
  try {
    await api('POST', '/api/logout-all');
    logout();
  } catch (e) {
    alert(`로그아웃하지 못했습니다: ${e.message}`);
  }
};
$('delete-account').onclick = async () => {
  const email = state.user?.email || state.user?.name || '';
  const typed = prompt(`서버에 있는 노트와 계정 정보를 모두 지웁니다. 되돌릴 수 없습니다.\n계속하려면 이메일을 그대로 입력하세요:\n${email}`);
  if (typed == null) return;
  if (typed.trim() !== email) return void alert('이메일이 맞지 않아 지우지 않았습니다.');
  try {
    await api('DELETE', '/api/me', { confirm: email });
    state.queue = []; // 지운 계정으로 더 보낼 것이 없다(나갈 때 "못 보낸 것이 있다"고 묻지 않게)
    alert('계정을 지웠습니다.');
    logout();
  } catch (e) {
    alert(`지우지 못했습니다: ${e.message}`);
  }
};
window.addEventListener('resize', drawPaper);

// ------------------------------------------------------------------ 종이 확대·축소
const ZOOM_MIN = 0.25, ZOOM_MAX = 4;
let rawZoom = 1; // 맞춤(100%에 붙이기)을 하기 전의 배율
let zoomGoal = null; // 부드럽게 다가가는 중인 목표 배율과 기준 자리
/** 목표 배율까지 여러 장면에 걸쳐 부드럽게 바꾼다(휠, 단추, 단축키). */
function zoomTo(goal, at) {
  goal = Math.min(ZOOM_MAX, Math.max(ZOOM_MIN, goal));
  const running = zoomGoal != null;
  zoomGoal = { z: goal, at };
  if (running) return;
  const step = () => {
    if (!zoomGoal) return;
    const left = Math.log(zoomGoal.z / rawZoom);
    if (Math.abs(left) < 0.004 || matchMedia('(prefers-reduced-motion: reduce)').matches) {
      setZoom(zoomGoal.z, zoomGoal.at);
      zoomGoal = null;
      return;
    }
    setZoom(rawZoom * Math.exp(left * 0.3), zoomGoal.at);
    requestAnimationFrame(step);
  };
  requestAnimationFrame(step);
}
/** 배율을 바꾼다. [at]은 화면 좌표로, 그 자리에 있던 종이의 점이 바꾼 뒤에도 그 자리에 있게 스크롤을 맞춘다(없으면 보이는 곳의 가운데). */
function setZoom(next, at) {
  const wrap = $('paper-wrap');
  rawZoom = Math.min(ZOOM_MAX, Math.max(ZOOM_MIN, next));
  // 거의 원래 크기면 딱 맞춘다. 조금씩 바꾸는 값은 rawZoom에 따로 쌓으므로 100%에 붙어서 안 떨어지는 일은 없다
  const z = Math.abs(rawZoom - 1) < 0.025 ? 1 : rawZoom;
  const old = state.zoom;
  if (z === old) return;
  const box = wrap.getBoundingClientRect();
  const fx = at ? at[0] - box.left : wrap.clientWidth / 2;
  const fy = at ? at[1] - box.top : wrap.clientHeight / 2;
  const px = (wrap.scrollLeft + fx) / old, py = (wrap.scrollTop + fy) / old; // 그 자리의 종이 좌표
  state.zoom = z;
  drawPaper();
  wrap.scrollLeft = px * z - fx;
  wrap.scrollTop = py * z - fy;
  $('zoom-reset').textContent = Math.round(z * 100) + '%';
}
/** 끝 쪽으로 밀고 있으면 종이를 한 화면만큼 더 펼친다. [dx], [dy]는 밀려는 화면 거리다. */
function growToward(dx, dy) {
  const wrap = $('paper-wrap');
  const z = state.zoom;
  let grown = false;
  if (dy > 0 && wrap.scrollTop + wrap.clientHeight + dy > wrap.scrollHeight - 80) {
    state.extent.h = Math.ceil((wrap.scrollHeight + wrap.clientHeight) / z);
    grown = true;
  }
  if (dx > 0 && wrap.scrollLeft + wrap.clientWidth + dx > wrap.scrollWidth - 80) {
    state.extent.w = Math.ceil((wrap.scrollWidth + wrap.clientWidth) / z);
    grown = true;
  }
  if (grown) drawPaper();
}
// 스크롤하면 그 자리의 종이를 다시 그린다. 끝에 가까워지면 미리 펼친다
{
  let queued = false;
  let lastTop = 0, lastLeft = 0;
  $('paper-wrap').addEventListener('scroll', () => {
    const wrap = $('paper-wrap');
    growToward(wrap.scrollLeft - lastLeft, wrap.scrollTop - lastTop);
    lastLeft = wrap.scrollLeft;
    lastTop = wrap.scrollTop;
    if (queued) return;
    queued = true;
    requestAnimationFrame(() => ((queued = false), drawPaper()));
  });
}
// Ctrl+휠, 그리고 트랙패드에서 두 손가락을 벌리고 오므리는 동작(브라우저가 Ctrl+휠로 알려 준다)
$('paper-wrap').addEventListener(
  'wheel',
  (e) => {
    if (!e.ctrlKey && !e.metaKey) return void growToward(e.shiftKey ? e.deltaY : e.deltaX, e.shiftKey ? 0 : e.deltaY); // 그냥 휠은 평소처럼 스크롤. 끝이면 먼저 펼친다
    e.preventDefault();
    const at = [e.clientX, e.clientY];
    const d = e.deltaMode ? e.deltaY * 40 : e.deltaY;
    if (Math.abs(d) >= 40 && Number.isInteger(d)) {
      // 마우스 휠: 한 칸에 8%쯤, 부드럽게 다가간다
      zoomTo((zoomGoal?.z ?? rawZoom) * Math.exp(-Math.sign(d) * 0.08 * Math.min(2, Math.abs(d) / 100)), at);
    } else {
      // 트랙패드 두 손가락: 손가락이 움직인 만큼 바로 따라간다
      zoomGoal = null;
      setZoom(rawZoom * Math.exp(-Math.max(-30, Math.min(30, d)) * 0.008), at);
    }
  },
  { passive: false },
);
$('zoom-in').onclick = () => zoomTo((zoomGoal?.z ?? rawZoom) * 1.25);
$('zoom-out').onclick = () => zoomTo((zoomGoal?.z ?? rawZoom) / 1.25);
$('zoom-reset').onclick = () => zoomTo(1);
// 터치 화면: 두 손가락으로 벌리고 오므린다
{
  const touches = new Map();
  let last = null;
  const read = () => {
    const [a, b] = [...touches.values()];
    return { d: Math.hypot(a.x - b.x, a.y - b.y), cx: (a.x + b.x) / 2, cy: (a.y + b.y) / 2 };
  };
  const wrap = $('paper-wrap');
  wrap.addEventListener('pointerdown', (e) => {
    if (e.pointerType !== 'touch') return;
    touches.set(e.pointerId, { x: e.clientX, y: e.clientY });
    if (touches.size >= 2) {
      e.stopPropagation(); // 둘째 손가락은 선을 긋지 않는다
      last = touches.size === 2 ? read() : null;
      state.drag = null;
      if (state.drawing) (state.drawing = null), drawPaper(); // 첫 손가락이 긋던 선은 버린다
    }
  }, true);
  wrap.addEventListener('pointermove', (e) => {
    if (!touches.has(e.pointerId)) return;
    touches.set(e.pointerId, { x: e.clientX, y: e.clientY });
    if (touches.size !== 2 || !last) return;
    e.stopPropagation();
    const now = read();
    growToward(last.cx - now.cx, last.cy - now.cy);
    wrap.scrollLeft -= now.cx - last.cx;
    wrap.scrollTop -= now.cy - last.cy;
    if (last.d > 0) setZoom(rawZoom * (now.d / last.d), [now.cx, now.cy]);
    last = now;
  }, true);
  const end = (e) => {
    touches.delete(e.pointerId);
    if (touches.size < 2) last = null;
  };
  wrap.addEventListener('pointerup', end, true);
  wrap.addEventListener('pointercancel', end, true);
}
window.addEventListener('online', () => (push(), pull()));
window.addEventListener('beforeunload', (e) => {
  if (state.queue.length) e.preventDefault(); // 아직 못 보낸 것이 있으면 나가기 전에 묻는다
});

renderColors();
boot();
