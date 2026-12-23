import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpick/util/app_update.dart';
import 'package:inkpick/version.dart';

void main() {
  group('앱 업데이트', () {
    test('버전 비교', () {
      expect(isNewer('1.12.0', '1.11.0'), isTrue);
      expect(isNewer('1.11.1', '1.11.0'), isTrue);
      expect(isNewer('2.0.0', '1.99.99'), isTrue);
      expect(isNewer('v1.12.0', '1.11.0'), isTrue);
      expect(isNewer('1.11.0', '1.11.0'), isFalse);
      expect(isNewer('1.9.9', '1.10.0'), isFalse); // 글자가 아니라 숫자로 견준다
      expect(isNewer('', '1.11.0'), isFalse);
      expect(isNewer('최신', '1.11.0'), isFalse);
    });

    test('설치 파일은 우리 저장소의 릴리스에서만 받는다', () {
      expect(isTrustedApkUrl('https://github.com/dillon71509939/inkpick/releases/download/v1.12.0/inkpick-v1.12.0-nokey.apk'), isTrue);
      expect(isTrustedApkUrl('http://github.com/dillon71509939/inkpick/releases/download/v1.12.0/a.apk'), isFalse);
      expect(isTrustedApkUrl('https://github.com/someone/else/releases/download/v9/a.apk'), isFalse);
      expect(isTrustedApkUrl('https://github.com.evil.example/dillon71509939/inkpick/releases/download/v1/a.apk'), isFalse);
      expect(isTrustedApkUrl('https://github.com/dillon71509939/inkpick/releases/download/../../../x/a.apk'), isFalse);
      expect(isTrustedApkUrl('https://github.com/dillon71509939/inkpick/releases/download/v1/a.zip'), isFalse);
      expect(isTrustedApkUrl('https://github.com/dillon71509939/inkpick/releases/download/v1/a.apk?x=1'), isFalse);
      expect(isTrustedDownloadHost('release-assets.githubusercontent.com'), isTrue);
      expect(isTrustedDownloadHost('objects.githubusercontent.com'), isTrue);
      expect(isTrustedDownloadHost('githubusercontent.com.evil.example'), isFalse);
      expect(megabytes(112130236), '107MB');
      // 비공개 저장소: 우리 서버의 정해진 주소
      expect(isTrustedApkUrl('/api/app/apk/1.12.1'), isTrue);
      expect(isTrustedApkUrl('/api/app/apk/../../x'), isFalse);
      expect(isTrustedApkUrl('//evil.example/api/app/apk/1.12.1'), isFalse);
      expect(resolveApkUrl('/api/app/apk/1.12.1', 'https://memo.eskr.co.kr').toString(), 'https://memo.eskr.co.kr/api/app/apk/1.12.1');
      expect(isTrustedDownloadHost('memo.eskr.co.kr', server: 'memo.eskr.co.kr'), isTrue);
      expect(isTrustedDownloadHost('memo.eskr.co.kr'), isFalse);
    });

    test('앱 안의 버전이 pubspec과 같다', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final m = RegExp(r'^version:\s*(\d+\.\d+\.\d+)\+', multiLine: true).firstMatch(pubspec)!;
      expect(kAppVersion, m.group(1));
    });
  });
}
