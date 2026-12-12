#!/bin/sh
# 컨테이너가 켜질 때 먼저 도는 스크립트.
# NAS에서 연결한 data 폴더는 보통 root 것이라, 서버가 쓰는 계정(node)이 DB 파일을 만들지 못한다.
# 그래서 root로 시작해 폴더의 주인을 바꾼 다음, 권한을 내려놓고(node 계정으로) 서버를 켠다.
set -e
if [ "$(id -u)" = "0" ]; then
  mkdir -p "$DATA_DIR"
  chown -R node:node "$DATA_DIR" 2>/dev/null || true
  if su-exec node test -w "$DATA_DIR"; then
    exec su-exec node "$@"
  fi
  # 주인을 바꿀 수 없는 저장소(일부 NAS 공유 폴더): root로 켠다
  echo "알림: $DATA_DIR 의 주인을 바꿀 수 없어 root 계정으로 실행합니다."
fi
exec "$@"
