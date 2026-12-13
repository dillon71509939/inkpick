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
  const batch = state.queue.slice(0, 500);
  try {
    // 글 줄은 "서버가 마지막으로 알던 글"(base)을 같이 보낸다. 그 사이 다른 사람이 고쳤으면 서버가 둘을 합친다
    const records = batch.map((r) => (r.kind === 'line' && !r.deleted ? { ...r, base: state.lineBase.get(r.id) ?? '' } : r));
    const { applied } = await api('POST', '/api/sync', { device: DEVICE, records });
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
      const { records, more, shares } = await api('GET', `/api/sync?since=${state.since}&limit=1000`);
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
      if (state.current === r.id) state.current = null;
    } else state.notes.set(r.id, r.data);
  } else if (r.kind === 'folder') {
    if (r.deleted) state.folders.delete(r.id);
    else state.folders.set(r.id, r.data);
  } else if (r.kind === 'stroke' && r.noteId) {
    const map = bucket(state.strokes, r.noteId);
    if (r.deleted) map.delete(r.id);
    else map.set(r.id, r.data);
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

async function enter(user) {
  state.user = user;
  $('login').hidden = true;
  $('app').hidden = false;
  $('who').textContent = user.email || user.name;
  connect();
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

function renderFilter() {
  const count = (test) => [...state.notes.values()].filter((n) => !n.trashedAt && test(n)).length;
  const options = [
    ['all', `전체 (${count(() => true)})`],
    ['fav', `★ 즐겨찾기 (${count((n) => n.fav)})`],
    ['shared', `공유 노트 (${[...state.notes.entries()].filter(([id, n]) => !n.trashedAt && (state.sharedWithMe.has(id) || state.sharedByMe.has(id))).length})`],
    ...folderList().map(([id, f]) => [`folder:${id}`, `${f.name || '(이름 없음)'} (${count((n) => n.subject === id)})`]),
    ['none', `폴더 없음 (${count((n) => !n.subject || !state.folders.has(n.subject))})`],
    ['trash', `휴지통 (${[...state.notes.values()].filter((n) => n.trashedAt).length})`],
  ];
  if (!options.some(([v]) => v === state.filter)) state.filter = 'all'; // 보던 폴더가 지워졌다
  fillSelect($('filter'), options, state.filter);
}

function noteText(id) {
  const lines = state.lines.get(id);
  if (!lines) return '';
  return [...lines.entries()].sort((a, b) => a[0] - b[0]).map(([, l]) => (l.t || '').trim()).filter(Boolean).join(' ');
}

function renderList() {
  renderFilter();
  const q = state.query.trim().toLowerCase();
  const list = shownNotes()
    .filter(([id, n]) => !q || (n.title || '').toLowerCase().includes(q) || noteText(id).toLowerCase().includes(q))
    .sort((a, b) => (b[1].updatedAt || 0) - (a[1].updatedAt || 0));
  const ul = $('notes');
  ul.replaceChildren(
    ...list.map(([id, n]) => {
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
      t.append(n.title || '(제목 없음)');
      if (state.sharedWithMe.has(id) || state.sharedByMe.has(id)) {
        const badge = document.createElement('span');
        badge.className = 'badge';
        badge.textContent = state.sharedWithMe.has(id) ? '공유받음' : '공유 중';
        t.append(badge);
      }
      const s = document.createElement('span');
      s.className = 's';
      const date = n.updatedAt ? new Date(n.updatedAt).toLocaleDateString('ko-KR', { month: 'numeric', day: 'numeric' }) : '';
      s.textContent = [date, n.summary || noteText(id)].filter(Boolean).join(' · ');
      button.append(t, s);
      button.onclick = () => openNote(id);
      li.append(button);
      return li;
    }),
  );
}

function openNote(id) {
  state.current = id;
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
}

// ------------------------------------------------------------------ 종이 그리기
const paper = $('paper');
const ctx = paper.getContext('2d');
const rowHeightOf = (id) => state.notes.get(id)?.rowHeight || 64;
const css = (argb) => `rgba(${(argb >> 16) & 255},${(argb >> 8) & 255},${argb & 255},${((argb >>> 24) & 255) / 255})`;
const isHighlighter = (s) => ((s.c >>> 24) & 255) < 255;

function renderNote(resetScroll = false) {
  const id = state.current;
  const note = id ? state.notes.get(id) : null;
  $('empty').hidden = !!note;
  $('note').hidden = !note;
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
  fillSelect($('paper-kind'), PAPER_KINDS.map(([v, label]) => [v, `종이: ${label}`]), note.paper || 'lined');
  renderUndo();
  drawPaper();
  renderTyped();
  renderLines();
  if (resetScroll) $('paper-wrap').scrollTo(0, 0);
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
  const width = Math.max(wrap.clientWidth, Math.ceil(maxX + 80));
  const height = Math.max(wrap.clientHeight, Math.ceil(maxY / rowH + 6) * rowH);
  const ratio = window.devicePixelRatio || 1;
  if (paper.width !== Math.round(width * ratio) || paper.height !== Math.round(height * ratio)) {
    paper.width = Math.round(width * ratio);
    paper.height = Math.round(height * ratio);
    paper.style.width = width + 'px';
    paper.style.height = height + 'px';
  }
  ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
  ctx.fillStyle = '#fcfcf8';
  ctx.fillRect(0, 0, width, height);
  ctx.strokeStyle = '#dde3ea';
  ctx.lineWidth = 1;
  // 종이 모양(앱과 같은 이름): 줄·좁은 줄·넓은 줄 / 격자·좁은 격자·넓은 격자 / 점 / 빈 페이지
  const kind = state.notes.get(state.current)?.paper || 'lined';
  const hLines = (gap) => {
    for (let y = gap; y < height; y += gap) (ctx.moveTo(0, y + 0.5), ctx.lineTo(width, y + 0.5));
  };
  const vLines = (gap) => {
    for (let x = gap; x < width; x += gap) (ctx.moveTo(x + 0.5, 0), ctx.lineTo(x + 0.5, height));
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
    ctx.fillStyle = '#b9c2cf';
    const gap = rowH / 2;
    for (let y = gap; y < height; y += gap) for (let x = gap; x < width; x += gap) ctx.fillRect(x - 1, y - 1, 2, 2);
  }
  // 형광펜을 먼저(글씨 아래에), 그 위에 펜
  for (const s of strokes) if (isHighlighter(s)) drawStroke(s);
  for (const s of strokes) if (!isHighlighter(s)) drawStroke(s);
}

function drawStroke(s) {
  const p = s.p;
  if (!p.length) return;
  ctx.strokeStyle = ctx.fillStyle = css(s.c);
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
  const box = paper.getBoundingClientRect();
  return [Math.round((e.clientX - box.left) * 10) / 10, Math.round((e.clientY - box.top) * 10) / 10];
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

// ------------------------------------------------------------------ 실행 취소·다시 실행(획만)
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
  box.style.height = Math.round(rowH * 0.5) + 'px';
  box.textContent = text;
  box.setAttribute('aria-label', '키보드로 쓴 줄');
  let timer = null;
  box.addEventListener('keydown', (e) => {
    if (e.isComposing) return; // 한글을 조합하는 중의 엔터는 글자 확정이다
    if (e.key === 'Enter' || e.key === 'Escape') {
      e.preventDefault();
      box.blur();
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
  box.addEventListener('focus', () => sendPresence(true));
  box.addEventListener('blur', () => {
    clearTimeout(timer);
    saveTyped(box, x, true);
    sendPresence(true);
  });
  return box;
}

function startTyping(x, y) {
  const rowH = rowHeightOf(state.current);
  const lines = bucket(state.lines, state.current);
  let row = Math.max(0, Math.floor(y / rowH)); // 그 자리의 줄 번호. 이미 쓰는 번호면 아래의 빈 번호
  while (lines.has(row)) row++;
  const box = typedBox(row, x, Math.round(y - rowH * 0.25), '', rowH);
  $('typed').append(box);
  setTimeout(() => box.focus(), 0);
}

/** 입력 칸의 글을 저장한다. [done]이면 입력을 끝낸 것(칸을 다시 그린다), 아니면 치는 중의 중간 저장. */
function saveTyped(box, x, done) {
  const noteId = state.current;
  if (!noteId || !box.isConnected) return;
  const row = Number(box.dataset.row);
  const raw = box.textContent.replace(/\n/g, ' ');
  const text = done ? raw.trim() : raw;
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

function renderLines() {
  const lines = [...(state.lines.get(state.current)?.entries() || [])]
    .filter(([, l]) => (l.t || '').trim())
    .sort((a, b) => (a[1].y ?? a[0] * rowHeightOf(state.current)) - (b[1].y ?? b[0] * rowHeightOf(state.current)));
  $('lines').replaceChildren(
    ...lines.map(([, l]) => {
      const li = document.createElement('li');
      li.textContent = l.t.trim();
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
  $('colors').hidden = state.tool === 'eraser' || state.tool === 'text';
  $('width').hidden = state.tool !== 'pen';
  $('colors').replaceChildren(
    ...colors.map((c, i) => {
      const b = document.createElement('button');
      b.style.background = css((c | 0xff000000) >>> 0);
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

for (const b of document.querySelectorAll('[data-tool]')) {
  b.onclick = () => {
    state.tool = b.dataset.tool;
    for (const o of document.querySelectorAll('[data-tool]')) o.setAttribute('aria-pressed', String(o === b));
    $('paper-wrap').dataset.tool = state.tool;
    renderColors();
  };
}

$('new-note').onclick = () => {
  const id = newId();
  const now = Date.now();
  state.notes.set(id, { title: '', rowHeight: 64, createdAt: now, updatedAt: now });
  enqueue({ kind: 'note', id, data: state.notes.get(id) });
  openNote(id);
  $('title').focus();
};

let titleTimer = null;
$('title').oninput = () => {
  clearTimeout(titleTimer);
  const id = state.current;
  titleTimer = setTimeout(() => touchNote(id, { title: $('title').value.trim() }), 400); // 글자마다 보내지 않는다
};

$('delete-note').onclick = () => {
  const id = state.current;
  if (!id || !confirm('노트를 휴지통으로 옮길까요? 휴지통에서 30일 안에 되살릴 수 있습니다.')) return;
  touchNote(id, { trashedAt: Date.now() });
  openNote(null);
};

$('back').onclick = () => openNote(null);
$('search').oninput = (e) => ((state.query = e.target.value), renderList());
$('filter').onchange = (e) => ((state.filter = e.target.value), renderList());
$('fav').onclick = () => {
  const note = state.notes.get(state.current);
  if (!note) return;
  const { fav, ...rest } = note; // 앱과 같게: 즐겨찾기가 아니면 fav를 아예 적지 않는다
  state.notes.set(state.current, rest);
  touchNote(state.current, fav ? {} : { fav: true });
  renderNote();
};
$('folder').onchange = (e) => {
  const note = state.notes.get(state.current);
  if (!note) return;
  const { subject, ...rest } = note;
  state.notes.set(state.current, rest);
  touchNote(state.current, e.target.value ? { subject: e.target.value } : {});
};
$('paper-kind').onchange = (e) => {
  const note = state.notes.get(state.current);
  if (!note) return;
  const { paper: old, ...rest } = note; // 기본(줄)이면 적지 않는다
  state.notes.set(state.current, rest);
  touchNote(state.current, e.target.value === 'lined' ? {} : { paper: e.target.value });
  drawPaper();
};
$('restore').onclick = () => {
  const note = state.notes.get(state.current);
  if (!note) return;
  const { trashedAt, ...rest } = note;
  state.notes.set(state.current, rest);
  touchNote(state.current);
  renderNote();
};
fillSelect($('width'), PEN_WIDTHS.map(([w, label]) => [String(w), `굵기: ${label}`]), String(state.penWidth));
$('width').onchange = (e) => {
  state.penWidth = Number(e.target.value) || 3;
  localStorage.setItem('inkpick.penWidth', String(state.penWidth));
};
$('undo').onclick = () => stepHistory(true);
$('redo').onclick = () => stepHistory(false);
window.addEventListener('keydown', (e) => {
  // 글을 치는 중의 Ctrl+Z는 그 글의 되돌리기다
  if (!(e.ctrlKey || e.metaKey) || e.key.toLowerCase() !== 'z' || e.target.closest?.('input, [contenteditable], dialog')) return;
  e.preventDefault();
  stepHistory(!e.shiftKey);
});

// ------------------------------------------------------------------ 설정 창
function applyTheme(theme) {
  if (theme === 'light' || theme === 'dark') document.documentElement.dataset.theme = theme;
  else delete document.documentElement.dataset.theme;
}
applyTheme(localStorage.getItem('inkpick.theme'));

$('open-settings').onclick = async () => {
  $('account-email').textContent = state.user?.email || state.user?.name || '';
  $('theme').value = localStorage.getItem('inkpick.theme') || 'auto';
  $('settings').showModal();
  try {
    const me = await api('GET', '/api/me');
    const mb = (n) => (n / 1048576).toFixed(n < 10485760 ? 2 : 0);
    const { used, quota } = me.usage;
    $('usage-text').textContent = quota ? `저장 공간 ${mb(used)}MB / ${mb(quota)}MB 사용` : `저장 공간 ${mb(used)}MB 사용`;
    $('usage-bar').hidden = !quota;
    $('usage-bar').value = quota ? Math.min(100, (used / quota) * 100) : 0;
  } catch {
    $('usage-text').textContent = '사용량을 불러오지 못했습니다.';
  }
  api('GET', '/api/health').then((h) => ($('server-version').textContent = h.version ? `서버 버전 ${String(h.version).slice(0, 7)}` : '')).catch(() => {});
};
$('theme').onchange = (e) => {
  if (e.target.value === 'auto') localStorage.removeItem('inkpick.theme');
  else localStorage.setItem('inkpick.theme', e.target.value);
  applyTheme(e.target.value);
};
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
window.addEventListener('online', () => (push(), pull()));
window.addEventListener('beforeunload', (e) => {
  if (state.queue.length) e.preventDefault(); // 아직 못 보낸 것이 있으면 나가기 전에 묻는다
});

renderColors();
boot();
