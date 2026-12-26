// 설정: 일정 찾기·줄 간격·캘린더, AI(LLM), 학기 주차, 인식 모델, 과목과 약어 사전, 통계
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/services.dart';

import '../db/app_database.dart';
import '../models/models.dart';
import '../recognition/ink_recognizer.dart';
import '../services/app_settings.dart';
import '../services/calendar_service.dart';
import '../services/llm_service.dart';
import '../services/schedule_service.dart';
import '../services/sync_service.dart';
import '../services/update_service.dart';
import '../services/error_log.dart';
import '../sync/sync_config.dart';
import '../util/dates.dart';
import 'intro_page.dart';
import 'theme.dart';
import 'timetable_page.dart';
import '../version.dart';
import 'widgets/update_banner.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final AppDatabase _db = AppDatabase.instance;
  AppSettings _settings = AppSettings();
  List<Subject> _subjects = <Subject>[];
  DateTime? _semesterStart;
  bool _modelReady = false;
  bool _downloading = false;
  int _shown = 0;
  int _accepted = 0;
  int _pendingCount = 0; // 확인이 필요한 일정 수
  bool _loading = true;
  bool _llmTesting = false;
  String? _llmTestResult;

  @override
  void initState() {
    super.initState();
    SyncService.instance.serverLlm.addListener(_onServerLlm);
    _load();
  }

  @override
  void dispose() {
    SyncService.instance.serverLlm.removeListener(_onServerLlm);
    super.dispose();
  }

  /// 로그인하거나 로그아웃하면 "키 없이 AI 쓰기"가 되는지가 바뀐다.
  void _onServerLlm() {
    if (!mounted) return;
    setState(() => _settings.serverLlm = SyncService.instance.serverLlm.value && SyncService.instance.signedIn);
  }

  Future<void> _load() async {
    final settings = await AppSettings.load();
    final subjects = await _db.subjects();
    final semester = await _db.getSemester();
    final ready = await InkRecognizerService.instance.isModelReady();
    final stats = await _db.suggestionStats();
    final pending = await ScheduleService().pendingAll();
    if (!mounted) return;
    setState(() {
      _settings = settings;
      _subjects = subjects;
      _semesterStart = semester?.startDate;
      _modelReady = ready;
      _shown = stats.$1;
      _accepted = stats.$2;
      _pendingCount = pending.length;
      _loading = false;
    });
  }

  Future<void> _saveSettings() async {
    await _settings.save();
  }

  // ------------------------------------------------------------ LLM 교정
  Future<String?> _askString({
    required String title,
    required String initial,
    String? hint,
    String? help,
    bool obscure = false,
    bool pasteButton = false, // 복사해 둔 글을 한 번에 붙여 넣는 버튼
  }) async {
    final controller = TextEditingController(text: initial);
    final result = await showDialog<String>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (help != null)
              Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: Text(help, style: TextStyle(color: kMuted, fontSize: 13, height: 1.4)),
              ),
            TextField(
              controller: controller,
              autofocus: true,
              obscureText: obscure,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(hintText: hint),
            ),
          ],
        ),
        actions: [
          if (pasteButton)
            TextButton.icon(
              icon: Icon(Icons.content_paste, size: 18),
              label: Text('붙여넣기'),
              onPressed: () async {
                final data = await Clipboard.getData(Clipboard.kTextPlain);
                final text = (data?.text ?? '').trim();
                if (text.isNotEmpty) controller.text = text;
              },
            ),
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text('취소')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(controller.text), child: Text('확인')),
        ],
      ),
    );
    return result;
  }

  Future<void> _editApiKey() async {
    final v = await _askString(
      title: 'AI API 키',
      initial: _settings.llmApiKey,
      hint: '여기에 붙여넣기',
      help: 'Gemini 키(Google AI Studio, aistudio.google.com/apikey)나 Claude 키(console.anthropic.com) 가운데 하나를 넣습니다. '
          '어느 쪽 키인지는 앱이 알아서 구분합니다.\n'
          '발급 화면에서 키를 복사한 뒤 아래 "붙여넣기"를 누르세요. 키는 이 기기에만 저장되며, 다른 사람에게 보여 주거나 깃허브에 올리지 마세요.'
          '${_settings.hasBuiltInKey ? '\n비워 두면 앱에 포함된 키를 씁니다.' : ''}',
      obscure: true,
      pasteButton: true,
    );
    if (v == null || !mounted) return;
    if (v.trim().isNotEmpty && !LlmService.looksLikeKey(v)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('API 키 형식이 아닙니다. 영문과 숫자로 된 키만 넣을 수 있습니다. 저장하지 않았습니다.')),
      );
      return;
    }
    setState(() {
      _settings.llmApiKey = v.trim();
      if (_settings.effectiveLlmKey.isEmpty) _settings.llmEnabled = false;
      _llmTestResult = null;
    });
    await _saveSettings();
  }

  Future<void> _editName() async {
    final v = await _askString(
      title: '이름',
      initial: _settings.userName,
      hint: '예) 성준',
      help: '홈 화면 인사말에 씁니다. 비워 두면 이름 없이 인사합니다. 이 기기에만 저장됩니다.',
    );
    if (v == null || !mounted) return;
    setState(() => _settings.userName = v.trim());
    await _saveSettings();
  }

  /// 화면 모드: 자동(기기 설정에 맞춤) / 라이트 / 다크
  Future<void> _chooseTheme() async {
    final picked = await showModalBottomSheet<ThemeMode>(
      context: context,
      showDragHandle: true,
      builder: (BuildContext ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final mode in <ThemeMode>[ThemeMode.system, ThemeMode.light, ThemeMode.dark])
              ListTile(
                leading: Icon(
                  mode == ThemeMode.system
                      ? Icons.brightness_auto_outlined
                      : (mode == ThemeMode.light ? Icons.light_mode_outlined : Icons.dark_mode_outlined),
                ),
                title: Text(themeModeLabel(mode)),
                trailing: appThemeMode.value == mode ? Icon(Icons.check, color: kPrimaryFg) : null,
                onTap: () => Navigator.of(ctx).pop(mode),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    appThemeMode.value = picked;
    await _db.setSetting('theme_mode', themeModeName(picked));
    if (mounted) setState(() {});
  }

  /// 테마 색: 버튼·강조 글자·선택 표시에 쓰는 색
  Future<void> _chooseAccent() async {
    final picked = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (BuildContext ctx) => SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('테마 색', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
              SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 10,
                children: [
                  for (final c in kAccentChoices)
                    InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => Navigator.of(ctx).pop(c.$2),
                      child: SizedBox(
                        width: 60,
                        child: Column(
                          children: [
                            Container(
                              width: 42,
                              height: 42,
                              decoration: BoxDecoration(
                                color: Color(c.$2),
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: appAccent.value == c.$2 ? Color(0xFFFFB300) : kRule,
                                  width: appAccent.value == c.$2 ? 3.5 : 1,
                                ),
                              ),
                              child: appAccent.value == c.$2 ? Icon(Icons.check, color: Colors.white, size: 20) : null,
                            ),
                            SizedBox(height: 4),
                            Text(c.$1, style: TextStyle(fontSize: 12)),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    appAccent.value = picked;
    await _db.setSetting('theme_accent', '$picked');
    if (mounted) setState(() {});
  }

  String get _accentName {
    for (final c in kAccentChoices) {
      if (c.$2 == appAccent.value) return c.$1;
    }
    return kAccentChoices[0].$1;
  }

  void _showTutorial() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext routeContext) => TutorialPage(
          doneLabel: '닫기',
          onDone: () => Navigator.of(routeContext).pop(),
        ),
      ),
    );
  }

  Future<void> _editModel() async {
    final v = await _askString(
      title: '모델 이름',
      initial: _settings.llmModel,
      hint: LlmService.defaultModel,
      help: '보통은 바꿀 필요가 없습니다. 비워 두면 기본 모델을 씁니다(Gemini 키: ${LlmService.defaultModel}, Claude 키: ${LlmService.defaultClaudeModel}). '
          '모델이 없어지면 다른 모델로 자동으로 바꿔 시도합니다.',
    );
    if (v == null || !mounted) return;
    setState(() {
      _settings.llmModel = v.trim().isEmpty ? LlmService.defaultModel : v.trim();
      _llmTestResult = null;
    });
    await _saveSettings();
  }

  Future<void> _toggleLlm(bool on) async {
    if (on && _settings.effectiveLlmKey.isEmpty) {
      await _editApiKey(); // 키가 없으면 먼저 입력받는다
      if (!mounted || _settings.effectiveLlmKey.isEmpty) return;
    }
    setState(() => _settings.llmEnabled = on);
    await _saveSettings();
  }

  /// 예시 후보를 보내 교정이 실제로 되는지 확인한다.
  Future<void> _testLlm() async {
    if (_settings.effectiveLlmKey.isEmpty) {
      setState(() => _llmTestResult = 'API 키를 먼저 입력해 주세요');
      return;
    }
    setState(() {
      _llmTesting = true;
      _llmTestResult = null;
    });
    const sample = <String>['당주 수 데구 과재', '당주 수 대구 과재', '담추 수 데구 과재'];
    final results = await LlmService.instance.analyzeLines(
      apiKey: _settings.effectiveLlmKey,
      model: _settings.llmModel,
      lines: <LlmLine>[LlmLine(0, sample)],
      contextLines: <String>['데이터구조 3장 스택'],
      subjects: _subjects,
      semesterStart: _semesterStart,
    );
    if (!mounted) return;
    setState(() {
      _llmTesting = false;
      final r = results[0];
      final text = r?.text;
      final sch = r?.schedule;
      if (text != null) {
        final when = sch == null ? '' : ' · 일정 ${fmtMd(sch.date)} ${sch.type.label}';
        _llmTestResult = '연결됨. "${sample.first}" → "$text"$when';
      } else {
        _llmTestResult = '실패: ${LlmService.instance.lastError ?? '결과를 받지 못했습니다'}';
      }
    });
  }

  Future<void> _setWeek(int week) async {
    if (week < 1 || week > 30) return;
    final start = ScheduleService.semesterStartForWeek(week, DateTime.now());
    await _db.setSemester(start);
    ScheduleService().invalidate();
    if (!mounted) return;
    setState(() => _semesterStart = start);
  }

  Future<void> _downloadModel() async {
    setState(() => _downloading = true);
    final ok = await InkRecognizerService.instance.downloadModel();
    if (!mounted) return;
    setState(() {
      _downloading = false;
      _modelReady = ok;
    });
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('모델을 받지 못했습니다: ${InkRecognizerService.instance.lastError ?? '네트워크를 확인해 주세요'}'),
        ),
      );
    }
  }

  Future<void> _toggleCalendar(bool on) async {
    if (on) {
      final granted = await CalendarService.instance.requestPermission();
      if (!mounted) return;
      if (!granted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('캘린더 권한이 없어 앱 안 플래너에만 저장합니다.')),
        );
        on = false;
      }
    }
    setState(() => _settings.calendarSync = on);
    await _saveSettings();
    if (on) {
      // 그동안 앱 안에만 저장된 일정을 캘린더에 올린다
      final n = await ScheduleService().syncUnsynced(settings: _settings);
      if (!mounted || n == 0) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('일정 $n개를 캘린더에 올렸습니다.')));
    }
  }

  Future<void> _editSubject(Subject? existing) async {
    final nameController = TextEditingController(text: existing?.name ?? '');
    final aliasController = TextEditingController(text: existing?.aliases.join(', ') ?? '');
    var color = existing?.color ?? kSubjectPalette[_subjects.length % kSubjectPalette.length];

    final action = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) {
        return StatefulBuilder(
          builder: (BuildContext ctx, StateSetter setDialogState) {
            return AlertDialog(
              title: Text(existing == null ? '과목 추가' : '과목 고치기'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      controller: nameController,
                      autofocus: existing == null,
                      decoration: InputDecoration(labelText: '과목명', hintText: '예: 데이터구조'),
                    ),
                    TextField(
                      controller: aliasController,
                      decoration: InputDecoration(labelText: '약어 (쉼표로 구분)', hintText: '예: 데구, 자료구조'),
                    ),
                    SizedBox(height: 16),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final c in kSubjectPalette)
                          GestureDetector(
                            onTap: () => setDialogState(() => color = c),
                            child: Container(
                              width: 30,
                              height: 30,
                              decoration: BoxDecoration(
                                color: Color(c),
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: color == c ? kText : Colors.transparent,
                                  width: 3,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              actions: [
                if (existing != null)
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop('delete'),
                    child: Text('삭제', style: TextStyle(color: Color(0xFFC0392B))),
                  ),
                TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: Text('취소')),
                FilledButton(onPressed: () => Navigator.of(dialogContext).pop('save'), child: Text('저장')),
              ],
            );
          },
        );
      },
    );

    if (action == 'delete' && existing != null) {
      final id = existing.id;
      if (id != null) await _db.deleteSubject(id);
    } else if (action == 'save') {
      final name = nameController.text.trim();
      if (name.isEmpty) return;
      final aliases = <String>[];
      for (final a in aliasController.text.split(RegExp(r'[,\s]+'))) {
        final t = a.trim();
        if (t.isNotEmpty && t != name && !aliases.contains(t)) aliases.add(t);
      }
      final subject = existing ?? Subject(name: name);
      subject.name = name;
      subject.aliases = aliases;
      subject.color = color;
      await _db.upsertSubject(subject);
    } else {
      return;
    }
    ScheduleService().invalidate();
    if (!mounted) return;
    _load();
  }

  // ------------------------------------------------------------ 계정과 동기화
  bool _signingIn = false;

  Future<void> _signIn() async {
    setState(() => _signingIn = true);
    final error = await SyncService.instance.signInWithGoogle();
    if (!mounted) return;
    setState(() => _signingIn = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(error ?? '로그인했습니다. 노트를 서버와 맞추는 중입니다.')),
    );
  }

  Future<void> _joinByLink() async {
    final link = await _askString(
      title: '초대 링크',
      initial: '',
      hint: 'https://memo.eskr.co.kr/?join=…',
      help: '다른 사람이 보낸 공유 링크를 붙여 넣습니다.',
      pasteButton: true,
    );
    if (link == null || link.trim().isEmpty || !mounted) return;
    final error = await SyncService.instance.join(link);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(error ?? '노트에 들어갔습니다. 노트 탭에서 확인하세요.')),
    );
  }

  Future<void> _signOut() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: Text('로그아웃'),
        content: Text('이 기기의 노트는 그대로 남습니다. 로그아웃한 동안 고친 것은 다시 로그인하면 서버와 맞춰집니다.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text('취소')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text('로그아웃')),
        ],
      ),
    );
    if (ok == true) await SyncService.instance.signOut();
  }

  /// 계정 삭제: 되돌릴 수 없으므로 "삭제"를 직접 써야 진행한다.
  Future<void> _deleteAccount() async {
    final controller = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => StatefulBuilder(
        builder: (BuildContext c, StateSetter setDialog) => AlertDialog(
          title: Text('계정 삭제'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '서버에 있는 내 노트, 공유, 녹음 글, 사용 기록이 모두 지워지고 되돌릴 수 없습니다. 내가 공유한 노트는 다른 사람에게서도 사라집니다.\n\n'
                '이 기기에 있는 노트는 그대로 남습니다. 서버의 백업에서는 최대 7일 뒤에 지워집니다.',
                style: TextStyle(height: 1.5),
              ),
              SizedBox(height: 14),
              TextField(
                controller: controller,
                autofocus: true,
                decoration: InputDecoration(labelText: '계속하려면 "삭제"라고 써 주세요', border: OutlineInputBorder()),
                onChanged: (_) => setDialog(() {}),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text('취소')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: kRed, foregroundColor: Colors.white),
              onPressed: controller.text.trim() == '삭제' ? () => Navigator.of(ctx).pop(true) : null,
              child: Text('계정 삭제'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await SyncService.instance.deleteAccount();
      messenger.showSnackBar(SnackBar(content: Text('계정을 지웠습니다. 이 기기의 노트는 그대로 있습니다.')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e is SyncHttpException ? e.message : '지우지 못했습니다. 인터넷을 확인하고 다시 해 주세요.')));
    }
  }

  Future<void> _openWeb(String path) async {
    var ok = false;
    try {
      ok = await launchUrl(Uri.parse('$kSyncServer$path'), mode: LaunchMode.externalApplication);
    } catch (_) {
      // 브라우저가 없는 기기
    }
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('브라우저를 열지 못했습니다. $kSyncServer$path')));
    }
  }

  /// 문제가 생겼을 때 개발자에게 보낼 글(앱 버전, 최근 오류)을 복사한다. 키·토큰·이메일은 가려진다.
  Future<void> _copyReport() async {
    final status = SyncService.instance.status.value;
    final text = await ErrorLog.report(
      extra: '로그인: ${status.signedIn ? '함' : '안 함'} · AI: ${_settings.llmReady ? (_settings.usesServerLlm ? '서버' : '내 키') : '끔'}',
    );
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('복사했습니다. 어떤 화면에서 무엇을 하다 생긴 일인지 한 줄 적어서 같이 보내 주세요.')));
  }

  /// 로그인 상태와 동기화 상태. 상태가 바뀌면 이 부분만 다시 그린다.
  Widget _buildSync() {
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: SyncService.instance.status,
      builder: (BuildContext context, SyncStatus s, Widget? _) {
        if (!s.signedIn) {
          return Column(
            children: [
              ListTile(
                leading: Icon(Icons.cloud_off_outlined),
                title: Text('구글 계정으로 로그인'),
                subtitle: Text(
                  s.error ?? '로그인하면 이 기기의 노트가 서버에 올라가고, 웹(memo.eskr.co.kr)과 다른 기기에서 같은 노트를 보고 고칠 수 있습니다.',
                ),
                trailing: _signingIn
                    ? SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                    : Icon(Icons.chevron_right),
                onTap: _signingIn ? null : _signIn,
              ),
            ],
          );
        }
        final last = s.lastSync;
        final state = s.busy
            ? '맞추는 중'
            : (s.error != null ? '실패: ${s.error}' : (last == null ? '대기 중' : '마지막으로 맞춘 때 ${fmtStamp(last)}'));
        return Column(
          children: [
            ListTile(
              leading: Icon(Icons.account_circle_outlined),
              title: Text(s.email.isEmpty ? '로그인됨' : s.email),
              subtitle: Text('웹: memo.eskr.co.kr'),
              trailing: TextButton(onPressed: _signOut, child: Text('로그아웃')),
            ),
            ListTile(
              leading: Icon(Icons.person_remove_outlined),
              title: Text('계정 삭제'),
              subtitle: Text('서버에 있는 내 노트와 기록을 모두 지웁니다'),
              onTap: _deleteAccount,
            ),
            ListTile(
              leading: Icon(s.error != null ? Icons.cloud_off_outlined : Icons.cloud_done_outlined),
              title: Text('지금 동기화'),
              subtitle: Text(state),
              trailing: s.busy
                  ? SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : Icon(Icons.sync),
              onTap: s.busy ? null : () => SyncService.instance.sync(),
            ),
            ListTile(
              leading: Icon(Icons.link),
              title: Text('초대 링크로 노트에 들어가기'),
              subtitle: Text('받은 공유 링크를 붙여 넣으면 그 노트가 내 목록에 나타납니다'),
              onTap: _joinByLink,
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Scaffold(
        appBar: AppBar(title: Text('설정')),
        body: Center(child: CircularProgressIndicator()),
      );
    }
    final start = _semesterStart;
    final week = start == null ? 1 : ScheduleService.currentWeek(start, DateTime.now());
    final rate = _shown == 0 ? '-' : '${(_accepted * 100 / _shown).round()}%';

    return Scaffold(
      appBar: AppBar(title: Text('설정')),
      body: ListView(
        padding: EdgeInsets.only(bottom: 32),
        children: _grouped(<Widget>[
          _sectionTitle('내 정보'),
          ListTile(
            leading: Icon(Icons.person_outline),
            title: Text('이름'),
            subtitle: Text(_settings.userName.isEmpty ? '입력하지 않음' : _settings.userName),
            trailing: Icon(Icons.chevron_right),
            onTap: _editName,
          ),
          ListTile(
            leading: Icon(Icons.dark_mode_outlined),
            title: Text('화면 모드'),
            subtitle: Text(themeModeLabel(appThemeMode.value)),
            trailing: Icon(Icons.chevron_right),
            onTap: _chooseTheme,
          ),
          ListTile(
            leading: Icon(Icons.palette_outlined),
            title: Text('테마 색'),
            subtitle: Text(_accentName),
            trailing: CircleAvatar(radius: 10, backgroundColor: kNavy),
            onTap: _chooseAccent,
          ),
          Divider(height: 32),
          _sectionTitle('계정과 동기화'),
          _buildSync(),
          Divider(height: 32),
          _sectionTitle('필기와 일정'),
          SwitchListTile(
            title: Text('필기 중 일정 찾기'),
            subtitle: Text('끄면 저장할 때만 확인 카드가 뜹니다'),
            value: _settings.suggestEnabled,
            onChanged: (bool v) {
              setState(() => _settings.suggestEnabled = v);
              _saveSettings();
            },
          ),
          SwitchListTile(
            title: Text('찾은 일정을 바로 등록'),
            subtitle: Text('켜면 묻지 않고 등록한 뒤 아래 칩에서 취소할 수 있습니다. AI만 찾은 일정은 항상 물어봅니다.'),
            isThreeLine: true,
            value: _settings.autoRegister,
            onChanged: !_settings.suggestEnabled
                ? null
                : (bool v) {
                    setState(() => _settings.autoRegister = v);
                    _saveSettings();
                  },
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('펜을 멈춘 뒤 읽기까지  ${(_settings.idleMs / 1000).toStringAsFixed(1)}초', style: TextStyle(fontSize: 16)),
                Slider(
                  value: _settings.idleMs.toDouble().clamp(800.0, 3000.0).toDouble(),
                  min: 800,
                  max: 3000,
                  divisions: 22,
                  onChanged: (double v) => setState(() => _settings.idleMs = v.round()),
                  onChangeEnd: (double v) => _saveSettings(),
                ),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('줄 간격', style: TextStyle(fontSize: 16)),
                SizedBox(height: 2),
                Text('새 노트부터 적용됩니다. 글씨가 줄을 넘으면 넓게 하세요.', style: TextStyle(color: kMuted, fontSize: 13)),
                SizedBox(height: 8),
                SegmentedButton<double>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment<double>(value: 52, label: Text('좁게')),
                    ButtonSegment<double>(value: 64, label: Text('보통')),
                    ButtonSegment<double>(value: 84, label: Text('넓게')),
                  ],
                  selected: <double>{_nearestRowHeight(_settings.rowHeight)},
                  onSelectionChanged: (Set<double> s) {
                    setState(() => _settings.rowHeight = s.first);
                    _saveSettings();
                  },
                ),
              ],
            ),
          ),
          SwitchListTile(
            title: Text('기기 캘린더에도 등록'),
            subtitle: Text('하루 전과 1시간 전에 캘린더 알림이 옵니다'),
            value: _settings.calendarSync,
            onChanged: _toggleCalendar,
          ),
          SwitchListTile(
            title: Text('시험·퀴즈 복습 일정 자동 생성'),
            subtitle: Text('등록하면 D-7, D-3, D-1에 복습 일정을 함께 만듭니다'),
            value: _settings.autoReview,
            onChanged: (bool v) {
              setState(() => _settings.autoReview = v);
              _saveSettings();
            },
          ),
          Divider(height: 32),
          _sectionTitle('AI'),
          SwitchListTile(
            title: Text('AI 교정·일정 찾기·문서 정리'),
            subtitle: Text(
              _settings.usesServerLlm
                  ? '로그인한 계정으로 바로 씁니다(키 필요 없음). 인식한 글과 과목 목록이 잉크픽 서버를 거쳐 Google의 AI로 전송됩니다. 필기 획과 이미지는 보내지 않습니다.'
                  : '인식한 글과 과목 목록이 AI 서비스(넣은 키에 따라 Google 또는 Anthropic)로 전송됩니다. 필기 획과 이미지는 보내지 않습니다. 인터넷이 없으면 인식 결과만 씁니다.',
            ),
            isThreeLine: true,
            value: _settings.llmEnabled,
            onChanged: _toggleLlm,
          ),
          ListTile(
            leading: Icon(Icons.key_outlined),
            title: Text('내 API 키 (선택)'),
            subtitle: Text(
              _settings.llmApiKey.trim().isNotEmpty
                  ? '직접 넣은 ${LlmService.providerName(_settings.llmApiKey)} 키 사용 중'
                  : (_settings.hasBuiltInKey
                      ? '앱에 포함된 키 사용 중'
                      : (_settings.usesServerLlm ? '넣지 않아도 됩니다 · 로그인한 계정으로 사용 중(하루 횟수 제한)' : '로그인하면 키 없이 쓸 수 있습니다 · 또는 Gemini·Claude 키 입력')),
            ),
            trailing: Icon(Icons.edit_outlined, size: 18),
            onTap: _editApiKey,
          ),
          ListTile(
            leading: Icon(Icons.wifi_tethering),
            title: Text('연결 확인'),
            subtitle: Text(_llmTestResult ?? '예시 문장을 보내 교정과 일정 찾기가 되는지 확인합니다'),
            trailing: _llmTesting
                ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(Icons.play_arrow_outlined),
            onTap: _llmTesting ? null : _testLlm,
          ),
          // 모델 이름은 평소에 볼 일이 없으므로 접어 둔다
          ExpansionTile(
            leading: Icon(Icons.tune),
            title: Text('고급'),
            shape: Border(),
            children: [
              ListTile(
                contentPadding: EdgeInsets.only(left: 72, right: 24),
                title: Text('모델 이름'),
                subtitle: Text(
                  LlmService.isClaudeKey(_settings.effectiveLlmKey) && !_settings.llmModel.startsWith('claude')
                      ? LlmService.defaultClaudeModel
                      : _settings.llmModel,
                ),
                trailing: Icon(Icons.edit_outlined, size: 18),
                onTap: _editModel,
              ),
            ],
          ),
          Divider(height: 32),
          _sectionTitle('학기'),
          ListTile(
            leading: Icon(Icons.schedule),
            title: Text('시간표'),
            subtitle: Text('수업 시간에 쓴 필기를 그 과목 폴더에 넣고, 홈에 오늘 수업을 보여 줍니다'),
            trailing: Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<Object?>(builder: (_) => TimetablePage())),
          ),
          ListTile(
            leading: Icon(Icons.calendar_month),
            title: Text('이번 주는 $week주차'),
            subtitle: Text(start == null ? '학기 시작일 미설정' : '1주차 시작: ${fmtFull(start)}'),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: '한 주 앞으로',
                  icon: Icon(Icons.remove_circle_outline),
                  onPressed: week <= 1 ? null : () => _setWeek(week - 1),
                ),
                IconButton(
                  tooltip: '한 주 뒤로',
                  icon: Icon(Icons.add_circle_outline),
                  onPressed: week >= 30 ? null : () => _setWeek(week + 1),
                ),
              ],
            ),
          ),
          Divider(height: 32),
          _sectionTitle('손글씨 인식'),
          ListTile(
            leading: Icon(
              _modelReady ? Icons.check_circle : Icons.download_for_offline_outlined,
              color: _modelReady ? Color(0xFF2E9E6B) : kMuted,
            ),
            title: Text('한국어 손글씨 모델 (Google ML Kit)'),
            subtitle: Text(_modelReady ? '준비됨 · 기기 안에서 동작하며 인터넷이 필요 없습니다' : '아직 받지 않았습니다 (약 20MB, 한 번만)'),
            trailing: _modelReady
                ? null
                : (_downloading
                    ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : FilledButton(onPressed: _downloadModel, child: Text('받기'))),
          ),
          Divider(height: 32),
          Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 8, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text('과목과 약어', style: TextStyle(fontWeight: FontWeight.w800, color: kPrimaryFg)),
                ),
                TextButton.icon(
                  onPressed: () => _editSubject(null),
                  icon: Icon(Icons.add),
                  label: Text('추가'),
                ),
              ],
            ),
          ),
          if (_subjects.isEmpty)
            Padding(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text('과목을 넣어 두면 "데구 과제"를 데이터구조 과제로 읽습니다.', style: TextStyle(color: kMuted)),
            ),
          for (final s in _subjects)
            ListTile(
              leading: CircleAvatar(backgroundColor: Color(s.color), radius: 10),
              title: Text(s.name),
              subtitle: Text(s.aliases.isEmpty ? '약어 없음' : s.aliases.join(', ')),
              trailing: Icon(Icons.chevron_right),
              onTap: () => _editSubject(s),
            ),
          Divider(height: 32),
          _sectionTitle('일정 통계'),
          ListTile(
            leading: Icon(Icons.insights),
            title: Text('찾은 일정 $_shown건 · 등록 $_accepted건 · 확인 필요 $_pendingCount건'),
            subtitle: Text('등록률 $rate · 확인 필요는 날짜나 종류가 빠져 등록하지 못한 줄입니다(플래너에서 채워 등록)'),
          ),
          Divider(height: 32),
          _sectionTitle('앱 정보'),
          ListTile(
            leading: Icon(Icons.slideshow_outlined),
            title: Text('사용법 다시 보기'),
            trailing: Icon(Icons.chevron_right),
            onTap: _showTutorial,
          ),
          ValueListenableBuilder<UpdateInfo?>(
            valueListenable: UpdateService.instance.available,
            builder: (BuildContext ctx, UpdateInfo? info, Widget? _) => ListTile(
              leading: Icon(Icons.system_update_alt, color: info == null ? null : kPrimaryFg),
              title: Text(info == null ? '업데이트 확인' : '새 버전 ${info.version} 받기'),
              subtitle: Text('지금 버전 $kAppVersion · 새 버전이 나오면 홈에서도 알려 줍니다'),
              trailing: _checkingUpdate
                  ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Icon(Icons.chevron_right),
              onTap: _checkingUpdate ? null : _checkUpdate,
            ),
          ),
          ListTile(
            leading: Icon(Icons.bug_report_outlined),
            title: Text('문제 보고 내용 복사'),
            subtitle: Text('앱 버전과 최근 오류를 복사합니다. 노트 내용은 들어가지 않고, 키와 이메일은 가려집니다'),
            onTap: _copyReport,
          ),
          ListTile(
            leading: Icon(Icons.description_outlined),
            title: Text('이용약관'),
            trailing: Icon(Icons.open_in_new, size: 18),
            onTap: () => _openWeb('/terms.html'),
          ),
          ListTile(
            leading: Icon(Icons.privacy_tip_outlined),
            title: Text('개인정보 처리방침'),
            trailing: Icon(Icons.open_in_new, size: 18),
            onTap: () => _openWeb('/privacy.html'),
          ),
          ListTile(
            leading: Icon(Icons.code),
            title: Text('오픈소스 라이선스'),
            trailing: Icon(Icons.chevron_right),
            onTap: () => showLicensePage(context: context, applicationName: '잉크픽', applicationVersion: kAppVersion),
          ),
          ListTile(
            leading: Icon(Icons.info_outline),
            title: Text('잉크픽 $kAppVersion'),
            subtitle: Text('필기 인식: Google ML Kit(기기 안에서 처리)\nAI: Google Gemini API · 녹음을 글로: 음성 인식 서비스\n로그인하면 노트가 서버에 올라가 웹과 다른 기기에서도 보입니다'),
            isThreeLine: true,
          ),
        ]),
      ),
    );
  }

  /// 제목과 그 아래 항목들을 묶어 카드 하나로 만든다(항목 사이에는 가는 줄).
  List<Widget> _grouped(List<Widget> flat) {
    final out = <Widget>[];
    Widget? title;
    var items = <Widget>[];
    void flush() {
      if (title != null) out.add(title!);
      if (items.isNotEmpty) {
        out.add(
          Card(
            margin: EdgeInsets.symmetric(horizontal: 16),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var i = 0; i < items.length; i++) ...[
                  if (i > 0) Divider(height: 1, indent: 16, endIndent: 16),
                  items[i],
                ],
              ],
            ),
          ),
        );
      }
      title = null;
      items = <Widget>[];
    }

    for (final w in flat) {
      if (w is _SectionTitle) {
        flush();
        title = w;
      } else if (w is Divider) {
        continue; // 묶음 사이의 줄은 카드가 대신한다
      } else {
        items.add(w);
      }
    }
    flush();
    return out;
  }

  Future<void> _checkUpdate() async {
    setState(() => _checkingUpdate = true);
    final ok = await UpdateService.instance.check(force: true);
    if (!mounted) return;
    setState(() => _checkingUpdate = false);
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('새 버전을 확인하지 못했습니다. 인터넷을 확인해 주세요.')));
      return;
    }
    await showUpdateSheet(context);
    if (mounted) setState(() {});
  }

  bool _checkingUpdate = false;

  double _nearestRowHeight(double v) {
    const options = <double>[52, 64, 84];
    var best = options.first;
    for (final o in options) {
      if ((o - v).abs() < (best - v).abs()) best = o;
    }
    return best;
  }

  Widget _sectionTitle(String text) => _SectionTitle(text);
}

/// 설정의 묶음 제목. [_SettingsPageState._grouped]가 이것을 만나면 새 묶음을 시작한다.
class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(28, 22, 16, 8),
      child: Text(text, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: kMuted)),
    );
  }
}
