// 앱 설정. DB의 settings 테이블에 문자열로 저장한다.
import '../db/app_database.dart';
import 'llm_service.dart';
import 'secret_store.dart';

class AppSettings {
  bool suggestEnabled; // 필기 중 실시간으로 일정을 찾는다
  bool autoRegister; // 찾은 일정을 물어보지 않고 바로 등록한다(취소 가능)
  int idleMs; // 펜을 멈춘 뒤 인식까지 기다리는 시간
  double rowHeight; // 줄 간격(px)
  double penWidth; // 펜 굵기
  bool calendarSync; // 기기 캘린더에도 등록
  bool autoReview; // 시험·퀴즈 등록 시 복습 일정 자동 생성
  bool penOnly; // 펜 전용(손가락은 스크롤)
  bool llmEnabled; // LLM 사용(인식 텍스트가 외부 서버로 전송됨)
  String llmApiKey; // 사용자가 직접 넣은 Gemini API 키(이 기기에만 저장)
  String llmModel; // 사용할 모델 이름
  String userName; // 홈 인사말에 쓰는 이름(비워 둘 수 있음)
  bool serverLlm = false; // 로그인한 계정으로 서버의 AI를 쓸 수 있는가(저장하는 값이 아니라 읽을 때 채운다)

  AppSettings({
    this.suggestEnabled = true,
    this.autoRegister = true,
    this.idleMs = 1500,
    this.rowHeight = 64,
    this.penWidth = 3,
    this.calendarSync = true,
    this.autoReview = false,
    this.penOnly = false,
    this.llmEnabled = false,
    this.llmApiKey = '',
    this.llmModel = LlmService.defaultModel,
    this.userName = '',
  });

  /// 앱을 만들 때 넣어 둔 키가 있는가
  bool get hasBuiltInKey => LlmService.builtInKey.isNotEmpty;

  /// 실제로 쓸 키: 사용자가 넣은 키가 있으면 그것, 없으면 앱에 들어 있는 키
  /// 둘 다 없고 로그인한 계정으로 서버의 AI를 쓸 수 있으면 "서버에게 맡긴다"는 표시를 돌려준다.
  String get effectiveLlmKey {
    if (llmApiKey.trim().isNotEmpty) return llmApiKey.trim();
    if (LlmService.builtInKey.isNotEmpty) return LlmService.builtInKey;
    return serverLlm ? LlmService.serverKey : '';
  }

  /// 내 키 없이 로그인한 계정으로 AI를 쓰는 중인가
  bool get usesServerLlm => effectiveLlmKey == LlmService.serverKey;

  /// LLM을 실제로 쓸 수 있는 상태인가(켜져 있고 키가 있음)
  bool get llmReady => llmEnabled && effectiveLlmKey.isNotEmpty;

  static Future<AppSettings> load() async {
    final db = AppDatabase.instance;
    final s = AppSettings();
    s.suggestEnabled = (await db.getSetting('suggest_enabled')) != '0';
    s.autoRegister = (await db.getSetting('auto_register')) != '0';
    s.idleMs = int.tryParse((await db.getSetting('idle_ms')) ?? '') ?? 1500;
    s.rowHeight = double.tryParse((await db.getSetting('row_height')) ?? '') ?? 64;
    s.penWidth = double.tryParse((await db.getSetting('pen_width')) ?? '') ?? 3;
    s.calendarSync = (await db.getSetting('calendar_sync')) != '0';
    s.autoReview = (await db.getSetting('auto_review')) == '1';
    s.penOnly = (await db.getSetting('pen_only')) == '1';
    s.llmApiKey = (await SecretStore.read('llm_api_key')).trim();
    // 키 칸에 다른 글이 잘못 저장돼 있으면 버린다(앱에 들어 있는 키가 있으면 그것을 쓰게 된다)
    if (!LlmService.looksLikeKey(s.llmApiKey)) s.llmApiKey = '';
    final enabled = await db.getSetting('llm_enabled');
    // 한 번도 정한 적이 없으면: 앱에 키가 들어 있을 때만 켠 상태로 시작한다
    s.llmEnabled = enabled == null ? s.hasBuiltInKey : enabled == '1';
    final model = ((await db.getSetting('llm_model')) ?? '').trim();
    if (model.isNotEmpty) s.llmModel = model;
    s.userName = ((await db.getSetting('user_name')) ?? '').trim();
    s.serverLlm = (await db.getSetting('server_llm')) == '1' && (await SecretStore.read('sync_token')).isNotEmpty;
    return s;
  }

  Future<void> save() async {
    final db = AppDatabase.instance;
    await db.setSetting('suggest_enabled', suggestEnabled ? '1' : '0');
    await db.setSetting('auto_register', autoRegister ? '1' : '0');
    await db.setSetting('idle_ms', '$idleMs');
    await db.setSetting('row_height', '$rowHeight');
    await db.setSetting('pen_width', '$penWidth');
    await db.setSetting('calendar_sync', calendarSync ? '1' : '0');
    await db.setSetting('auto_review', autoReview ? '1' : '0');
    await db.setSetting('pen_only', penOnly ? '1' : '0');
    await db.setSetting('llm_enabled', llmEnabled ? '1' : '0');
    await SecretStore.write('llm_api_key', llmApiKey.trim());
    await db.setSetting('llm_model', llmModel.trim());
    await db.setSetting('user_name', userName.trim());
  }
}
