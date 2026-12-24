// 로그인 토큰과 AI 키처럼 남이 보면 안 되는 값을 두는 곳.
//
// 안드로이드의 키 저장소(Keystore)로 암호화해 둔다. 예전 버전은 이 값들을 앱 DB에 그대로 적어 두었으므로,
// 처음 읽을 때 금고로 옮기고 DB에서는 지운다. 금고를 쓸 수 없는 기기에서는 예전 방식(DB)으로 계속 쓴다(앱이 멈추지 않게).
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../db/app_database.dart';

class SecretStore {
  SecretStore._();
  static const FlutterSecureStorage _vault = FlutterSecureStorage();
  static final Map<String, String> _cache = <String, String>{};

  static Future<String> read(String key) async {
    final cached = _cache[key];
    if (cached != null) return cached;
    final db = AppDatabase.instance;
    final legacy = (await db.getSetting(key)) ?? '';
    try {
      if (legacy.isNotEmpty) {
        // 예전 버전이 DB에 둔 값: 금고로 옮긴 것을 확인한 뒤에만 DB에서 지운다
        await _vault.write(key: key, value: legacy);
        if (await _vault.read(key: key) == legacy) await db.setSetting(key, '');
        return _cache[key] = legacy;
      }
      return _cache[key] = (await _vault.read(key: key)) ?? '';
    } catch (e) {
      // 금고가 깨졌거나(다른 기기에서 복원한 경우 등) 쓸 수 없는 기기
      debugPrint('보안 저장소 읽기 실패($key): ${e.runtimeType}');
      return _cache[key] = legacy;
    }
  }

  static Future<void> write(String key, String value) async {
    _cache[key] = value;
    final db = AppDatabase.instance;
    try {
      if (value.isEmpty) {
        await _vault.delete(key: key);
      } else {
        await _vault.write(key: key, value: value);
      }
      await db.setSetting(key, '');
    } catch (e) {
      debugPrint('보안 저장소 쓰기 실패($key): ${e.runtimeType}');
      await db.setSetting(key, value); // 금고를 못 쓰면 예전 방식으로라도 저장한다
    }
  }
}
