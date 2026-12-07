// 하단 일정 칩. 대화상자(모달)가 아니라서 칩이 떠 있어도 필기를 계속할 수 있다.
//
// 세 가지 모양
//  - ask        : "이 일정을 추가할까요?"  → [일정 추가]
//  - registered : "등록했습니다"            → [취소]
//  - updated    : "일정을 고쳤습니다"        → [삭제]
import 'package:flutter/material.dart';

import '../theme.dart';

enum ScheduleChipKind { ask, registered, updated }

class ScheduleChip extends StatelessWidget {
  final ScheduleChipKind kind;
  final String title; // 예: 11/18(수) 데이터구조 과제 제출
  final String? detail; // 예: "담주 수" → 11/18(수)
  final String actionLabel;
  final VoidCallback onAction;
  final VoidCallback onDismiss;

  const ScheduleChip({
    super.key,
    required this.kind,
    required this.title,
    this.detail,
    required this.actionLabel,
    required this.onAction,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final asking = kind == ScheduleChipKind.ask;
    final IconData icon;
    final String head;
    switch (kind) {
      case ScheduleChipKind.ask:
        icon = Icons.event_available;
        head = '일정으로 보입니다';
      case ScheduleChipKind.registered:
        icon = Icons.check_circle;
        head = '일정을 등록했습니다';
      case ScheduleChipKind.updated:
        icon = Icons.edit_calendar;
        head = '일정을 고쳤습니다';
    }
    final d = detail;
    return Material(
      elevation: 6,
      color: asking ? kNavy : kGreenDeep,
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: EdgeInsets.fromLTRB(14, 8, 4, 8),
        child: Row(
          children: [
            Icon(icon, color: Colors.white, size: 22),
            SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    d == null || d.isEmpty ? head : '$head · $d',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                  SizedBox(height: 1),
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 15),
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: onAction,
              style: TextButton.styleFrom(
                foregroundColor: Colors.white,
                backgroundColor: asking ? Colors.white24 : Colors.transparent,
                padding: EdgeInsets.symmetric(horizontal: 12),
              ),
              child: Text(actionLabel),
            ),
            IconButton(
              onPressed: onDismiss,
              tooltip: '닫기',
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.close, color: Colors.white60, size: 18),
            ),
          ],
        ),
      ),
    );
  }
}
