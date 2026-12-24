// DB를 날마다 한 번 통째로 떠 둔다(같은 폴더의 backup/ 아래, 최근 것만 남긴다).
//
// 막아 주는 것: DB 파일이 깨지거나, 실수로 지워지거나, 잘못된 버전이 데이터를 망가뜨린 경우.
// 막아 주지 못하는 것: 디스크 자체가 죽는 경우(같은 디스크에 있다). 그래서 backup 폴더는 다른 곳에도 복사해 두는 것이 좋다.
import { mkdirSync, readdirSync, rmSync, statSync } from 'node:fs';
import path from 'node:path';

const NAME = /^inkpick-(\d{4}-\d{2}-\d{2})\.db$/;

/** 남겨 둘 것만 빼고 오래된 것부터 지울 파일 이름들. */
export function toPrune(names, keep) {
  const ours = names.filter((n) => NAME.test(n)).sort();
  return ours.slice(0, Math.max(0, ours.length - keep));
}

/**
 * 오늘 것이 없으면 뜬다. 떴으면 파일 경로, 이미 있으면 null.
 * VACUUM INTO는 쓰는 중에도 앞뒤가 맞는 한 벌을 만들어 준다(서버를 멈출 필요가 없다).
 */
export function backupNow(db, dir, { keep = 7, now = new Date() } = {}) {
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  const day = new Date(now.getTime() + 9 * 3600_000).toISOString().slice(0, 10); // 한국 날짜
  const file = path.join(dir, `inkpick-${day}.db`);
  let made = null;
  let exists = true;
  try {
    statSync(file);
  } catch {
    exists = false;
  }
  if (!exists) {
    db.exec(`VACUUM INTO '${file.replaceAll("'", "''")}'`);
    made = file;
  }
  for (const old of toPrune(readdirSync(dir), keep)) rmSync(path.join(dir, old), { force: true });
  return made;
}

/** 켜질 때 한 번, 그 뒤로 6시간마다 "오늘 것이 있나" 본다. */
export function scheduleBackups(db, dir, { keep = 7, log = () => {} } = {}) {
  const run = () => {
    try {
      const made = backupNow(db, dir, { keep });
      if (made) log('DB 백업:', path.basename(made));
    } catch (e) {
      log('DB 백업 실패:', e.message);
    }
  };
  run();
  const timer = setInterval(run, 6 * 3600_000);
  timer.unref();
  return () => clearInterval(timer);
}
