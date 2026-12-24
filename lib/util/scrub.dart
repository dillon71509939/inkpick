// 오류 기록이나 문제 보고에 비밀값이 섞여 나가지 않게 가린다(순수 함수).

final List<RegExp> _secrets = <RegExp>[
  RegExp(r'AIza[0-9A-Za-z_\-]{20,}'), // Google API 키
  RegExp(r'sk-ant-[0-9A-Za-z_\-]{10,}'), // Anthropic 키
  RegExp(r'gh[pousr]_[0-9A-Za-z]{20,}'), // 깃허브 토큰
  RegExp(r'eyJ[0-9A-Za-z_\-]{10,}\.[0-9A-Za-z_\-]{10,}\.[0-9A-Za-z_\-]{10,}'), // 로그인 토큰(JWT)
  RegExp(r'(Bearer|token|ticket|key|secret)([=:\s]+)[0-9A-Za-z_\-\.]{16,}', caseSensitive: false),
];
final RegExp _email = RegExp(r'[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}');

/// 키·토큰·이메일로 보이는 부분을 가리고, 너무 길면 자른다.
String scrubSecrets(String text, {int max = 600}) {
  var out = text;
  for (final r in _secrets) {
    out = out.replaceAllMapped(r, (Match m) => m.groupCount >= 2 && m.group(1) != null ? '${m.group(1)}${m.group(2)}[가림]' : '[가림]');
  }
  out = out.replaceAll(_email, '[이메일]');
  return out.length > max ? '${out.substring(0, max)}…' : out;
}
