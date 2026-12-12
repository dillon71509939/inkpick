// v1.8에서 넣은 것들의 테스트: 인식 후보 다듬기, 제목의 날짜 쓰기, 종이 모양 동기화, Claude 요청.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpick/models/models.dart';
import 'package:inkpick/parser/schedule_parser.dart';
import 'package:inkpick/services/llm_service.dart';
import 'package:inkpick/sync/sync_records.dart';
import 'package:inkpick/util/recog_fix.dart';

void main() {
  group('인식 후보 다듬기', () {
    test('빗금이 1로 읽힌 날짜: 후보에 빗금 날짜가 있으면 그것을 쓴다', () {
      expect(refineCandidates(<String>['12110 시험', '12/10 시험']).first, '12/10 시험');
      // 원래 후보는 뒤에 남는다
      expect(refineCandidates(<String>['12110 시험', '12/10 시험']), <String>['12/10 시험', '12110 시험']);
    });
    test('후보에 빗금 날짜가 없으면 숫자를 건드리지 않는다', () {
      expect(refineCandidates(<String>['12110 시험', '12ll0 시험']).first, '12110 시험');
      expect(refineCandidates(<String>['1011호 강의실']).first, '1011호 강의실');
    });
    test('빗금으로 읽어도 날짜가 안 되면 바꾸지 않는다', () {
      expect(refineCandidates(<String>['13150', '13/50']).first, '13150'); // 13월은 없다
    });
    test('빗금이 l·I로 읽힌 날짜는 직접 고친다', () {
      expect(refineCandidates(<String>['12l10 자바 시험']).first, '12/10 자바 시험');
      expect(refineCandidates(<String>['3I5 과제']).first, '3/5 과제');
      expect(fixLookalikes('40l50'), '40l50'); // 날짜가 아니다
      expect(fixLookalikes('all5'), 'all5'); // 영어 낱말 안의 l
    });
    test('대괄호가 1·C·J로 읽힌 날짜', () {
      expect(fixLookalikes('112월10일1 자바 시험'), '[12월10일] 자바 시험');
      expect(fixLookalikes('C12월10일J'), '[12월10일]');
      expect(fixLookalikes('11월 10일 시험'), '11월 10일 시험'); // 멀쩡한 날짜는 그대로
      expect(fixLookalikes('12월10일 1교시'), '12월10일 1교시');
    });
    test('다른 후보에 괄호가 있으면 그것을 쓴다', () {
      expect(refineCandidates(<String>['1중요1', '[중요]']).first, '[중요]');
      expect(refineCandidates(<String>['C가)', '(가)']).first, '(가)');
    });
    test('여는 괄호가 C로 읽힌 경우', () {
      expect(fixLookalikes('C가) 정의'), '(가) 정의');
      expect(fixLookalikes('C언어 (기초)'), 'C언어 (기초)'); // 여는 괄호가 이미 있다
      expect(fixLookalikes('C언어'), 'C언어');
    });
    test('초성 옆의 영문 한 글자만 한글로', () {
      expect(fixLookalikes('Lㄴ'), 'ㄴㄴ');
      expect(fixLookalikes('ㅇㅋ'), 'ㅇㅋ');
      expect(fixLookalikes('L사이즈'), 'L사이즈');
      expect(fixLookalikes('A반 OK'), 'A반 OK');
    });
    test('고칠 것이 없으면 목록을 그대로 돌려준다', () {
      final c = <String>['담주 수 데구 과제', '당주 수 데구 과재'];
      expect(identical(refineCandidates(c), c), isTrue);
      expect(refineCandidates(<String>[]), isEmpty);
    });
  });

  group('제목의 날짜', () {
    final parser = ScheduleParser(
      semester: Semester(startDate: DateTime(2026, 8, 24)),
      subjects: <Subject>[
        Subject(id: 2, name: '자바프로그래밍', aliases: <String>['자바'])
      ],
    );
    final now = DateTime(2026, 12, 1, 10);
    ParseResult p(String s) => parser.parse(s, now: now);

    test('날짜 없는 일정 줄은 제목의 날짜를 쓴다', () {
      final r = p('자바 시험').withTitleDate(p('12월 10일'));
      expect(r.date, DateTime(2026, 12, 10));
      expect(r.fromTitle, isTrue);
      expect(r.isSuggestible, isTrue);
      expect(r.hasTime, isFalse);
    });
    test('줄에 시각이 있으면 제목 날짜의 그 시각', () {
      final r = p('3시 자바 시험').withTitleDate(p('12/10 필기'));
      expect(r.date, DateTime(2026, 12, 10, 15));
      expect(r.hasTime, isTrue);
    });
    test('줄에 날짜가 있으면 줄의 날짜가 우선', () {
      final r = p('12월 15일 자바 시험').withTitleDate(p('12월 10일'));
      expect(r.date, DateTime(2026, 12, 15));
      expect(r.fromTitle, isFalse);
    });
    test('일정 낱말이 없는 줄, 날짜 없는 제목, 지난 날짜의 제목은 그대로', () {
      expect(p('스택은 후입선출').withTitleDate(p('12월 10일')).date, isNull);
      expect(p('자바 시험').withTitleDate(p('자바 3주차 정리')).fromTitle, isFalse);
      expect(p('자바 시험').withTitleDate(p('11월 3일')).date, isNull);
    });
  });

  group('종이 모양 동기화', () {
    test('기본(줄)은 적지 않고, 바꾼 모양만 적는다', () {
      final n = Note(uid: 'n1', title: '노트');
      expect(noteRecords(n, null).first.data.containsKey('paper'), isFalse);
      n.paper = 'grid';
      expect(noteRecords(n, null).first.data['paper'], 'grid');
    });
    test('받은 모양을 노트에 반영한다', () {
      final a = Note(uid: 'n1', title: '노트')..paper = 'plain';
      final b = Note(uid: 'n1');
      applyToNote(b, noteRecords(a, null).first, (String uid) => null);
      expect(b.paper, 'plain');
      a.paper = 'lined';
      applyToNote(b, noteRecords(a, null).first, (String uid) => null);
      expect(b.paper, 'lined');
    });
  });

  group('Claude 키', () {
    test('키 모양으로 서비스를 구분한다', () {
      expect(LlmService.isClaudeKey('sk-ant-test-0123456789abcdef'), isTrue);
      expect(LlmService.isClaudeKey('test-key-0123456789abcdef'), isFalse);
      expect(LlmService.providerName(' sk-ant-xyz'), 'Claude');
      expect(LlmService.looksLikeKey('sk-ant-test-0123456789abcdef'), isTrue);
    });
    test('응답에서 글 꺼내기', () {
      expect(LlmService.extractClaudeText('{"content":[{"type":"text","text":"{\\"a\\":1}"}]}'), '{"a":1}');
      expect(LlmService.extractClaudeText('{"content":[]}'), isNull);
      expect(LlmService.extractClaudeText('아님'), isNull);
    });
    test('가짜 서버로 요청 보내기', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final seen = <String, Object?>{};
      server.listen((HttpRequest req) async {
        seen['path'] = req.uri.path;
        seen['key'] = req.headers.value('x-api-key');
        seen['google'] = req.headers.value('x-goog-api-key');
        seen['version'] = req.headers.value('anthropic-version');
        seen['body'] = jsonDecode(await utf8.decoder.bind(req).join());
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'content': [
              {'type': 'text', 'text': '{"lines":[{"row":3,"text":"담주 수 데구 과제","schedule":null}]}'}
            ]
          }));
        await req.response.close();
      });
      LlmService.claudeEndpoint = Uri.parse('http://127.0.0.1:${server.port}/v1/messages');
      try {
        final out = await LlmService.instance.analyzeLines(
          apiKey: 'sk-ant-test-0123456789abcdef',
          model: 'gemini-2.5-flash-lite', // 설정에 Gemini 모델이 남아 있어도 Claude 기본 모델로 보낸다
          lines: const <LlmLine>[
            LlmLine(3, <String>['당주 수 데구 과재', '담주 수 데구 과제'])
          ],
          subjects: <Subject>[],
          now: DateTime(2026, 11, 26, 10),
        );
        expect(seen['path'], '/v1/messages');
        expect(seen['key'], 'sk-ant-test-0123456789abcdef');
        expect(seen['google'], isNull);
        expect(seen['version'], '2023-06-01');
        final body = seen['body'] as Map;
        expect(body['model'], LlmService.defaultClaudeModel);
        expect(body['system'] is String, isTrue);
        expect(((body['messages'] as List).first as Map)['role'], 'user');
        expect(out[3]!.text, '담주 수 데구 과제');
        expect(LlmService.instance.lastError, isNull);
      } finally {
        LlmService.claudeEndpoint = LlmService.defaultClaudeEndpoint;
        await server.close(force: true);
      }
    });
  });
}
