// LLM 요청·응답 흐름 테스트. 이 기기 안에 가짜 서버를 띄워 실제 HTTP로 주고받는다(인터넷 불필요).
// 실행: flutter test
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpick/models/models.dart';
import 'package:inkpick/services/llm_service.dart';

/// 모델 글(JSON 문자열)을 Gemini API 응답 모양으로 감싼다.
String wrap(String modelText) => jsonEncode({
      'candidates': [
        {
          'content': {
            'role': 'model',
            'parts': [
              {'text': modelText}
            ]
          }
        }
      ]
    });

void main() {
  final now = DateTime(2026, 11, 26, 10);
  const lines = <LlmLine>[
    LlmLine(3, <String>['당주 수 데구 과재', '담주 수 데구 과제'])
  ];
  const okText =
      '{"lines":[{"row":3,"text":"담주 수 데구 과제","schedule":{"date":"2026-12-02","time":null,"type":"submit","subject":"데이터구조"}}]}';

  group('가짜 서버로 요청 보내기', () {
    test('요청 모양과 정상 응답', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final seen = <String, Object?>{};
      server.listen((HttpRequest req) async {
        seen['method'] = req.method;
        seen['path'] = req.uri.path;
        seen['key'] = req.headers.value('x-goog-api-key');
        seen['type'] = req.headers.contentType?.mimeType;
        seen['body'] = jsonDecode(await utf8.decoder.bind(req).join());
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(wrap(okText));
        await req.response.close();
      });
      LlmService.endpointFor = (String model) => Uri.parse('http://127.0.0.1:${server.port}/v1beta/models/$model:generateContent');
      try {
        final out = await LlmService.instance.analyzeLines(
          apiKey: ' test-key-0123456789abcdef ',
          model: 'gemini-2.5-flash-lite',
          lines: lines,
          subjects: <Subject>[
            Subject(id: 1, name: '데이터구조', aliases: <String>['데구'])
          ],
          now: now,
          semesterStart: DateTime(2026, 8, 24),
        );
        expect(seen['method'], 'POST');
        expect(seen['path'], '/v1beta/models/gemini-2.5-flash-lite:generateContent');
        expect(seen['key'], 'test-key-0123456789abcdef'); // 앞뒤 공백은 떼고 헤더로 보낸다
        expect(seen['type'], 'application/json');
        final body = seen['body'] as Map;
        expect(((body['systemInstruction'] as Map)['parts'] as List).length, 1);
        final user = (((body['contents'] as List).first as Map)['parts'] as List).first as Map;
        expect(user['text'] as String, contains('줄 3'));
        expect(user['text'] as String, contains('오늘: 2026-11-26 (목), 14주차'));
        expect((body['generationConfig'] as Map)['responseMimeType'], 'application/json');
        expect((body['generationConfig'] as Map)['temperature'], 0);

        expect(out[3]!.text, '담주 수 데구 과제');
        expect(out[3]!.schedule!.date, DateTime(2026, 12, 2));
        expect(LlmService.instance.lastError, isNull);
      } finally {
        LlmService.endpointFor = LlmService.defaultEndpoint;
        await server.close(force: true);
      }
    });

    test('모델이 없으면(404) 다음 모델로 넘어가고, 다음부터는 그 모델을 먼저 쓴다', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final paths = <String>[];
      server.listen((HttpRequest req) async {
        await utf8.decoder.bind(req).join();
        paths.add(req.uri.path);
        final gone = req.uri.path.contains('retired-model');
        req.response.statusCode = gone ? 404 : 200;
        req.response.write(gone ? '{"error":{"message":"model not found"}}' : wrap(okText));
        await req.response.close();
      });
      LlmService.endpointFor = (String model) => Uri.parse('http://127.0.0.1:${server.port}/m/$model');
      try {
        final a = await LlmService.instance.analyzeLines(apiKey: 'k-0123456789abcdefghij', model: 'retired-model', lines: lines, now: now);
        expect(a[3]!.text, '담주 수 데구 과제');
        expect(paths, <String>['/m/retired-model', '/m/${LlmService.fallbackModels.first}']);
        paths.clear();
        await LlmService.instance.analyzeLines(apiKey: 'k-0123456789abcdefghij', model: 'retired-model', lines: lines, now: now);
        expect(paths, <String>['/m/${LlmService.fallbackModels.first}']);
      } finally {
        LlmService.endpointFor = LlmService.defaultEndpoint;
        await server.close(force: true);
      }
    });

    test('한도 초과(429)는 한 번 다시 시도한다', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var count = 0;
      server.listen((HttpRequest req) async {
        await utf8.decoder.bind(req).join();
        count++;
        req.response.statusCode = count == 1 ? 429 : 200;
        req.response.write(count == 1 ? '{"error":{"message":"quota"}}' : wrap(okText));
        await req.response.close();
      });
      LlmService.endpointFor = (String model) => Uri.parse('http://127.0.0.1:${server.port}/m/$model');
      LlmService.retryDelay = const Duration(milliseconds: 20);
      try {
        final out = await LlmService.instance.analyzeLines(apiKey: 'k-0123456789abcdefghij', model: 'retry-model', lines: lines, now: now);
        expect(count, 2);
        expect(out[3]!.text, '담주 수 데구 과제');
      } finally {
        LlmService.endpointFor = LlmService.defaultEndpoint;
        LlmService.retryDelay = const Duration(milliseconds: 1500);
        await server.close(force: true);
      }
    });

    test('키가 틀리면(403) 빈 결과와 이유를 돌려준다', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest req) async {
        await utf8.decoder.bind(req).join();
        req.response.statusCode = 403;
        req.response.write('{"error":{"message":"API key not valid"}}');
        await req.response.close();
      });
      LlmService.endpointFor = (String model) => Uri.parse('http://127.0.0.1:${server.port}/m/$model');
      try {
        final out = await LlmService.instance.analyzeLines(apiKey: 'bad-0123456789abcdefghij', model: 'm403', lines: lines, now: now);
        expect(out, isEmpty);
        expect(LlmService.instance.lastError, contains('API key not valid'));
      } finally {
        LlmService.endpointFor = LlmService.defaultEndpoint;
        await server.close(force: true);
      }
    });

    test('서버에 닿지 못하면 빈 결과(앱은 인식 결과만으로 계속 동작)', () async {
      // 닫힌 포트로 보낸다
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;
      await server.close(force: true);
      LlmService.endpointFor = (String model) => Uri.parse('http://127.0.0.1:$port/m/$model');
      try {
        final out = await LlmService.instance.analyzeLines(apiKey: 'k-0123456789abcdefghij', model: 'down', lines: lines, now: now);
        expect(out, isEmpty);
        expect(LlmService.instance.lastError, isNotNull);
      } finally {
        LlmService.endpointFor = LlmService.defaultEndpoint;
      }
    });

    test('문서 정리', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest req) async {
        await utf8.decoder.bind(req).join();
        req.response.write(wrap(jsonEncode({'title': '스택', 'body': '# 스택\n\n- 후입선출\n\n## 일정\n- 담주 수 데구 과제'})));
        await req.response.close();
      });
      LlmService.endpointFor = (String model) => Uri.parse('http://127.0.0.1:${server.port}/m/$model');
      try {
        final doc = await LlmService.instance.tidy(apiKey: 'k-0123456789abcdefghij', model: 'doc-model', text: '스택은 후입선출\n담주 수 데구 과제');
        expect(doc!.title, '스택');
        expect(doc.body, contains('## 일정'));
        expect(await LlmService.instance.tidy(apiKey: 'k-0123456789abcdefghij', model: 'doc-model', text: '   '), isNull);
        expect(await LlmService.instance.tidy(apiKey: '', model: 'doc-model', text: '내용'), isNull);
        // 키 칸에 다른 글이 들어간 경우: 요청을 보내지 않고, 오류 문장에 그 글을 싣지 않는다
        const pasted = '줄\t인식(ML Kit)\t교정 후\n3\t오펜모은 인적해서';
        expect(await LlmService.instance.tidy(apiKey: pasted, model: 'doc-model', text: '내용'), isNull);
        expect(LlmService.instance.lastError, LlmService.keyFormatError);
        expect(LlmService.instance.lastError!.contains('오펜모은'), isFalse);
      } finally {
        LlmService.endpointFor = LlmService.defaultEndpoint;
        await server.close(force: true);
      }
    });
  });
}
