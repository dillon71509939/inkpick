// 노트 탭: 폴더(과목)로 노트를 관리한다.
//   · 좁은 화면(폰): 첫 화면에 폴더 카드와 최근 노트. 폴더를 누르면 그 안의 노트가 보인다.
//   · 넓은 화면(태블릿): 왼쪽에 폴더 목록, 오른쪽에 노트.
//   · 노트를 길게 누르면 여러 개를 골라 한 번에 옮기거나 지울 수 있다.
//   · 지운 노트는 휴지통에 30일 동안 남는다.
import 'package:flutter/material.dart';

import '../db/app_database.dart';
import '../models/models.dart';
import '../models/rec.dart';
import '../services/sync_service.dart';
import '../util/dates.dart';
import '../util/folder_rules.dart';
import '../util/note_sort.dart';
import '../util/rec_text.dart';
import 'note_editor_page.dart';
import 'text_input_page.dart';
import 'share_sheet.dart';
import 'theme.dart';
import 'widgets/folder_dialogs.dart';
import 'widgets/ink_canvas.dart';
import 'widgets/note_menu.dart';

class NotesPage extends StatefulWidget {
  /// true면 즐겨찾기만 보이는 상태로 연다(홈의 "전체 보기").
  final bool favoritesOnly;

  const NotesPage({super.key, this.favoritesOnly = false});

  @override
  State<NotesPage> createState() => _NotesPageState();
}

/// 지금 보고 있는 곳. home은 폴더 카드가 놓인 첫 화면이다.
enum _Folder { home, all, favorites, subject, noSubject, trash }

class _NotesPageState extends State<NotesPage> {
  static const double _wideBreakpoint = 720; // 이보다 넓으면 폴더 목록을 왼쪽에 세로로 둔다
  static const int _recentCount = 6; // 첫 화면에 보일 최근 노트 수
  static const int _trashDays = 30;

  final AppDatabase _db = AppDatabase.instance;
  final TextEditingController _search = TextEditingController();
  List<Note> _notes = <Note>[];
  List<Note> _trash = <Note>[];
  List<Subject> _subjectList = <Subject>[];
  Map<int, Subject> _subjects = <int, Subject>{};
  Map<int, int> _eventCounts = <int, int>{};
  String _query = '';
  Map<String, List<NoteRec>> _recs = <String, List<NoteRec>>{}; // 노트 uid → 그 노트의 녹음들(찾기와 표시에 쓴다)
  _Folder _folder = _Folder.home;
  int? _folderSubject; // _folder가 subject일 때 고른 폴더의 id
  final Set<int> _selected = <int>{}; // 여러 개 고르기: 고른 노트의 id
  NoteSort _sort = NoteSort.updatedDesc;
  bool _grid = false; // 격자로 보기(false면 목록)
  bool _loading = true;
  bool _wide = false;

  bool get _selecting => _selected.isNotEmpty;

  @override
  void initState() {
    super.initState();
    if (widget.favoritesOnly) _folder = _Folder.favorites;
    _load();
    // 웹이나 다른 기기에서 고친 것이 들어오면 목록을 다시 읽는다
    SyncService.instance.revision.addListener(_onSynced);
    SyncService.instance.sharesRevision.addListener(_onSynced);
  }

  void _onSynced() {
    if (mounted) _load();
  }

  @override
  void dispose() {
    SyncService.instance.revision.removeListener(_onSynced);
    SyncService.instance.sharesRevision.removeListener(_onSynced);
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    List<Note> notes;
    List<Note> trash;
    List<Subject> subjects;
    Map<int, int> counts;
    NoteSort sort;
    bool grid;
    try {
      await _db.purgeTrash(days: _trashDays); // 휴지통에서 30일이 지난 노트를 정리한다
      notes = await _db.notes();
      final recs = <String, List<NoteRec>>{};
      for (final r in await _db.allRecs()) {
        (recs[r.noteUid] ??= <NoteRec>[]).add(r);
      }
      _recs = recs;
      trash = await _db.trashedNotes();
      subjects = await _db.subjects();
      counts = await _db.eventCounts();
      sort = noteSortFromName(await _db.getSetting('note_sort'));
      grid = (await _db.getSetting('note_view')) == 'grid';
    } catch (e) {
      // 읽기에 실패해도 빈 목록으로 화면은 띄운다
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('노트를 불러오지 못했습니다: $e')));
      return;
    }
    if (!mounted) return;
    setState(() {
      _notes = notes;
      _trash = trash;
      _subjectList = subjects;
      _subjects = <int, Subject>{
        for (final s in subjects)
          if (s.id != null) s.id!: s
      };
      // 보던 폴더가 지워졌거나 휴지통이 비었으면 첫 화면으로 돌아간다
      if (_folder == _Folder.subject && !_subjects.containsKey(_folderSubject)) _goHome();
      if (_folder == _Folder.trash && trash.isEmpty) _goHome();
      final alive = <int>{
        for (final n in <Note>[...notes, ...trash])
          if (n.id != null) n.id!
      };
      _selected.removeWhere((int id) => !alive.contains(id));
      _eventCounts = counts;
      _sort = sort;
      _grid = grid;
      _loading = false;
    });
  }

  void _goHome() {
    _folder = _Folder.home;
    _folderSubject = null;
  }

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  // ------------------------------------------------------------ 동작
  Future<void> _openNote(Note n) async {
    await Navigator.of(context).push(
      MaterialPageRoute<Object?>(
        builder: (_) => NoteEditorPage(note: n, startInTextView: n.strokes.isEmpty && n.lines.isNotEmpty),
      ),
    );
    if (!mounted) return;
    _load();
  }

  Future<void> _openTextInput() async {
    await Navigator.of(context).push(MaterialPageRoute<Object?>(builder: (_) => TextInputPage()));
    if (!mounted) return;
    _load();
  }

  Future<void> _toggleFavorite(Note n) async {
    final id = n.id;
    if (id == null) return;
    final next = !n.favorite;
    setState(() => n.favorite = next);
    try {
      await _db.setFavorite(id, next);
    } catch (e) {
      if (!mounted) return;
      setState(() => n.favorite = !next);
      _say('저장하지 못했습니다: $e');
    }
  }

  Future<void> _showMenu(Note n) async {
    final changed = await showNoteMenu(
      context,
      n,
      subject: n.subjectId == null ? null : _subjects[n.subjectId],
      eventCount: n.id == null ? 0 : (_eventCounts[n.id] ?? 0),
      folders: _subjectList,
    );
    if (!mounted || !changed) return;
    _load();
  }

  Future<void> _setSort(NoteSort sort) async {
    setState(() => _sort = sort);
    await _db.setSetting('note_sort', sort.name);
  }

  Future<void> _toggleGrid() async {
    final next = !_grid;
    setState(() => _grid = next);
    await _db.setSetting('note_view', next ? 'grid' : 'list');
  }

  void _selectFolder(_Folder folder, {int? subjectId}) {
    setState(() {
      _folder = folder;
      _folderSubject = subjectId;
      _selected.clear();
    });
  }

  Future<void> _addFolder() async {
    final id = await showFolderEditor(context, all: _subjectList);
    if (id == null || !mounted) return;
    await _load();
  }

  Future<void> _editFolder(Subject s) async {
    final id = await showFolderEditor(
      context,
      folder: s,
      all: _subjectList,
      noteCount: _notes.where((Note n) => n.subjectId == s.id).length,
    );
    if (id == null || !mounted) return;
    await _load();
    if (id < 0) _say('"${s.name}" 폴더를 지웠습니다. 노트는 미분류에 있습니다.');
  }

  // ---- 여러 개 고르기
  void _toggleSelected(Note n) {
    final id = n.id;
    if (id == null) return;
    setState(() {
      if (!_selected.remove(id)) _selected.add(id);
    });
  }

  void _selectAll(List<Note> shown) {
    final ids = <int>{
      for (final n in shown)
        if (n.id != null) n.id!
    };
    setState(() {
      if (_selected.length == ids.length) {
        _selected.clear();
      } else {
        _selected
          ..clear()
          ..addAll(ids);
      }
    });
  }

  Future<void> _moveSelected() async {
    final ids = _selected.toList();
    final picked = await pickFolder(context, folders: _subjectList, title: '노트 ${ids.length}개를 어느 폴더로 옮길까요?');
    if (picked == null || !mounted) return;
    await _db.moveNotes(ids, picked.id);
    _selected.clear();
    await _load();
    final name = picked.id == null ? '미분류' : (_subjects[picked.id]?.name ?? '폴더');
    _say('노트 ${ids.length}개를 "$name"(으)로 옮겼습니다.');
  }

  Future<void> _favoriteSelected() async {
    final picked = _notes.where((Note n) => _selected.contains(n.id)).toList();
    // 하나라도 즐겨찾기가 아니면 모두 즐겨찾기로, 모두 즐겨찾기면 모두 해제
    final next = picked.any((Note n) => !n.favorite);
    for (final n in picked) {
      await _db.setFavorite(n.id!, next);
    }
    _selected.clear();
    await _load();
    _say(next ? '즐겨찾기에 추가했습니다.' : '즐겨찾기에서 뺐습니다.');
  }

  Future<void> _trashSelected() async {
    final ids = _selected.toList();
    await _db.trashNotes(ids);
    _selected.clear();
    await _load();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text('노트 ${ids.length}개를 휴지통으로 옮겼습니다.'),
        action: SnackBarAction(
          label: '되돌리기',
          onPressed: () async {
            await _db.restoreNotes(ids);
            if (mounted) _load();
          },
        ),
      ));
  }

  // ---- 휴지통
  Future<void> _restoreSelected() async {
    final ids = _selected.toList();
    await _db.restoreNotes(ids);
    _selected.clear();
    await _load();
    _say('노트 ${ids.length}개를 되살렸습니다.');
  }

  Future<void> _deleteForever(List<int> ids) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: Text('완전히 삭제'),
        content: Text('노트 ${ids.length}개를 완전히 지웁니다. 되살릴 수 없습니다.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text('취소')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kRed),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('완전히 삭제'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    for (final id in ids) {
      await _db.deleteNote(id);
    }
    _selected.clear();
    if (!mounted) return;
    await _load();
  }

  Future<void> _trashMenu(Note n) async {
    final id = n.id;
    if (id == null) return;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      backgroundColor: kCard,
      builder: (BuildContext ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(Icons.restore_from_trash_outlined, color: kPrimaryFg),
              title: Text('되살리기'),
              onTap: () => Navigator.of(ctx).pop('restore'),
            ),
            ListTile(
              leading: Icon(Icons.delete_forever_outlined, color: kRed),
              title: Text('완전히 삭제', style: TextStyle(color: kRed)),
              onTap: () => Navigator.of(ctx).pop('delete'),
            ),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;
    if (action == 'restore') {
      await _db.restoreNotes(<int>[id]);
      await _load();
      _say('노트를 되살렸습니다.');
    } else {
      await _deleteForever(<int>[id]);
    }
  }

  // ------------------------------------------------------------ 계산
  bool _isLoose(Note n) => n.subjectId == null || !_subjects.containsKey(n.subjectId);

  bool _inFolder(Note n) {
    switch (_folder) {
      case _Folder.home:
      case _Folder.all:
        return true;
      case _Folder.favorites:
        return n.favorite;
      case _Folder.subject:
        return n.subjectId == _folderSubject;
      case _Folder.noSubject:
        return _isLoose(n);
      case _Folder.trash:
        return true;
    }
  }

  String get _folderLabel {
    switch (_folder) {
      case _Folder.home:
      case _Folder.all:
        return '전체 노트';
      case _Folder.favorites:
        return '즐겨찾기';
      case _Folder.subject:
        return _subjects[_folderSubject]?.name ?? '전체 노트';
      case _Folder.noSubject:
        return '미분류';
      case _Folder.trash:
        return '휴지통';
    }
  }

  /// 폴더 카드에 쓸 한 줄: "노트 3개 · 최근 12/7"
  String _folderInfo(Iterable<Note> notes) {
    var count = 0;
    DateTime? latest;
    for (final n in notes) {
      count++;
      if (latest == null || n.updatedAt.isAfter(latest)) latest = n.updatedAt;
    }
    if (latest == null) return '비어 있음';
    return '노트 $count개 · 최근 ${fmtRecent(latest, DateTime.now())}';
  }

  List<Note> _shownNotes(String q) {
    final source = _folder == _Folder.trash ? _trash : _notes;
    final list = <Note>[
      for (final n in source)
        if (_inFolder(n) && (noteMatches(n, q) || recMatch(_recs[n.uid], q) != null)) n // 녹음에서 한 말로도 찾는다
    ];
    // 휴지통은 넣은 순서(최근 먼저) 그대로 보인다
    return _folder == _Folder.trash ? list : sortNotes(list, _sort);
  }

  // ------------------------------------------------------------ 화면
  @override
  Widget build(BuildContext context) {
    final q = _query.trim();
    final shown = _shownNotes(q);
    final inTrash = _folder == _Folder.trash;
    return PopScope<Object?>(
      // 뒤로 가기: 고르기를 끝내고 → 폴더에서 나오고 → 그다음에 앱이 처리한다
      canPop: !_selecting && (_folder == _Folder.home || _wide),
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        setState(() {
          if (_selecting) {
            _selected.clear();
          } else {
            _goHome();
          }
        });
      },
      child: Scaffold(
        appBar: _selecting ? _buildSelectionBar(shown, inTrash) : _buildAppBar(),
        // 받은 초대가 있으면 맨 위에 보여 준다(수락해야 노트가 목록에 들어온다)
        body: Column(
          children: [
            InviteBanner(),
            Expanded(
              child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints box) {
            _wide = box.maxWidth >= _wideBreakpoint;
            if (_wide) {
              // 넓은 화면(태블릿): 왼쪽에 폴더 목록, 오른쪽에 노트
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 248,
                    child: SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(12, 4, 0, 24),
                      child: Card(clipBehavior: Clip.antiAlias, child: _buildFolderList()),
                    ),
                  ),
                  Expanded(
                    child: Column(
                      children: [
                        if (inTrash) _buildTrashNotice(),
                        Expanded(child: _buildList(shown, q)),
                      ],
                    ),
                  ),
                ],
              );
            }
            // 좁은 화면(폰): 첫 화면은 폴더 카드, 폴더 안에서는 노트
            if (_folder == _Folder.home && q.isEmpty) return _buildHome();
            return Column(
              children: [
                _buildFolderHeader(shown.length),
                if (inTrash) _buildTrashNotice(),
                Expanded(child: _buildList(shown, q)),
              ],
            );
          },
              ),
            ),
          ],
        ),
      ),
    );
  }

  PreferredSizeWidget _buildAppBar() {
    return AppBar(
      title: Text('노트'),
      actions: [
        IconButton(
          tooltip: _grid ? '목록으로 보기' : '격자로 보기',
          icon: Icon(_grid ? Icons.view_list : Icons.grid_view),
          onPressed: _toggleGrid,
        ),
        PopupMenuButton<NoteSort>(
          tooltip: '정렬',
          icon: Icon(Icons.sort),
          initialValue: _sort,
          onSelected: _setSort,
          itemBuilder: (BuildContext ctx) => [
            for (final s in NoteSort.values) PopupMenuItem<NoteSort>(value: s, child: Text(s.label)),
          ],
        ),
        IconButton(
          tooltip: '공지·메모 붙여넣기',
          icon: Icon(Icons.content_paste_go),
          onPressed: _openTextInput,
        ),
      ],
      bottom: PreferredSize(
        preferredSize: Size.fromHeight(60),
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: TextField(
            controller: _search,
            onChanged: (String v) => setState(() => _query = v),
            decoration: InputDecoration(
              prefixIcon: Icon(Icons.search),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      tooltip: '검색어 지우기',
                      icon: Icon(Icons.close, size: 20),
                      onPressed: () {
                        _search.clear();
                        setState(() => _query = '');
                      },
                    ),
              hintText: '모든 노트에서 검색',
              isDense: true,
              filled: true,
              fillColor: kCard,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.all(Radius.circular(12)),
                borderSide: BorderSide.none,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 노트를 고르는 동안의 윗줄: 몇 개 골랐는지와, 고른 노트에 할 일
  PreferredSizeWidget _buildSelectionBar(List<Note> shown, bool inTrash) {
    return AppBar(
      leading: IconButton(
        tooltip: '고르기 끝내기',
        icon: Icon(Icons.close),
        onPressed: () => setState(_selected.clear),
      ),
      title: Text('${_selected.length}개 선택'),
      actions: [
        IconButton(
          tooltip: '모두 고르기',
          icon: Icon(Icons.select_all),
          onPressed: () => _selectAll(shown),
        ),
        if (inTrash) ...[
          IconButton(
            tooltip: '되살리기',
            icon: Icon(Icons.restore_from_trash_outlined),
            onPressed: _restoreSelected,
          ),
          IconButton(
            tooltip: '완전히 삭제',
            icon: Icon(Icons.delete_forever_outlined, color: kRed),
            onPressed: () => _deleteForever(_selected.toList()),
          ),
        ] else ...[
          IconButton(
            tooltip: '폴더로 이동',
            icon: Icon(Icons.drive_file_move_outlined),
            onPressed: _moveSelected,
          ),
          IconButton(
            tooltip: '즐겨찾기',
            icon: Icon(Icons.star_border),
            onPressed: _favoriteSelected,
          ),
          IconButton(
            tooltip: '휴지통으로',
            icon: Icon(Icons.delete_outline),
            onPressed: _trashSelected,
          ),
        ],
      ],
    );
  }

  // ---- 좁은 화면의 첫 화면: 폴더 카드 + 최근 노트
  Widget _buildHome() {
    if (_loading) return Center(child: CircularProgressIndicator());
    final recent = sortNotes(_notes, NoteSort.updatedDesc).take(_recentCount).toList();
    final loose = _notes.where(_isLoose).toList();
    return ListView(
      padding: EdgeInsets.fromLTRB(12, 0, 12, 24),
      children: [
        _sectionTitle('폴더', action: '새 폴더', icon: Icons.create_new_folder_outlined, onAction: _addFolder),
        LayoutBuilder(
          builder: (BuildContext ctx, BoxConstraints box) {
            final columns = box.maxWidth >= 520 ? 3 : 2;
            final width = (box.maxWidth - (columns - 1) * 10) / columns;
            return Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final card in <Widget>[
                  _folderCard(
                    icon: Icons.folder_copy_outlined,
                    color: kPrimaryFg,
                    label: '전체 노트',
                    info: _folderInfo(_notes),
                    onTap: () => _selectFolder(_Folder.all),
                  ),
                  _folderCard(
                    icon: Icons.star,
                    color: kStar,
                    label: '즐겨찾기',
                    info: _folderInfo(_notes.where((Note n) => n.favorite)),
                    onTap: () => _selectFolder(_Folder.favorites),
                  ),
                  for (final s in _subjectList)
                    _folderCard(
                      icon: Icons.folder,
                      color: Color(s.color),
                      label: s.name,
                      info: _folderInfo(_notes.where((Note n) => n.subjectId == s.id)),
                      onTap: () => _selectFolder(_Folder.subject, subjectId: s.id),
                      onEdit: () => _editFolder(s),
                    ),
                  if (loose.isNotEmpty && _subjectList.isNotEmpty)
                    _folderCard(
                      icon: Icons.folder_off_outlined,
                      color: kMuted,
                      label: '미분류',
                      info: _folderInfo(loose),
                      onTap: () => _selectFolder(_Folder.noSubject),
                    ),
                  if (_trash.isNotEmpty)
                    _folderCard(
                      icon: Icons.delete_outline,
                      color: kMuted,
                      label: '휴지통',
                      info: '노트 ${_trash.length}개',
                      onTap: () => _selectFolder(_Folder.trash),
                    ),
                ])
                  SizedBox(width: width, child: card),
              ],
            );
          },
        ),
        if (_subjectList.isEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(4, 12, 4, 0),
            child: Text(
              '과목마다 폴더를 만들어 두면, 노트에 과목 이름이 나올 때 알아서 그 폴더에 들어갑니다.',
              style: TextStyle(fontSize: 13, color: kMuted, height: 1.5),
            ),
          ),
        _sectionTitle(
          '최근 노트',
          action: _notes.length > recent.length ? '전체 보기' : null,
          onAction: () => _selectFolder(_Folder.all),
        ),
        if (recent.isEmpty)
          Padding(
            padding: EdgeInsets.all(28),
            child: Text(
              '아직 노트가 없습니다.\n아래 가운데 버튼을 눌러 손으로 써 보세요.\n예) 담주 수 데구 과제',
              textAlign: TextAlign.center,
              style: TextStyle(color: kMuted, height: 1.6),
            ),
          ),
        for (final n in recent) _noteTile(n, ''),
      ],
    );
  }

  Widget _sectionTitle(String title, {String? action, IconData? icon, VoidCallback? onAction}) {
    return Padding(
      padding: EdgeInsets.fromLTRB(4, 14, 0, 6),
      child: Row(
        children: [
          Expanded(child: Text(title, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800))),
          if (action != null)
            TextButton.icon(
              onPressed: onAction,
              icon: Icon(icon ?? Icons.chevron_right, size: 18),
              label: Text(action),
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            ),
        ],
      ),
    );
  }

  Widget _folderCard({
    required IconData icon,
    required Color color,
    required String label,
    required String info,
    required VoidCallback onTap,
    VoidCallback? onEdit,
  }) {
    return Material(
      color: kCard,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onEdit, // 길게 눌러도 고칠 수 있다
        child: Padding(
          padding: EdgeInsets.fromLTRB(14, 12, 4, 12),
          child: Row(
            children: [
              Icon(icon, color: color, size: 30),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                    ),
                    SizedBox(height: 2),
                    Text(
                      info,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: kMuted),
                    ),
                  ],
                ),
              ),
              if (onEdit != null)
                IconButton(
                  tooltip: '폴더 고치기',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.more_vert, size: 20, color: kMuted),
                  onPressed: onEdit,
                )
              else
                SizedBox(width: 10),
            ],
          ),
        ),
      ),
    );
  }

  /// 좁은 화면에서 폴더 안에 들어갔을 때의 윗줄: 뒤로, 폴더 이름, 노트 수, 폴더 고치기
  Widget _buildFolderHeader(int count) {
    final subject = _folder == _Folder.subject ? _subjects[_folderSubject] : null;
    final searching = _folder == _Folder.home; // 첫 화면에서 검색 중
    return Padding(
      padding: EdgeInsets.fromLTRB(4, 0, 8, 2),
      child: Row(
        children: [
          if (searching)
            SizedBox(width: 12)
          else
            IconButton(
              tooltip: '폴더 목록으로',
              icon: Icon(Icons.arrow_back),
              onPressed: () => setState(_goHome),
            ),
          if (subject != null) ...[
            Icon(Icons.folder, color: Color(subject.color), size: 22),
            SizedBox(width: 8),
          ],
          Expanded(
            child: Text(
              searching ? '검색 결과 $count개' : '$_folderLabel  $count',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
            ),
          ),
          if (subject != null)
            IconButton(
              tooltip: '폴더 고치기',
              icon: Icon(Icons.edit_outlined, size: 20),
              onPressed: () => _editFolder(subject),
            ),
          if (_folder == _Folder.trash)
            TextButton(
              onPressed: () => _deleteForever(<int>[
                for (final n in _trash)
                  if (n.id != null) n.id!
              ]),
              child: Text('비우기', style: TextStyle(color: kRed)),
            ),
        ],
      ),
    );
  }

  Widget _buildTrashNotice() {
    return Container(
      width: double.infinity,
      margin: EdgeInsets.fromLTRB(12, 0, 12, 6),
      padding: EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(color: kSubtleBg, borderRadius: BorderRadius.circular(12)),
      child: Text(
        '휴지통의 노트는 넣은 날부터 $_trashDays일 뒤에 완전히 지워집니다. 눌러서 되살릴 수 있습니다.',
        style: TextStyle(fontSize: 12.5, color: kTextSoft, height: 1.4),
      ),
    );
  }

  /// 세로 폴더 목록(넓은 화면): 전체, 즐겨찾기, 폴더들, 미분류, 휴지통, 새 폴더
  Widget _buildFolderList() {
    final loose = _notes.where(_isLoose).length;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _folderTile(
          icon: Icon(Icons.folder_copy_outlined, size: 20, color: kPrimaryFg),
          label: '전체 노트',
          count: _notes.length,
          selected: _folder == _Folder.all || _folder == _Folder.home,
          onTap: () => _selectFolder(_Folder.all),
        ),
        _folderTile(
          icon: Icon(Icons.star, size: 20, color: kStar),
          label: '즐겨찾기',
          count: _notes.where((Note n) => n.favorite).length,
          selected: _folder == _Folder.favorites,
          onTap: () => _selectFolder(_Folder.favorites),
        ),
        for (final s in _subjectList)
          _folderTile(
            icon: Icon(Icons.folder, size: 20, color: Color(s.color)),
            label: s.name,
            count: _notes.where((Note n) => n.subjectId == s.id).length,
            selected: _folder == _Folder.subject && _folderSubject == s.id,
            onTap: () => _selectFolder(_Folder.subject, subjectId: s.id),
            onEdit: () => _editFolder(s),
          ),
        if (loose > 0 && _subjectList.isNotEmpty)
          _folderTile(
            icon: Icon(Icons.folder_off_outlined, size: 20, color: kMuted),
            label: '미분류',
            count: loose,
            selected: _folder == _Folder.noSubject,
            onTap: () => _selectFolder(_Folder.noSubject),
          ),
        if (_trash.isNotEmpty)
          _folderTile(
            icon: Icon(Icons.delete_outline, size: 20, color: kMuted),
            label: '휴지통',
            count: _trash.length,
            selected: _folder == _Folder.trash,
            onTap: () => _selectFolder(_Folder.trash),
          ),
        Divider(height: 1),
        _folderTile(
          icon: Icon(Icons.create_new_folder_outlined, size: 20, color: kPrimaryFg),
          label: '새 폴더',
          selected: false,
          onTap: _addFolder,
        ),
      ],
    );
  }

  Widget _folderTile({
    required Widget icon,
    required String label,
    int? count,
    required bool selected,
    required VoidCallback onTap,
    VoidCallback? onEdit,
  }) {
    return Material(
      color: selected ? kSelectedBg : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onLongPress: onEdit,
        child: Padding(
          padding: EdgeInsets.fromLTRB(14, 4, 4, 4),
          child: Row(
            children: [
              icon,
              SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14, fontWeight: selected ? FontWeight.w800 : FontWeight.w500),
                ),
              ),
              if (count != null) Text('$count', style: TextStyle(fontSize: 13, color: kMuted)),
              if (onEdit != null)
                IconButton(
                  tooltip: '폴더 고치기',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.more_vert, size: 18, color: kMuted),
                  onPressed: onEdit,
                )
              else
                SizedBox(width: 12, height: 40),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildList(List<Note> shown, String q) {
    if (_loading) return Center(child: CircularProgressIndicator());
    if (shown.isEmpty) {
      return Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text(
            q.isNotEmpty
                ? '"$q"이(가) 들어 있는 노트가 없습니다.'
                : (_folder == _Folder.subject
                    ? '이 폴더에는 아직 노트가 없습니다.\n노트를 길게 눌러 여기로 옮길 수 있습니다.'
                    : (_notes.isEmpty && _folder != _Folder.favorites
                        ? '아직 노트가 없습니다.\n아래 가운데 버튼을 눌러 손으로 써 보세요.\n예) 담주 수 데구 과제'
                        : '여기에는 노트가 없습니다.')),
            textAlign: TextAlign.center,
            style: TextStyle(color: kMuted, height: 1.6),
          ),
        ),
      );
    }
    if (_grid && _folder != _Folder.trash) return _buildGrid(shown);
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(12, 4, 12, 24),
      itemCount: shown.length,
      itemBuilder: (BuildContext ctx, int i) => _noteTile(shown[i], q),
    );
  }

  /// 검색어가 든 줄을, 검색어만 칠해서 보여 준다.
  Widget _matchText(String line, String q) {
    return Text.rich(
      TextSpan(
        children: [
          for (final (part, hit) in splitByQuery(line, q))
            TextSpan(
              text: part,
              style: hit ? TextStyle(fontWeight: FontWeight.w800, color: kText, backgroundColor: Color(0x66FFE100)) : null,
            ),
        ],
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }

  /// 목록의 노트 한 칸. 누르면 열고, 길게 누르면 고르기를 시작한다.
  Widget _noteTile(Note n, String q) {
    final inTrash = n.deletedAt != null;
    final subject = n.subjectId == null ? null : _subjects[n.subjectId];
    final count = n.id == null ? 0 : (_eventCounts[n.id] ?? 0);
    final picked = _selected.contains(n.id);
    final recCount = _recs[n.uid]?.length ?? 0;
    final spoken = q.isEmpty ? null : recMatch(_recs[n.uid], q);
    final hit = q.isEmpty ? null : (matchLine(n, q) ?? (spoken == null ? null : '녹음: $spoken'));
    final preview = n.subtitle; // 요약이 있으면 요약, 없으면 변환 텍스트 앞부분
    String stamp;
    if (inTrash) {
      final left = _trashDays - DateTime.now().difference(n.deletedAt!).inDays;
      stamp = '${left < 1 ? 1 : left}일 뒤 삭제';
    } else if (_sort == NoteSort.createdDesc || _sort == NoteSort.createdAsc) {
      // 만든 날짜순일 때는 그 기준이 되는 날짜를 보여 준다
      stamp = '만든 날 ${fmtStamp(n.createdAt)}';
    } else {
      stamp = fmtStamp(n.updatedAt);
    }
    final meta = '$stamp${subject == null ? '' : ' · ${subject.name}'}${recCount == 0 ? '' : ' · 녹음 $recCount'}';
    final Widget leading = _selecting
        ? SizedBox(
            width: 52,
            height: 52,
            child: Icon(
              picked ? Icons.check_circle : Icons.radio_button_unchecked,
              color: picked ? kPrimaryFg : kMuted,
              size: 28,
            ),
          )
        : (n.strokes.isEmpty
            ? CircleAvatar(
                radius: 26,
                backgroundColor: subject == null ? kNoSubject : Color(subject.color),
                child: Icon(Icons.notes, color: Colors.white, size: 22),
              )
            : InkThumbnail(strokes: previewStrokes(n)));
    return Card(
      elevation: 0,
      color: picked ? kSelectedBg : kCard,
      margin: EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        leading: leading,
        title: Text(
          n.title.isEmpty ? '(제목 없음)' : n.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: hit != null
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis), _matchText(hit, q)],
              )
            : Text(
                '$meta${preview.isEmpty ? '' : '\n$preview'}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
        isThreeLine: hit != null || preview.isNotEmpty,
        contentPadding: EdgeInsets.only(left: 12, right: 4),
        trailing: (_selecting || inTrash)
            ? SizedBox(width: 8)
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 공유 중인 노트(내가 공유했거나 공유받았거나)
                  if (SyncService.instance.isShared(n.uid))
                    Padding(
                      padding: EdgeInsets.only(right: 6),
                      child: Tooltip(
                        message: SyncService.instance.sharedWithMe(n.uid) != null ? '공유받은 노트' : '공유 중인 노트',
                        child: Icon(Icons.group, size: 18, color: kPrimaryFg),
                      ),
                    ),
                  if (count > 0)
                    Container(
                      padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: kGreen.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        '일정 $count',
                        style: TextStyle(color: kGreenDark, fontSize: 12, fontWeight: FontWeight.w700),
                      ),
                    ),
                  SizedBox(
                    width: 36,
                    child: IconButton(
                      tooltip: n.favorite ? '즐겨찾기 해제' : '즐겨찾기',
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        n.favorite ? Icons.star : Icons.star_border,
                        color: n.favorite ? kStar : kMuted,
                        size: 22,
                      ),
                      onPressed: () => _toggleFavorite(n),
                    ),
                  ),
                  SizedBox(
                    width: 36,
                    child: IconButton(
                      tooltip: '더 보기',
                      padding: EdgeInsets.zero,
                      icon: Icon(Icons.more_vert, color: kMuted, size: 20),
                      onPressed: () => _showMenu(n),
                    ),
                  ),
                ],
              ),
        onTap: () {
          if (_selecting) {
            _toggleSelected(n);
          } else if (inTrash) {
            _trashMenu(n);
          } else {
            _openNote(n);
          }
        },
        onLongPress: () => _toggleSelected(n), // 길게 누르면 여러 개 고르기
      ),
    );
  }

  /// 격자 보기: 필기 미리보기를 크게 보여 준다. 칸 너비는 화면에 맞춰 2칸 이상으로 나뉜다.
  Widget _buildGrid(List<Note> shown) {
    return GridView.builder(
      padding: EdgeInsets.fromLTRB(12, 4, 12, 24),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 220,
        mainAxisExtent: 206,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
      ),
      itemCount: shown.length,
      itemBuilder: (BuildContext ctx, int i) {
        final n = shown[i];
        final subject = n.subjectId == null ? null : _subjects[n.subjectId];
        final count = n.id == null ? 0 : (_eventCounts[n.id] ?? 0);
        final picked = _selected.contains(n.id);
        return Material(
          color: picked ? kSelectedBg : kCard,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => _selecting ? _toggleSelected(n) : _openNote(n),
            onLongPress: () => _toggleSelected(n),
            child: Padding(
              padding: EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    height: 104,
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: n.strokes.isEmpty
                              // 손글씨가 없는 노트는 글 앞부분을 종이 위에 보여 준다
                              ? Container(
                                  padding: EdgeInsets.all(8),
                                  decoration: BoxDecoration(
                                    color: kNotePaper,
                                    border: Border.all(color: kNoteRule),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    n.text,
                                    maxLines: 5,
                                    overflow: TextOverflow.fade,
                                    style: TextStyle(fontSize: 11, height: 1.4, color: kNoteInk),
                                  ),
                                )
                              : LayoutBuilder(
                                  builder: (BuildContext c, BoxConstraints box) =>
                                      InkThumbnail(strokes: previewStrokes(n), width: box.maxWidth, size: 104),
                                ),
                        ),
                        Positioned(
                          right: 0,
                          top: 0,
                          child: _selecting
                              ? Padding(
                                  padding: EdgeInsets.all(6),
                                  child: Icon(
                                    picked ? Icons.check_circle : Icons.radio_button_unchecked,
                                    color: picked ? kNavy : kLightMuted,
                                    size: 22,
                                  ),
                                )
                              : IconButton(
                                  tooltip: n.favorite ? '즐겨찾기 해제' : '즐겨찾기',
                                  visualDensity: VisualDensity.compact,
                                  icon: Icon(
                                    n.favorite ? Icons.star : Icons.star_border,
                                    color: n.favorite ? kStar : kLightMuted,
                                    size: 20,
                                  ),
                                  onPressed: () => _toggleFavorite(n),
                                ),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          n.title.isEmpty ? '(제목 없음)' : n.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (!_selecting)
                        InkWell(
                          customBorder: CircleBorder(),
                          onTap: () => _showMenu(n),
                          child: Padding(
                            padding: EdgeInsets.all(2),
                            child: Icon(Icons.more_vert, size: 18, color: kMuted, semanticLabel: '더 보기'),
                          ),
                        ),
                    ],
                  ),
                  SizedBox(height: 2),
                  Text(
                    '${fmtRecent(n.updatedAt, DateTime.now())}${subject == null ? '' : ' · ${subject.name}'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: kMuted),
                  ),
                  if (count > 0)
                    Padding(
                      padding: EdgeInsets.only(top: 4),
                      child: Text(
                        '일정 $count',
                        style: TextStyle(color: kGreenDark, fontSize: 11, fontWeight: FontWeight.w700),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
