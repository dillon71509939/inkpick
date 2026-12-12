// 손글씨 인식 결과 다듬기.
//
// 인식기(ML Kit)는 한 줄에 대해 후보를 여러 개 준다(첫째가 가장 그럴듯하다고 본 것).
// 그런데 모양이 비슷한 글자는 자주 틀린 쪽이 첫째로 온다.
//   - 날짜의 빗금:  12/10  →  12110, 12l10
//   - 대괄호:       [12월10일]  →  112월10일1, C12월10일J
//   - 괄호:         (가)  →  C가)
//   - 초성:         ㄴㄴ  →  Lㄴ   (자모 옆에 붙은 영문 한 글자만. "L사이즈", "A반"은 건드리지 않는다)
// 인식기 자체는 고칠 수 없으므로, 여기서는 "문맥상 맞는 쪽"을 고른다.
//   1) 다른 후보 가운데 문맥에 맞는 것이 있으면 그것을 첫째로 올린다.
//   2) 없으면, 틀릴 수 없는 경우에만 글자를 직접 바꾼 후보를 만들어 첫째로 올린다.
// 원래 후보들은 뒤에 그대로 남긴다(일정 파서와 AI 교정이 나머지도 본다).
//
// 너무 적극적으로 바꾸면 멀쩡한 1이 /로 바뀌므로, 날짜로 읽힐 때만 바꾸는 식으로 조건을 좁게 잡았다.

/// 한글 자모(ㄱ~ㅎ, ㅏ~ㅣ)인가
bool _isJamo(int c) => c >= 0x3131 && c <= 0x318E;

bool _isLatin(int c) => (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);

bool _validMonthDay(String m, String d) {
  final mm = int.tryParse(m), dd = int.tryParse(d);
  return mm != null && dd != null && mm >= 1 && mm <= 12 && dd >= 1 && dd <= 31;
}

// 빗금이 다른 글자(l, I, |, \)로 읽힌 날짜: 12l10, 3I5
final RegExp _reSlashLookalike = RegExp(r'(?<![\dA-Za-z])(\d{1,2})[lI|\\](\d{1,2})(?![\dA-Za-z])');

// 대괄호가 다른 글자로 읽힌 날짜: 112월10일1, C12월10일J, [12월10일1
final RegExp _reBracketDate = RegExp(r'(?<![\d가-힣])[1ICL\[]\s?(\d{1,2})\s*월\s*(\d{1,2})\s*일\s?[1IJ\]](?![\d가-힣])');

// 여는 괄호가 C로 읽힌 경우: "C가)" "C1)"  (닫는 괄호는 있는데 여는 괄호가 없다)
final RegExp _reOpenParenAsC = RegExp(r'(^|\s)[Cc]([가-힣0-9][^()\s]{0,12}\))');

/// 초성으로 자주 쓰는 자모와 모양이 비슷한 영문자
const Map<String, String> _latinToJamo = <String, String>{'L': 'ㄴ', 'O': 'ㅇ', 'o': 'ㅇ', 'E': 'ㅌ', 'T': 'ㅜ', 'l': 'ㅣ', 'I': 'ㅣ'};

/// [text]에서 틀릴 수 없는 경우만 직접 고친다. 고칠 것이 없으면 그대로 돌려준다.
String fixLookalikes(String text) {
  var s = text;
  // 12l10 → 12/10
  s = s.replaceAllMapped(_reSlashLookalike, (Match m) {
    return _validMonthDay(m[1]!, m[2]!) ? '${m[1]}/${m[2]}' : m[0]!;
  });
  // 112월10일1 → [12월10일]
  s = s.replaceAllMapped(_reBracketDate, (Match m) {
    return _validMonthDay(m[1]!, m[2]!) ? '[${m[1]}월${m[2]}일]' : m[0]!;
  });
  // C가) → (가)
  if (!s.contains('(')) {
    s = s.replaceAllMapped(_reOpenParenAsC, (Match m) => '${m[1]}(${m[2]}');
  }
  // 자모 옆에 붙은 영문 한 글자: Lㄴ → ㄴㄴ, ㅇK는 그대로(짝이 없다)
  final runes = s.runes.toList();
  var changed = false;
  for (var i = 0; i < runes.length; i++) {
    if (!_isLatin(runes[i])) continue;
    final prevLatin = i > 0 && _isLatin(runes[i - 1]);
    final nextLatin = i + 1 < runes.length && _isLatin(runes[i + 1]);
    if (prevLatin || nextLatin) continue; // 영어 낱말의 일부
    final prevJamo = i > 0 && _isJamo(runes[i - 1]);
    final nextJamo = i + 1 < runes.length && _isJamo(runes[i + 1]);
    if (!prevJamo && !nextJamo) continue;
    final jamo = _latinToJamo[String.fromCharCode(runes[i])];
    if (jamo == null) continue;
    runes[i] = jamo.runes.first;
    changed = true;
  }
  return changed ? String.fromCharCodes(runes) : s;
}

/// [alt]가 [top]보다 문맥에 맞는가. 둘의 글자 수가 같고, 다른 자리가 모두 "헷갈리는 글자"일 때만 본다.
bool _betterAlternative(String top, String alt) {
  final a = top.runes.toList(), b = alt.runes.toList();
  if (a.length != b.length || a.isEmpty) return false;
  var better = 0;
  for (var i = 0; i < a.length; i++) {
    if (a[i] == b[i]) continue;
    final ca = String.fromCharCode(a[i]), cb = String.fromCharCode(b[i]);
    final prevDigit = i > 0 && _digit(a[i - 1]);
    final nextDigit = i + 1 < a.length && _digit(a[i + 1]);
    // 숫자 사이의 1·l·I가 다른 후보에서는 빗금이고, 그렇게 읽으면 날짜가 된다
    if (cb == '/' && '1lI|\\'.contains(ca) && prevDigit && nextDigit) {
      if (_slashMakesDate(b, i)) {
        better++;
        continue;
      }
      return false;
    }
    // 줄 맨 앞·맨 뒤의 1·C·J가 다른 후보에서는 괄호다
    if ('[('.contains(cb) && '1ICLc'.contains(ca) && _closes(b, i)) {
      better++;
      continue;
    }
    if ('])'.contains(cb) && '1IJj'.contains(ca) && _opens(b, i)) {
      better++;
      continue;
    }
    return false; // 그 밖의 차이가 있으면 인식기의 순서를 믿는다
  }
  return better > 0;
}

bool _digit(int c) => c >= 0x30 && c <= 0x39;

/// [runes]의 [at] 자리가 빗금일 때, 앞뒤 숫자가 월/일로 읽히는가
bool _slashMakesDate(List<int> runes, int at) {
  var i = at - 1;
  while (i >= 0 && _digit(runes[i])) {
    i--;
  }
  var j = at + 1;
  while (j < runes.length && _digit(runes[j])) {
    j++;
  }
  final m = String.fromCharCodes(runes.sublist(i + 1, at));
  final d = String.fromCharCodes(runes.sublist(at + 1, j));
  return m.length <= 2 && d.length <= 2 && _validMonthDay(m, d);
}

/// [at]의 여는 괄호 뒤에 닫는 괄호가 있는가
bool _closes(List<int> runes, int at) {
  for (var i = at + 1; i < runes.length; i++) {
    final c = String.fromCharCode(runes[i]);
    if (c == ']' || c == ')') return true;
  }
  return false;
}

/// [at]의 닫는 괄호 앞에 여는 괄호가 있는가
bool _opens(List<int> runes, int at) {
  for (var i = at - 1; i >= 0; i--) {
    final c = String.fromCharCode(runes[i]);
    if (c == '[' || c == '(') return true;
  }
  return false;
}

/// 인식 후보를 다듬어 돌려준다. 첫째 후보가 바뀔 수 있고, 원래 후보들은 모두 뒤에 남는다.
List<String> refineCandidates(List<String> candidates) {
  if (candidates.isEmpty) return candidates;
  final top = candidates.first;
  String? chosen;
  // 1) 다른 후보 가운데 문맥에 맞는 것
  for (final alt in candidates.skip(1)) {
    if (_betterAlternative(top, alt)) {
      chosen = alt;
      break;
    }
  }
  // 2) 숫자 덩어리(12110)는 후보에 빗금 날짜(12/10)가 있을 때만 그 후보를 쓴다 — 1)에서 처리됨.
  //    여기서는 틀릴 수 없는 경우만 직접 고친다
  final fixed = fixLookalikes(chosen ?? top);
  if (fixed != (chosen ?? top)) chosen = fixed;
  if (chosen == null || chosen == top) return candidates;
  return <String>[
    chosen,
    for (final c in candidates)
      if (c != chosen) c
  ];
}
