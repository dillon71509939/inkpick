// 필기 화면(핵심).
//
// 한 줄이 처리되는 순서
//   펜 멈춤 → ① ML Kit 인식(기기) → 화면에 인식 결과 표시
//           → ② LLM 교정 + 일정 찾기(서버, 켜져 있을 때만) → 교정 문장으로 교체
//           → ③ 규칙 파서로 일정 판단(LLM이 찾은 일정은 보조)
//           → ④ 일정이면 등록하고 아래 칩으로 알린다(취소 가능). 화면을 가리는 창은 띄우지 않는다.
//
// 화면은 두 가지: 필기(캔버스)와 문서(변환 텍스트·정리본).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../db/app_database.dart';
import '../models/models.dart';
import '../models/rec.dart';
import '../parser/schedule_parser.dart';
import '../recognition/ink_recognizer.dart';
import '../services/app_settings.dart';
import '../services/llm_service.dart';
import '../services/rec_service.dart';
import '../services/schedule_decider.dart';
import '../services/schedule_service.dart';
import '../services/sync_service.dart';
import '../util/dates.dart';
import '../util/doc_structure.dart';
import '../util/folder_rules.dart';
import '../util/ink_rows.dart';
import '../util/rec_text.dart';
import '../util/recog_fix.dart';
import 'share_sheet.dart';
import 'confirm_cards_page.dart';
import 'rec_page.dart';
import 'theme.dart';
import 'widgets/event_editor.dart';
import 'widgets/ink_canvas.dart';
import 'widgets/note_menu.dart';
import 'widgets/pen_tool_button.dart';
import 'widgets/subject_picker.dart';
import 'widgets/suggestion_chip.dart';

class NoteEditorPage extends StatefulWidget {
  final Note note;
  final bool startInTextView;
  final bool openRecorder; // 열자마자 녹음 화면을 띄운다(홈의 "녹음 노트")

  const NoteEditorPage({super.key, required this.note, this.startInTextView = false, this.openRecorder = false});

  @override
  State<NoteEditorPage> createState() => _NoteEditorPageState();
}

/// LLM 분석을 기다리는 한 줄
class _LlmJob {
  final List<String> candidates; // 보낼 후보(맨 앞이 지금 화면에 보이는 인식 결과)
  final int version; // 이 후보를 얻었을 때의 줄 버전(그 뒤 획이 바뀌면 결과를 버린다)
  final bool realtime; // 필기 중이면 true(칩을 띄울 수 있음), 저장 중이면 false
  final String mlText; // ML Kit 인식 결과(교정 전)
  final ParseResult rule; // ML Kit 결과만으로 규칙 파서가 내린 해석(LLM이 실패했을 때 쓴다)
  const _LlmJob(this.candidates, this.version, this.realtime, this.mlText, this.rule);
}

/// 실행 취소·다시 실행을 위한 편집 한 번(획을 더했거나 지웠거나)
class _Edit {
  final List<InkStroke> added;
  final List<InkStroke> removed;
  const _Edit({this.added = const <InkStroke>[], this.removed = const <InkStroke>[]});
}

/// 아래에 떠 있는 일정 칩의 내용
class _ChipInfo {
  final ScheduleChipKind kind;
  final ParseResult result;
  final int row;
  final ScheduleEvent? event; // 이미 등록한 일정(ask일 때는 null)
  const _ChipInfo(this.kind, this.result, this.row, [this.event]);
}

class _NoteEditorPageState extends State<NoteEditorPage> {
  static const Duration _chipLifetime = Duration(seconds: 12);
  static const Duration _chipQuick = Duration(seconds: 3); // 뒤에 기다리는 칩이 있을 때 알림 칩을 보여 주는 시간
  static const double _eraserRadius = 14;

  final AppDatabase _db = AppDatabase.instance;
  final InkRecognizerService _recognizer = InkRecognizerService.instance;
  final ScheduleService _service = ScheduleService();
  final LlmService _llm = LlmService.instance;
  final ScrollController _scroll = ScrollController();
  final ScrollController _hScroll = ScrollController(); // 확대했을 때 좌우로 미는 데 쓴다
  final GlobalKey _viewportKey = GlobalKey(); // 종이가 보이는 영역(확대할 때 손가락 자리를 계산)

  // 키보드 입력(필기 화면 안에서 글자로 쓰기)
  final TextEditingController _typeController = TextEditingController();
  final FocusNode _typeFocus = FocusNode();
  bool _typing = false; // 키보드 도구가 켜져 있는가
  bool _typeOpen = false; // 입력 칸이 열려 있는가
  List<int> _typeRows = const <int>[]; // 고치고 있는 줄 번호들(새로 쓰는 글이면 비어 있음)
  Map<int, String> _typeBase = const <int, String>{}; // 입력 칸을 열었을 때 그 줄들에 있던 글
  int _typeLines = 1; // 입력 칸에 있는 줄 수
  double _typeX = 0; // 입력 칸의 자리(캔버스 좌표)
  double _typeY = 0;

  late Note _note;
  AppSettings _settings = AppSettings();
  List<Subject> _subjects = <Subject>[];
  DateTime? _semesterStart;
  bool _loaded = false;
  bool _modelReady = true;
  bool _downloading = false;
  bool _closing = false;
  bool _docView = false;
  bool _stylusNotified = false;

  // 필기 상태
  final List<_Edit> _undoStack = <_Edit>[];
  final List<_Edit> _redoStack = <_Edit>[];
  final Set<int> _dirtyRows = <int>{}; // 획이 바뀌어 다시 인식해야 하는 줄
  final Set<String> _seenStrokes = <String>{}; // 이 화면이 알고 있는 획(다른 기기에서 온 새 획을 가려내려고)
  final Map<int, int> _rowVersion = <int, int>{}; // 줄마다 획이 바뀐 횟수(늦게 온 결과 버리기용)
  int _revision = 0; // 획 목록이 바뀐 횟수(캔버스가 다시 그릴지 판단)
  int? _activeRow;
  int? _lastEndMs; // 마지막 획이 끝난 시각
  double? _lastEndX; // 마지막 획이 끝난 x좌표
  int _recognizing = 0;
  double _canvasWidth = 360; // 종이의 너비(필기 좌표 기준). 화면보다 넓을 수 있다
  double _viewScale = 1; // 종이가 화면에 그려지는 비율(화면 맞춤 × 확대)
  double _zoom = 1; // 두 손가락으로 바꾼 배율(1 = 화면 너비에 맞춤, 0.25~4). 1보다 작으면 종이가 그만큼 넓게 펼쳐진다
  int _extraRows = 0; // 아래 끝까지 밀어서 더 펼친 줄 수(이 노트를 보는 동안만)
  double _extraWidth = 0; // 오른쪽 끝까지 밀어서 더 펼친 너비
  double? _baseWidth; // 배율 1일 때 화면 너비에 맞추는 종이 너비. 노트를 열 때와 "원래 크기"를 누를 때만 다시 잰다(쓰는 도중에 화면이 줄어들지 않게)
  double? _pendingV; // 확대한 뒤 다음 그리기에서 옮길 스크롤 자리
  double? _pendingH;

  /// 종이의 너비. 보통은 화면 너비지만, 더 넓은 화면(태블릿, 웹)에서 쓴 필기가 있으면 그 필기가 다 들어가는 너비다.
  /// 그러면 좁은 화면에서는 종이 전체를 줄여서 보여 준다(오른쪽이 잘리지 않게).
  double _pageWidthFor(double viewWidth) {
    var right = 0.0;
    for (final s in _note.strokes) {
      if (s.points.isNotEmpty && s.maxX > right) right = s.maxX;
    }
    for (final l in _note.lines.values) {
      final x = l.x;
      if (x != null && x + 60 > right) right = x + 60;
    }
    final need = right + 24; // 오른쪽에 조금 여백을 둔다
    return need > viewWidth ? need : viewWidth;
  }
  int _penColor = kPenColors[0];
  bool _highlighter = false; // 형광펜으로 긋는 중인가
  int _highlighterColor = kHighlighterColors[0];
  double _penWidth = kPenWidths[1];
  bool _eraser = false;

  // LLM
  final Map<int, _LlmJob> _pendingLlm = <int, _LlmJob>{}; // 분석을 기다리는 줄
  Future<void> _llmTail = Future<void>.value(); // 요청을 한 번에 하나씩 차례로 처리
  int _llmActive = 0;
  String? _llmError;
  bool _llmErrorShown = false;
  bool _batching = false; // 여러 줄을 한꺼번에 변환하는 중(줄마다 따로 보내지 않고 끝에 한 번에 보낸다)

  // 일정
  final Map<int, ScheduleEvent> _rowEvent = <int, ScheduleEvent>{}; // 줄 번호 → 그 줄에서 등록한 일정
  final Map<int, ParseResult> _rowResult = <int, ParseResult>{}; // 줄 번호 → 가장 최근 해석(저장 시 확인 카드용)
  _ChipInfo? _chip;

  // 문서 보기
  int _docTab = 0; // 0: 변환 텍스트, 1: 정리본
  bool _showRaw = false; // 교정 전 인식 결과도 함께 보기
  bool _tidying = false;

  // 폴더: 사용자가 폴더를 직접 골랐으면 자동 분류가 그것을 바꾸지 않는다
  bool _subjectTouched = false;
  String? _classNotice; // 시간표로 폴더를 정했을 때 한 번 알려 줄 말

  Timer? _idleTimer;
  Timer? _chipTimer;
  // 여러 줄을 이어서 쓰면 일정 칩이 한꺼번에 생긴다. 덮어쓰지 않고 차례로 보여 주려고 줄을 세운다
  final List<_ChipInfo> _chipQueue = <_ChipInfo>[];
  Timer? _saveTimer;

  @override
  void initState() {
    super.initState();
    _note = widget.note;
    // 동기화에게 "이 노트가 화면에 열려 있다"고 알린다. 웹이나 다른 기기에서 고치면 이 화면의 노트에 바로 반영된다
    SyncService.instance.attach(_note, _onRemoteChange);
    _loadImages();
    SyncService.instance.peers.addListener(_onPeers);
    SyncService.instance.sharesRevision.addListener(_onPeers);
    _docView = widget.startInTextView;
    _typeController.addListener(_onTypeChanged);
    RecService.instance.revision.addListener(_loadRecs);
    RecService.instance.playback.addListener(_onRecPlayback);
    _loadRecs();
    _init();
  }

  // ------------------------------------------------------------ 녹음
  List<NoteRec> _recs = <NoteRec>[]; // 이 노트의 녹음 기록(글씨를 눌러 그때 녹음을 찾는 데 쓴다)

  bool _wasListening = false;

  /// 듣기를 시작하거나 멈추면 종이의 동작(필기 ↔ 눌러 듣기)이 바뀌므로 다시 그린다.
  void _onRecPlayback() {
    final now = _tapListens;
    if (now == _wasListening || !mounted) return;
    _wasListening = now;
    setState(() {});
  }

  Future<void> _loadRecs() async {
    final recs = await _db.recsOf(_note.uid);
    if (mounted) setState(() => _recs = recs);
  }

  Future<void> _openRecs([String? openId]) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RecPage(note: _note, readOnly: _readOnly, openId: openId, onInsert: _readOnly ? null : _insertFromRec),
      ),
    );
    // 녹음 화면에서 등록한 일정이 있을 수 있다
    final id = _note.id;
    if (id != null && mounted) {
      for (final e in await _db.eventsForNote(id)) {
        final r = e.sourceRow;
        if (r != null && e.type != EventType.review) _rowEvent[r] = e;
      }
    }
    if (mounted) setState(() {});
  }

  /// 녹음 화면에서 고른 글을 노트의 맨 아래에 키보드 줄로 붙인다.
  void _insertFromRec(List<String> texts) {
    if (appendTextToNote(_note, texts).isEmpty) return;
    if (mounted) setState(() {});
    _scheduleAutosave();
  }

  void _recToast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), duration: Duration(seconds: 2)));
  }

  /// 녹음을 듣는 중에 종이를 눌렀다: 그 글씨를 쓸 때 하던 말로 간다.
  Future<void> _listenAt(Offset p) async {
    final stroke = strokeNear(_note.strokes, p.dx, p.dy);
    if (stroke == null) return;
    final hit = recForStroke(_recs.where((NoteRec r) => r.hasAudio), stroke);
    if (hit == null) {
      _recToast('이 글씨는 녹음하면서 쓴 것이 아닙니다.');
      return;
    }
    // 쓰기 조금 전부터 들려준다(말을 듣고 나서 받아 적으므로)
    final error = await RecService.instance.play(hit.$1, atMs: hit.$2 - 3000);
    if (error != null) _recToast(error);
  }

  /// 도구 줄 아래: 녹음 중이면 시계와 끝내기, 듣는 중이면 재생 막대.
  Widget _buildRecBar() {
    final service = RecService.instance;
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[service.live, service.playback]),
      builder: (BuildContext ctx, Widget? _) {
        final live = service.live.value;
        if (live != null && live.noteUid == _note.uid) {
          return Container(
            height: 44,
            padding: EdgeInsets.only(left: 14, right: 6),
            decoration: BoxDecoration(color: kCard, border: Border(bottom: BorderSide(color: kRule))),
            child: Row(
              children: [
                Icon(Icons.fiber_manual_record, color: kRed, size: 14),
                SizedBox(width: 8),
                ValueListenableBuilder<int>(
                  valueListenable: service.elapsed,
                  builder: (BuildContext c, int ms, Widget? _) =>
                      Text(clock(ms), style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: kText)),
                ),
                SizedBox(width: 10),
                Expanded(
                  child: Text('녹음 중 · 지금 쓰는 글씨는 나중에 눌러서 들을 수 있습니다',
                      overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: kMuted)),
                ),
                TextButton.icon(
                  onPressed: () async {
                    final rec = await service.stop();
                    _recToast(rec == null ? '너무 짧아서 저장하지 않았습니다.' : '녹음을 저장했습니다.');
                  },
                  icon: Icon(Icons.stop_circle_outlined, color: kRed),
                  label: Text('끝내기', style: TextStyle(color: kRed)),
                ),
              ],
            ),
          );
        }
        final p = service.playback.value;
        if (p == null || p.noteUid != _note.uid) return SizedBox.shrink();
        final i = _recs.indexWhere((NoteRec r) => r.id == p.id);
        if (i < 0) return SizedBox.shrink();
        final rec = _recs[i];
        final seg = segAt(rec.segs, p.pos);
        return Container(
          decoration: BoxDecoration(color: kCard, border: Border(bottom: BorderSide(color: kRule))),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              RecPlayerControls(rec: rec, onError: _recToast, onClose: service.stopPlayback),
              InkWell(
                onTap: () => _openRecs(rec.id),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(14, 0, 14, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          seg >= 0 ? rec.segs[seg].t : (_docView ? rec.title : '글씨를 누르면 그때 한 말을 들려줍니다 · 밀면 스크롤'),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13, color: seg >= 0 ? kText : kMuted, height: 1.4),
                        ),
                      ),
                      Icon(Icons.chevron_right, size: 18, color: kFaint),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 듣는 중인 녹음이 이 노트의 것이면, 종이를 누르는 것은 필기가 아니라 "그때로 가기"다.
  bool get _tapListens => RecService.instance.playback.value?.noteUid == _note.uid;

  Future<void> _init() async {
    final settings = await AppSettings.load();
    final subjects = await _db.subjects();
    final semester = await _db.getSemester();
    final ready = await _recognizer.isModelReady();
    await _service.parser();
    if (!mounted) return;
    if (_note.strokes.isEmpty && _note.lines.isEmpty) {
      _note.rowHeight = settings.rowHeight; // 새 노트는 설정의 줄 간격을 따른다
    }
    if (_note.id == null) {
      // 새 노트: 시간표에 지금 수업이 있으면 그 과목의 폴더에 넣는다
      if (_note.subjectId == null) {
        try {
          final now = currentClass(await _db.classSlots(), DateTime.now());
          for (final s in subjects) {
            if (now != null && s.id == now.subjectId) {
              _note.subjectId = s.id;
              _classNotice = '지금은 ${s.name} 수업 시간이라 "${s.name}" 폴더에 넣었습니다.';
            }
          }
        } catch (_) {
          // 시간표를 못 읽어도 필기는 계속한다
        }
      }
      await _db.upsertNote(_note); // 일정 기록에 노트 id가 필요하다
    }
    // 예전 버전에서 저장한 획에는 줄 번호가 없다 → 계산해서 채운다.
    // 획은 있는데 변환 텍스트가 없는 줄은 다시 인식 대상으로 올린다.
    for (final s in _note.strokes) {
      final row = _rowOf(s);
      if (row >= 0 && !_note.lines.containsKey(row)) _dirtyRows.add(row);
      _seenStrokes.add(s.id);
    }
    // 이 노트에서 이미 등록한 일정을 줄 번호에 연결해 둔다(같은 줄을 고치면 그 일정을 고치기 위해)
    final id = _note.id;
    if (id != null) {
      for (final e in await _db.eventsForNote(id)) {
        final r = e.sourceRow;
        if (r != null && e.type != EventType.review) _rowEvent[r] = e;
      }
    }
    if (!mounted) return;
    setState(() {
      _settings = settings;
      _subjects = subjects;
      _semesterStart = semester?.startDate;
      _penWidth = settings.penWidth;
      _modelReady = ready;
      _loaded = true;
    });
    final notice = _classNotice;
    if (notice != null) {
      _classNotice = null;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(notice), duration: Duration(seconds: 3)));
    }
    if (_docView && _dirtyRows.isNotEmpty) _recognizeDirty();
    if (widget.openRecorder) _openRecs();
  }

  @override
  void dispose() {
    SyncService.instance.peers.removeListener(_onPeers);
    SyncService.instance.sharesRevision.removeListener(_onPeers);
    SyncService.instance.detach(_note);
    RecService.instance.revision.removeListener(_loadRecs);
    RecService.instance.playback.removeListener(_onRecPlayback);
    // 노트를 닫으면 이 노트의 녹음은 끝내서 저장하고, 듣던 것은 멈춘다
    if (RecService.instance.live.value?.noteUid == _note.uid) RecService.instance.stop();
    if (RecService.instance.playback.value?.noteUid == _note.uid) RecService.instance.stopPlayback();
    _idleTimer?.cancel();
    _chipTimer?.cancel();
    _saveTimer?.cancel();
    _scroll.dispose();
    _hScroll.dispose();
    _typeController.dispose();
    _typeFocus.dispose();
    super.dispose();
  }

  /// 웹이나 다른 기기에서 이 노트를 고쳤을 때 동기화가 부른다(노트 내용은 이미 바뀌어 있다).
  /// 새로 들어온 손글씨는 이 기기가 인식해서 글로 바꾼다(인식기는 앱에만 있다).
  // ------------------------------------------------------------ 공유
  /// 남이 나와 공유한 노트면 그 정보(권한, 주인). 내 노트면 null.
  SharedNote? get _guest => SyncService.instance.sharedWithMe(_note.uid);

  /// 보기 권한만 있는 노트인가(고칠 수 없다)
  bool get _readOnly => _guest?.canEdit == false;

  /// 같이 보는 사람이 바뀌었거나 공유 상태가 바뀌었다: 다시 그린다
  void _onPeers() {
    if (mounted && !_closing) setState(() {});
  }

  Future<void> _openShare() async {
    _commitTyping();
    await _db.upsertNote(_note); // 방금 만든 노트도 서버에 올라가 있어야 공유할 수 있다
    if (!mounted) return;
    final left = await showShareSheet(context, _note);
    if (left && mounted) Navigator.of(context).pop();
  }

  // 노트에 붙은 그림(웹에서 붙여넣은 것). 앱은 보여 주기만 한다
  List<NoteImage> _images = <NoteImage>[];
  int _imagesSeen = -1;

  Future<void> _loadImages() async {
    _imagesSeen = SyncService.instance.imageVersion(_note.uid);
    try {
      final list = await _db.imagesOf(_note.uid);
      if (mounted) setState(() => _images = list);
    } catch (e) {
      debugPrint('그림 읽기 실패: $e');
    }
  }

  void _onRemoteChange() {
    if (!mounted || _closing) return;
    if (SyncService.instance.imageVersion(_note.uid) != _imagesSeen) _loadImages();
    // 주인이 나를 내보냈거나 공유를 끝냈다: 알리고 닫는다(닫히면 이 기기에서 치워진다)
    if (SyncService.instance.isOrphaned(_note.uid)) {
      _closing = true;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('이 노트의 공유가 끝났습니다.')));
      Navigator.of(context).pop();
      return;
    }
    for (final s in _note.strokes) {
      if (!_seenStrokes.add(s.id)) continue; // 이미 알던 획
      final row = _rowOf(s);
      if (row >= 0 && !s.isHighlighter) _dirtyRows.add(row);
    }
    setState(() {});
    if (_dirtyRows.isNotEmpty) _restartIdle();
  }

  // ------------------------------------------------------------ 줄 계산
  int _rowOf(InkStroke s) => s.row ??= s.rowFor(_note.rowHeight);

  List<InkStroke> _strokesOfRow(int row) {
    return [
      for (final s in _note.strokes)
        if (_rowOf(s) == row) s
    ];
  }

  /// 캔버스의 줄 수. 쓴 곳 아래로 항상 여유 줄이 남도록 늘어난다.
  int get _rowCount {
    var bottom = 0.0;
    for (final s in _note.strokes) {
      if (s.points.isNotEmpty && s.maxY > bottom) bottom = s.maxY;
    }
    for (final im in _images) {
      if (im.y + im.h > bottom) bottom = im.y + im.h;
    }
    var last = (bottom / _note.rowHeight).ceil();
    for (final e in _note.lines.entries) {
      if (e.key > last) last = e.key;
      final y = e.value.y;
      if (y != null && (y / _note.rowHeight).ceil() + 1 > last) last = (y / _note.rowHeight).ceil() + 1;
    }
    if (_typeOpen) {
      final end = (_typeY / _note.rowHeight).ceil() + _typeLines;
      if (end > last) last = end;
    }
    final need = last + 12;
    return need < 40 ? 40 : need;
  }

  /// 어떤 줄의 글씨가 차지한 세로 범위(위, 아래). 획이 없으면 null.
  (double, double)? _bandOf(int? row) {
    if (row == null || row < 0) return null;
    var top = double.infinity;
    var bottom = double.negativeInfinity;
    for (final s in _note.strokes) {
      if (_rowOf(s) != row || s.points.isEmpty) continue;
      if (s.minY < top) top = s.minY;
      if (s.maxY > bottom) bottom = s.maxY;
    }
    return top.isFinite ? (top, bottom) : null;
  }

  /// 어떤 줄의 획이 바뀌었음을 표시한다.
  void _touchRow(int row) {
    if (row < 0) return; // 그림 획은 인식하지 않는다
    _rowVersion[row] = (_rowVersion[row] ?? 0) + 1;
    _dirtyRows.add(row);
    final line = _note.lines[row];
    if (line != null) line.manual = false;
    _activeRow = row;
  }

  // ------------------------------------------------------------ 획 이벤트
  void _onStrokeEnd(InkStroke s) {
    if (_readOnly) {
      setState(() => _revision++); // 보기만 할 수 있는 노트: 그은 것을 받지 않는다
      return;
    }
    // 같이 보는 사람에게 내 펜이 어디 있는지 알린다
    if (s.points.isNotEmpty) SyncService.instance.sendCursor(_note.uid, s.points.last.x, s.points.last.y);
    // 밑줄 칸이 아니라, 이미 쓴 글씨가 차지한 범위를 보고 줄을 정한다(화살표·동그라미는 -1)
    // 형광펜은 글씨가 아니므로 줄에 넣지 않는다(인식하지 않는다).
    var row = s.isHighlighter
        ? kDrawingRow
        : assignLine(
      stroke: s,
      rowHeight: _note.rowHeight,
      bands: buildBands(_note.strokes),
      activeRow: _activeRow,
      lastEndMs: _lastEndMs,
      lastEndX: _lastEndX,
    );
    // 키보드로 쓴 줄과 번호가 겹치면 다른 번호를 준다(손글씨 인식 결과가 그 글을 덮어쓰지 않게)
    if (row >= 0 && (_note.lines[row]?.typed ?? false) && _strokesOfRow(row).isEmpty) {
      row = freeRowFor(row * _note.rowHeight, _note.rowHeight, _usedRows());
    }
    s.row = row;
    _lastEndMs = s.points.last.t;
    _lastEndX = s.points.last.x;
    setState(() {
      _note.strokes.add(s);
      _undoStack.add(_Edit(added: <InkStroke>[s]));
      _redoStack.clear();
      _touchRow(row);
      _revision++;
    });
    _scheduleAutosave();
    _restartIdle();
  }

  // ------------------------------------------------------------ 키보드 입력
  /// 지금 쓰고 있는 줄 번호들(손글씨 줄 + 글자가 있는 줄)
  Set<int> _usedRows() {
    final used = <int>{..._note.lines.keys};
    for (final s in _note.strokes) {
      final r = _rowOf(s);
      if (r >= 0) used.add(r);
    }
    return used;
  }

  /// 키보드로 쓴 글자의 크기(줄 간격에 맞춘다)
  double get _typeFontSize => (_note.rowHeight * 0.38).clamp(16.0, 24.0);

  void _toggleTyping() {
    if (_typing) {
      _commitTyping();
      FocusScope.of(context).unfocus();
    }
    setState(() {
      _typing = !_typing;
      _eraser = false;
      _chip = _typing ? null : _chip;
    });
  }

  /// 캔버스의 [p] 자리에 입력 칸을 연다. 밑줄 칸에 맞춰 놓는다.
  void _typeAt(Offset p) {
    _commitTyping();
    final rowH = _note.rowHeight;
    var x = p.dx < 16 ? 16.0 : p.dx;
    if (x > _canvasWidth - 140) x = _canvasWidth - 140; // 오른쪽 끝에서는 쓸 자리가 남게 당긴다
    if (x < 16) x = 16;
    final y = (p.dy / rowH).floor() * rowH;
    _openTypeBox(x, y < 0 ? 0 : y, const <int>[], '');
  }

  /// 이미 쓴 글을 고친다. 바로 위아래로 이어진 줄들은 한 덩어리로 같이 연다.
  void _editTyped(int row) {
    final line = _note.lines[row];
    if (line == null || !line.typed) return;
    _commitTyping();
    final rows = typedBlock(_note.lines, row, _note.rowHeight);
    final first = _note.lines[rows.first]!;
    _openTypeBox(first.x!, first.y!, rows, [for (final r in rows) _note.lines[r]!.text].join('\n'));
  }

  void _openTypeBox(double x, double y, List<int> rows, String text) {
    // 고치기 전의 글을 적어 둔다. 내가 고치는 동안 다른 사람이 같은 줄을 고쳤으면 서버가 이 글을 기준으로 둘을 합친다
    _typeBase = <int, String>{for (final r in rows) r: _note.lines[r]?.text ?? ''};
    setState(() {
      _typeOpen = true;
      _typeRows = rows;
      _typeX = x;
      _typeY = y;
      _typeLines = '\n'.allMatches(text).length + 1;
      _typeController.text = text;
      _typeController.selection = TextSelection.collapsed(offset: text.length);
    });
    _typeFocus.requestFocus();
  }

  /// 입력 칸에서 줄이 늘거나 줄면 종이 길이를 맞추고, 쓰는 줄이 화면 밖이면 따라 내려간다.
  void _onTypeChanged() {
    if (!_typeOpen) return;
    final lines = '\n'.allMatches(_typeController.text).length + 1;
    if (lines == _typeLines) return;
    setState(() => _typeLines = lines);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || !_typeOpen) return;
      final bottom = (_typeY + (_typeLines + 1) * _note.rowHeight) * _viewScale;
      final visible = _scroll.offset + _scroll.position.viewportDimension;
      if (bottom > visible) _scrollBy(bottom - visible);
    });
  }

  /// 입력 칸의 글을 노트에 넣고 칸을 닫는다. 입력 칸의 한 줄이 노트의 한 줄이 된다.
  /// 엔터는 입력 칸 안에서 줄만 바꾼다(줄마다 칸을 새로 열지 않는다).
  void _commitTyping() {
    if (!_typeOpen) return;
    for (final e in _typeBase.entries) {
      SyncService.instance.rememberLineBase(_note.uid, e.key, e.value);
    }
    _typeBase = const <int, String>{};
    final rowH = _note.rowHeight;
    final placed = splitTypedLines(_typeController.text);
    final old = _typeRows;
    final changed = <(int, String)>[];
    setState(() {
      final before = <int, String>{
        for (final r in old)
          if (_note.lines[r] != null) r: _note.lines[r]!.text
      };
      for (final r in old) {
        _note.lines.remove(r);
      }
      final used = _usedRows();
      for (var k = 0; k < placed.length; k++) {
        final (index, text) = placed[k];
        final y = _typeY + index * rowH;
        // 고치던 줄은 원래 번호를 차례로 다시 쓰고(등록한 일정과의 연결이 유지된다), 늘어난 줄은 새 번호를 받는다
        final row = k < old.length ? old[k] : freeRowFor(y, rowH, used);
        used.add(row);
        _note.lines[row] = NoteLine(text, manual: true, x: _typeX, y: y);
        _dirtyRows.remove(row);
        if (before[row] != text) changed.add((row, text));
      }
      for (var k = placed.length; k < old.length; k++) {
        _rowResult.remove(old[k]); // 지워진 줄
        _dropRowEvent(old[k]);
      }
      _typeOpen = false;
      _typeRows = const <int>[];
      _typeLines = 1;
    });
    _typeController.clear();
    _scheduleAutosave();
    for (final (row, text) in changed) {
      _scheduleTyped(row, text);
    }
  }

  /// 고치고 있던 글 덩어리를 통째로 지운다(한 글자씩 지우지 않아도 되게).
  void _deleteTypedBlock() {
    if (!_typeOpen) return;
    _typeController.clear();
    _commitTyping();
  }

  /// 키보드로 쓴 줄에서도 손글씨와 같은 방식으로 일정을 찾는다.
  Future<void> _scheduleTyped(int row, String text) async {
    try {
      final rule = await _service.interpret(<String>[text]);
      if (!mounted || _note.lines[row]?.text != text) return;
      await _handleSchedule(row, rule, true);
    } catch (e) {
      debugPrint('일정 처리 실패: $e');
    }
  }

  void _onErase(Offset p) {
    if (_readOnly) return;
    final hit = <InkStroke>[];
    for (final s in _note.strokes) {
      if (s.points.isEmpty) continue;
      // 지우개에서 먼 획은 점을 하나하나 볼 필요 없다
      if (p.dy < s.minY - _eraserRadius || p.dy > s.maxY + _eraserRadius) continue;
      if (p.dx < s.minX - _eraserRadius || p.dx > s.maxX + _eraserRadius) continue;
      for (final q in s.points) {
        final dx = q.x - p.dx;
        final dy = q.y - p.dy;
        if (dx * dx + dy * dy <= _eraserRadius * _eraserRadius) {
          hit.add(s);
          break;
        }
      }
    }
    if (hit.isEmpty) return;
    setState(() {
      for (final s in hit) {
        _note.strokes.remove(s);
        _touchRow(_rowOf(s));
      }
      _undoStack.add(_Edit(removed: hit));
      _redoStack.clear();
      _revision++;
    });
    _scheduleAutosave();
    _restartIdle();
  }

  /// 편집 한 번을 되돌리거나(reverse=true) 다시 적용한다.
  void _applyEdit(_Edit edit, {required bool reverse}) {
    final toRemove = reverse ? edit.added : edit.removed;
    final toAdd = reverse ? edit.removed : edit.added;
    setState(() {
      for (final s in toRemove) {
        _note.strokes.remove(s);
        _touchRow(_rowOf(s));
      }
      for (final s in toAdd) {
        _note.strokes.add(s);
        _seenStrokes.add(s.id);
        _touchRow(_rowOf(s));
      }
      _revision++;
    });
    _scheduleAutosave();
    _restartIdle();
  }

  void _undo() {
    if (_undoStack.isEmpty) return;
    final edit = _undoStack.removeLast();
    _redoStack.add(edit);
    _applyEdit(edit, reverse: true);
  }

  void _redo() {
    if (_redoStack.isEmpty) return;
    final edit = _redoStack.removeLast();
    _undoStack.add(edit);
    _applyEdit(edit, reverse: false);
  }

  void _onStylusSeen() {
    if (_stylusNotified || _settings.penOnly) return;
    _stylusNotified = true;
    setState(() => _settings.penOnly = true);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('펜을 감지했습니다. 이제 손가락은 스크롤만 합니다.'), duration: Duration(seconds: 2)),
    );
  }

  void _scrollBy(double dy) {
    if (!_scroll.hasClients) return;
    final max = _scroll.position.maxScrollExtent;
    var next = _scroll.offset + dy;
    if (next < 0) next = 0;
    if (next > max) {
      // 아래 끝이다. 종이를 더 펼치고, 다시 그린 다음에 마저 내려간다
      if (dy > 0 && _growFor(next, null)) {
        final want = next;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _scroll.hasClients) _scroll.jumpTo(want.clamp(0.0, _scroll.position.maxScrollExtent));
        });
      }
      next = max;
    }
    _scroll.jumpTo(next);
  }

  /// 스크롤하려는 자리([v] 세로, [h] 가로)가 종이 끝을 넘으면 종이를 그만큼(그리고 조금 더) 펼친다. 펼쳤으면 true.
  /// 종이에는 끝이 없다. 다만 한 번에 한 화면쯤씩만 늘린다.
  bool _growFor(double? v, double? h) {
    var grown = false;
    final scale = _viewScale <= 0 ? 1.0 : _viewScale;
    if (v != null && _scroll.hasClients && v > _scroll.position.maxScrollExtent + 0.5) {
      final over = v - _scroll.position.maxScrollExtent;
      _extraRows += (over / (_note.rowHeight * scale)).ceil() + 10;
      grown = true;
    }
    if (h != null && _hScroll.hasClients && h > _hScroll.position.maxScrollExtent + 0.5) {
      final over = h - _hScroll.position.maxScrollExtent;
      _extraWidth += over / scale + 240;
      grown = true;
    }
    if (grown) setState(() {});
    return grown;
  }

  /// 형광펜 굵기: 글씨 한 줄을 덮을 만큼(줄 간격에 맞춘다)
  double get _highlighterWidth => (_note.rowHeight * 0.36).clamp(12.0, 26.0);

  void _usePen(int color) {
    if (_typing) _toggleTyping(); // 펜을 고르면 키보드 입력을 끝낸다
    setState(() {
      _penColor = color;
      _highlighter = false;
      _eraser = false;
    });
  }

  void _useHighlighter([int? color]) {
    if (_typing) _toggleTyping();
    setState(() {
      if (color != null) _highlighterColor = color;
      _highlighter = true;
      _eraser = false;
    });
  }

  // 펜·형광펜 버튼의 자리. 색 목록을 그 버튼 바로 아래에 내려 붙이려고 쓴다
  final GlobalKey _penButtonKey = GlobalKey();
  final GlobalKey _highlighterButtonKey = GlobalKey();

  /// 색 고르기: 누른 버튼 바로 아래로 색 목록이 내려온다. [highlighter]가 true면 형광펜 색, 아니면 펜 색.
  /// 펜과 형광펜의 색을 한 목록에 같이 두지 않는다(펜을 고르려다 형광펜이 눌리지 않게).
  Future<void> _chooseColor({required bool highlighter}) async {
    final anchor = (highlighter ? _highlighterButtonKey : _penButtonKey).currentContext;
    if (anchor == null) return;
    final picked = await showColorDropdown(
      anchor: anchor,
      colors: highlighter ? kHighlighterColors : kPenColors,
      selected: highlighter ? _highlighterColor : _penColor,
      // 형광펜은 종이 위에서의 색을 보여 주려고 종이 색에 겹쳐 칠한다
      swatch: (int c) => highlighter ? Color.alphaBlend(Color(c), kNotePaper) : Color(displayInk(c)),
      square: highlighter,
      note: highlighter ? '형광펜으로 그은 선은 글씨로 인식하지 않습니다.' : null,
    );
    if (picked == null || !mounted) return;
    if (highlighter) {
      _useHighlighter(picked);
    } else {
      _usePen(picked);
    }
  }

  bool get _penActive => !_eraser && !_highlighter && !_typing;
  bool get _highlighterActive => _highlighter && !_eraser && !_typing;

  /// 펜 버튼: 다른 도구를 쓰던 중이면 한 번에 펜으로 돌아오고, 이미 펜이면 색을 고르는 창을 연다.
  void _onPenButton() {
    if (_penActive) {
      _chooseColor(highlighter: false);
    } else {
      _usePen(_penColor);
    }
  }

  /// 형광펜 버튼: 같은 방식. 다른 도구를 쓰던 중이면 형광펜으로, 이미 형광펜이면 색 고르기.
  void _onHighlighterButton() {
    if (_highlighterActive) {
      _chooseColor(highlighter: true);
    } else {
      _useHighlighter();
    }
  }

  void _setPenWidth(double w, {bool save = true}) {
    setState(() {
      _penWidth = w;
      _eraser = false;
    });
    _settings.penWidth = w;
    if (save) _db.setSetting('pen_width', '$w');
  }

  /// 펜 굵기를 고르는 창: 다섯 단계를 굵기 모양으로 보여 주고, 슬라이더로 그 사이 값도 고른다.
  Future<void> _choosePenWidth() async {
    const labels = <String>['매우 가늘게', '가늘게', '보통', '굵게', '매우 굵게'];
    var w = _penWidth;
    final color = Color(displayInk(_penColor));
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      backgroundColor: kCard,
      builder: (BuildContext ctx) => StatefulBuilder(
        builder: (BuildContext ctx, StateSetter setSheet) {
          void pick(double v, {bool save = true}) {
            setSheet(() => w = v);
            _setPenWidth(v, save: save);
          }

          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('펜 굵기', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
                  SizedBox(height: 8),
                  Row(
                    children: [
                      for (var k = 0; k < kPenWidths.length; k++)
                        Expanded(
                          child: Semantics(
                            button: true,
                            label: labels[k],
                            selected: (kPenWidths[k] - w).abs() < 0.05,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () => pick(kPenWidths[k]),
                              child: Container(
                                height: 64,
                                margin: EdgeInsets.symmetric(horizontal: 3),
                                decoration: BoxDecoration(
                                  color: kNotePaper,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: (kPenWidths[k] - w).abs() < 0.05 ? Color(0xFFFFB300) : kRule,
                                    width: (kPenWidths[k] - w).abs() < 0.05 ? 3 : 1,
                                  ),
                                ),
                                // 글자 대신 그 굵기의 선을 그려 보여 준다
                                child: Center(
                                  child: Container(
                                    width: 34,
                                    height: kPenWidths[k],
                                    decoration: BoxDecoration(
                                      color: color,
                                      borderRadius: BorderRadius.circular(kPenWidths[k]),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: Slider(
                          min: kPenWidthMin,
                          max: kPenWidthMax,
                          value: w.clamp(kPenWidthMin, kPenWidthMax),
                          label: w.toStringAsFixed(1),
                          onChanged: (double v) => pick((v * 10).round() / 10, save: false),
                          onChangeEnd: (double v) => pick((v * 10).round() / 10),
                        ),
                      ),
                      // 지금 고른 굵기를 그대로 보여 준다
                      SizedBox(
                        width: 70,
                        height: 44,
                        child: Center(
                          child: Container(
                            width: 60,
                            height: w,
                            decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(w)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  // 숫자로 조금씩 올리고 내리기
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton.outlined(
                        tooltip: '가늘게',
                        icon: Icon(Icons.remove),
                        onPressed: w <= kPenWidthMin ? null : () => pick(((w - 0.5) * 10).round() / 10 < kPenWidthMin ? kPenWidthMin : ((w - 0.5) * 10).round() / 10),
                      ),
                      SizedBox(
                        width: 84,
                        child: Text(
                          w.toStringAsFixed(1),
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
                        ),
                      ),
                      IconButton.outlined(
                        tooltip: '굵게',
                        icon: Icon(Icons.add),
                        onPressed: w >= kPenWidthMax ? null : () => pick(((w + 0.5) * 10).round() / 10 > kPenWidthMax ? kPenWidthMax : ((w + 0.5) * 10).round() / 10),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // ------------------------------------------------------------ 확대·축소
  /// 두 손가락을 벌리거나 오므릴 때 캔버스가 부른다. [focal]과 [pan]은 화면 좌표다.
  /// 손가락 사이에 있던 자리가 확대한 뒤에도 손가락 사이에 있도록 스크롤 자리를 같이 옮긴다.
  void _onPinch(double factor, Offset focal, Offset pan) {
    final box = _viewportKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !_scroll.hasClients || !_hScroll.hasClients) return;
    final f = box.globalToLocal(focal);
    final old = _zoom;
    var z = (old * factor).clamp(0.25, 4.0);
    if ((z - 1.0).abs() < 0.03) z = 1.0; // 거의 원래 크기면 딱 맞춘다
    final ratio = z / old;
    final v = ((_pendingV ?? _scroll.offset) + f.dy) * ratio - f.dy - pan.dy;
    final h = ((_pendingH ?? _hScroll.offset) + f.dx) * ratio - f.dx - pan.dx;
    // 끝 쪽으로 밀고 있으면 종이를 더 펼친다(펼친 뒤에는 다시 그린 다음에 옮긴다)
    final grown = _growFor(pan.dy < 0 ? v : null, pan.dx < 0 ? h : null);
    if (z == old && _pendingV == null && !grown) {
      _jumpTo(v, h); // 밀기만 했으면 바로 옮긴다
      return;
    }
    // 배율이 바뀌면 종이 크기가 달라지므로, 다시 그린 다음에 스크롤 자리를 옮긴다
    final first = _pendingV == null;
    _pendingV = v;
    _pendingH = h;
    if (z != old) setState(() => _zoom = z);
    if (first) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final pv = _pendingV, ph = _pendingH;
        _pendingV = null;
        _pendingH = null;
        if (mounted && pv != null && ph != null) _jumpTo(pv, ph);
      });
    }
  }

  void _jumpTo(double v, double h) {
    if (_scroll.hasClients) _scroll.jumpTo(v.clamp(0.0, _scroll.position.maxScrollExtent));
    if (_hScroll.hasClients) _hScroll.jumpTo(h.clamp(0.0, _hScroll.position.maxScrollExtent));
  }

  void _scrollXBy(double dx) {
    if (!_hScroll.hasClients) return;
    final want = _hScroll.offset + dx;
    if (dx > 0 && _growFor(null, want)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _hScroll.hasClients) _hScroll.jumpTo(want.clamp(0.0, _hScroll.position.maxScrollExtent));
      });
    }
    _hScroll.jumpTo(want.clamp(0.0, _hScroll.position.maxScrollExtent));
  }

  void _resetZoom() {
    setState(() {
      _zoom = 1;
      _baseWidth = null; // 지금 쓴 것이 다 들어가는 너비로 다시 맞춘다
    });
    if (_hScroll.hasClients) _hScroll.jumpTo(0);
  }

  // ------------------------------------------------------------ 종이 모양·전체 지우기
  Future<void> _choosePaper() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: kCard,
      builder: (BuildContext ctx) => SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('종이 모양', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
              SizedBox(height: 10),
              // 모양을 그림으로 보여 주고 고르게 한다
              Wrap(
                spacing: 10,
                runSpacing: 12,
                children: [
                  for (final k in kPaperKinds)
                    Semantics(
                      button: true,
                      selected: _note.paper == k.$1,
                      label: k.$2,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => Navigator.of(ctx).pop(k.$1),
                        child: SizedBox(
                          width: 74,
                          child: Column(
                            children: [
                              Container(
                                width: 74,
                                height: 96,
                                clipBehavior: Clip.antiAlias,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: _note.paper == k.$1 ? Color(0xFFFFB300) : kRule,
                                    width: _note.paper == k.$1 ? 3 : 1,
                                  ),
                                ),
                                child: PaperPreview(paper: k.$1),
                              ),
                              SizedBox(height: 4),
                              Text(k.$2, style: TextStyle(fontSize: 12)),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              SizedBox(height: 10),
              Text(
                '모양만 바뀝니다. 글씨가 줄로 묶이는 방식과 텍스트 변환은 그대로입니다.',
                style: TextStyle(fontSize: 12, color: kMuted),
              ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted || picked == _note.paper) return;
    setState(() => _note.paper = picked);
    _scheduleAutosave();
  }

  /// 손글씨를 한 번에 모두 지운다. 실행 취소로 되돌릴 수 있다. 원하면 키보드로 쓴 글도 같이 지운다.
  Future<void> _clearAll() async {
    _commitTyping();
    final typedRows = <int>[
      for (final e in _note.lines.entries)
        if (e.value.typed) e.key
    ];
    if (_note.strokes.isEmpty && typedRows.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('지울 내용이 없습니다.'), duration: Duration(seconds: 2)),
      );
      return;
    }
    var alsoTyped = _note.strokes.isEmpty;
    final ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => StatefulBuilder(
        builder: (BuildContext ctx, StateSetter setDialog) => AlertDialog(
          title: Text('전체 지우기'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _note.strokes.isEmpty
                    ? '키보드로 쓴 글을 모두 지웁니다. 되돌릴 수 없습니다.'
                    : '이 노트의 손글씨를 모두 지웁니다. 실행 취소(↶)로 되돌릴 수 있습니다.',
              ),
              if (typedRows.isNotEmpty && _note.strokes.isNotEmpty)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: alsoTyped,
                  title: Text('키보드로 쓴 글도 지우기'),
                  subtitle: Text('키보드 글은 되돌릴 수 없습니다'),
                  onChanged: (bool? v) => setDialog(() => alsoTyped = v ?? false),
                ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text('취소')),
            FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text('지우기')),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final removed = List<InkStroke>.of(_note.strokes);
    setState(() {
      _note.strokes.clear();
      for (final s in removed) {
        _touchRow(_rowOf(s));
      }
      if (removed.isNotEmpty) {
        _undoStack.add(_Edit(removed: removed));
        _redoStack.clear();
      }
      if (alsoTyped) {
        for (final r in typedRows) {
          _note.lines.remove(r);
          _rowResult.remove(r);
          _dropRowEvent(r);
        }
      }
      _activeRow = null;
      _chip = null;
      _chipQueue.clear();
      _revision++;
    });
    // 획이 없어진 줄의 텍스트(와 그 줄에서 등록한 일정)를 정리한다
    for (final r in _dirtyRows.toList()) {
      _recognizeRow(r, realtime: true);
    }
    _scheduleAutosave();
  }

  /// 줄이 없어졌을 때 그 줄에서 등록했던 일정도 지운다(캘린더에서도 지워진다).
  /// 날짜를 잘못 써서 줄을 지우고 다시 쓰는 경우, 예전 날짜의 일정이 남지 않게 한다.
  void _dropRowEvent(int row) {
    final event = _rowEvent.remove(row);
    final id = _note.id;
    if (event == null || id == null) return;
    _service.removeForDeletedLine(event, noteId: id, row: row).then((_) {
      if (!mounted || _closing) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('지운 줄의 일정 "${event.title}"도 삭제했습니다.'), duration: Duration(seconds: 3)),
      );
    }).catchError((Object e) {
      debugPrint('일정 삭제 실패: $e');
    });
  }

  // ------------------------------------------------------------ 자동 저장·펜 멈춤 감지
  void _scheduleAutosave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(Duration(seconds: 1), () {
      _note.updatedAt = DateTime.now();
      _db.upsertNote(_note);
    });
  }

  /// 디바운스: 획이 끝날 때마다 타이머를 다시 건다. 펜이 idleMs 동안 멈춰야 한 번 실행된다.
  void _restartIdle() {
    _idleTimer?.cancel();
    _idleTimer = Timer(Duration(milliseconds: _settings.idleMs), () {
      if (!mounted || _closing) return;
      _recognizeDirty();
    });
  }

  /// 아직 변환하지 않은 줄을 위에서부터 모두 인식한다(인식기는 요청을 차례로 처리한다).
  void _recognizeDirty() {
    if (!_modelReady) {
      final row = _activeRow;
      if (row != null) _recognizeRow(row, realtime: true); // 모델이 그 사이 준비됐는지 확인
      return;
    }
    final rows = _dirtyRows.toList()..sort();
    for (final r in rows) {
      _recognizeRow(r, realtime: true);
    }
  }

  // ------------------------------------------------------------ ① 인식
  /// 바로 윗줄의 글(없으면 빈 문자열). 인식기와 LLM에 문맥으로 준다.
  String _previousLine(int row) {
    var best = -1;
    for (final r in _note.lines.keys) {
      if (r < row && r > best && _note.lines[r]!.text.trim().isNotEmpty) best = r;
    }
    return best < 0 ? '' : _note.lines[best]!.text.trim();
  }

  Future<void> _recognizeRow(int row, {required bool realtime}) async {
    // 읽는 순서로 넘긴다: 줄 가운데를 지우고 다시 쓴 글자가 문장 맨 뒤로 가지 않게
    final strokes = orderForReading(_strokesOfRow(row), _note.rowHeight);
    if (strokes.isEmpty) {
      // 획을 모두 지운 줄: 직접 입력한 글이 아니면 텍스트도 지운다
      final line = _note.lines[row];
      if (line != null && !line.manual) {
        _note.lines.remove(row);
        _dropRowEvent(row); // 이 줄에서 등록한 일정도 같이 지운다
      }
      _dirtyRows.remove(row);
      _rowResult.remove(row);
      if (mounted) setState(() {});
      return;
    }
    final version = _rowVersion[row] ?? 0;
    if (mounted) setState(() => _recognizing++);
    // 인식기에 "글씨가 놓인 칸"을 알려 준다: 이 줄의 글씨가 실제로 차지한 범위
    final band = _bandOf(row);
    final top = band == null ? row * _note.rowHeight : band.$1 - 8;
    final height = band == null ? _note.rowHeight : (band.$2 - band.$1) + 16;
    // 모양이 비슷해 자주 틀리는 글자(빗금·괄호·초성)는 문맥에 맞는 후보를 앞으로 올린다
    final candidates = refineCandidates(await _recognizer.recognize(
      strokes,
      areaWidth: _canvasWidth,
      areaHeight: height,
      offsetY: top,
      preContext: _previousLine(row),
    ));
    if (!mounted) return;
    setState(() => _recognizing--);
    if ((_rowVersion[row] ?? 0) != version) return; // 그 사이 획이 바뀌었으면 이 결과는 버린다

    if (candidates.isEmpty) {
      if (_recognizer.lastError != null) {
        final ready = await _recognizer.isModelReady();
        if (!mounted) return;
        setState(() => _modelReady = ready);
      }
      // 이 줄은 읽지 못했지만, 먼저 읽힌 다른 줄이 분석을 기다리고 있으면 보낸다
      if (!_closing && _recognizing == 0 && _pendingLlm.isNotEmpty) _flushLlm();
      return;
    }

    final rule = await _service.interpret(candidates);
    if (!mounted) return;
    if ((_rowVersion[row] ?? 0) != version) return;

    // 규칙 파서가 일정으로 읽은 후보가 있으면 그 후보를 줄의 텍스트로 삼는다
    final text = rule.isSuggestible ? rule.raw.trim() : candidates.first;
    setState(() {
      _note.lines[row] = NoteLine(text);
      _dirtyRows.remove(row);
    });
    _scheduleAutosave();

    if (_settings.llmReady) {
      // LLM 대기열에 올린다. 일정은 분석이 끝난 뒤에 판단한다.
      final ordered = <String>[text];
      for (final c in candidates) {
        if (!ordered.contains(c)) ordered.add(c);
      }
      _pendingLlm[row] = _LlmJob(ordered, version, realtime, text, rule);
      // 인식 중인 줄이 더 있으면 기다렸다가 한 번에 묶어 보낸다. 저장 중에는 저장 쪽에서 한 번에 보낸다.
      if (!_closing && !_batching && _recognizing == 0) _flushLlm();
      return;
    }
    await _handleSchedule(row, rule, realtime);
  }

  // ------------------------------------------------------------ ② LLM 교정 + 일정 찾기
  /// 대기열에 쌓인 줄을 한 번의 요청으로 분석한다. 요청이 겹치지 않게 앞 요청 뒤에 이어 붙인다.
  Future<void> _flushLlm() {
    // 한 번의 분석이 실패해도 줄이 끊기지 않게 오류는 여기서 삼킨다(그 줄은 인식 결과 그대로 남는다)
    _llmTail = _llmTail.then((_) => _runLlmBatch()).catchError((Object e) {
      debugPrint('LLM 분석 실패: $e');
    });
    return _llmTail;
  }

  Future<void> _runLlmBatch() async {
    if (_pendingLlm.isEmpty || !mounted) return;
    final jobs = Map<int, _LlmJob>.of(_pendingLlm);
    _pendingLlm.clear();
    final rows = jobs.keys.toList()..sort();

    // 문맥: 분석할 첫 줄보다 위에 있는 줄 가운데 마지막 5줄
    var contextLines = <String>[];
    for (final r in _note.sortedRows) {
      if (r >= rows.first) break;
      final t = _note.lines[r]!.text.trim();
      if (t.isNotEmpty) contextLines.add(t);
    }
    if (contextLines.length > 5) contextLines = contextLines.sublist(contextLines.length - 5);

    setState(() => _llmActive++);
    var results = <int, LlmLineResult>{};
    try {
      results = await _llm.analyzeLines(
        apiKey: _settings.effectiveLlmKey,
        model: _settings.llmModel,
        lines: [for (final r in rows) LlmLine(r, jobs[r]!.candidates)],
        contextLines: contextLines,
        subjects: _subjects,
        semesterStart: _semesterStart,
      );
    } catch (_) {
      // 분석은 실패해도 필기와 인식에 영향을 주지 않는다
    }
    if (!mounted) return;
    final error = results.isEmpty ? _llm.lastError : null;
    setState(() {
      _llmActive--;
      _llmError = error;
    });
    if (error == null) {
      _llmErrorShown = false;
    } else if (!_llmErrorShown && !_closing) {
      _llmErrorShown = true;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('AI 교정을 하지 못해 인식 결과만 표시합니다: $error')),
      );
    }

    for (final row in rows) {
      final job = jobs[row]!;
      if ((_rowVersion[row] ?? 0) != job.version) continue; // 그 사이 획이 바뀐 줄
      final line = _note.lines[row];
      if (line == null || line.manual) continue; // 지워졌거나 사용자가 직접 고친 줄
      final result = results[row];
      if (result == null) {
        // LLM 결과가 없는 줄은 ML Kit 결과만으로 판단한다
        await _handleSchedule(row, job.rule, job.realtime);
        if (!mounted) return;
        continue;
      }
      final corrected = result.text;
      if (corrected != null) {
        setState(() => _note.lines[row] = NoteLine(corrected, raw: job.mlText));
      }
      final finalText = corrected ?? job.mlText;
      // ③ 교정된 문장을 먼저, 그다음 원래 후보들을 규칙 파서에 준다
      var rule = await _service.interpret(<String>[finalText, ...job.candidates]);
      if (!mounted) return;
      // 시각만 적힌 줄은 AI 결과와 견주기 전에 앞줄의 날짜를 이어받는다.
      // 이 순서가 아니면 "10시 데구 기말 시험" 같은 줄이 "AI만 찾은 일정"이 되어 자동 등록되지 않고 묻기만 한다
      try {
        rule = await _service.withContext(_note, row, rule);
      } catch (e) {
        debugPrint('앞줄 날짜 이어받기 실패: $e');
      }
      if (!mounted) return;
      final decided = decideSchedule(
        rule: rule,
        llm: result.schedule,
        text: finalText,
        subjects: _subjects,
      );
      await _handleSchedule(row, decided, job.realtime);
      if (!mounted) return;
    }
    if (!_closing) _scheduleAutosave();
  }

  // ------------------------------------------------------------ ④ 일정 등록·제안
  bool _sameSchedule(ScheduleEvent e, ParseResult r) {
    final d = r.date;
    if (d == null) return true;
    if (e.type != (r.type ?? e.type) || e.hasTime != r.hasTime) return false;
    // 날짜가 같아도 제목이 달라졌으면 고친다(줄에 과목을 덧붙였거나 고쳐 쓴 경우).
    // 사용자가 과목을 직접 골라 둔 일정은 건드리지 않는다
    if (r.type != null && (r.subject != null || e.subjectId == null) && e.title != r.title) return false;
    if (r.hasTime) return e.date == d;
    return sameDay(e.date, d);
  }

  Future<void> _handleSchedule(int row, ParseResult parsed, bool realtime) async {
    // 시각만 적힌 줄은 앞줄의 날짜를 이어받는다("다음주 목요일 일정" 아래의 "09시~12시 …")
    var result = parsed;
    try {
      result = await _service.withContext(_note, row, parsed);
    } catch (e) {
      debugPrint('앞줄 날짜 이어받기 실패: $e');
    }
    // 그래도 날짜가 없으면 노트 제목의 날짜를 쓴다(제목이 "12월 10일"이고 줄이 "자바 시험"인 경우)
    try {
      result = await _service.withTitleDate(_note, result);
    } catch (e) {
      debugPrint('제목 날짜 쓰기 실패: $e');
    }
    _rowResult[row] = result; // 저장할 때 확인 카드에서 다시 쓴다
    if (!result.isSuggestible || !realtime || _closing || !_settings.suggestEnabled) return;
    final id = _note.id;
    if (id == null) return;
    try {
      await _registerOrAsk(id, row, result);
    } catch (e) {
      // 등록에 실패해도 필기는 계속된다. 저장할 때 확인 카드에서 다시 등록할 수 있다.
      debugPrint('일정 처리 실패: $e');
    }
  }

  Future<void> _registerOrAsk(int id, int row, ParseResult result) async {
    // 이 줄에서 이미 등록한 일정이 있으면: 내용이 달라졌을 때만 그 일정을 고친다
    final existing = _rowEvent[row];
    if (existing != null) {
      if (!_settings.autoRegister || _sameSchedule(existing, result)) return;
      await _service.reviseEvent(existing, result, settings: _settings);
      if (!mounted) return;
      _showChip(_ChipInfo(ScheduleChipKind.updated, result, row, existing));
      return;
    }

    // 같은 줄에서 같은 해석을 이미 보여 줬으면(닫았거나 취소했으면) 다시 묻지 않는다
    final ok = await _service.shouldSuggest(noteId: id, row: row, result: result);
    if (!mounted || !ok) return;

    // 남의 노트(공유받은 노트)에 적힌 일정은 내 캘린더에 자동으로 넣지 않고 물어본다
    if (_settings.autoRegister && !result.fromLlm && !result.fromTitle && _guest == null) {
      // 규칙 파서가 읽은 일정은 바로 등록하고, 칩에서 취소할 수 있게 한다
      final event = await _service.accept(result, noteId: id, row: row, settings: _settings);
      if (!mounted) return;
      _rowEvent[row] = event;
      if (_note.subjectId == null && event.subjectId != null) _note.subjectId = event.subjectId;
      _showChip(_ChipInfo(ScheduleChipKind.registered, result, row, event));
      _scheduleAutosave();
    } else {
      // LLM만 찾은 일정, 제목에서 날짜를 가져온 일정, 자동 등록을 끈 경우에는 물어본다
      _showChip(_ChipInfo(ScheduleChipKind.ask, result, row));
    }
  }

  void _showChip(_ChipInfo info) {
    final showing = _chip;
    if (showing != null && showing.row != info.row) {
      // 다른 줄의 칩이 떠 있다: 덮어쓰면 그 일정을 놓치므로 뒤에 세운다
      _chipQueue.removeWhere((c) => c.row == info.row);
      _chipQueue.add(info);
      if (showing.kind != ScheduleChipKind.ask) {
        // 떠 있는 것이 알림(등록·수정)이면 곧 다음 칩으로 넘긴다. 묻는 칩은 답할 시간을 그대로 준다
        _chipTimer?.cancel();
        _chipTimer = Timer(_chipQuick, _dismissChip);
      }
      return;
    }
    _chipTimer?.cancel();
    setState(() => _chip = info);
    final quick = _chipQueue.isNotEmpty && info.kind != ScheduleChipKind.ask;
    _chipTimer = Timer(quick ? _chipQuick : _chipLifetime, _dismissChip);
  }

  void _dismissChip() {
    _chipTimer?.cancel();
    if (!mounted) return;
    setState(() => _chip = null);
    // 기다리던 칩이 있으면 이어서 보여 준다
    if (_chipQueue.isNotEmpty && !_closing) _showChip(_chipQueue.removeAt(0));
  }

  /// 칩의 버튼: ask면 등록, registered·updated면 그 일정을 지운다.
  Future<void> _onChipAction() async {
    final info = _chip;
    if (info == null) return;
    _dismissChip();
    if (info.kind == ScheduleChipKind.ask) {
      await _acceptSuggestion(info);
      return;
    }
    final event = info.event;
    if (event == null) return;
    await _service.remove(event);
    if (!mounted) return;
    setState(() => _rowEvent.remove(info.row));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('일정 등록을 취소했습니다.'), duration: Duration(seconds: 2)),
    );
  }

  Future<void> _acceptSuggestion(_ChipInfo info) async {
    final r = info.result;
    Subject? chosen;
    var learn = false;
    if (r.subject == null && _subjects.isNotEmpty) {
      final choice = await pickSubject(context, subjects: _subjects, hint: r.subjectHint);
      if (!mounted) return;
      if (choice == null) {
        _showChip(info); // 고르지 않고 닫으면 칩을 다시 보여 준다
        return;
      }
      chosen = choice.subject;
      learn = choice.learnAlias && chosen != null;
    }
    final event = await _service.accept(
      r,
      noteId: _note.id,
      row: info.row,
      chosenSubject: chosen,
      subjectChosen: chosen != null,
      learnAlias: learn,
      promptCalendar: true, // 사용자가 직접 눌렀으므로 권한이 없으면 물어본다
      settings: _settings,
    );
    final subjects = learn ? await _db.subjects() : _subjects;
    if (!mounted) return;
    setState(() {
      _subjects = subjects;
      _rowEvent[info.row] = event;
      if (_note.subjectId == null && event.subjectId != null) _note.subjectId = event.subjectId;
    });
    _scheduleAutosave();
    final synced = event.calendarEventId != null ? ' · 캘린더에도 추가' : '';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('${fmtMd(event.date)} ${event.title} 등록$synced'), duration: Duration(seconds: 2)),
    );
  }

  /// 줄에 연결된 일정을 고치거나 지운다(문서 보기에서 일정 아이콘을 눌렀을 때).
  Future<void> _editRowEvent(int row) async {
    final event = _rowEvent[row];
    if (event == null) return;
    final result = await showEventEditor(context, event: event, subjects: _subjects);
    if (result == null || !mounted) return;
    if (result.deleted) {
      await _service.remove(event);
      if (!mounted) return;
      setState(() => _rowEvent.remove(row));
      return;
    }
    await _service.saveEvent(event, settings: _settings, promptCalendar: true);
    if (mounted) setState(() {});
  }

  // ------------------------------------------------------------ 모델 다운로드
  Future<void> _downloadModel() async {
    setState(() => _downloading = true);
    final ok = await _recognizer.downloadModel();
    if (!mounted) return;
    setState(() {
      _downloading = false;
      _modelReady = ok;
    });
    if (ok) {
      for (final s in _note.strokes) {
        final r = _rowOf(s);
        if (r >= 0) _dirtyRows.add(r);
      }
      _recognizeDirty();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('모델을 받지 못했습니다: ${_recognizer.lastError ?? '네트워크를 확인해 주세요'}')),
      );
    }
  }

  // ------------------------------------------------------------ 저장하고 닫기
  Future<void> _saveAndClose() async {
    if (_closing) return;
    _commitTyping(); // 입력 칸에 쓰던 글이 있으면 먼저 노트에 넣는다
    setState(() {
      _closing = true;
      _chip = null;
      _chipQueue.clear();
    });
    _idleTimer?.cancel();
    _chipTimer?.cancel();
    _saveTimer?.cancel();
    try {
      await _saveAndCloseBody();
    } catch (e) {
      // 저장 중 오류가 나도 화면이 멈추지 않게 한다
      if (!mounted) return;
      setState(() => _closing = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('저장하지 못했습니다: $e')));
    }
  }

  /// 아직 변환하지 않은 줄을 모두 변환하고, LLM 분석까지 끝날 때까지 기다린다.
  Future<void> _convertAll() async {
    final rows = _dirtyRows.toList()..sort();
    _batching = true;
    try {
      for (final row in rows) {
        await _recognizeRow(row, realtime: false);
        if (!mounted) return;
      }
    } finally {
      _batching = false;
    }
    if (_settings.llmReady || _pendingLlm.isNotEmpty) {
      await _flushLlm(); // 진행 중인 분석을 기다리고, 남은 줄을 한 번에 보낸다
    }
  }

  Future<void> _saveAndCloseBody() async {
    await _convertAll();
    if (!mounted) return;
    _saveTimer?.cancel();

    if (_note.isBlank) {
      final id = _note.id;
      if (id != null) await _db.deleteNote(id); // 빈 노트는 남기지 않는다
      if (!mounted) return;
      Navigator.of(context).pop(true);
      return;
    }

    if (_note.title.trim().isEmpty) {
      final first = _note.text.split('\n').first.trim();
      if (first.isEmpty) {
        _note.title = '필기 노트 ${fmtStamp(DateTime.now())}';
      } else {
        _note.title = first.length > 30 ? first.substring(0, 30) : first;
      }
    }
    // 자동 분류: 폴더를 정하지 않은 노트는 글에 가장 많이 나온 과목의 폴더에 넣는다
    if (_note.subjectId == null && !_subjectTouched) {
      final guess = suggestSubject(title: _note.title, text: _note.text, subjects: _subjects);
      if (guess != null) _note.subjectId = guess.id;
    }
    _note.updatedAt = DateTime.now();
    await _db.upsertNote(_note);

    // 필기 중에 등록되지 않은 일정이 남아 있으면 확인 카드로 보여 준다
    final found = await _service.analyzeNote(_note, decided: _rowResult);
    if (!mounted) return;
    // 날짜나 종류가 빠진 줄은 처음 한 번만 물어본다(그 뒤로는 플래너의 '확인이 필요한 일정'에 남는다)
    final pending = await _service.pendingForNote(_note, onlyNew: true);
    if (!mounted) return;
    if (found.isNotEmpty || pending.isNotEmpty) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ConfirmCardsPage(
            note: _note,
            results: found,
            pending: [for (final p in pending) (p.row, p.result)],
          ),
        ),
      );
      if (!mounted) return;
    }
    Navigator.of(context).pop(true);
  }

  // ------------------------------------------------------------ 문서 보기 동작
  void _toggleView() {
    _commitTyping();
    setState(() {
      _docView = !_docView;
      _chip = null;
      _chipQueue.clear();
    });
    if (_docView && _dirtyRows.isNotEmpty) _recognizeDirty();
  }

  Future<String?> _askText({required String title, required String initial, String? hintText}) async {
    final controller = TextEditingController(text: initial);
    final result = await showDialog<String>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: null,
          decoration: InputDecoration(hintText: hintText),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text('취소')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(controller.text), child: Text('확인')),
        ],
      ),
    );
    return result;
  }

  Future<void> _renameNote() async {
    final t = await _askText(title: '노트 제목', initial: _note.title, hintText: '비워 두면 첫 줄이 제목이 됩니다');
    if (t == null || !mounted) return;
    setState(() => _note.title = t.trim());
    _scheduleAutosave();
  }

  Future<void> _editLine(int row) async {
    final current = _note.lines[row]?.text ?? '';
    final t = await _askText(title: '이 줄 고치기', initial: current);
    if (t == null || !mounted) return;
    setState(() {
      if (t.trim().isEmpty) {
        _note.lines.remove(row);
      } else {
        // 키보드로 쓴 줄이면 필기 화면에서의 자리를 그대로 둔다
        final old = _note.lines[row];
        _note.lines[row] = NoteLine(t.trim(), manual: true, x: old?.x, y: old?.y);
      }
      _dirtyRows.remove(row);
      _rowResult.remove(row);
    });
    _scheduleAutosave();
  }

  Future<void> _addLine() async {
    final t = await _askText(title: '줄 추가', initial: '', hintText: '예: 담주 수 데구 과제');
    if (t == null || t.trim().isEmpty || !mounted) return;
    var next = 0;
    for (final r in _note.lines.keys) {
      if (r >= next) next = r + 1;
    }
    for (final s in _note.strokes) {
      final r = _rowOf(s);
      if (r >= next) next = r + 1;
    }
    setState(() => _note.lines[next] = NoteLine(t.trim(), manual: true));
    _scheduleAutosave();
  }

  Future<void> _chooseSubject() async {
    final choice = await pickSubject(context, subjects: _subjects, selectedId: _note.subjectId);
    if (choice == null || !mounted) return;
    setState(() {
      _note.subjectId = choice.subject?.id;
      _subjectTouched = true;
    });
    _scheduleAutosave();
  }

  Subject? _subjectOf(int? id) {
    if (id == null) return null;
    for (final s in _subjects) {
      if (s.id == id) return s;
    }
    return null;
  }

  Future<void> _copyText() async {
    // 변환 텍스트는 필기의 형식(들여쓰기, 목록, 제목)을 살려서 복사한다
    final text = (_docTab == 1 && _note.doc.isNotEmpty) ? _note.doc : structuredTextOf(_note, markEmphasis: false);
    if (text.trim().isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('복사했습니다.'), duration: Duration(seconds: 2)),
    );
  }

  /// 줄별 인식 결과와 교정 결과를 표 형태(탭 구분)로 복사한다. 스프레드시트에 붙여 인식률을 비교할 때 쓴다.
  Future<void> _copyComparison() async {
    final b = StringBuffer('줄\t인식(ML Kit)\t교정 후\n');
    for (final r in _note.sortedRows) {
      final l = _note.lines[r]!;
      if (l.text.trim().isEmpty) continue;
      b.writeln('${r + 1}\t${l.raw ?? l.text}\t${l.text}');
    }
    await Clipboard.setData(ClipboardData(text: b.toString()));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('비교표를 복사했습니다. 스프레드시트에 붙여 넣으세요.'), duration: Duration(seconds: 2)),
    );
  }

  /// LLM으로 노트 전체를 제목·소제목·항목으로 정리한다.
  Future<void> _tidy() async {
    if (_tidying) return;
    if (!_settings.llmReady) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('설정에서 AI(LLM)를 켜면 문서 정리를 쓸 수 있습니다.')),
      );
      return;
    }
    setState(() => _tidying = true);
    LlmDoc? doc;
    try {
      await _convertAll(); // 아직 변환하지 않은 줄부터 변환한다
      if (!mounted) return;
      doc = await _llm.tidy(
        apiKey: _settings.effectiveLlmKey,
        model: _settings.llmModel,
        // 글만이 아니라 필기에서 읽은 형식(들여쓰기, 목록, 제목, 강조)을 같이 넘긴다
        text: structuredTextOf(_note),
        subjects: _subjects,
      );
    } catch (e) {
      debugPrint('문서 정리 실패: $e');
    }
    if (!mounted) return;
    setState(() => _tidying = false);
    final tidy = doc;
    if (tidy == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('정리하지 못했습니다: ${_llm.lastError ?? '알 수 없는 오류'}')),
      );
      return;
    }
    setState(() {
      _note.doc = tidy.body;
      _note.summary = tidy.summary;
      if (_note.title.trim().isEmpty && tidy.title.isNotEmpty) _note.title = tidy.title;
      _docTab = 1;
    });
    _scheduleAutosave();
  }

  // ------------------------------------------------------------ 화면
  @override
  Widget build(BuildContext context) {
    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        if (!_loaded) {
          Navigator.of(context).pop(); // 아직 열리는 중이면 그냥 닫는다
          return;
        }
        _saveAndClose(); // 뒤로 가기도 저장으로 처리한다
      },
      child: Scaffold(
        backgroundColor: kCard,
        appBar: AppBar(
          backgroundColor: kCard,
          titleSpacing: 0,
          title: InkWell(
            onTap: _loaded && !_closing ? _renameNote : null,
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                _note.title.isEmpty ? '새 노트' : _note.title,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: _note.title.isEmpty ? kMuted : kText,
                ),
              ),
            ),
          ),
          actions: [
            ..._buildPeerAvatars(),
            ValueListenableBuilder<RecLive?>(
              valueListenable: RecService.instance.live,
              builder: (BuildContext ctx, RecLive? live, Widget? _) => IconButton(
                tooltip: '녹음',
                icon: Badge(
                  isLabelVisible: live == null && _recs.isNotEmpty,
                  label: Text('${_recs.length}'),
                  backgroundColor: kPrimaryFg,
                  child: Icon(live != null ? Icons.mic : Icons.mic_none, color: live != null ? kRed : null),
                ),
                onPressed: _loaded && !_closing ? _openRecs : null,
              ),
            ),
            IconButton(
              tooltip: _docView ? '필기로 돌아가기' : '문서로 보기',
              icon: Icon(_docView ? Icons.draw_outlined : Icons.article_outlined),
              onPressed: _loaded && !_closing ? _toggleView : null,
            ),
            // 덜 자주 쓰는 것은 메뉴로 모아 좁은 화면에서도 제목이 보이게 한다
            PopupMenuButton<String>(
              tooltip: '더 보기',
              enabled: _loaded && !_closing,
              icon: Icon(
                SyncService.instance.isShared(_note.uid) ? Icons.group : Icons.more_vert,
                color: SyncService.instance.isShared(_note.uid) ? kPrimaryFg : null,
              ),
              onSelected: (String v) {
                if (v == 'share') _openShare();
                if (v == 'rename') _renameNote();
                if (v == 'fav') {
                  setState(() => _note.favorite = !_note.favorite);
                  _scheduleAutosave();
                }
              },
              itemBuilder: (BuildContext ctx) => <PopupMenuEntry<String>>[
                if (SyncService.instance.signedIn)
                  PopupMenuItem<String>(
                    value: 'share',
                    child: ListTile(
                      leading: Icon(SyncService.instance.isShared(_note.uid) ? Icons.group : Icons.person_add_alt_1_outlined),
                      title: Text(SyncService.instance.isShared(_note.uid) ? '공유 중 · 관리' : '공유'),
                      dense: true,
                    ),
                  ),
                PopupMenuItem<String>(
                  value: 'fav',
                  child: ListTile(
                    leading: Icon(_note.favorite ? Icons.star : Icons.star_border, color: _note.favorite ? kStar : null),
                    title: Text(_note.favorite ? '즐겨찾기 해제' : '즐겨찾기'),
                    dense: true,
                  ),
                ),
                PopupMenuItem<String>(
                  value: 'rename',
                  child: ListTile(leading: Icon(Icons.edit_outlined), title: Text('이름 바꾸기'), dense: true),
                ),
              ],
            ),
            Padding(
              padding: EdgeInsets.only(right: 8),
              child: FilledButton.tonal(
                onPressed: _loaded && !_closing ? _saveAndClose : null,
                child: Text('저장'),
              ),
            ),
          ],
        ),
        body: _buildBody(),
      ),
    );
  }

  /// 사람마다 다른 색(이메일로 정한다. 웹과 같은 색 목록)
  static const List<int> _peerColors = <int>[
    0xFFD6408A, 0xFF1F5FBF, 0xFF1E8A4C, 0xFFE07B28, 0xFF7A4FB5, 0xFFC0392B, 0xFF0F8B8D, 0xFF6B7280, //
  ];
  Color _peerColor(Peer p) {
    var h = 0;
    for (final c in (p.email.isNotEmpty ? p.email : p.name).codeUnits) {
      h = (h * 31 + c) & 0xFFFFFFFF;
    }
    return Color(_peerColors[h % _peerColors.length]);
  }

  /// 위쪽 줄: 지금 같이 보고 있는 사람들의 동그라미(한 사람이 기기 둘로 보면 하나만)
  List<Widget> _buildPeerAvatars() {
    final seen = <String, Peer>{};
    for (final p in SyncService.instance.peers.value) {
      seen[p.email.isNotEmpty ? p.email : p.name] = p;
    }
    return [
      for (final p in seen.values.take(4))
        Padding(
          padding: EdgeInsets.only(right: 2),
          child: Tooltip(
            message: '${p.label} — 지금 보고 있음',
            child: CircleAvatar(
              radius: 13,
              backgroundColor: _peerColor(p),
              child: Text(
                p.label.isEmpty ? '?' : p.label.substring(0, 1).toUpperCase(),
                style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ),
    ];
  }

  /// 종이 위: 같이 보는 사람들의 커서(종이 좌표 그대로)
  List<Widget> _buildPeerCursors() {
    return [
      for (final p in SyncService.instance.peers.value)
        if (p.x != null && p.y != null)
          Positioned(
            left: p.x!,
            top: p.y!,
            child: IgnorePointer(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.near_me, size: 16, color: _peerColor(p)),
                  Container(
                    margin: EdgeInsets.only(top: 12),
                    padding: EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(color: _peerColor(p), borderRadius: BorderRadius.circular(8)),
                    child: Text(
                      p.typing ? '${p.label} · 입력 중' : p.label,
                      style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          ),
    ];
  }

  Widget _buildBody() {
    if (!_loaded) return Center(child: CircularProgressIndicator());
    if (_closing) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 16),
            Text('필기를 텍스트로 바꾸고 일정을 찾는 중…'),
            if (_settings.llmReady) ...[
              SizedBox(height: 4),
              Text('AI 교정까지 몇 초 걸릴 수 있습니다', style: TextStyle(color: kMuted, fontSize: 12)),
            ],
          ],
        ),
      );
    }
    return Column(
      children: [
        if (!_modelReady) _buildModelBanner(),
        if (_guest != null)
          Container(
            width: double.infinity,
            color: kSelectedBg,
            padding: EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Text(
              '${_guest!.owner}님이 공유한 노트 · ${_readOnly ? '보기만 할 수 있습니다' : '같이 고칠 수 있습니다'}',
              style: TextStyle(fontSize: 12.5, color: kText),
            ),
          ),
        if (!_docView && !_readOnly) _buildToolbar(),
        _buildRecBar(),
        Expanded(child: _docView ? _buildDocView() : _buildCanvasArea()),
        if (!_docView) _buildLiveStrip(),
      ],
    );
  }

  Widget _buildModelBanner() {
    return Container(
      width: double.infinity,
      color: kOrangeSoft,
      padding: EdgeInsets.fromLTRB(16, 8, 8, 8),
      child: Row(
        children: [
          Icon(Icons.download_for_offline_outlined, color: kOrangeDark),
          SizedBox(width: 10),
          Expanded(child: Text('한국어 손글씨 모델이 아직 없습니다. 받기 전까지는 텍스트 변환이 되지 않습니다.')),
          if (_downloading)
            Padding(
              padding: EdgeInsets.all(12),
              child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else
            TextButton(onPressed: _downloadModel, child: Text('받기')),
        ],
      ),
    );
  }

  Widget _buildToolbar() {
    final subject = _subjectOf(_note.subjectId);
    // 폰처럼 좁은 화면에서는 과목 이름표를 색 동그라미로 줄여 도구가 들어갈 자리를 만든다
    final narrow = MediaQuery.sizeOf(context).width < 520;
    return Container(
      height: 52,
      padding: EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: kCard,
        border: Border(bottom: BorderSide(color: kRule)),
      ),
      child: Row(
        children: [
          if (narrow)
            IconButton(
              tooltip: subject == null ? '과목 고르기' : '과목: ${subject.name}',
              visualDensity: VisualDensity.compact,
              icon: CircleAvatar(backgroundColor: subject == null ? kNoSubject : Color(subject.color), radius: 9),
              onPressed: _chooseSubject,
            )
          else
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: 120),
              child: ActionChip(
                avatar: CircleAvatar(backgroundColor: subject == null ? kNoSubject : Color(subject.color), radius: 7),
                label: Text(subject?.name ?? '과목', overflow: TextOverflow.ellipsis),
                onPressed: _chooseSubject,
              ),
            ),
          // 좁은 화면에서도 넘치지 않도록 도구들은 가로로 밀 수 있게 한다
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              // 가장 많이 쓰는 펜이 항상 먼저 보이게 왼쪽부터 놓는다(넘치는 도구는 옆으로 밀어서 본다)
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 펜: 펜 모양 그림(몸통이 지금 펜 색). 누르면 바로 펜이 되고, 펜인 상태에서 한 번 더 누르면 색 목록이 내려온다
                  PenToolButton(
                    key: _penButtonKey,
                    marker: false,
                    color: Color(displayInk(_penColor)),
                    active: _penActive,
                    tooltip: _penActive ? '펜 색 고르기' : '펜',
                    onTap: _onPenButton,
                  ),
                  // 형광펜: 펜과 따로 있는, 끝이 납작한 색 펜 그림. 동작은 펜과 같다
                  PenToolButton(
                    key: _highlighterButtonKey,
                    marker: true,
                    color: Color(_highlighterColor | 0xFF000000),
                    active: _highlighterActive,
                    tooltip: _highlighterActive ? '형광펜 색 고르기' : '형광펜',
                    onTap: _onHighlighterButton,
                  ),
                  IconButton(
                    tooltip: '펜 굵기',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.line_weight),
                    onPressed: _choosePenWidth,
                  ),
                  IconButton(
                    tooltip: _typing ? '키보드 입력 끄기 (펜으로 돌아가기)' : '키보드로 쓰기',
                    visualDensity: VisualDensity.compact,
                    isSelected: _typing,
                    icon: Icon(Icons.keyboard_alt_outlined),
                    selectedIcon: Icon(Icons.keyboard_alt, color: kPrimaryFg),
                    onPressed: _toggleTyping,
                  ),
                  IconButton(
                    tooltip: '지우개',
                    visualDensity: VisualDensity.compact,
                    isSelected: _eraser,
                    icon: Icon(Icons.auto_fix_normal_outlined),
                    selectedIcon: Icon(Icons.auto_fix_high),
                    onPressed: () {
                      if (_typing) _toggleTyping();
                      setState(() => _eraser = !_eraser);
                    },
                  ),
                  IconButton(
                    tooltip: '실행 취소',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.undo),
                    onPressed: _undoStack.isEmpty ? null : _undo,
                  ),
                  IconButton(
                    tooltip: '다시 실행',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.redo),
                    onPressed: _redoStack.isEmpty ? null : _redo,
                  ),
                  IconButton(
                    tooltip: _settings.penOnly ? '펜 전용 (손가락은 스크롤)' : '손가락으로 쓰기 (두 손가락으로 스크롤)',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(_settings.penOnly ? Icons.edit : Icons.touch_app_outlined),
                    onPressed: () => setState(() => _settings.penOnly = !_settings.penOnly),
                  ),
                  PopupMenuButton<String>(
                    tooltip: '더 보기',
                    icon: Icon(Icons.more_vert),
                    onSelected: (String v) {
                      if (v == 'paper') _choosePaper();
                      if (v == 'clear') _clearAll();
                    },
                    itemBuilder: (BuildContext ctx) => <PopupMenuEntry<String>>[
                      PopupMenuItem<String>(
                        value: 'paper',
                        child: ListTile(leading: Icon(Icons.description_outlined), title: Text('종이 모양'), dense: true),
                      ),
                      PopupMenuItem<String>(
                        value: 'clear',
                        child: ListTile(leading: Icon(Icons.delete_sweep_outlined), title: Text('전체 지우기'), dense: true),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCanvasArea() {
    final chip = _chip;
    final contentRows = _rowCount;
    return Row(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (BuildContext ctx, BoxConstraints c) {
              // 종이가 화면보다 넓으면(넓은 화면에서 쓴 노트) 화면 너비에 맞게 줄여서 보여 준다.
              // 줄여도 펜의 좌표는 Flutter가 종이 기준으로 바꿔 주므로, 필기와 지우개는 그대로 동작한다.
              // 두 손가락으로 줄이면(배율 1 미만) 종이가 그만큼 넓고 길게 펼쳐져서, 보이는 곳은 늘 쓸 수 있는 종이다.
              final need = _pageWidthFor(c.maxWidth);
              final base = _baseWidth ??= need;
              final scale = c.maxWidth * _zoom / base;
              var pageWidth = need > base ? need : base;
              if (c.maxWidth / scale > pageWidth) pageWidth = c.maxWidth / scale;
              pageWidth += _extraWidth;
              final viewRows = c.maxHeight.isFinite ? (c.maxHeight / (_note.rowHeight * scale)).ceil() + 2 : 0;
              final rowCount = (viewRows > contentRows ? viewRows : contentRows) + _extraRows;
              _canvasWidth = pageWidth;
              _viewScale = scale;
              return Stack(
                key: _viewportKey,
                children: [
                  Positioned.fill(
                    // 세로 스크롤 안에 가로 스크롤을 넣는다(확대했을 때만 좌우로 움직인다).
                    // 둘 다 손가락이 직접 밀지 않고, 캔버스가 알려 주는 만큼 코드로 옮긴다.
                    child: SingleChildScrollView(
                      controller: _scroll,
                      physics: NeverScrollableScrollPhysics(),
                      child: SingleChildScrollView(
                        controller: _hScroll,
                        scrollDirection: Axis.horizontal,
                        physics: NeverScrollableScrollPhysics(),
                        child: SizedBox(
                          width: pageWidth * scale,
                          height: rowCount * _note.rowHeight * _viewScale,
                          child: FittedBox(
                            fit: BoxFit.fitWidth,
                            alignment: Alignment.topLeft,
                            child: SizedBox(
                              width: pageWidth,
                              height: rowCount * _note.rowHeight,
                              child: Stack(
                                children: [
                                  Positioned.fill(
                                    child: InkCanvas(
                                      strokes: _note.strokes,
                                      revision: _revision,
                                      rowHeight: _note.rowHeight,
                                      rowCount: rowCount,
                                      paper: _note.paper,
                                      activeTop: _bandOf(_activeRow)?.$1,
                                      activeBottom: _bandOf(_activeRow)?.$2,
                                      penColor: _highlighter ? _highlighterColor : _penColor,
                                      penWidth: _highlighter ? _highlighterWidth : _penWidth,
                                      eraser: _eraser,
                                      eraserRadius: _eraserRadius,
                                      penOnly: _settings.penOnly,
                                      onStrokeEnd: _onStrokeEnd,
                                      onErase: _onErase,
                                      onScrollBy: _scrollBy,
                                      onScrollXBy: _scrollXBy,
                                      onPinch: _onPinch,
                                      onStylusSeen: _onStylusSeen,
                                      onTap: _tapListens ? _listenAt : null,
                                      // 붙인 그림: 종이 위, 필기 아래. 눌러도 필기를 막지 않는다
                                      underlay: [
                                        for (final im in _images)
                                          if (im.bytes.isNotEmpty)
                                            Positioned(
                                              key: ValueKey<String>('img-${im.id}'),
                                              left: im.x,
                                              top: im.y,
                                              width: im.w,
                                              height: im.h,
                                              child: IgnorePointer(
                                                child: Image.memory(
                                                  im.bytes,
                                                  fit: BoxFit.fill,
                                                  gaplessPlayback: true,
                                                  filterQuality: FilterQuality.medium,
                                                  errorBuilder: (BuildContext c, Object e, StackTrace? st) => SizedBox.shrink(),
                                                ),
                                              ),
                                            ),
                                      ],
                                    ),
                                  ),
                                  ..._buildTypedLayer(pageWidth),
                                  ..._buildPeerCursors(),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (_zoom != 1)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: ActionChip(
                        avatar: Icon(Icons.zoom_out_map, size: 16),
                        label: Text('${(_zoom * 100).round()}% · 원래 크기'),
                        onPressed: _resetZoom,
                      ),
                    ),
                  if (_typing && !_typeOpen)
                    Positioned(
                      top: 10,
                      left: 0,
                      right: 0,
                      child: IgnorePointer(
                        child: Center(
                          child: Container(
                            padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                            decoration: BoxDecoration(color: kNavy, borderRadius: BorderRadius.circular(20)),
                            child: Text(
                              '글을 쓸 자리를 누르세요 · 쓴 글을 누르면 고칩니다',
                              style: TextStyle(color: Colors.white, fontSize: 13),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (_note.strokes.isEmpty && _note.lines.isEmpty && !_typing)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: Center(
                          child: Text(
                            '여기에 손으로 써 보세요\n예) 담주 수 데구 과제',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: kFaint, fontSize: 16, height: 1.6),
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    left: 12,
                    right: 12,
                    bottom: 10,
                    child: AnimatedSwitcher(
                      duration: Duration(milliseconds: 220),
                      transitionBuilder: (Widget child, Animation<double> animation) => SlideTransition(
                        position: Tween<Offset>(begin: Offset(0, 0.6), end: Offset.zero).animate(animation),
                        child: FadeTransition(opacity: animation, child: child),
                      ),
                      child: chip == null ? SizedBox.shrink() : _buildChip(chip),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        _buildScrollStrip(),
      ],
    );
  }

  /// 키보드로 쓴 글을 캔버스 위에 놓는다. 키보드 도구가 켜져 있을 때만 누를 수 있다
  /// (꺼져 있을 때는 펜이 그 위로 그대로 지나가야 하므로 입력을 받지 않는다).
  List<Widget> _buildTypedLayer(double width) {
    final rowH = _note.rowHeight;
    // 한 줄의 높이를 밑줄 간격과 똑같이 맞춘다(입력 칸에서도, 넣은 뒤에도 같은 자리에 보이게)
    final lineHeight = rowH / _typeFontSize;
    final style = TextStyle(fontSize: _typeFontSize, height: lineHeight, color: kNoteInk);
    final strut = StrutStyle(fontSize: _typeFontSize, height: lineHeight, forceStrutHeight: true);
    double leftOf(double x) => x > width - 60 ? width - 60 : x; // 화면이 좁아졌어도 밖으로 나가지 않게
    return <Widget>[
      if (_typing)
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (TapUpDetails d) => _typeAt(d.localPosition),
            onVerticalDragUpdate: (DragUpdateDetails d) => _scrollBy(-d.delta.dy),
          ),
        ),
      for (final e in _note.lines.entries)
        if (e.value.typed && !(_typeOpen && _typeRows.contains(e.key)))
          Positioned(
            left: leftOf(e.value.x!),
            top: e.value.y!,
            height: rowH,
            child: IgnorePointer(
              ignoring: !_typing,
              child: GestureDetector(
                onTap: () => _editTyped(e.key),
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: width - leftOf(e.value.x!) - 8),
                  child: Text(
                    e.value.text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                    strutStyle: strut,
                  ),
                ),
              ),
            ),
          ),
      if (_typeOpen)
        Positioned(
          left: leftOf(_typeX) - 6,
          top: _typeY,
          width: width - leftOf(_typeX) - 2,
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: Color(AppColors.dark ? 0xCC26303F : 0xCCEAF1FB), // 살짝 비쳐서 밑줄이 보인다
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: kNavy, width: 1.2),
            ),
            child: TextField(
              controller: _typeController,
              focusNode: _typeFocus,
              style: style,
              strutStyle: strut,
              // 여러 줄 입력: 엔터는 칸 안에서 줄만 바꾼다. 다른 곳을 누르거나 키보드 도구를 끄면 노트에 들어간다.
              maxLines: null,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              // "1. …"이나 "- …", "[ ] …"를 쓰다가 줄을 바꾸면 다음 줄에 기호를 미리 넣어 준다
              inputFormatters: [ListContinueFormatter()],
              decoration: InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: '입력 · 엔터로 줄바꿈',
              ),
            ),
          ),
        ),
      // 이미 쓴 글을 고치는 중이면 그 덩어리를 한 번에 지우는 버튼을 입력 칸 위(자리가 없으면 아래)에 둔다
      if (_typeOpen && _typeRows.isNotEmpty)
        Positioned(
          left: leftOf(_typeX) - 6,
          top: _typeY >= 40 ? _typeY - 38 : _typeY + _typeLines * rowH + 4,
          child: Material(
            color: kCard,
            elevation: 2,
            borderRadius: BorderRadius.circular(18),
            child: InkWell(
              borderRadius: BorderRadius.circular(18),
              onTap: _deleteTypedBlock,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.delete_outline, size: 16, color: kRed),
                    SizedBox(width: 4),
                    Text('이 글 지우기', style: TextStyle(fontSize: 13, color: kRed, fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
            ),
          ),
        ),
    ];
  }

  Widget _buildChip(_ChipInfo info) {
    final r = info.result;
    final e = info.event;
    final d = e?.date ?? r.date ?? r.today;
    final hasTime = e?.hasTime ?? r.hasTime;
    final when = hasTime ? '${fmtMd(d)} ${fmtTime(d)}' : fmtMd(d);
    final what = e?.title ?? (r.title.isEmpty ? '일정' : r.title);
    String? detail;
    if (r.fromTitle) {
      detail = r.dateExpr;
    } else if (r.dateExpr.isNotEmpty) {
      detail = '"${r.dateExpr}"';
    } else if (r.fromLlm) {
      detail = 'AI가 찾음';
    }
    return ScheduleChip(
      key: ValueKey<String>('${info.kind.name}-${info.row}-${r.signature}'),
      kind: info.kind,
      title: '$when $what',
      detail: detail,
      actionLabel: info.kind == ScheduleChipKind.ask
          ? '일정 추가'
          : (info.kind == ScheduleChipKind.registered ? '취소' : '삭제'),
      onAction: _onChipAction,
      onDismiss: _dismissChip,
    );
  }

  /// 오른쪽 스크롤 띠: 손가락 하나로 필기할 때도 캔버스를 넘길 수 있게 따로 둔다.
  Widget _buildScrollStrip() {
    return Container(
      width: 36,
      color: kSubtleBg,
      child: Column(
        children: [
          IconButton(
            tooltip: '위로',
            padding: EdgeInsets.zero,
            icon: Icon(Icons.keyboard_arrow_up),
            onPressed: () => _scrollBy(-3 * _note.rowHeight),
          ),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragUpdate: (DragUpdateDetails d) => _scrollBy(-d.delta.dy * 2),
              child: Center(child: Icon(Icons.drag_indicator, color: kMuted)),
            ),
          ),
          IconButton(
            tooltip: '아래로',
            padding: EdgeInsets.zero,
            icon: Icon(Icons.keyboard_arrow_down),
            onPressed: () => _scrollBy(3 * _note.rowHeight),
          ),
        ],
      ),
    );
  }

  /// 지금 쓰는 줄이 어떤 텍스트로 읽혔는지 보여 주는 띠. 누르면 그 줄을 고친다.
  Widget _buildLiveStrip() {
    final row = _activeRow;
    final line = row == null ? null : _note.lines[row];
    final text = line?.text ?? '';
    final llmError = _llmError;
    String label;
    if (text.isNotEmpty && row != null) {
      label = text;
    } else if (_recognizing > 0) {
      label = '읽는 중…';
    } else {
      label = '쓰고 잠시 멈추면 여기에 텍스트가 나타납니다';
    }
    return SafeArea(
      top: false,
      child: InkWell(
        onTap: (row != null && text.isNotEmpty) ? () => _editLine(row) : null,
        child: Container(
          width: double.infinity,
          padding: EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: kCard,
            border: Border(top: BorderSide(color: kRule)),
          ),
          child: Row(
            children: [
              Icon(Icons.text_fields, size: 18, color: kMuted),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    color: text.isEmpty ? kMuted : kText,
                    fontWeight: text.isEmpty ? FontWeight.w400 : FontWeight.w600,
                  ),
                ),
              ),
              if (line != null && line.corrected)
                Padding(
                  padding: EdgeInsets.only(left: 8),
                  child: Tooltip(message: 'AI가 교정한 줄', child: Icon(Icons.auto_fix_high, size: 16, color: kPrimaryFg)),
                ),
              if (llmError != null && _llmActive == 0)
                Padding(
                  padding: EdgeInsets.only(left: 8),
                  child: Tooltip(
                    message: 'AI 교정 실패: $llmError',
                    child: Icon(Icons.cloud_off, size: 16, color: kMuted),
                  ),
                ),
              if (_recognizing > 0 || _llmActive > 0)
                Padding(
                  padding: EdgeInsets.only(left: 8),
                  child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------ 문서 보기
  Widget _buildDocView() {
    // 필기의 형식을 읽어 위에서 아래 순서로 놓는다
    final structure = buildStructure(_note);
    final rows = <int>[for (final l in structure) l.row];
    final hasDoc = _note.doc.trim().isNotEmpty;
    final showTidy = hasDoc && _docTab == 1;
    final subject = _subjectOf(_note.subjectId);
    final anyCorrected = rows.any((int r) => _note.lines[r]!.corrected);
    final busy = _recognizing > 0 || _llmActive > 0;

    return Container(
      color: kBackground,
      child: ListView(
        padding: EdgeInsets.fromLTRB(12, 12, 12, 32),
        children: [
          // 동작 버튼들
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (hasDoc)
                SegmentedButton<int>(
                  showSelectedIcon: false,
                  style: ButtonStyle(visualDensity: VisualDensity.compact),
                  segments: [
                    ButtonSegment<int>(value: 0, label: Text('변환 텍스트')),
                    ButtonSegment<int>(value: 1, label: Text('정리본')),
                  ],
                  selected: <int>{_docTab},
                  onSelectionChanged: (Set<int> v) => setState(() => _docTab = v.first),
                ),
              ActionChip(
                avatar: _tidying
                    ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(Icons.auto_awesome, size: 16),
                label: Text(hasDoc ? '다시 정리' : 'AI로 정리'),
                onPressed: _tidying || rows.isEmpty ? null : _tidy,
              ),
              ActionChip(
                avatar: Icon(Icons.copy_outlined, size: 16),
                label: Text('복사'),
                onPressed: rows.isEmpty ? null : _copyText,
              ),
              if (!showTidy && anyCorrected)
                FilterChip(
                  label: Text('교정 전 보기'),
                  selected: _showRaw,
                  onSelected: (bool v) => setState(() => _showRaw = v),
                ),
              if (!showTidy)
                PopupMenuButton<String>(
                  tooltip: '더 보기',
                  onSelected: (String v) {
                    if (v == 'add') _addLine();
                    if (v == 'compare') _copyComparison();
                    if (v == 'share') shareNoteText(context, _note, subject: _subjectOf(_note.subjectId));
                    if (v == 'pdf') exportNotePdf(context, _note, subject: _subjectOf(_note.subjectId));
                  },
                  itemBuilder: (BuildContext ctx) => [
                    PopupMenuItem<String>(value: 'add', child: Text('줄 직접 입력')),
                    PopupMenuItem<String>(value: 'share', child: Text('텍스트로 공유')),
                    PopupMenuItem<String>(value: 'pdf', child: Text('PDF로 내보내기')),
                    PopupMenuItem<String>(value: 'compare', child: Text('인식·교정 비교표 복사')),
                  ],
                  child: Padding(padding: EdgeInsets.all(6), child: Icon(Icons.more_horiz, color: kMuted)),
                ),
            ],
          ),
          SizedBox(height: 10),
          Card(
            child: Padding(
              padding: EdgeInsets.fromLTRB(4, 12, 4, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 문서 머리: 날짜와 과목
                  Padding(
                    padding: EdgeInsets.fromLTRB(14, 0, 14, 8),
                    child: Row(
                      children: [
                        Text(fmtFull(_note.createdAt), style: TextStyle(color: kMuted, fontSize: 12.5)),
                        if (subject != null) ...[
                          SizedBox(width: 8),
                          CircleAvatar(backgroundColor: Color(subject.color), radius: 4),
                          SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              subject.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: kMuted, fontSize: 12.5),
                            ),
                          ),
                        ],
                        Spacer(),
                        if (busy) SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                      ],
                    ),
                  ),
                  Divider(height: 1),
                  if (rows.isEmpty)
                    Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(
                        child: Text(
                          '아직 변환된 텍스트가 없습니다.\n필기 화면에서 쓰고 잠시 멈추면 줄마다 텍스트로 바뀝니다.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: kMuted, height: 1.6),
                        ),
                      ),
                    )
                  else if (showTidy)
                    Padding(
                      padding: EdgeInsets.fromLTRB(14, 12, 14, 4),
                      child: SelectionArea(child: _buildTidyBody(_note.doc)),
                    )
                  else
                    for (var i = 0; i < structure.length; i++) _buildDocLine(structure[i], i + 1),
                ],
              ),
            ),
          ),
          if (!showTidy && _dirtyRows.isNotEmpty)
            Padding(
              padding: EdgeInsets.fromLTRB(8, 10, 8, 0),
              child: Text('변환 중인 줄이 있습니다. 잠시 뒤 나타납니다.', style: TextStyle(color: kMuted, fontSize: 12)),
            ),
          if (showTidy)
            Padding(
              padding: EdgeInsets.fromLTRB(8, 10, 8, 0),
              child: Text(
                '정리본은 AI가 변환 텍스트를 다시 배열한 것입니다. 원래 내용은 "변환 텍스트"에서 확인하세요.',
                style: TextStyle(color: kMuted, fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }

  /// 문서 화면의 한 줄. 필기에서 읽은 형식대로 보인다: 제목은 크게, 하위 항목은 들여서,
  /// 목록은 글머리와 함께, 형광펜을 칠한 줄은 바탕색으로, 문단이 바뀌면 위를 띄운다.
  Widget _buildDocLine(DocLine doc, int number) {
    final row = doc.row;
    final line = _note.lines[row]!;
    final event = _rowEvent[row];
    final heading = doc.kind == DocKind.heading;
    final prefix = doc.kind == DocKind.bullet
        ? '•  '
        : (doc.kind == DocKind.numbered ? '${doc.marker} ' : (doc.indent > 0 ? '◦  ' : ''));
    final textStyle = heading
        ? TextStyle(fontSize: 19, height: 1.35, fontWeight: FontWeight.w800)
        : TextStyle(fontSize: 16, height: 1.4);
    Widget body = Text('$prefix${doc.text}', style: textStyle);
    if (doc.emphasized) {
      body = Container(
        padding: EdgeInsets.symmetric(horizontal: 4, vertical: 1),
        decoration: BoxDecoration(color: Color(0x66FFE100), borderRadius: BorderRadius.circular(4)),
        child: body,
      );
    }
    return InkWell(
      onTap: () => _editLine(row),
      child: Padding(
        padding: EdgeInsets.fromLTRB(14.0 + doc.indent * 18, doc.gapBefore ? 20 : 9, 8, 9),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 26,
              child: Padding(
                padding: EdgeInsets.only(top: 3),
                child: Text('$number', style: TextStyle(color: kFaint, fontSize: 12)),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  body,
                  if (_showRaw && line.corrected)
                    Padding(
                      padding: EdgeInsets.only(top: 2),
                      child: Text('교정 전: ${line.raw}', style: TextStyle(color: kMuted, fontSize: 12.5)),
                    ),
                  if (event != null)
                    Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: ActionChip(
                        visualDensity: VisualDensity.compact,
                        avatar: Icon(
                          event.calendarEventId != null ? Icons.event_available : Icons.event_note,
                          size: 15,
                          color: kGreenDark,
                        ),
                        label: Text(
                          '${event.hasTime ? '${fmtMd(event.date)} ${fmtTime(event.date)}' : fmtMd(event.date)} ${event.title}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5),
                        ),
                        onPressed: () => _editRowEvent(row),
                      ),
                    ),
                ],
              ),
            ),
            if (line.typed)
              Padding(
                padding: EdgeInsets.only(left: 6, top: 3),
                child: Tooltip(message: '키보드로 쓴 줄', child: Icon(Icons.keyboard_alt_outlined, size: 15, color: kMuted)),
              )
            else if (line.manual)
              Padding(
                padding: EdgeInsets.only(left: 6, top: 3),
                child: Tooltip(message: '직접 고친 줄', child: Icon(Icons.edit_note, size: 16, color: kMuted)),
              )
            else if (line.corrected)
              Padding(
                padding: EdgeInsets.only(left: 6, top: 3),
                child: Tooltip(message: 'AI가 교정한 줄', child: Icon(Icons.auto_fix_high, size: 15, color: kPrimaryFg)),
              ),
          ],
        ),
      ),
    );
  }

  /// 정리본("# 제목", "## 소제목", "- 항목")을 화면에 그린다.
  /// "**강조**"가 든 글을 굵은 글씨로 바꾼다.
  InlineSpan _rich(String text) {
    final parts = text.split('**');
    if (parts.length < 3) return TextSpan(text: text);
    return TextSpan(
      children: [
        for (var i = 0; i < parts.length; i++)
          TextSpan(
            text: parts[i],
            // 홀수 번째 조각이 ** 사이의 글이다
            style: i.isOdd ? TextStyle(fontWeight: FontWeight.w800, backgroundColor: Color(0x55FFE100)) : null,
          ),
      ],
    );
  }

  Widget _buildTidyBody(String doc) {
    final children = <Widget>[];
    final body = TextStyle(fontSize: 15, height: 1.45);
    for (final raw in doc.split('\n')) {
      final l = raw.trimRight();
      final t = l.trimLeft();
      final indent = l.length - t.length; // 줄 앞 빈칸 수(2칸이 한 단계)
      if (t.isEmpty) {
        children.add(SizedBox(height: 6));
      } else if (l.startsWith('# ')) {
        children.add(Padding(
          padding: EdgeInsets.only(bottom: 6),
          child: Text.rich(_rich(l.substring(2).trim()), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
        ));
      } else if (l.startsWith('## ')) {
        children.add(Padding(
          padding: EdgeInsets.only(top: 10, bottom: 4),
          child: Text.rich(
            _rich(l.substring(3).trim()),
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: kPrimaryFg),
          ),
        ));
      } else if (t.startsWith('- ')) {
        children.add(Padding(
          padding: EdgeInsets.only(left: 4.0 + indent * 8, top: 2, bottom: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(indent > 0 ? '◦  ' : '•  ', style: body),
              Expanded(child: Text.rich(_rich(t.substring(2)), style: body)),
            ],
          ),
        ));
      } else {
        children.add(Padding(
          padding: EdgeInsets.only(left: indent * 8.0, top: 2, bottom: 2),
          child: Text.rich(_rich(t), style: body),
        ));
      }
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: children);
  }
}
