# 잉크픽 동기화 서버

앱과 웹이 같은 노트를 보게 하는 서버. 노트의 속은 해석하지 않고, 앱과 웹이 보내는 **레코드**에 번호를 매겨 보관하고 "바뀌었다"고 알려 주는 일만 한다.

```
앱(Flutter) ─┐
             ├─ https://memo.도메인 ─ Cloudflare 터널 ─ NAS (이 컨테이너 + data 폴더)
웹(public/) ─┘
```

## 생각하는 방법

| 말 | 뜻 |
|---|---|
| 레코드 | `(kind, id)`로 구분되는 한 조각. 노트 한 개, 획 한 개, 글 한 줄 |
| seq | 서버가 받은 순서대로 매기는 번호. 기기는 "N번까지 받았다"만 기억한다 |
| pull | `GET /api/sync?since=N` → N번 뒤에 바뀐 레코드만 받는다 |
| push | `POST /api/sync` → 고친 레코드를 보낸다. 같은 `(kind, id)`는 나중에 도착한 것이 이긴다 |
| 알림 | WebSocket으로 `{type:"changed", latest}`. 내용은 싣지 않는다. 받은 기기가 pull 한다 |

획은 한 번 그으면 바뀌지 않고 "있다/지웠다"뿐이라, 두 기기에서 동시에 그어도 둘 다 남는다. 글 한 줄을 두 기기에서 동시에 고치면 나중에 도착한 쪽이 남는다.

## 레코드 종류와 내용

내용(`data`)은 앱이 노트를 저장하는 모양과 같다.

| kind | id | noteId | data |
|---|---|---|---|
| `note` | 노트 고유 id | – | `title, rowHeight, subject(폴더 id), fav, doc, summary, createdAt, updatedAt, trashedAt` |
| `stroke` | 획 고유 id | 노트 id | `c`(색 ARGB), `w`(굵기), `t0`, `r`(줄 번호, 선택), `p: [[x, y, 지난 시간], …]` |
| `line` | `노트id:줄번호` | 노트 id | `t`(글), `m`(사람이 고쳤는가), `r`(고치기 전), `x, y`(키보드로 쓴 줄의 자리) |
| `folder` | 폴더 고유 id | – | `name, aliases, color` |
| `event` | 일정 고유 id | 노트 id(선택) | 일정 한 건 |
| `slot` | 시간표 칸 id | – | `folder, weekday, start, end, room` |

## 주소

| 주소 | 하는 일 |
|---|---|
| `POST /api/auth/google` `{idToken}` | 구글 ID 토큰을 확인하고 세션 토큰을 준다 |
| `GET /api/me` | 내 정보와 지금 번호 |
| `GET /api/sync?since=N&limit=500` | N번 뒤의 레코드 |
| `POST /api/sync` `{device, records:[…]}` | 레코드 저장 |
| `POST /api/ws-ticket` | WebSocket 입장권(30초, 한 번) |
| `WS /ws?ticket=…` | 알림 통로 |
| `GET /api/health` | 살아 있는지 |

`/api/health`, `/api/config`, 로그인 말고는 모두 `Authorization: Bearer 세션토큰`이 필요하다.

## 설정 (환경 변수)

| 이름 | 뜻 |
|---|---|
| `SESSION_SECRET` | 세션 토큰 서명용 비밀값. 32자 이상. **깃·채팅에 올리지 않는다** |
| `GOOGLE_CLIENT_IDS` | 구글 OAuth 클라이언트 ID. 쉼표로 여러 개. 첫 번째가 웹용 |
| `DATA_DIR` | DB 파일 폴더(기본 `/data`) |
| `PORT` | 포트(기본 8080) |
| `USER_QUOTA_MB` | 한 사람이 쓸 수 있는 양(MB). 기본 100. 넘으면 올리기가 507로 거절되고, 지우면 다시 된다 |
| `MAX_USERS` | 가입할 수 있는 사람 수. 기본 300. 넘으면 새 구글 계정의 로그인이 403으로 거절된다 |
| `DEV_LOGIN=1` | 개발용 로그인. 운영에서는 쓰지 않는다 |
| `STT_PROVIDER` | 녹음을 글로 바꾸는 서비스. `rtzr`(리턴제로) 또는 `clova`(CLOVA Speech). 비우면 기능이 꺼진다 |
| `RTZR_CLIENT_ID`, `RTZR_CLIENT_SECRET` | 리턴제로 개발자 사이트에서 받은 값. **깃·채팅에 올리지 않는다** |
| `CLOVA_SPEECH_INVOKE_URL`, `CLOVA_SPEECH_SECRET` | CLOVA Speech를 쓸 때. **깃·채팅에 올리지 않는다** |
| `STT_MONTHLY_MINUTES` | 한 사람이 한 달에 바꿀 수 있는 분. 기본 180. 사람마다 다르게 주려면 관리자 화면에서 바꾼다 |
| `STT_MAX_MB`, `STT_MAX_MINUTES` | 녹음 하나의 최대 크기(기본 60MB)와 길이(기본 180분) |
| `GEMINI_API_KEY` | 로그인한 사람을 대신해 AI를 부를 때 쓰는 키. 넣으면 앱에서 키 없이 AI를 쓸 수 있다. **깃·채팅에 올리지 않는다** |
| `GEMINI_MODEL`, `LLM_DAILY` | 쓸 모델(기본 `gemini-2.5-flash-lite`)과 한 사람의 하루 횟수(기본 300) |
| `APP_RELEASE_REPO` | 앱의 새 버전을 알려 줄 때 볼 깃허브 저장소(기본 `dillon71509939/inkpick`). 저장소가 비공개면 앱의 업데이트 확인이 되지 않는다 |
| `APP_RELEASE_TOKEN` | 저장소가 비공개일 때만. 그 저장소를 읽을 수만 있는 깃허브 토큰(fine-grained, Contents 읽기). 넣으면 서버가 설치 파일을 받아 앱에 건넨다(`/api/app/apk/버전`). **깃·채팅에 올리지 않는다** |
| `BACKUP_KEEP` | 날마다 뜨는 DB 백업을 며칠 치 남길지(기본 7, 0이면 끔). `data/backup/inkpick-날짜.db`로 쌓인다. 같은 디스크라 디스크 고장은 못 막으므로 이 폴더를 다른 곳에도 복사해 두는 것이 좋다. 되살릴 때는 서버를 끄고 백업 파일을 `data/inkpick.db`로 바꿔 놓는다 |
| `ADMIN_EMAILS` | 관리자 구글 이메일. 쉼표로 여러 명. 웹 설정에 "사용자와 사용량"이 보인다 |

### 녹음을 글로 바꾸기

앱이나 웹이 녹음 파일을 `POST /api/stt`로 올리면 서버는 저장하지 않고 변환 서비스로 넘긴 뒤 작업 번호를 돌려준다. 결과는 `GET /api/stt/번호`로 받아 가고, 하루 뒤 서버에서 지운다. 받아 간 글은 `rec` 레코드로 노트와 함께 동기화된다. 실패하면 쓴 시간을 돌려준다.

### AI 대신 부르기

`POST /api/llm {task, text}`. `task`는 `lines`(줄 교정·일정), `doc`(문서 정리), `speech`(녹음 요약) 셋뿐이고, 지시문은 서버가 가진 것(`src/prompts.json`, 앱의 것과 같은지 테스트가 본다)만 쓴다. 보낸 글과 받은 글은 저장하지 않는다. 실패한 호출은 횟수에서 뺀다.

### 앱 새 버전 알림

`GET /api/app/latest` → `{version, url, size, notes}`. 깃허브의 최신 릴리스를 10분에 한 번 읽어 둔다. 받는 주소는 그 저장소의 릴리스 파일일 때만 알려 준다.

### 관리자

`ADMIN_EMAILS`에 적힌 계정으로 웹에 로그인하면 설정에 "사용자와 사용량"이 생긴다. 사용자 수, 저장 공간, 이번 달 변환 시간, 최근 변환 작업을 보고, 계정을 차단하거나 사람별 변환 한도를 바꿀 수 있다. 노트 내용은 볼 수 없다. 관리자가 아닌 계정에게 이 주소들은 없는 주소(404)로 보인다.

## 내 PC에서 돌려 보기

```
cd server
npm ci
npm test
DEV_LOGIN=1 SESSION_SECRET=아무거나_32자_이상_아무거나_32자_이상 npm start
```

브라우저에서 `http://localhost:8080`을 두 창으로 열고 "개발용 로그인"을 누른다. 한 창에서 그으면 다른 창에 나타난다.

## 배포

`deploy/docker-compose.yml` 참고. 터널(cloudflared)과 이 서버를 공용 Docker 네트워크 `edge`에 같이 넣고, 터널 경로는 `http://inkpick-server:8080`으로 둔다. NAS의 포트는 열지 않는다. 이미지는 `main`에 올라올 때마다 GitHub Actions가 만들어 GHCR에 올린다.
