// 로그인한 사용자를 대신해 AI(Gemini)를 불러 준다. 키는 서버에만 있고 앱·웹에는 가지 않는다.
//
// 아무 글이나 시킬 수 있는 통로가 되지 않도록, 지시문(system)은 서버가 가진 세 가지 일만 쓴다:
//   lines  필기 줄 교정 + 일정 찾기      doc  문서 정리      speech  녹음 요약
// 지시문은 앱(lib/services/llm_service.dart)의 것과 같다. prompts.json은 그 파일에서 뽑은 것이고, 테스트가 둘이 같은지 본다.
import { readFileSync } from 'node:fs';

export const PROMPTS = JSON.parse(readFileSync(new URL('./prompts.json', import.meta.url), 'utf8'));
export const LLM_TASKS = Object.keys(PROMPTS);

const FALLBACK_MODELS = ['gemini-3.1-flash-lite', 'gemini-2.5-flash-lite', 'gemini-2.5-flash'];

/** Gemini 응답에서 모델이 낸 글만 꺼낸다. */
export function textOf(json) {
  const parts = json?.candidates?.[0]?.content?.parts;
  if (!Array.isArray(parts)) return null;
  const text = parts.map((p) => (typeof p?.text === 'string' ? p.text : '')).join('');
  return text.trim() ? text : null;
}

/** 환경 변수에 키가 있으면 호출기를 만든다. 없으면 null(기능 꺼짐). */
export function createLlm({ env = {}, fetchImpl = fetch, log = () => {} } = {}) {
  const key = String(env.GEMINI_API_KEY ?? '').trim();
  if (!key) return null;
  const first = String(env.GEMINI_MODEL ?? '').trim() || 'gemini-2.5-flash-lite';
  const models = [first, ...FALLBACK_MODELS.filter((m) => m !== first)];
  let good = 0; // 마지막으로 잘 된 모델(없는 모델을 매번 다시 두드리지 않게)

  return {
    name: 'gemini',
    model: () => models[good],
    /** task의 지시문과 사용자의 글로 한 번 부른다. 글(JSON 문자열)을 돌려준다. */
    async generate(task, user) {
      const body = JSON.stringify({
        systemInstruction: { parts: [{ text: PROMPTS[task] }] },
        contents: [{ role: 'user', parts: [{ text: user }] }],
        generationConfig: { temperature: 0, responseMimeType: 'application/json' },
      });
      let retried = false;
      for (let i = good; i < models.length; ) {
        let res;
        try {
          res = await fetchImpl(`https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(models[i])}:generateContent`, {
            method: 'POST',
            // 키는 주소가 아니라 머리말로 보낸다(주소는 기록에 남기 쉽다)
            headers: { 'content-type': 'application/json', 'x-goog-api-key': key },
            body,
            signal: AbortSignal.timeout(45_000),
          });
        } catch (e) {
          throw new LlmError(504, 'AI가 제때 답하지 않았습니다.', `연결 실패: ${e.name}`);
        }
        if (res.ok) {
          const text = textOf(await res.json().catch(() => null));
          if (!text) throw new LlmError(502, 'AI의 답에 내용이 없습니다.', '빈 응답');
          good = i;
          return text;
        }
        if (res.status === 404 && i + 1 < models.length) {
          i++; // 이 모델이 없으면 다음 후보로
          continue;
        }
        if ((res.status === 429 || res.status >= 500) && !retried) {
          retried = true;
          await new Promise((r) => setTimeout(r, 1200));
          continue;
        }
        // 바깥 서비스의 오류 글은 사용자에게 그대로 내보내지 않는다
        const detail = `${res.status} ${(await res.text().catch(() => '')).replace(/\s+/g, ' ').slice(0, 200)}`;
        log('AI 호출 실패:', detail);
        if (res.status === 429) throw new LlmError(429, '지금 AI 요청이 많습니다. 잠시 뒤에 다시 해 주세요.', detail);
        throw new LlmError(502, 'AI를 부르지 못했습니다. 잠시 뒤에 다시 해 주세요.', detail);
      }
      throw new LlmError(502, 'AI를 부르지 못했습니다.', '쓸 수 있는 모델 없음');
    },
  };
}

export class LlmError extends Error {
  constructor(status, message, detail) {
    super(message);
    this.status = status;
    this.detail = detail;
  }
}
