// 앱에서 난 오류를 최근 것 몇 개만 기기에 적어 둔다. 밖으로 보내지 않는다.
// 설정의 "문제 보고 내용 복사"로 사용자가 직접 복사해 전달할 때만 나간다(키·토큰·이메일은 가린다).
import 'dart:convert';
import 'dart:io';

import '../db/app_database.dart';
import '../util/scrub.dart';
import '../version.dart';

class ErrorLog {
  ErrorLog._();
  static const int _max = 20;
  static final List<String> _items = <String>[];
  static bool _loaded = false;
  static bool _saving = false;

  static Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = await AppDatabase.instance.getSetting('error_log');
      if (raw != null && raw.isNotEmpty) {
        final old = <String>[for (final v in jsonDecode(raw) as List) '$v'];
        _items.insertAll(0, old);
      }
    } catch (_) {
      // 예전 기록을 못 읽어도 새 기록은 남긴다
    }
  }

  /// 오류 하나를 적는다. 여기서 다시 오류가 나도 앱에 영향을 주지 않는다.
  static Future<void> add(Object error, [StackTrace? stack]) async {
    try {
      await _load();
      final lines = '${stack ?? ''}'.split('\n').where((String l) => l.trim().isNotEmpty).take(6).join('\n');
      final entry = scrubSecrets('${DateTime.now().toIso8601String().substring(0, 19)} $error${lines.isEmpty ? '' : '\n$lines'}', max: 900);
      // 같은 오류가 연달아 나면(화면을 그릴 때마다 등) 한 번만 적는다
      if (_items.isNotEmpty && _items.last.substring(19 < _items.last.length ? 19 : 0) == entry.substring(19 < entry.length ? 19 : 0)) return;
      _items.add(entry);
      while (_items.length > _max) {
        _items.removeAt(0);
      }
      if (_saving) return;
      _saving = true;
      try {
        await AppDatabase.instance.setSetting('error_log', jsonEncode(_items));
      } finally {
        _saving = false;
      }
    } catch (_) {
      // 적지 못하면 그만이다
    }
  }

  static Future<int> count() async {
    await _load();
    return _items.length;
  }

  static Future<void> clear() async {
    _items.clear();
    await AppDatabase.instance.setSetting('error_log', '');
  }

  /// 사용자가 복사해 보낼 글: 앱 버전, 기기의 안드로이드 버전, 최근 오류.
  static Future<String> report({String extra = ''}) async {
    await _load();
    final b = StringBuffer()
      ..writeln('잉크픽 $kAppVersion')
      ..writeln('기기: ${Platform.operatingSystem} ${scrubSecrets(Platform.operatingSystemVersion, max: 120)}');
    if (extra.isNotEmpty) b.writeln(extra);
    b.writeln('최근 오류 ${_items.length}개${_items.isEmpty ? '' : ':'}');
    for (final e in _items.reversed) {
      b
        ..writeln('---')
        ..writeln(e);
    }
    return b.toString();
  }
}
