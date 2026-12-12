// 처음 실행: 이번 주가 몇 주차인지 + 과목·약어 + 한국어 손글씨 모델 받기 + 캘린더 권한 + AI 사용 여부
import 'package:flutter/material.dart';

import '../db/app_database.dart';
import '../models/models.dart';
import '../recognition/ink_recognizer.dart';
import '../services/app_settings.dart';
import '../services/calendar_service.dart';
import '../services/llm_service.dart';
import '../services/schedule_service.dart';
import '../util/dates.dart';
import 'home_shell.dart';
import 'theme.dart';

class OnboardingPage extends StatefulWidget {
  const OnboardingPage({super.key});

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _aliasController = TextEditingController();
  final TextEditingController _userController = TextEditingController(); // 홈 인사말에 쓸 이름
  final List<Subject> _subjects = <Subject>[
    Subject(name: '데이터구조', aliases: <String>['데구', '자료구조'], color: kSubjectPalette[0]),
    Subject(name: '자바프로그래밍', aliases: <String>['자바'], color: kSubjectPalette[1]),
    Subject(name: '앱프로그래밍기초', aliases: <String>['앱프'], color: kSubjectPalette[2]),
  ];
  late int _week;
  bool _modelReady = false;
  bool _downloading = false;
  bool _saving = false;
  String _modelMessage = '';
  bool _calendarOk = false;
  bool _calendarAsked = false;
  bool _llmOn = LlmService.builtInKey.isNotEmpty; // 앱에 키가 들어 있으면 켠 상태로 시작

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final w = ScheduleService.currentWeek(ScheduleService.defaultSemesterStart(now), now);
    _week = w < 1 ? 1 : (w > 20 ? 20 : w);
    _checkModel();
    _checkCalendar();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _aliasController.dispose();
    _userController.dispose();
    super.dispose();
  }

  Future<void> _checkModel() async {
    final ready = await InkRecognizerService.instance.isModelReady();
    if (!mounted) return;
    setState(() => _modelReady = ready);
  }

  Future<void> _checkCalendar() async {
    final ok = await CalendarService.instance.hasPermission();
    if (!mounted) return;
    setState(() => _calendarOk = ok);
  }

  Future<void> _allowCalendar() async {
    final ok = await CalendarService.instance.requestPermission();
    if (!mounted) return;
    setState(() {
      _calendarOk = ok;
      _calendarAsked = true;
    });
  }

  Future<void> _downloadModel() async {
    setState(() {
      _downloading = true;
      _modelMessage = '받는 중입니다… 화면을 켜 둔 채로 잠시 기다려 주세요.';
    });
    final ok = await InkRecognizerService.instance.downloadModel();
    if (!mounted) return;
    setState(() {
      _downloading = false;
      _modelReady = ok;
      _modelMessage = ok
          ? ''
          : '받지 못했습니다. 인터넷 연결을 확인한 뒤 다시 눌러 주세요. (${InkRecognizerService.instance.lastError ?? '알 수 없는 오류'})';
    });
  }

  void _addSubject() {
    final name = _nameController.text.trim();
    if (name.isEmpty) return;
    final aliases = <String>[];
    for (final a in _aliasController.text.split(RegExp(r'[,\s]+'))) {
      final t = a.trim();
      if (t.isNotEmpty && t != name && !aliases.contains(t)) aliases.add(t);
    }
    setState(() {
      _subjects.add(Subject(
        name: name,
        aliases: aliases,
        color: kSubjectPalette[_subjects.length % kSubjectPalette.length],
      ));
      _nameController.clear();
      _aliasController.clear();
    });
  }

  Future<void> _finish() async {
    // 폰처럼 좁은 화면은 손가락으로 쓰기 편하게 줄 간격을 넓게 시작한다
    final narrow = MediaQuery.of(context).size.shortestSide < 600;
    setState(() => _saving = true);
    try {
      final db = AppDatabase.instance;
      await db.setSemester(ScheduleService.semesterStartForWeek(_week, DateTime.now()));
      for (final s in _subjects) {
        await db.upsertSubject(s);
      }
      final settings = await AppSettings.load();
      settings.rowHeight = narrow ? 84 : 64;
      settings.calendarSync = true;
      settings.userName = _userController.text.trim();
      settings.llmEnabled = _llmOn && settings.effectiveLlmKey.isNotEmpty;
      await settings.save();
      ScheduleService().invalidate();
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('저장하지 못했습니다: $e')));
      return;
    }
    if (!mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => HomeShell()));
  }

  @override
  Widget build(BuildContext context) {
    final start = ScheduleService.semesterStartForWeek(_week, DateTime.now());
    return Scaffold(
      appBar: AppBar(title: Text('잉크픽 시작하기')),
      body: SafeArea(
        child: ListView(
          padding: EdgeInsets.fromLTRB(20, 8, 20, 32),
          children: [
            Text(
              '손으로 쓴 필기를 텍스트 문서로 바꾸고, 쓰는 중에 일정을 찾아 캘린더와 플래너에 넣어 줍니다.',
              style: TextStyle(color: kMuted, height: 1.5),
            ),
            SizedBox(height: 20),
            TextField(
              controller: _userController,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: '이름 (선택)',
                helperText: '홈 화면 인사말에 씁니다. 비워 둬도 됩니다.',
                isDense: true,
              ),
            ),
            SizedBox(height: 24),
            _stepTitle('1', '이번 주는 몇 주차인가요?'),
            Padding(
              padding: EdgeInsets.only(left: 36, top: 2),
              child: Text('"5주차" 같은 표현을 날짜로 바꿀 때 씁니다.', style: TextStyle(color: kMuted, fontSize: 13)),
            ),
            Padding(
              padding: EdgeInsets.only(left: 24, top: 4),
              child: Row(
                children: [
                  IconButton(
                    icon: Icon(Icons.remove_circle_outline),
                    onPressed: _week <= 1 ? null : () => setState(() => _week--),
                  ),
                  Text('$_week주차', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                  IconButton(
                    icon: Icon(Icons.add_circle_outline),
                    onPressed: _week >= 20 ? null : () => setState(() => _week++),
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text('1주차 시작 ${fmtMd(start)}', style: TextStyle(color: kMuted, fontSize: 13)),
                  ),
                ],
              ),
            ),
            SizedBox(height: 20),
            _stepTitle('2', '과목과 줄임말'),
            Padding(
              padding: EdgeInsets.only(left: 36, top: 2),
              child: Text(
                '필기할 때 쓰는 줄임말을 넣어 두면 "데구 과제"를 데이터구조 과제로 읽습니다. 예시는 지우고 내 과목을 넣으세요.',
                style: TextStyle(color: kMuted, fontSize: 13, height: 1.4),
              ),
            ),
            SizedBox(height: 4),
            for (final s in List<Subject>.of(_subjects))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.only(left: 24),
                leading: CircleAvatar(backgroundColor: Color(s.color), radius: 8),
                title: Text(s.name),
                subtitle: s.aliases.isEmpty ? null : Text(s.aliases.join(', ')),
                trailing: IconButton(
                  icon: Icon(Icons.close, size: 18),
                  onPressed: () => setState(() => _subjects.remove(s)),
                ),
              ),
            Padding(
              padding: EdgeInsets.only(left: 24),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _nameController,
                      decoration: InputDecoration(labelText: '과목명', isDense: true),
                    ),
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _aliasController,
                      decoration: InputDecoration(labelText: '줄임말 (쉼표)', isDense: true),
                      onSubmitted: (String _) => _addSubject(),
                    ),
                  ),
                  IconButton(tooltip: '과목 추가', onPressed: _addSubject, icon: Icon(Icons.add_circle)),
                ],
              ),
            ),
            SizedBox(height: 24),
            _stepTitle('3', '한국어 손글씨 모델'),
            Padding(
              padding: EdgeInsets.only(left: 36, top: 6),
              child: Row(
                children: [
                  Icon(
                    _modelReady ? Icons.check_circle : Icons.download_for_offline_outlined,
                    color: _modelReady ? Color(0xFF2E9E6B) : kMuted,
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _modelReady ? '준비됨 — 이제 인터넷 없이도 인식합니다' : '처음 한 번만 받으면 됩니다 (약 20MB)',
                    ),
                  ),
                  if (!_modelReady && !_downloading)
                    FilledButton.tonal(onPressed: _downloadModel, child: Text('받기')),
                  if (_downloading)
                    SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                ],
              ),
            ),
            if (_modelMessage.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(left: 36, top: 8),
                child: Text(_modelMessage, style: TextStyle(color: kMuted, fontSize: 13)),
              ),
            SizedBox(height: 24),
            _stepTitle('4', '기기 캘린더'),
            Padding(
              padding: EdgeInsets.only(left: 36, top: 6),
              child: Row(
                children: [
                  Icon(
                    _calendarOk ? Icons.check_circle : Icons.event_note,
                    color: _calendarOk ? kGreen : kMuted,
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _calendarOk
                          ? '허용됨 — 찾은 일정이 캘린더에도 등록되고 알림이 옵니다'
                          : (_calendarAsked
                              ? '허용하지 않았습니다. 일정은 앱 안 플래너에만 저장됩니다(나중에 플래너에서 허용 가능)'
                              : '허용하면 찾은 일정을 캘린더에도 넣어 줍니다'),
                    ),
                  ),
                  if (!_calendarOk) FilledButton.tonal(onPressed: _allowCalendar, child: Text('허용')),
                ],
              ),
            ),
            SizedBox(height: 24),
            _stepTitle('5', 'AI 교정 (선택)'),
            if (LlmService.builtInKey.isNotEmpty)
              SwitchListTile(
                contentPadding: EdgeInsets.only(left: 36),
                title: Text('AI로 인식 결과 교정·일정 찾기'),
                subtitle: Text('악필로 잘못 읽힌 글자를 문맥으로 고칩니다. 켜면 인식한 텍스트와 과목 목록이 Google 서버로 전송됩니다(필기 획·이미지는 보내지 않음).'),
                value: _llmOn,
                onChanged: (bool v) => setState(() => _llmOn = v),
              )
            else
              Padding(
                padding: EdgeInsets.only(left: 36, top: 6),
                child: Text(
                  '설정 > AI에서 Gemini나 Claude API 키를 넣으면 악필로 잘못 읽힌 글자를 문맥으로 고쳐 줍니다. 키가 없어도 필기·인식·일정 찾기는 동작합니다.',
                  style: TextStyle(color: kMuted, fontSize: 13, height: 1.4),
                ),
              ),
            SizedBox(height: 32),
            FilledButton(
              onPressed: _saving || _downloading ? null : _finish,
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 14),
                child: Text(_modelReady ? '시작하기' : '모델 없이 시작하기 (나중에 설정에서 받기)'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stepTitle(String number, String text) {
    return Row(
      children: [
        CircleAvatar(
          radius: 13,
          backgroundColor: kNavy,
          child: Text(number, style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700)),
        ),
        SizedBox(width: 10),
        Expanded(child: Text(text, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
      ],
    );
  }
}
