// 한 달 달력. 날짜마다 일정이 있으면 과목 색 점을 찍는다. 날짜를 누르면 onSelect가 불린다.
import 'package:flutter/material.dart';

import '../../util/dates.dart';
import '../theme.dart';

class MonthCalendar extends StatelessWidget {
  final DateTime month; // 보여 줄 달(그 달의 아무 날)
  final DateTime selected;
  final DateTime today;

  /// 날짜 열쇠([dayKey]) → 그날 일정들의 색(ARGB). 최대 3개까지 점으로 그린다.
  final Map<int, List<int>> dots;
  final ValueChanged<DateTime> onSelect;

  const MonthCalendar({
    super.key,
    required this.month,
    required this.selected,
    required this.today,
    required this.dots,
    required this.onSelect,
  });

  static const List<String> _heads = ['일', '월', '화', '수', '목', '금', '토'];

  @override
  Widget build(BuildContext context) {
    final days = monthGrid(month);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            for (var i = 0; i < 7; i++)
              Expanded(
                child: Center(
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: 6),
                    child: Text(
                      _heads[i],
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: i == 0 ? kRed : (i == 6 ? kBlue : kMuted),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        for (var w = 0; w < 6; w++)
          Row(
            children: [
              for (var i = 0; i < 7; i++) Expanded(child: _cell(days[w * 7 + i], i)),
            ],
          ),
      ],
    );
  }

  Widget _cell(DateTime d, int column) {
    final inMonth = d.month == month.month;
    final isToday = sameDay(d, today);
    final isSelected = sameDay(d, selected);
    final colors = dots[dayKey(d)] ?? <int>[];

    Color textColor;
    if (isSelected) {
      textColor = Colors.white;
    } else if (!inMonth) {
      textColor = kFaint;
    } else if (column == 0) {
      textColor = kRed;
    } else if (column == 6) {
      textColor = kBlue;
    } else {
      textColor = kText;
    }

    return InkWell(
      onTap: () => onSelect(d),
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        height: 46,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: isSelected ? kNavy : Colors.transparent,
                shape: BoxShape.circle,
                border: isToday && !isSelected ? Border.all(color: kPrimaryFg, width: 1.5) : null,
              ),
              child: Text(
                '${d.day}',
                style: TextStyle(
                  fontSize: 14,
                  color: textColor,
                  fontWeight: isToday || isSelected ? FontWeight.w800 : FontWeight.w500,
                ),
              ),
            ),
            SizedBox(height: 3),
            SizedBox(
              height: 6,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (final c in colors.take(3))
                    Container(
                      width: 5,
                      height: 5,
                      margin: EdgeInsets.symmetric(horizontal: 1),
                      decoration: BoxDecoration(
                        color: Color(c).withValues(alpha: inMonth ? 1 : 0.4),
                        shape: BoxShape.circle,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
