# 잉크픽 (InkPick) v1.8

손으로 쓴 필기를 텍스트 문서로 바꾸고, 그 안의 일정을 찾아 캘린더와 플래너에 넣어 주는 필기 노트 앱.
Flutter / Dart, Android 대상.

## 1. 처리 과정

| 단계 | 하는 일 | 어디서 | 담당 코드 |
|---|---|---|---|
| ① 필기 | 펜·손가락의 움직임을 획(좌표+시각)으로 기록, 줄 단위로 묶음 | 기기 | `ui/widgets/ink_canvas.dart`, `util/ink_rows.dart` |
| ② 인식 | 한 줄의 획 → 글자 후보 여러 개 (Google ML Kit) | 기기 | `recognition/ink_recognizer.dart` |
| ③ 교정 | 후보 + 앞줄 + 과목 목록 → 문맥에 맞는 문장 (Gemini API) | 서버 | `services/llm_service.dart` |
| ④ 일정 찾기 | 규칙 파서가 날짜·시각·종류·과목 추출. 파서가 못 읽은 문장은 LLM이 찾은 일정을 검증해 사용 | 기기 (+서버) | `parser/schedule_parser.dart`, `services/schedule_decider.dart` |
| ⑤ 등록 | 앱 플래너 + 기기 캘린더(알림)에 등록. 아래 칩으로 알리고 취소 가능 | 기기 | `services/schedule_service.dart`, `services/calendar_service.dart` |
| ⑥ 문서 | 변환 텍스트 보기·수정, LLM으로 제목·항목 정리 | 기기 (+서버) | `ui/note_editor_page.dart` |

③은 꺼도 된다(설정 > AI). 꺼져 있거나 인터넷이 없으면 ②의 결과와 규칙 파서만으로 동작한다.

일정 등록 방식
- **규칙 파서가 읽은 일정**: 바로 등록하고 칩에 [취소]를 보여 준다. (설정에서 "찾은 일정을 바로 등록"을 끄면 매번 물어본다)
- **LLM만 찾은 일정**: 날짜 계산이 틀릴 수 있으므로 항상 "일정 추가" 칩으로 물어본다.
- **저장할 때**: 필기 중에 등록되지 않은 일정이 남아 있으면 확인 카드로 한 번 더 보여 준다.

## 2. 실행과 배포 (Windows, Flutter가 설치된 PC)

1. 이 폴더(`inkpick`)를 **한글이 없는 경로**에 둔다. 예: `C:\Users\user57\Documents\coding\inkpick`
   - 예전 버전 폴더가 있으면 그 위에 덮어써도 된다(`android` 폴더는 그대로 쓴다).
2. **`setup.bat`** 더블클릭 — android 폴더 생성(없을 때만), 권한·앱 이름·아이콘·minSdk 설정, 패키지 설치, 분석, 테스트.
   - 결과가 `analyze_result.txt`, `test_result.txt` 로 저장된다. `error` 가 있으면 내용을 그대로 Claude에게 붙여 넣는다.
3. (선택) AI 키를 앱에 넣으려면 `secrets.example.json` 을 `secrets.json` 으로 복사하고 본인 키를 적는다.
   - 키는 Google AI Studio(aistudio.google.com)에서 발급한다.
   - `secrets.json` 은 `.gitignore` 에 들어 있다. **깃허브·단체방에 올리지 않는다.**
4. **`run.bat`** — USB 디버깅을 켠 폰을 연결하고 실행하면 폰에서 앱이 뜬다.
5. **`build_debug.bat`** — 폰을 연결하지 않고 디버그 APK를 만든다. 결과: `dist\inkpick-debug.apk` (팀원·태블릿 설치용)
6. **`build_share.bat`** — 팀 공유용 APK를 만든다. **AI 키를 넣지 않고** 빌드한다. 결과: `dist\inkpick-v<버전>-nokey.apk` (노션 등에 올려도 되는 파일)
7. **`build_apk.bat`** — 배포용 APK를 만든다. 결과: `dist\inkpick-1.8.0.apk`
   - 이 파일을 폰으로 옮겨 누르면 설치된다("출처를 알 수 없는 앱" 허용 필요).

### AI 키를 넣는 두 가지 방법
| 방법 | 받은 사람이 할 일 | 주의 |
|---|---|---|
| `secrets.json` 을 두고 빌드 | 없음. 설치하면 AI가 바로 동작 | APK에서 키를 뽑아낼 수 있다. 팀·교수님처럼 믿을 수 있는 사람에게만 준다. 키 사용량은 AI Studio에서 확인하고, 필요하면 키를 지운다 |
| 키 없이 빌드 | 설정 > AI > Gemini API 키에 자기 키 입력 | 키가 APK에 들어가지 않는다 |

### 배포 범위
`build_apk.bat` 이 만드는 APK는 파일로 주고받아 설치하는 용도다(디버그 서명).
Play 스토어에 올리려면 별도의 서명 키와 개인정보 처리방침이 필요하다 — 이 프로젝트 범위 밖.

## 3. 2분 시연 순서

| 순서 | 할 일 | 화면에 보이는 것 |
|---|---|---|
| 0 | (미리) 첫 화면에서 주차·과목 확인, **손글씨 모델 받기**, 캘린더 **허용** | "준비됨", "허용됨" |
| 1 | 아래 가운데 **새 필기** 버튼 → `담주 수 데구 과제` 쓰고 손을 뗀다 | 1.5초 뒤 아래 띠에 인식 결과 → (AI 켜짐) 교정된 문장으로 바뀜 |
| 2 | 그대로 둔다 | 초록 칩 "일정을 등록했습니다 · 12/2(수) 데이터구조 과제 제출 [취소]" |
| 3 | 다음 줄에 흘려 쓴 글씨로 `스택은 후입선출` | 인식이 틀려도 AI가 문맥으로 고침(마법봉 아이콘) |
| 4 | 오른쪽 위 **문서 아이콘** | 변환 텍스트. "교정 전 보기"로 ML Kit 결과와 비교, **AI로 정리** → 제목·항목 문서 |
| 5 | **저장** → 플래너 탭 | 달력에 점, 그날의 일정, D-day |
| 6 | (예비) 노트 탭 오른쪽 위 **붙여넣기** → 공지 문장 | 글자로 된 공지에서도 일정 추출 |

잘 읽히게 쓰는 요령: 한 줄에 한 문장, 밑줄 칸 안에, 낱말 사이를 조금 띄운다. 폰은 가로로 돌리면 길게 쓸 수 있다.

## 4. 화면

| 화면 | 기능 |
|---|---|
| 홈 | 인사말, 다가오는 일정, 즐겨찾기, 최근 노트 |
| 노트 | 목록(필기 미리보기, 한 줄 요약), 검색, 과목 필터, 즐겨찾기, 공지 붙여넣기 |
| 필기 | 펜 3색·굵기 3단계, 지우개(획 단위, 펜 옆 버튼), 실행 취소·다시 실행(지우기 포함), 펜 전용 모드(펜 감지 시 자동), 두 손가락 스크롤, 자동 저장, 줄이 모자라면 자동으로 늘어남 |
| 문서 | 줄별 변환 텍스트 수정, 교정 전 보기, AI 정리본, 복사, 인식·교정 비교표 복사(실험용), 줄에 연결된 일정 수정 |
| 플래너 | 월 달력(좌우로 밀어 이동), 고른 날의 일정, 다가오는 일정(D-day), 완료 표시, 밀어서 삭제(되돌리기), 수정, 직접 추가, 일정이 나온 노트 열기 |
| 설정 | 일정 찾기·자동 등록, 펜 멈춤 시간, 줄 간격, 캘린더 연동, AI(키·모델·연결 확인), 주차, 인식 모델, 과목·줄임말, 통계 |

## 5. AI(LLM) 사용 방식

- 모델: Gemini API `gemini-2.5-flash-lite` (설정에서 변경 가능. 모델이 없어지면 `gemini-3.1-flash-lite` 등으로 자동 전환).
- 보내는 것: 인식 후보(줄당 최대 4개), 앞의 5줄, 과목·줄임말 목록, 오늘 날짜와 3주치 달력. **필기 획과 이미지는 보내지 않는다.**
- 여러 줄을 한 번의 요청으로 묶어 보낸다(무료 등급의 분당 요청 제한 대응).
- 지어내기 방지: "후보에 없는 내용을 만들지 말 것"을 지시하고, 결과가 후보와 길이가 크게 다르면 버린다.
- 일정 검증: LLM이 준 날짜는 형식·범위(오늘~1년)·종류를 검사한 것만 쓰고, 등록 전에 사용자에게 묻는다.
- 실패 시: ML Kit 결과와 규칙 파서만으로 계속 동작한다.

## 6. 구조

```
lib/
  main.dart                        앱 시작. 처음이면 온보딩, 아니면 홈
  models/models.dart               InkStroke · Note · Subject · ScheduleEvent (순수 Dart)
  util/dates.dart                  한국어 날짜 표시·계산, 달력 칸
  util/ink_rows.dart               ★ 획을 어느 줄에 넣을지(받침이 아랫줄로 내려가도 같은 줄로)
  sync/sync_records.dart           ★ 동기화의 순수한 부분: 노트를 레코드로 쪼개기, 달라진 것 고르기, 받은 것 반영
  sync/sync_config.dart            동기화 서버 주소, 구글 클라이언트 ID
  services/sync_service.dart       동기화: 올리기 → 받기, 서버 알림 듣기, 구글 로그인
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
    widgets/ink_canvas.dart        획 수집·그리기(3겹), 목록 미리보기
    widgets/suggestion_chip.dart   일정 칩
    widgets/month_calendar.dart    월 달력
    widgets/event_editor.dart      일정 추가·수정 시트
    widgets/subject_picker.dart    과목 고르기
test/                              단위 테스트 145개 (파서 · LLM 프롬프트/응답 · LLM 요청 흐름 · 줄 배정 · 달력 · 저장 형식 · PDF · 필기 형식 · 폴더·시간표 규칙 · 동기화)
android_assets/                    앱 아이콘(setup.bat이 android 폴더로 복사)
setup.bat · run.bat · build_apk.bat
```
★ = 팀이 직접 설계·구현한 핵심 로직.

의존 패키지: `google_mlkit_digital_ink_recognition ^1.0.2`, `sqflite ^2.4.0`, `device_calendar_plus ^0.12.0`, `flutter_localizations`. (v0.2와 같다. HTTP 요청은 Dart 기본 `dart:io`)

## 7. 검증 상태

| 항목 | 방법 | 결과 |
|---|---|---|
| 컴파일 오류 | Dart SDK 3.13.2 + Flutter 3.47.2 프레임워크 소스 + 플러그인 3종 소스로 `dart analyze` | **오류·경고 0건** |
| 순수 로직 | 테스트 4개 파일을 Dart VM에서 실행 | **85개 통과** |
| LLM 요청 흐름 | 가짜 서버를 띄워 실제 HTTP로 요청 모양, 모델 전환(404), 재시도(429), 오류(403), 연결 실패 확인 | 통과 |
| DB | v1 → v2 변경문(ALTER TABLE)을 실제 SQLite에서 실행 | 통과 |
| 스크립트 | 실제 PowerShell 7로 문법 검사 + 가짜 프로젝트에서 실행 | 통과 |
| **Gradle 빌드, 실기기 실행** | 작성 환경에 Android SDK·기기가 없음 | **하지 못함** — `setup.bat`, `run.bat` 으로 확인 필요 |
| **Gemini API 실제 호출** | 키 없음 | **하지 못함** — 설정 > AI > 연결 확인으로 확인 필요 |
| **화면 배치·터치 동작** | 화면을 띄울 수 없음 | **하지 못함** — 실기기에서 확인 필요 |

v0.2는 팀 PC에서 빌드와 실기기 필기 인식을 확인했다(2026-11-23). v1.0은 화면을 크게 바꿨으므로 다시 확인해야 한다.

## 8. 문제가 생기면

| 증상 | 확인할 것 |
|---|---|
| `flutter pub get` 버전 충돌 | 오류 메시지를 그대로 Claude에게 |
| 빌드 오류 | PowerShell의 빨간 줄부터 끝까지 Claude에게 |
| 쓰고 멈춰도 텍스트가 안 나옴 | 화면 위 노란 띠(모델 없음) → "받기" |
| 아래 띠에 구름 아이콘 | AI 요청 실패. 설정 > AI > 연결 확인에서 이유 확인(키, 인터넷, 429 한도) |
| 칩이 안 뜸 | 변환 텍스트에 날짜와 행위(과제·시험·퀴즈·휴강·보강·발표)가 있는지, 지난 날짜가 아닌지, 설정의 "필기 중 일정 찾기" |
| 캘린더에 안 들어감 | 플래너 위쪽 노란 카드의 "허용". 기기에 캘린더 계정이 있는지(에뮬레이터는 없을 수 있음) |
| 받침이 다른 줄로 읽힘 | 설정 > 줄 간격 "넓게" |
