// 앱 안에서 새 버전을 확인하고, 받아서, 설치 화면을 띄운다.
//
// 새 버전이 있는지는 우리 서버에 묻는다(서버가 저장소의 최신 릴리스를 읽어 둔다).
// 설치 파일은 저장소의 릴리스에서 직접 받는다. 다른 곳의 파일은 받지 않는다.
// 마지막 "설치"는 안드로이드가 사용자에게 직접 묻는다(앱이 몰래 설치할 수는 없다).
// 같은 서명으로 만든 파일만 덮어 설치되므로, 남이 만든 파일로는 바뀌지 않는다.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:open_filex/open_filex.dart';
import 'package:sqflite/sqflite.dart';

import '../db/app_database.dart';
import '../sync/sync_config.dart';
import '../util/app_update.dart';
import '../version.dart';

class UpdateInfo {
  final String version;
  final String url;
  final int size;
  final String notes;
  const UpdateInfo(this.version, this.url, this.size, this.notes);
}

class UpdateService {
  UpdateService._();
  static final UpdateService instance = UpdateService._();

  /// 받을 수 있는 새 버전(없으면 null).
  final ValueNotifier<UpdateInfo?> available = ValueNotifier<UpdateInfo?>(null);

  /// 받는 중이면 0~1, 아니면 null.
  final ValueNotifier<double?> progress = ValueNotifier<double?>(null);

  DateTime? _checkedAt;
  bool _busy = false;

  /// 새 버전이 있는지 본다. [force]가 아니면 6시간에 한 번만 묻는다. 물어봤으면 true.
  Future<bool> check({bool force = false}) async {
    final last = _checkedAt;
    if (!force && last != null && DateTime.now().difference(last) < const Duration(hours: 6)) return true;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(Uri.parse('$kSyncServer/api/app/latest'));
      final res = await req.close().timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return false;
      final json = jsonDecode(await res.transform(utf8.decoder).join());
      if (json is! Map) return false;
      _checkedAt = DateTime.now();
      final version = '${json['version'] ?? ''}';
      final url = '${json['url'] ?? ''}';
      if (isNewer(version, kAppVersion) && isTrustedApkUrl(url)) {
        available.value = UpdateInfo(version, url, (json['size'] as num?)?.toInt() ?? 0, '${json['notes'] ?? ''}');
      } else {
        available.value = null;
        unawaited(_cleanup()); // 최신이면 예전에 받아 둔 설치 파일을 치운다
      }
      return true;
    } catch (e) {
      debugPrint('새 버전 확인 실패: $e');
      return false;
    } finally {
      client.close();
    }
  }

  /// "나중에"를 누른 버전인가(홈의 알림을 다시 띄우지 않는다. 설정에서는 계속 보인다).
  Future<bool> skipped(String version) async => (await AppDatabase.instance.getSetting('update_skip')) == version;
  Future<void> skip(String version) => AppDatabase.instance.setSetting('update_skip', version);

  /// 설치 파일을 두는 곳: 앱의 임시 폴더(다른 앱은 볼 수 없고, 설치 화면에만 넘겨 준다).
  Future<File> _apkFile() async {
    final base = File(await getDatabasesPath()).parent.path; // …/databases 의 윗 폴더
    final dir = Directory('$base/cache');
    if (!await dir.exists()) await dir.create(recursive: true);
    return File('${dir.path}/inkpick-update.apk');
  }

  Future<void> _cleanup() async {
    try {
      final f = await _apkFile();
      if (await f.exists()) await f.delete();
      final part = File('${f.path}.part');
      if (await part.exists()) await part.delete();
    } catch (_) {
      // 못 지워도 다음에 덮어쓴다
    }
  }

  /// 새 버전을 받아 설치 화면을 띄운다. 안 되면 이유를 돌려준다(되면 null).
  Future<String?> downloadAndInstall() async {
    final info = available.value;
    if (info == null) return '새 버전이 없습니다.';
    if (_busy) return null;
    if (!isTrustedApkUrl(info.url)) return '받는 주소가 올바르지 않습니다.';
    _busy = true;
    progress.value = 0;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final file = await _apkFile();
      final part = File('${file.path}.part');
      // 이미 다 받아 둔 파일이 있으면 다시 받지 않는다
      final have = info.size > 0 && await file.exists() && await file.length() == info.size;
      if (!have) {
        // 옮겨 가는 주소를 하나씩 따라가며 믿을 수 있는 곳인지 본다
        var uri = resolveApkUrl(info.url, kSyncServer);
        final serverHost = Uri.parse(kSyncServer).host;
        HttpClientResponse? res;
        for (var hop = 0; hop < 5; hop++) {
          if (uri.scheme != 'https' || !isTrustedDownloadHost(uri.host, server: serverHost)) return '받는 주소가 올바르지 않습니다.';
          final req = await client.getUrl(uri);
          req.followRedirects = false;
          final r = await req.close().timeout(const Duration(seconds: 30));
          if (r.isRedirect) {
            final next = r.headers.value(HttpHeaders.locationHeader);
            await r.drain<void>();
            if (next == null) return '받지 못했습니다.';
            uri = uri.resolve(next);
            continue;
          }
          res = r;
          break;
        }
        if (res == null || res.statusCode != 200) return '받지 못했습니다. 잠시 뒤에 다시 해 주세요.';
        final total = res.contentLength > 0 ? res.contentLength : info.size;
        if (total > 400 * 1048576) return '파일이 너무 큽니다.';
        final sink = part.openWrite();
        var got = 0;
        try {
          await for (final chunk in res.timeout(const Duration(seconds: 60))) {
            got += chunk.length;
            if (got > 400 * 1048576) throw const FileSystemException('too large');
            sink.add(chunk);
            if (total > 0) progress.value = (got / total).clamp(0.0, 1.0);
          }
        } finally {
          await sink.close();
        }
        if (info.size > 0 && got != info.size) {
          await part.delete();
          return '받다가 끊겼습니다. 다시 해 주세요.';
        }
        if (await file.exists()) await file.delete();
        await part.rename(file.path);
      }
      progress.value = 1;
      final result = await OpenFilex.open(file.path, type: 'application/vnd.android.package-archive');
      if (result.type != ResultType.done) {
        debugPrint('설치 화면 열기 실패: ${result.type} ${result.message}');
        if (result.type == ResultType.permissionDenied) return '"출처를 알 수 없는 앱 설치"를 잉크픽에 허용한 뒤 다시 눌러 주세요.';
        return '설치 화면을 열지 못했습니다.';
      }
      return null;
    } catch (e) {
      debugPrint('업데이트 받기 실패: $e');
      return '받지 못했습니다. 인터넷을 확인하고 다시 해 주세요.';
    } finally {
      client.close();
      progress.value = null;
      _busy = false;
    }
  }
}
