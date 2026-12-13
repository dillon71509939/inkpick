# 잉크픽 (InkPick)

손으로 쓴 필기를 글로 바꾸고, 그 안의 일정을 찾아 캘린더에 넣어 주는 필기 노트입니다.
태블릿 앱(Flutter, Android)과 웹이 같은 노트를 실시간으로 같이 씁니다.

- 앱 내려받기: [Releases](https://github.com/dillon71509939/inkpick/releases/latest)의 `inkpick-v버전-nokey.apk`
- 웹: <https://memo.eskr.co.kr>
- 버전: v1.10.0 (2026-12-13). 버전별 변경 내용은 [CHANGES.md](CHANGES.md)

## 1. 앱 소개

| 항목 | 내용 |
|---|---|
| 대상 사용자 | 태블릿으로 강의 필기를 하는 대학생 |
| 해결할 문제 | ① 손으로 쓴 필기는 검색·복사·공유가 안 되고 다른 기기에서 이어 쓰기 어렵습니다. ② 필기 속에 적어 둔 과제·시험 날짜를 캘린더에 다시 옮겨 적다가 빠뜨립니다. |
| 해결 방법 | 쓰는 즉시 글로 바꾸고, 그 글에서 일정을 찾아 캘린더와 플래너에 자동으로 넣습니다. 노트는 앱과 웹에 동시에 보이고 여러 사람이 같이 고칠 수 있습니다. |

### 비슷한 앱과의 차이

| | 삼성 노트 | 노션 | 굿노트 | 잉크픽 |
|---|---|---|---|---|
| 손필기 | O | X | O | O |
| 필기를 글로 바꾸기 | 사용자가 골라서 실행 | X | 사용자가 골라서 실행 | **쓰면 줄마다 자동** |
| 필기에서 일정을 찾아 캘린더에 등록 | X | X | X | **자동(취소 가능)** |
| 웹에서 보고 고치기 | X (갤럭시 기기와 PC 앱) | O | O | O |
| 여러 사람이 동시에 고치기 | O (공유 노트) | O | O | O (손글씨 포함) |

손필기, 웹, 동시 편집은 각각 이미 있는 기능입니다. 잉크픽이 다른 점은 **글로 바꾸는 일과 일정 등록을 사용자가 시키지 않아도 쓰는 동안 끝낸다**는 것입니다.

## 2. 핵심 기능

| 기능 | 설명 |
|---|---|
| 필기 → 글 | 한 줄을 쓰고 펜을 떼면 그 줄이 글로 바뀝니다. 기기 안에서 인식하므로 인터넷이 없어도 됩니다(Google ML Kit 디지털 잉크 인식, 한국어). |
| AI 문맥 교정 (선택) | 인식 후보와 앞줄을 LLM에 보내 문맥에 맞는 문장으로 고칩니다. 꺼도 앱은 그대로 동작합니다. |
| 일정 찾기 → 캘린더 | `담주 수 자바 과제`, `12/20 14:30 기말 시험` 같은 줄에서 날짜·시각·종류·과목을 읽어 플래너와 기기 캘린더에 넣습니다. 화면 아래 칩으로 알리고 바로 취소할 수 있습니다. 줄을 지우면 그 일정도 지워집니다. |
| 문서 | 필기의 들여쓰기·제목·목록·형광펜 강조를 읽어 문서로 보여 줍니다. 복사, 텍스트 공유, PDF 내보내기. |
| 앱과 웹 동기화 | 구글 계정으로 로그인하면 노트가 서버에 올라가고, 웹과 다른 기기에서 같은 노트를 보고 고칩니다. 손글씨 획 단위로 달라진 것만 주고받습니다. |
| 공유와 동시 편집 | 초대 링크나 이메일 초대로 노트를 같이 씁니다. 손글씨는 동시에 써도 둘 다 남고, 키보드 글은 같은 줄을 동시에 고쳐도 합쳐집니다. 같이 보는 사람의 커서가 보입니다. |
| 정리 | 폴더, 즐겨찾기, 휴지통(30일), 전체 검색, 시간표(수업 시간의 필기는 그 과목 폴더로), 플래너(월 달력, D-day). |
| 웹 | 서식으로 새 노트(강의 노트·회의록·할 일 등), 글 줄 서식(`#` 제목, `-` 목록, `[ ]` 할 일), 문서 보기, 끌어 옮기기, 내용 검색. |
| 그림 붙여넣기 | 웹에서 복사한 그림(화면 캡처)을 `Ctrl+V`로 노트에 붙입니다. 옮기고 크기를 바꿀 수 있고, 그 위에 필기할 수 있습니다. 앱에서도 같은 자리에 보입니다. |

### 처리 과정

| 단계 | 하는 일 | 어디서 | 코드 |
|---|---|---|---|
| ① 필기 | 펜의 움직임을 획(좌표+시각)으로 기록하고 줄 단위로 묶음 | 기기 | `ui/widgets/ink_canvas.dart`, `util/ink_rows.dart` |
| ② 인식 | 한 줄의 획 → 글자 후보 여러 개 | 기기 | `recognition/ink_recognizer.dart`, `util/recog_fix.dart` |
| ③ 교정 (선택) | 후보 + 앞줄 + 과목 목록 → 문맥에 맞는 문장 | LLM API | `services/llm_service.dart` |
| ④ 일정 찾기 | 규칙 파서가 날짜·시각·종류·과목을 읽음. 파서가 못 읽은 문장은 LLM이 찾은 일정을 검증한 뒤 사용자에게 물어봄 | 기기 | `parser/schedule_parser.dart`, `services/schedule_decider.dart` |
| ⑤ 등록 | 플래너와 기기 캘린더에 등록, 칩으로 알림 | 기기 | `services/schedule_service.dart`, `services/calendar_service.dart` |
| ⑥ 동기화 | 노트를 "노트 정보 + 획 + 줄" 레코드로 쪼개 달라진 것만 올리고 받음 | 서버 | `sync/sync_records.dart`, `services/sync_service.dart`, `server/` |

### 실패했을 때의 동작

| 상황 | 동작 |
|---|---|
| 인터넷이 없음 / AI 키가 없음 / AI 요청 실패 | 기기 인식 결과와 규칙 파서만으로 계속 동작합니다. 줄 옆에 구름 아이콘으로 알리고, 설정의 "연결 확인"에서 이유를 보여 줍니다. |
| AI가 후보에 없는 내용을 지어냄 | 결과가 인식 후보와 크게 다르면 버리고 기기 인식 결과를 씁니다. |
| AI만 찾은 일정 | 날짜 계산이 틀릴 수 있으므로 자동 등록하지 않고 물어봅니다. |
| 지난 날짜, 범위 안내("3장부터 5장까지"), 소수(3.14) | 일정으로 보지 않습니다. |
| 날짜나 종류 중 하나가 빠진 줄 | 등록하지 않고 "확인이 필요한 일정"으로 모아 보여 줍니다. |
| 캘린더 권한 없음 | 앱 안의 플래너에만 넣고, 플래너 위에 "허용" 안내를 보여 줍니다. |
| 손글씨 모델이 아직 없음 | 필기 화면 위에 "받기" 안내를 보여 줍니다. |
| 동기화 서버에 연결할 수 없음 | 기기에 먼저 저장하고, 연결되면 밀린 것을 올립니다. |

## 3. 실행 방법

### 3-1. 설치 파일로 실행 (가장 간단)

1. [Releases](https://github.com/dillon71509939/inkpick/releases/latest)에서 `inkpick-v버전-nokey.apk`를 받습니다(약 110MB).
2. Android 폰이나 태블릿에서 파일을 눌러 설치합니다("출처를 알 수 없는 앱" 허용 필요). Android 7.0 이상.
3. 처음 실행하면 손글씨 모델 받기와 캘린더 권한을 묻습니다. 둘 다 허용합니다.
4. 구글 계정으로 로그인하면 웹(<https://memo.eskr.co.kr>)에서도 같은 노트가 보입니다. "로그인 없이 써 보기"로 건너뛸 수 있습니다.

### 3-2. 소스에서 빌드 (Windows)

1. 이 저장소를 **한글이 없는 경로**에 받습니다.
2. `setup.bat` 실행: android 폴더 생성, 권한·앱 이름·아이콘·minSdk 설정, 패키지 설치, 분석, 테스트.
3. `run.bat`: USB 디버깅을 켠 기기에 설치·실행. 또는 `build_debug.bat`: `dist\inkpick-debug.apk` 생성.

`main`에 버전을 올려 올리면 GitHub Actions(`.github/workflows/release-apk.yml`)가 분석 → 테스트 → APK 빌드 → APK 안에 키가 없는지 검사 → Releases 등록을 자동으로 합니다.

### 3-3. 동기화 서버와 웹 (선택)

서버 없이도 앱은 기기 안에서 모두 동작합니다. 서버를 직접 띄우려면 [server/README.md](server/README.md)를 봅니다(Node 22, Docker 이미지 제공).

## 4. 필요한 모델과 환경 설정

| 항목 | 내용 |
|---|---|
| 개발 환경 | Flutter 3.47.2 (Dart 3.13.2), Android SDK, JDK 17 이상. minSdk 24 |
| 손글씨 인식 모델 | Google ML Kit 디지털 잉크 인식 한국어 모델(약 20MB). 앱이 처음 실행될 때 기기로 내려받습니다. 따로 넣을 파일은 없습니다. |
| LLM (선택) | Gemini API `gemini-2.5-flash-lite` 또는 Claude API `claude-haiku-5-5`. 키는 사용자가 앱의 설정 → AI에 직접 넣습니다. 키의 모양으로 어느 쪽인지 자동으로 구분합니다. |
| API 키 | 저장소와 배포 APK에는 키가 없습니다. 빌드에 넣어 쓰려면 `secrets.example.json`을 `secrets.json`으로 복사해 적습니다(`.gitignore`에 포함, 올리지 않습니다). |
| 권한 | 인터넷, 캘린더 읽기·쓰기 |
| 주요 패키지 | `google_mlkit_digital_ink_recognition`, `sqflite`, `device_calendar_plus`, `share_plus`, `google_sign_in` |
| 서버 | Node 22, `ws`, `jose`, SQLite(`node:sqlite`). 환경 변수는 `server/README.md` 참고 |

LLM에 보내는 것은 인식 후보 글자(줄당 최대 4개), 앞의 5줄, 과목 목록, 날짜입니다. **필기 획과 이미지는 보내지 않습니다.**

## 5. 검증

| 항목 | 방법 | 결과 |
|---|---|---|
| 앱 코드 분석 | GitHub Actions에서 실제 Flutter로 `flutter analyze` | 오류 0건 |
| 앱 단위 테스트 | 일정 파서, LLM 요청·응답 검증, 줄 묶기, 필기 형식, 동기화 레코드, 인식 보정 등 14개 파일 | 전부 통과 (순수 로직 181개 + 화면 의존 2개 파일) |
| LLM 요청 흐름 | 가짜 서버를 띄워 실제 HTTP로 모델 전환(404), 재시도(429), 오류(403), 연결 실패 확인 | 통과 |
| 서버 테스트 | 동기화, 공유 권한, 초대 수락, 같은 줄 동시 수정 병합, 요청 수 제한, 계정 삭제, 그림 | 24개 통과 |
| 웹 | 실제 브라우저 자동 시험(브라우저 3개로 동시 편집 포함) | 5종 83개 항목 통과 |
| 배포 APK | 빌드할 때마다 APK를 풀어 API 키 모양의 글자가 있는지 검사 | 없음 |

## 6. 코드 구조 (앱)

```
lib/
  main.dart                        앱 시작. 처음이면 온보딩, 아니면 홈
  models/models.dart               InkStroke · Note · Subject · ScheduleEvent (순수 Dart)
  util/dates.dart                  한국어 날짜 표시·계산, 달력 칸
  util/ink_rows.dart               ★ 획을 어느 줄에 넣을지(받침이 아랫줄로 내려가도 같은 줄로)
  sync/sync_records.dart           ★ 동기화의 순수한 부분: 노트를 레코드로 쪼개기, 달라진 것 고르기, 받은 것 반영
  sync/sync_config.dart            동기화 서버 주소, 구글 클라이언트 ID
  services/sync_service.dart       동기화: 올리기 → 받기, 서버 알림 듣기, 구글 로그인
  util/recog_fix.dart              ★ 인식 후보 가운데 문맥에 맞는 것 고르기(빗금·괄호·초성)
  util/list_continue.dart          목록 이어 쓰기(1. 다음 줄은 2.)
  util/doc_structure.dart          ★ 필기의 형식 읽기(들여쓰기·제목·목록·강조·문단)
  util/folder_rules.dart           ★ 자동 분류, 시간표에서 지금 수업 찾기, 검색, 필기 통계
  parser/schedule_parser.dart      ★ 일정 규칙 파서 — 날짜·시간·과목·행위, 자모 편집 거리
  recognition/ink_recognizer.dart  ML Kit 디지털 잉크 인식 래퍼(한국어, 온디바이스)
  services/
    llm_service.dart               ★ Gemini API: 교정 + 일정 찾기 + 문서 정리 (프롬프트·응답 검증)
    schedule_decider.dart          ★ 규칙 파서와 LLM 결과 중 무엇을 쓸지
    schedule_service.dart          ★ 등록·수정·취소, 저장 시 전체 분석, 복습 일정
    calendar_service.dart          기기 캘린더 등록·수정·삭제 (device_calendar_plus)
    app_settings.dart              설정 읽기·쓰기
  db/app_database.dart             sqflite: settings · subject · note · event · suggestion_log · class_slot
  ui/
    onboarding_page.dart           주차 · 과목 · 모델 · 캘린더 권한 · AI
    splash_page.dart               로고가 그려지는 첫 화면
    intro_page.dart                앱 소개 한 장 + 사용법 3장
    home_shell.dart                하단 탭 (홈 / 노트 / 새 필기 / 플래너 / 설정)
    home_page.dart                 홈: 일정·즐겨찾기·최근 노트 요약
    widgets/note_menu.dart         노트 메뉴(폴더로 이동, 공유, PDF, 삭제), 상세정보
  util/note_sort.dart              노트 정렬, 글자 수
  services/note_export.dart        텍스트 공유, PDF 만들기
  services/pdf_writer.dart         PDF 작성기(순수 Dart)
    notes_page.dart                노트 탭: 폴더, 여러 개 고르기, 휴지통, 검색
    timetable_page.dart            시간표
    widgets/folder_dialogs.dart    폴더 만들기·고치기, 옮길 폴더 고르기
    note_editor_page.dart          ★ 필기 + 문서 화면
    planner_page.dart              달력 + 일정
    text_input_page.dart           공지·메모 붙여넣기
    confirm_cards_page.dart        저장 시 확인 카드
    settings_page.dart             설정
    theme.dart                     색·테마
    share_sheet.dart               공유 창, 받은 초대
    login_page.dart                구글 로그인 첫 화면
    widgets/pen_tool_button.dart   펜·형광펜 버튼, 색 목록
    widgets/ink_canvas.dart        획 수집·그리기(3겹), 목록 미리보기
    widgets/suggestion_chip.dart   일정 칩
    widgets/month_calendar.dart    월 달력
    widgets/event_editor.dart      일정 추가·수정 시트
    widgets/subject_picker.dart    과목 고르기
test/                              단위 테스트 12개 파일 (파서 · LLM 프롬프트/응답 · LLM 요청 흐름 · 줄 배정 · 달력 · 저장 형식 · PDF · 필기 형식 · 폴더·시간표 규칙 · 동기화 · 인식 보정 · 목록 이어 쓰기)
android_assets/                    앱 아이콘(setup.bat이 android 폴더로 복사)
setup.bat · run.bat · build_apk.bat
```
★ = 팀이 직접 설계·구현한 핵심 로직.

★ = 팀이 직접 설계·구현한 핵심 로직.

```
server/
  src/app.js      HTTP·WebSocket, 공유 권한, 요청 수 제한, 보안 머리말
  src/db.js       SQLite 저장, 레코드 번호 매기기, 글 줄 3방향 병합
  src/auth.js     구글 ID 토큰 확인, 세션 토큰
  public/         웹 클라이언트 (HTML·CSS·JS, 프레임워크 없음)
  test/           서버 테스트
```

## 7. 문제가 생기면

| 증상 | 확인할 것 |
|---|---|
| 쓰고 멈춰도 글이 안 나옴 | 화면 위 노란 띠(모델 없음) → "받기" |
| 줄 옆에 구름 아이콘 | AI 요청 실패. 설정 → AI → 연결 확인에서 이유 확인(키, 인터넷, 사용량 한도) |
| 일정 칩이 안 뜸 | 글에 날짜와 종류(과제·시험·퀴즈·휴강·보강·발표)가 둘 다 있는지, 지난 날짜가 아닌지 |
| 캘린더에 안 들어감 | 플래너 위쪽 노란 카드의 "허용". 기기에 캘린더 계정이 있는지 |
| 받침이 다른 줄로 읽힘 | 설정 → 줄 간격 "넓게" |
| 웹에 노트가 안 보임 | 앱과 같은 구글 계정으로 로그인했는지, 앱의 설정 → 계정과 동기화 상태 |
