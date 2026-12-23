// 하단 탭: 홈 / 노트 / (새 필기) / 플래너 / 설정
import 'package:flutter/material.dart';

import '../models/models.dart';
import 'home_page.dart';
import 'note_editor_page.dart';
import 'notes_page.dart';
import 'planner_page.dart';
import 'settings_page.dart';
import 'theme.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  int _generation = 0; // 값이 바뀌면 지금 탭을 새로 만들어 DB에서 다시 읽게 한다
  bool _favoritesOnly = false; // 노트 탭을 즐겨찾기만 보이게 열지

  void _go(int index, {bool favoritesOnly = false}) {
    setState(() {
      _index = index;
      _favoritesOnly = favoritesOnly;
      _generation++;
    });
  }

  Future<void> _newNote() async {
    await Navigator.of(context).push(MaterialPageRoute<Object?>(builder: (_) => NoteEditorPage(note: Note())));
    if (!mounted) return;
    setState(() => _generation++);
  }

  @override
  Widget build(BuildContext context) {
    // 탭을 바꿀 때마다 화면을 새로 만들어 DB에서 최신 내용을 다시 읽게 한다.
    Widget page;
    if (_index == 0) {
      page = HomePage(
        key: ValueKey<String>('home$_generation'),
        onOpenPlanner: () => _go(2),
        onOpenNotes: () => _go(1),
        onOpenFavorites: () => _go(1, favoritesOnly: true),
      );
    } else if (_index == 1) {
      page = NotesPage(key: ValueKey<String>('notes$_generation'), favoritesOnly: _favoritesOnly);
    } else if (_index == 2) {
      page = PlannerPage(key: ValueKey<String>('planner$_generation'));
    } else {
      page = SettingsPage(key: ValueKey<String>('settings$_generation'));
    }
    return Scaffold(
      body: page,
      bottomNavigationBar: DecoratedBox(
        decoration: BoxDecoration(
          color: kCard,
          border: Border(top: BorderSide(color: kRule)),
        ),
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: 68,
            child: Row(
              children: [
                _tab(0, Icons.home_outlined, Icons.home, '홈'),
                _tab(1, Icons.description_outlined, Icons.description, '노트'),
                Expanded(
                  child: Center(
                    child: Tooltip(
                      message: '새 필기',
                      child: Material(
                        color: kNavy,
                        shape: CircleBorder(),
                        elevation: 3,
                        child: InkWell(
                          customBorder: CircleBorder(),
                          onTap: _newNote,
                          child: SizedBox(
                            width: 52,
                            height: 52,
                            child: Icon(Icons.edit, color: Colors.white, semanticLabel: '새 필기'),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                _tab(2, Icons.calendar_month_outlined, Icons.calendar_month, '플래너'),
                _tab(3, Icons.settings_outlined, Icons.settings, '설정'),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _tab(int index, IconData icon, IconData selectedIcon, String label) {
    final selected = _index == index;
    final color = selected ? kPrimaryFg : kMuted;
    return Expanded(
      child: Semantics(
        selected: selected,
        button: true,
        child: InkWell(
          onTap: () => _go(index),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // 고른 탭은 아이콘 뒤에 옅은 알약 모양 바탕을 깐다
              AnimatedContainer(
                duration: Duration(milliseconds: 180),
                curve: Curves.easeOut,
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 3),
                decoration: BoxDecoration(color: selected ? kSelectedBg : Colors.transparent, borderRadius: BorderRadius.circular(14)),
                child: Icon(selected ? selectedIcon : icon, color: color, size: 24),
              ),
              SizedBox(height: 2),
              Text(
                label,
                style: TextStyle(fontSize: 11, color: color, fontWeight: selected ? FontWeight.w700 : FontWeight.w400),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
