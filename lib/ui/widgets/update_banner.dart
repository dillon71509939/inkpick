// 새 버전 알림 띠와 업데이트 창. 홈과 설정이 같이 쓴다.
import 'package:flutter/material.dart';

import '../../services/update_service.dart';
import '../../util/app_update.dart';
import '../../version.dart';
import '../theme.dart';

/// 새 버전이 있으면 보이는 띠. "나중에"를 누른 버전은 다시 띄우지 않는다.
class UpdateBanner extends StatefulWidget {
  const UpdateBanner({super.key});

  @override
  State<UpdateBanner> createState() => _UpdateBannerState();
}

class _UpdateBannerState extends State<UpdateBanner> {
  final UpdateService _update = UpdateService.instance;
  String? _skipped;

  @override
  void initState() {
    super.initState();
    _update.available.addListener(_refresh);
    _update.check(); // 6시간에 한 번만 실제로 묻는다
    _refresh();
  }

  @override
  void dispose() {
    _update.available.removeListener(_refresh);
    super.dispose();
  }

  Future<void> _refresh() async {
    final info = _update.available.value;
    final skipped = info != null && await _update.skipped(info.version) ? info.version : null;
    if (mounted) setState(() => _skipped = skipped);
  }

  @override
  Widget build(BuildContext context) {
    final info = _update.available.value;
    if (info == null || _skipped == info.version) return SizedBox.shrink();
    return Container(
      margin: EdgeInsets.only(bottom: 16),
      padding: EdgeInsets.fromLTRB(14, 10, 6, 10),
      decoration: BoxDecoration(color: kSelectedBg, borderRadius: BorderRadius.circular(16)),
      child: Row(
        children: [
          Icon(Icons.system_update_alt, color: kPrimaryFg),
          SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('새 버전 ${info.version}이 나왔습니다', style: TextStyle(fontWeight: FontWeight.w700, color: kText)),
                Text('지금 버전 $kAppVersion', style: TextStyle(fontSize: 12, color: kMuted)),
              ],
            ),
          ),
          TextButton(
            onPressed: () async {
              await _update.skip(info.version);
              _refresh();
            },
            child: Text('나중에', style: TextStyle(color: kMuted)),
          ),
          FilledButton(onPressed: () => showUpdateSheet(context), child: Text('업데이트')),
        ],
      ),
    );
  }
}

/// 업데이트 창: 바뀐 것, 받기 진행, 설치.
Future<void> showUpdateSheet(BuildContext context) {
  final update = UpdateService.instance;
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (BuildContext ctx) {
      String? error;
      return StatefulBuilder(
        builder: (BuildContext c, StateSetter setSheet) {
          final info = update.available.value;
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: info == null
                  ? Padding(
                      padding: EdgeInsets.symmetric(vertical: 24),
                      child: Row(
                        children: [
                          Icon(Icons.check_circle, color: kGreen),
                          SizedBox(width: 10),
                          Expanded(child: Text('최신 버전($kAppVersion)을 쓰고 있습니다.', style: TextStyle(fontSize: 15))),
                        ],
                      ),
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('잉크픽 ${info.version}', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                        SizedBox(height: 2),
                        Text(
                          '지금 버전 $kAppVersion${info.size > 0 ? ' · ${megabytes(info.size)}' : ''}',
                          style: TextStyle(fontSize: 13, color: kMuted),
                        ),
                        if (info.notes.trim().isNotEmpty) ...[
                          SizedBox(height: 12),
                          ConstrainedBox(
                            constraints: BoxConstraints(maxHeight: 180),
                            child: SingleChildScrollView(
                              child: Text(info.notes.trim(), style: TextStyle(fontSize: 13.5, color: kTextSoft, height: 1.5)),
                            ),
                          ),
                        ],
                        SizedBox(height: 14),
                        ValueListenableBuilder<double?>(
                          valueListenable: update.progress,
                          builder: (BuildContext b, double? p, Widget? _) {
                            if (p == null) {
                              return SizedBox(
                                width: double.infinity,
                                child: FilledButton.icon(
                                  style: FilledButton.styleFrom(minimumSize: Size.fromHeight(50)),
                                  icon: Icon(Icons.download),
                                  label: Text('받아서 설치'),
                                  onPressed: () async {
                                    setSheet(() => error = null);
                                    final e = await update.downloadAndInstall();
                                    if (ctx.mounted) setSheet(() => error = e);
                                  },
                                ),
                              );
                            }
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(4),
                                  child: LinearProgressIndicator(value: p <= 0 ? null : p, minHeight: 8),
                                ),
                                SizedBox(height: 8),
                                Text(p >= 1 ? '설치 화면을 여는 중…' : '받는 중 ${(p * 100).round()}%', style: TextStyle(fontSize: 13, color: kMuted)),
                              ],
                            );
                          },
                        ),
                        if (error != null) ...[
                          SizedBox(height: 10),
                          Text(error!, style: TextStyle(color: kRed, fontSize: 13)),
                        ],
                        SizedBox(height: 10),
                        Text(
                          '받은 뒤 안드로이드가 설치할지 한 번 묻습니다. 처음에는 "이 출처의 앱 설치 허용"을 켜 달라고 할 수 있습니다. 노트와 설정은 그대로 남습니다.',
                          style: TextStyle(fontSize: 12, color: kMuted, height: 1.5),
                        ),
                      ],
                    ),
            ),
          );
        },
      );
    },
  );
}
