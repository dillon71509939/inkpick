// 동기화가 붙는 곳. 둘 다 비밀값이 아니다(웹페이지에서도 그대로 보이는 값이다).

/// 동기화 서버 주소
const String kSyncServer = 'https://memo.eskr.co.kr';

/// 구글 로그인의 "웹 애플리케이션" 클라이언트 ID.
/// 앱은 이 ID 앞으로 발급된 신분증(ID 토큰)을 구글에서 받아 서버에 내고, 서버는 자기 앞으로 온 것인지 이 값으로 확인한다.
/// 안드로이드용 클라이언트 ID(앱 이름 + 서명 지문으로 등록하는 것)는 구글 콘솔에만 있으면 되고 앱 코드에는 적지 않는다.
const String kGoogleServerClientId = '836890169368-u6lv63fc2er4c7c1277nhd3iubjksskb.apps.googleusercontent.com';
