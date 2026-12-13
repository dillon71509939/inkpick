// 공유 테스트: 초대 링크 읽기, 서버가 준 공유 설정 읽기, 공유받은 노트의 권한.
// (서버 쪽 동작은 server/test/server.test.js에서 실제 서버를 띄워 시험한다.)
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpick/services/sync_service.dart';

void main() {
  group('공유', () {
    test('초대 링크에서 토큰 꺼내기', () {
      expect(joinTokenOf('https://memo.eskr.co.kr/?join=abcDEF_123-xyz456789'), 'abcDEF_123-xyz456789');
      expect(joinTokenOf('  https://memo.eskr.co.kr/?join=abcDEF_123-xyz456789&x=1  '), 'abcDEF_123-xyz456789');
      expect(joinTokenOf('https://memo.eskr.co.kr/?join=abcDEF_123-xyz456789#top'), 'abcDEF_123-xyz456789');
      expect(joinTokenOf('abcDEF_123-xyz456789'), 'abcDEF_123-xyz456789'); // 글자만 붙여 넣어도 된다
      expect(joinTokenOf('링크: https://memo.eskr.co.kr/?join=abcDEF_123-xyz456789 들어와'), 'abcDEF_123-xyz456789');
    });
    test('공유 설정 읽기', () {
      final info = ShareInfo.fromJson(<String, dynamic>{
        'role': 'owner',
        'owner': <String, dynamic>{'name': '딜론', 'email': 'a@example.com'},
        'link': <String, dynamic>{'on': true, 'role': 'view', 'token': 'tok12345678901234567'},
        'members': <Object?>[
          <String, dynamic>{'email': 'b@example.com', 'name': '', 'role': 'edit', 'via': 'invite', 'joined': false},
        ],
      });
      expect(info.isOwner, isTrue);
      expect(info.linkOn, isTrue);
      expect(info.linkRole, 'view');
      expect(info.linkUrl.endsWith('/?join=tok12345678901234567'), isTrue);
      expect(info.members.single.email, 'b@example.com');
      expect(info.members.single.joined, isFalse);
      expect(info.members.single.pending, isFalse);
      // 공유받은 사람에게는 링크 글자가 오지 않는다
      final guest = ShareInfo.fromJson(<String, dynamic>{
        'role': 'view',
        'owner': <String, dynamic>{'name': '', 'email': 'a@example.com'},
        'link': <String, dynamic>{'on': true, 'role': 'view'},
        'members': <Object?>[],
      });
      expect(guest.isOwner, isFalse);
      expect(guest.linkUrl, '');
    });
    test('받은 초대 읽기', () {
      final i = Invite.fromJson(<String, dynamic>{
        'noteId': 'n1',
        'role': 'view',
        'title': '팀 회의',
        'owner': <String, dynamic>{'name': '', 'email': 'a@example.com'},
      });
      expect(i.noteId, 'n1');
      expect(i.title, '팀 회의');
      expect(i.role, 'view');
      expect(i.owner, 'a@example.com'); // 이름이 없으면 이메일
    });
    test('공유받은 노트의 권한', () {
      expect(const SharedNote(role: 'view', ownerName: '', ownerEmail: 'a@example.com').canEdit, isFalse);
      expect(const SharedNote(role: 'edit', ownerName: '딜론', ownerEmail: 'a@example.com').canEdit, isTrue);
      expect(const SharedNote(role: 'edit', ownerName: '', ownerEmail: 'a@example.com').owner, 'a@example.com');
      final back = SharedNote.fromJson(const SharedNote(role: 'view', ownerName: '딜론', ownerEmail: 'a@example.com').toJson());
      expect(back.role, 'view');
      expect(back.owner, '딜론');
    });
  });
}
