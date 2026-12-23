// 녹음을 글로 바꾸는 바깥 서비스와 말하는 부분.
// 키는 서버 환경 변수에만 있다(앱과 웹에는 없다). 녹음 파일은 여기서 바로 넘기고 서버에 저장하지 않는다.
//
//   STT_PROVIDER=rtzr   리턴제로:  RTZR_CLIENT_ID, RTZR_CLIENT_SECRET
//   STT_PROVIDER=clova  CLOVA Speech 장문 인식:  CLOVA_SPEECH_INVOKE_URL, CLOVA_SPEECH_SECRET
//   STT_PROVIDER=mock   시험용(정해진 글을 돌려준다)
//
// 어느 서비스든 결과는 같은 모양으로 맞춘다: [{ s: 시작(ms), e: 끝(ms), t: 글, sp?: 말한 사람 번호 }]

const clean = (text) => String(text ?? '').replace(/\s+/g, ' ').trim().slice(0, 2000);

/** 결과 조각을 다듬는다: 빈 것 버리기, 숫자 확인, 시간 순서, 너무 많으면 자르기. */
export function normalizeSegments(list) {
  const out = [];
  for (const seg of Array.isArray(list) ? list : []) {
    const t = clean(seg?.t);
    const s = Math.max(0, Math.round(Number(seg?.s) || 0));
    const e = Math.max(s, Math.round(Number(seg?.e) || s));
    if (!t) continue;
    const one = { s, e, t };
    if (Number.isInteger(seg?.sp) && seg.sp >= 0 && seg.sp < 50) one.sp = seg.sp;
    out.push(one);
    if (out.length >= 5000) break;
  }
  return out.sort((a, b) => a.s - b.s);
}

function formOf(fields, file) {
  const form = new FormData();
  form.set(file.field, new Blob([file.bytes], { type: file.mime }), file.name);
  for (const [k, v] of Object.entries(fields)) form.set(k, v);
  return form;
}

async function readError(res) {
  const text = (await res.text().catch(() => '')).slice(0, 300);
  return `${res.status} ${text}`;
}

function rtzr({ clientId, clientSecret, config, fetchImpl, base = 'https://openapi.vito.ai' }) {
  let token = '';
  let tokenUntil = 0;
  async function authorize() {
    if (token && Date.now() < tokenUntil) return token;
    const res = await fetchImpl(`${base}/v1/authenticate`, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({ client_id: clientId, client_secret: clientSecret }),
      signal: AbortSignal.timeout(20_000),
    });
    if (!res.ok) throw new Error(`리턴제로 인증 실패: ${await readError(res)}`);
    const json = await res.json();
    token = String(json.access_token ?? '');
    if (!token) throw new Error('리턴제로 인증 응답에 토큰이 없습니다.');
    // 토큰은 6시간쯤 간다. 넉넉히 5시간만 쓴다
    tokenUntil = Date.now() + 5 * 3600_000;
    return token;
  }
  return {
    name: 'rtzr',
    /** 녹음을 넘기고 작업 번호를 받는다. */
    async submit(audio, { keywords = [] } = {}) {
      const settings = { use_itn: true, use_disfluency_filter: true, use_paragraph_splitter: true, ...config };
      if (keywords.length) settings.keywords = keywords;
      const res = await fetchImpl(`${base}/v1/transcribe`, {
        method: 'POST',
        headers: { authorization: `bearer ${await authorize()}` },
        body: formOf({ config: JSON.stringify(settings) }, { field: 'file', ...audio }),
        signal: AbortSignal.timeout(180_000),
      });
      if (res.status === 401) token = '';
      if (!res.ok) throw new Error(`리턴제로 접수 실패: ${await readError(res)}`);
      const id = String((await res.json()).id ?? '');
      if (!id) throw new Error('리턴제로가 작업 번호를 주지 않았습니다.');
      return { id };
    },
    /** 작업이 끝났는지 본다. 안 끝났으면 null. */
    async poll(id) {
      const res = await fetchImpl(`${base}/v1/transcribe/${encodeURIComponent(id)}`, {
        headers: { authorization: `bearer ${await authorize()}` },
        signal: AbortSignal.timeout(20_000),
      });
      if (res.status === 401) token = '';
      if (res.status === 429) return null; // 너무 자주 물었다. 다음에 다시
      if (!res.ok) throw new Error(`리턴제로 조회 실패: ${await readError(res)}`);
      const json = await res.json();
      if (json.status === 'failed') throw new Error(`리턴제로 변환 실패: ${clean(json.message ?? json.code ?? '')}`);
      if (json.status !== 'completed') return null;
      return (json.results?.utterances ?? []).map((u) => ({
        s: u.start_at,
        e: (Number(u.start_at) || 0) + (Number(u.duration) || 0),
        t: u.msg,
        sp: u.spkr,
      }));
    },
    pollEveryMs: 5000, // 리턴제로가 권하는 간격. 더 자주 물으면 429를 준다
  };
}

function clova({ invokeUrl, secret, fetchImpl }) {
  return {
    name: 'clova',
    // 장문 인식을 "끝날 때까지 기다렸다 받기"로 쓴다. 그래서 접수와 결과가 한 번에 온다
    async submit(audio) {
      const params = { language: 'ko-KR', completion: 'sync', wordAlignment: false, fullText: false };
      const res = await fetchImpl(`${invokeUrl.replace(/\/$/, '')}/recognizer/upload`, {
        method: 'POST',
        headers: { 'x-clovaspeech-api-key': secret },
        body: formOf({ params: JSON.stringify(params) }, { field: 'media', ...audio }),
        signal: AbortSignal.timeout(30 * 60_000),
      });
      if (!res.ok) throw new Error(`CLOVA Speech 실패: ${await readError(res)}`);
      const json = await res.json();
      if (json.result && json.result !== 'COMPLETED' && json.result !== 'SUCCEEDED') {
        throw new Error(`CLOVA Speech 실패: ${clean(json.message ?? json.result)}`);
      }
      return { segments: (json.segments ?? []).map((g) => ({ s: g.start, e: g.end, t: g.text, sp: Number(g.speaker?.label) - 1 })) };
    },
    async poll() {
      return null;
    },
    pollEveryMs: 5000,
  };
}

function mock() {
  return {
    name: 'mock',
    async submit(audio) {
      if (audio.bytes.length < 4) throw new Error('빈 녹음입니다.');
      return { id: 'mock-1' };
    },
    async poll() {
      return [
        { s: 0, e: 2400, t: '오늘은 스택과 큐를 배웁니다.' },
        { s: 2600, e: 6800, t: '다음 주 수요일까지 자바 과제 제출하세요.', sp: 0 },
        { s: 7000, e: 9000, t: '중간고사 범위는 3장부터 5장까지입니다.' },
      ];
    },
    pollEveryMs: 20,
  };
}

/** 환경 변수를 보고 쓸 서비스를 고른다. 설정이 없으면 null(기능 꺼짐). */
export function createStt({ env = {}, fetchImpl = fetch, log = () => {} } = {}) {
  const which = String(env.STT_PROVIDER ?? '').trim().toLowerCase();
  if (which === 'mock') return mock();
  if (which === 'clova') {
    if (!env.CLOVA_SPEECH_INVOKE_URL || !env.CLOVA_SPEECH_SECRET) {
      log('경고: STT_PROVIDER=clova 인데 CLOVA_SPEECH_INVOKE_URL 또는 CLOVA_SPEECH_SECRET이 없습니다. 녹음 변환을 끕니다.');
      return null;
    }
    return clova({ invokeUrl: env.CLOVA_SPEECH_INVOKE_URL, secret: env.CLOVA_SPEECH_SECRET, fetchImpl });
  }
  if (which === 'rtzr' || (!which && env.RTZR_CLIENT_ID)) {
    if (!env.RTZR_CLIENT_ID || !env.RTZR_CLIENT_SECRET) {
      log('경고: 리턴제로를 쓰려면 RTZR_CLIENT_ID와 RTZR_CLIENT_SECRET이 모두 있어야 합니다. 녹음 변환을 끕니다.');
      return null;
    }
    let config = {};
    try {
      config = env.STT_RTZR_CONFIG ? JSON.parse(env.STT_RTZR_CONFIG) : {};
    } catch {
      log('경고: STT_RTZR_CONFIG가 JSON이 아닙니다. 무시합니다.');
    }
    return rtzr({ clientId: env.RTZR_CLIENT_ID, clientSecret: env.RTZR_CLIENT_SECRET, config, fetchImpl });
  }
  return null;
}
