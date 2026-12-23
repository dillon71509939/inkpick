// 새 버전 확인에 쓰는 계산(화면·통신과 무관한 순수 함수).

/// "1.12.0" → [1, 12, 0]. 모양이 다르면 null.
List<int>? parseVersion(String v) {
  final m = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)').firstMatch(v.trim());
  if (m == null) return null;
  return <int>[int.parse(m.group(1)!), int.parse(m.group(2)!), int.parse(m.group(3)!)];
}

/// [latest]가 [current]보다 새 버전인가. 읽을 수 없는 값이면 false(괜히 알리지 않는다).
bool isNewer(String latest, String current) {
  final a = parseVersion(latest), b = parseVersion(current);
  if (a == null || b == null) return false;
  for (var i = 0; i < 3; i++) {
    if (a[i] != b[i]) return a[i] > b[i];
  }
  return false;
}

/// 설치 파일을 받아도 되는 주소인가: 우리 저장소의 릴리스 파일(https, .apk)만 받는다.
/// 서버가 잘못된 주소를 알려 주더라도 다른 곳의 파일은 받지 않게 앱에서도 한 번 더 본다.
/// 저장소가 비공개일 때는 우리 서버가 파일을 건네므로, 서버의 정해진 주소("/api/app/apk/버전")도 받는다.
bool isTrustedApkUrl(String url, {String repo = 'dillon71509939/inkpick'}) {
  if (RegExp(r'^/api/app/apk/\d+\.\d+\.\d+$').hasMatch(url)) return true;
  final u = Uri.tryParse(url);
  if (u == null || u.scheme != 'https' || u.host != 'github.com' || u.hasQuery || u.hasFragment) return false;
  if (u.path.contains('..')) return false;
  return u.path.startsWith('/$repo/releases/download/') && u.path.toLowerCase().endsWith('.apk');
}

/// 받는 도중에 옮겨 가도 되는 주소인가(깃허브가 파일 저장소로 넘겨 준다).
bool isTrustedDownloadHost(String host, {String server = ''}) =>
    (server.isNotEmpty && host == server) ||
    host == 'github.com' || host.endsWith('.githubusercontent.com') || host.endsWith('.github.com');

/// 12345678 → "11.8MB"
String megabytes(int bytes) => '${(bytes / 1048576).toStringAsFixed(bytes < 10485760 ? 1 : 0)}MB';

/// 서버가 알려 준 주소를 실제로 받을 주소로 바꾼다("/api/…"처럼 서버 안의 주소면 서버 주소를 앞에 붙인다).
Uri resolveApkUrl(String url, String serverBase) => url.startsWith('/') ? Uri.parse('$serverBase$url') : Uri.parse(url);
