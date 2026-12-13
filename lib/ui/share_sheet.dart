// 노트 공유 창.
//
// 주인에게는: 초대 링크 켜고 끄기(권한, 복사, 새 링크), 이메일로 초대, 같이 쓰는 사람 목록(권한 바꾸기, 내보내기)
// 공유받은 사람에게는: 누구의 노트인지, 내 권한, 같이 쓰는 사람 목록, 나가기
//
// 서버와 말하는 일은 모두 SyncService가 한다. 여기서는 결과(ShareInfo)를 그리기만 한다.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../models/models.dart';
import '../services/sync_service.dart';
import 'theme.dart';

/// 공유 창을 연다. 공유받은 노트에서 "나가기"를 눌렀으면 true를 돌려준다(필기 화면이 닫히게).
Future<bool> showShareSheet(BuildContext context, Note note) async {
  final left = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: kCard,
    builder: (BuildContext ctx) => Padding(
      // 키보드가 올라오면 그만큼 위로
      padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
      child: _ShareSheet(note: note),
    ),
  );
  return left == true;
}

class _ShareSheet extends StatefulWidget {
  final Note note;
  const _ShareSheet({required this.note});

  @override
  State<_ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends State<_ShareSheet> {
  final SyncService _sync = SyncService.instance;
  final TextEditingController _email = TextEditingController();
  ShareInfo? _info;
  String? _error;
  bool _busy = true;
  String _inviteRole = 'edit';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  /// 서버에 한 가지를 시키고, 돌아온 공유 설정으로 화면을 바꾼다.
  Future<void> _do(Future<ShareInfo> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final info = await action();
      if (!mounted) return;
      setState(() => _info = info);
    } on SyncHttpException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = '서버에 연결하지 못했습니다.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _load() async {
    // 방금 만든 노트면 서버에 올라간 뒤에야 공유할 수 있다
    await _sync.sync();
    await _do(() => _sync.shareInfo(widget.note.uid));
  }

  Future<void> _copy(String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('초대 링크를 복사했습니다.'), duration: Duration(seconds: 2)),
    );
  }

  Future<void> _invite() async {
    final email = _email.text.trim();
    if (email.isEmpty) return;
    await _do(() => _sync.invite(widget.note.uid, email, _inviteRole));
    if (_error == null) _email.clear();
  }

  Future<void> _leave() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: Text('노트에서 나가기'),
        content: Text('내 목록에서 사라집니다. 주인의 노트는 그대로 남습니다.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text('취소')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text('나가기')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await _sync.leave(widget.note.uid);
      if (mounted) Navigator.of(context).pop(true);
    } on SyncHttpException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = '서버에 연결하지 못했습니다.');
    }
  }

  Widget _roleMenu(String value, ValueChanged<String> onChanged) => DropdownButton<String>(
        value: value,
        underline: SizedBox.shrink(),
        items: [
          DropdownMenuItem<String>(value: 'edit', child: Text('편집')),
          DropdownMenuItem<String>(value: 'view', child: Text('보기만')),
        ],
        onChanged: _busy ? null : (String? v) => v == null ? null : onChanged(v),
      );

  Widget _heading(String text) => Padding(
        padding: EdgeInsets.only(top: 14, bottom: 4),
        child: Text(text, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: kMuted)),
      );

  @override
  Widget build(BuildContext context) {
    final info = _info;
    final uid = widget.note.uid;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(18, 0, 18, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text('노트 공유', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
                if (_busy) SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.5)),
              ],
            ),
            if (_error != null)
              Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(_error!, style: TextStyle(color: kRed, fontSize: 13)),
              ),
            if (info == null && !_busy && _error == null) Text('공유 설정을 불러오지 못했습니다.'),
            if (info != null && info.isOwner) ...[
              _heading('링크로 초대'),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('링크가 있는 사람은 들어올 수 있음'),
                subtitle: Text('구글 계정으로 로그인해야 들어옵니다'),
                value: info.linkOn,
                onChanged: _busy ? null : (bool v) => _do(() => _sync.setLink(uid, on: v, role: info.linkRole)),
              ),
              if (info.linkOn) ...[
                Row(
                  children: [
                    Expanded(child: Text('들어온 사람의 권한')),
                    _roleMenu(info.linkRole, (String v) => _do(() => _sync.setLink(uid, on: true, role: v))),
                  ],
                ),
                Container(
                  width: double.infinity,
                  padding: EdgeInsets.all(10),
                  decoration: BoxDecoration(color: kSubtleBg, borderRadius: BorderRadius.circular(10), border: Border.all(color: kRule)),
                  child: SelectableText(info.linkUrl, style: TextStyle(fontSize: 12.5)),
                ),
                SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton.icon(
                      icon: Icon(Icons.copy, size: 18),
                      label: Text('링크 복사'),
                      onPressed: () => _copy(info.linkUrl),
                    ),
                    OutlinedButton.icon(
                      icon: Icon(Icons.ios_share, size: 18),
                      label: Text('보내기'),
                      onPressed: () => SharePlus.instance.share(ShareParams(text: info.linkUrl)),
                    ),
                    TextButton(
                      onPressed: _busy ? null : () => _do(() => _sync.setLink(uid, on: true, renew: true)),
                      child: Text('새 링크'),
                    ),
                  ],
                ),
                Text('새 링크를 만들면 예전 링크로는 더 들어올 수 없습니다. 이미 들어온 사람은 그대로입니다.',
                    style: TextStyle(fontSize: 12, color: kMuted)),
              ],
              _heading('이메일로 초대'),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _email,
                      keyboardType: TextInputType.emailAddress,
                      autocorrect: false,
                      decoration: InputDecoration(hintText: '구글 계정 이메일', isDense: true),
                      onSubmitted: (_) => _invite(),
                    ),
                  ),
                  SizedBox(width: 8),
                  _roleMenu(_inviteRole, (String v) => setState(() => _inviteRole = v)),
                  SizedBox(width: 4),
                  FilledButton(onPressed: _busy ? null : _invite, child: Text('초대')),
                ],
              ),
              Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text('메일은 보내지 않습니다. 그 이메일의 구글 계정으로 로그인하면 노트 목록에 나타납니다.',
                    style: TextStyle(fontSize: 12, color: kMuted)),
              ),
            ],
            if (info != null && !info.isOwner) ...[
              SizedBox(height: 8),
              Text('${info.ownerName.isNotEmpty ? info.ownerName : info.ownerEmail}님의 노트입니다. '
                  '내 권한: ${info.role == 'view' ? '보기만' : '편집'}'),
              SizedBox(height: 6),
              OutlinedButton(
                style: OutlinedButton.styleFrom(foregroundColor: kRed),
                onPressed: _leave,
                child: Text('이 노트에서 나가기'),
              ),
            ],
            if (info != null) ...[
              _heading('같이 쓰는 사람'),
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(info.ownerName.isNotEmpty ? info.ownerName : info.ownerEmail),
                subtitle: Text('${info.ownerEmail} · 주인'),
              ),
              for (final m in info.members)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Text(m.name.isNotEmpty ? m.name : m.email),
                  subtitle: Text(
                    '${m.email}${m.joined ? '' : ' · 아직 로그인한 적 없음'}'
                    '${info.isOwner ? '' : ' · ${m.role == 'view' ? '보기만' : '편집'}'}',
                  ),
                  trailing: !info.isOwner
                      ? null
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _roleMenu(m.role, (String v) => _do(() => _sync.invite(uid, m.email, v))),
                            IconButton(
                              tooltip: '내보내기',
                              icon: Icon(Icons.person_remove_outlined, color: kRed),
                              onPressed: _busy ? null : () => _do(() => _sync.removeMember(uid, m.email)),
                            ),
                          ],
                        ),
                ),
              if (info.members.isEmpty)
                Text('아직 같이 쓰는 사람이 없습니다.', style: TextStyle(fontSize: 13, color: kMuted)),
            ],
          ],
        ),
      ),
    );
  }
}
