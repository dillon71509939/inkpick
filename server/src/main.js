// 서버를 켜는 곳. 설정은 전부 환경 변수로 받는다(비밀값을 코드에 적지 않는다).
//   PORT              듣는 포트 (기본 8080)
//   DATA_DIR          DB 파일을 둘 폴더 (기본 ./data). Docker에서는 볼륨에 연결한다
//   SESSION_SECRET    세션 토큰 서명용 비밀값, 32자 이상 (필수)
//   GOOGLE_CLIENT_IDS 구글 OAuth 클라이언트 ID. 여러 개면 쉼표로 구분. 첫 번째가 웹용
//   USER_QUOTA_MB     한 사람이 쓸 수 있는 양(MB). 기본 100. 0이면 제한 없음
//   MAX_USERS         가입할 수 있는 사람 수. 기본 300. 0이면 제한 없음
//   DEV_LOGIN=1       개발용 로그인 허용. 운영에서는 주지 않는다
//   BACKUP_KEEP       날마다 뜨는 DB 백업을 며칠 치 남길지 (기본 7, 0이면 끔). DATA_DIR/backup 에 쌓인다
import { mkdirSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { openDb } from './db.js';
import { Auth } from './auth.js';
import { createApp } from './app.js';
import { createStt } from './stt.js';
import { createLlm } from './llm.js';
import { scheduleBackups } from './backup.js';

const here = path.dirname(fileURLToPath(import.meta.url));
const port = Number(process.env.PORT ?? 8080);
const dataDir = process.env.DATA_DIR ?? path.join(here, '..', 'data');
const googleClientIds = (process.env.GOOGLE_CLIENT_IDS ?? '').split(',').map((s) => s.trim()).filter(Boolean);
const devLogin = process.env.DEV_LOGIN === '1';
const number = (value, fallback) => (Number.isFinite(Number(value)) && value !== undefined && value !== '' ? Number(value) : fallback);
const quotaMb = number(process.env.USER_QUOTA_MB, 100);
const maxUsers = number(process.env.MAX_USERS, 300);

mkdirSync(dataDir, { recursive: true });
const store = openDb(path.join(dataDir, 'inkpick.db'), { quotaBytes: Math.round(quotaMb * 1024 * 1024), maxUsers });
// 날마다 DB를 한 벌 떠 둔다(BACKUP_KEEP=남길 개수, 0이면 끔)
const backupKeep = number(process.env.BACKUP_KEEP, 7);
if (backupKeep > 0) scheduleBackups(store.db, path.join(dataDir, 'backup'), { keep: backupKeep, log: (...a) => console.log(new Date().toISOString(), ...a) });
const auth = new Auth({ secret: process.env.SESSION_SECRET ?? '', googleClientIds });
const version = process.env.APP_VERSION || 'dev';
const say = (...a) => console.log(new Date().toISOString(), ...a);
// 녹음을 글로 바꾸는 서비스. 키가 없으면 기능이 꺼진다(앱과 웹에는 "켜져 있지 않다"고 보인다)
const stt = createStt({ env: process.env, log: say });
const sttLimits = {
  monthlyMinutes: number(process.env.STT_MONTHLY_MINUTES, 180),
  maxMb: number(process.env.STT_MAX_MB, 60),
  maxMinutes: number(process.env.STT_MAX_MINUTES, 180),
};
const adminEmails = (process.env.ADMIN_EMAILS ?? '').split(',').map((s) => s.trim()).filter(Boolean);
const llm = createLlm({ env: process.env, log: (...a) => console.log(new Date().toISOString(), ...a) });
console.log(llm ? `AI 대신 부르기 켜짐(${llm.model()})` : 'AI 대신 부르기 꺼짐(GEMINI_API_KEY 없음)');
const server = createApp({
  store,
  auth,
  googleClientIds,
  devLogin,
  version,
  stt,
  sttLimits,
  adminEmails,
  llm,
  llmDaily: number(process.env.LLM_DAILY, 300),
  appRelease: { repo: process.env.APP_RELEASE_REPO ?? 'dillon71509939/inkpick', token: process.env.APP_RELEASE_TOKEN ?? '' },
  publicDir: path.join(here, '..', 'public'),
  log: (...a) => console.log(new Date().toISOString(), ...a),
});

server.listen(port, () => {
  console.log(`버전 ${version}`);
  console.log(`잉크픽 서버가 ${port}번 포트에서 듣고 있습니다. 구글 클라이언트 ${googleClientIds.length}개, 개발 로그인 ${devLogin ? '켜짐' : '꺼짐'}, 한 사람 ${quotaMb || '무제한'}MB, 가입 ${maxUsers || '무제한'}명까지`);
  console.log(`녹음 변환 ${stt ? `${stt.name}, 한 사람 한 달 ${sttLimits.monthlyMinutes}분, 파일 ${sttLimits.maxMb}MB·${sttLimits.maxMinutes}분까지` : '꺼짐'}, 관리자 ${adminEmails.length}명`);
  if (googleClientIds.length === 0 && !devLogin) console.log('경고: GOOGLE_CLIENT_IDS가 없어 아무도 로그인할 수 없습니다.');
});

// 어디선가 처리하지 못한 오류가 나도 서버 전체가 꺼지지 않게 한다(요청 하나 때문에 모두가 끊기는 일을 막는다).
// 기록만 남기고 계속 돈다. 내용에 사용자 글이 섞일 수 있어 오류의 종류와 위치만 적는다
process.on('unhandledRejection', (e) => {
  console.log(new Date().toISOString(), '처리하지 못한 오류:', e instanceof Error ? `${e.name}: ${e.message}`.slice(0, 300) : typeof e, e instanceof Error ? String(e.stack).split('\n').slice(1, 4).join(' | ') : '');
});

// 컨테이너가 멈출 때 하던 일을 마치고 DB를 닫는다
for (const signal of ['SIGTERM', 'SIGINT']) {
  process.on(signal, () => {
    server.close(() => {
      store.close();
      process.exit(0);
    });
    setTimeout(() => process.exit(0), 5000).unref();
  });
}
