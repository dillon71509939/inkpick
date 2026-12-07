// 기기 캘린더 연동 (device_calendar_plus). 알림은 OS 캘린더가 울린다.
// 권한이 없거나 캘린더가 없어도 앱은 계속 동작한다(앱 안 플래너에만 저장).
//
// 필기 중에는 권한 창을 띄우지 않는다(prompt=false). 권한은 온보딩·설정·플래너에서 사용자가 누를 때만 묻는다.
import 'package:device_calendar_plus/device_calendar_plus.dart' as dc;

import '../models/models.dart';

class CalendarService {
  CalendarService._();
  static final CalendarService instance = CalendarService._();

  /// 마지막 실패 사유(없으면 null)
  String? lastError;

  bool _canWrite(dc.CalendarPermissionStatus s) =>
      s == dc.CalendarPermissionStatus.granted || s == dc.CalendarPermissionStatus.writeOnly;

  /// 권한이 이미 있는가(창을 띄우지 않는다)
  Future<bool> hasPermission() async {
    try {
      return _canWrite(await dc.DeviceCalendar.instance.hasPermissions());
    } catch (e) {
      lastError = '$e';
      return false;
    }
  }

  /// 권한을 요청한다(필요하면 시스템 창이 뜬다)
  Future<bool> requestPermission() async {
    try {
      if (_canWrite(await dc.DeviceCalendar.instance.hasPermissions())) return true;
      if (_canWrite(await dc.DeviceCalendar.instance.requestPermissions())) return true;
      lastError = '캘린더 권한이 없습니다';
      return false;
    } catch (e) {
      lastError = '$e';
      return false;
    }
  }

  // 시간이 없는 일정은 오전 9시로 넣는다
  DateTime _start(ScheduleEvent e) => e.hasTime ? e.date : DateTime(e.date.year, e.date.month, e.date.day, 9);

  String? _description(ScheduleEvent e) => e.sourceLine.isEmpty ? null : '필기 원문: ${e.sourceLine}';

  /// 기본 캘린더에 일정을 만든다. 성공하면 캘린더 쪽 일정 id, 실패하면 null.
  /// [prompt]가 false면 권한이 없을 때 창을 띄우지 않고 그냥 null을 돌려준다.
  Future<String?> add(ScheduleEvent e, {bool prompt = false}) async {
    final ok = prompt ? await requestPermission() : await hasPermission();
    if (!ok) {
      lastError ??= '캘린더 권한이 없습니다';
      return null;
    }
    try {
      final start = _start(e);
      final id = await dc.DeviceCalendar.instance.createEvent(
        title: e.title.trim().isEmpty ? '일정' : e.title.trim(),
        startDate: start,
        endDate: start.add(const Duration(hours: 1)),
        description: _description(e),
        reminders: const [Duration(days: 1), Duration(hours: 1)], // 하루 전, 1시간 전
      );
      lastError = null;
      return id;
    } catch (err) {
      lastError = '$err';
      return null;
    }
  }

  /// 이미 등록한 캘린더 일정의 제목·시각을 고친다. 실패하면 false.
  Future<bool> update(ScheduleEvent e) async {
    final id = e.calendarEventId;
    if (id == null) return false;
    if (!await hasPermission()) return false;
    try {
      final start = _start(e);
      await dc.DeviceCalendar.instance.updateEvent(
        instanceId: id,
        title: e.title.trim().isEmpty ? '일정' : e.title.trim(),
        startDate: start,
        endDate: start.add(const Duration(hours: 1)),
      );
      lastError = null;
      return true;
    } catch (err) {
      lastError = '$err';
      return false;
    }
  }

  Future<void> remove(String calendarEventId) async {
    if (!await hasPermission()) return;
    try {
      await dc.DeviceCalendar.instance.deleteEvent(instanceId: calendarEventId);
    } catch (err) {
      lastError = '$err';
    }
  }
}
