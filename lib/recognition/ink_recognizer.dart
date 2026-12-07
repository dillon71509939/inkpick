// Google ML Kit 디지털 잉크 인식 래퍼. 온디바이스, 한국어 모델 'ko'.
// 모델은 최초 1회만 내려받고(네트워크 필요), 그 뒤로는 오프라인에서 동작한다.
//
// ML Kit의 Ink 클래스가 Flutter Material의 Ink 위젯과 이름이 겹치므로 mlkit 접두어를 붙여 쓴다.
import 'dart:async';

import 'package:google_mlkit_digital_ink_recognition/google_mlkit_digital_ink_recognition.dart' as mlkit;

import '../models/models.dart';

class InkRecognizerService {
  InkRecognizerService._();
  static final InkRecognizerService instance = InkRecognizerService._();

  static const String languageCode = 'ko';

  final mlkit.DigitalInkRecognizerModelManager _models = mlkit.DigitalInkRecognizerModelManager();
  mlkit.DigitalInkRecognizer? _recognizer;

  /// 마지막 인식 실패 사유(없으면 null). 화면에 안내를 띄울 때 쓴다.
  String? lastError;

  // 인식 요청을 한 번에 하나씩 차례로 처리하기 위한 줄(큐).
  Future<void> _tail = Future<void>.value();

  Future<bool> isModelReady() async {
    try {
      return await _models.isModelDownloaded(languageCode);
    } catch (e) {
      lastError = '$e';
      return false;
    }
  }

  /// 모델을 내려받는다. 모바일 데이터에서도 받도록 Wi-Fi 조건을 끈다.
  Future<bool> downloadModel() async {
    try {
      final ok = await _models
          .downloadModel(languageCode, isWifiRequired: false)
          .timeout(const Duration(minutes: 3));
      if (!ok) lastError = '모델 다운로드에 실패했습니다';
      return ok;
    } on TimeoutException {
      lastError = '모델 다운로드 시간이 초과됐습니다';
      return false;
    } catch (e) {
      lastError = '$e';
      return false;
    }
  }

  /// 한 줄의 획들을 텍스트 후보 목록으로 바꾼다(첫 번째가 가장 유력).
  /// [areaWidth]×[areaHeight]는 그 줄이 놓인 칸의 크기, [offsetY]는 칸의 위쪽 y좌표.
  /// [preContext]는 이 줄 바로 앞에 쓴 글(끝 20자). 인식기가 문맥을 참고해 더 잘 읽는다.
  Future<List<String>> recognize(
    List<InkStroke> strokes, {
    required double areaWidth,
    required double areaHeight,
    double offsetY = 0,
    String preContext = '',
  }) {
    final pre = preContext.length > 20 ? preContext.substring(preContext.length - 20) : preContext;
    final job = _tail.then((_) => _recognizeNow(strokes, areaWidth, areaHeight, offsetY, pre));
    _tail = job.then<void>((_) {}, onError: (Object _) {});
    return job;
  }

  Future<List<String>> _recognizeNow(
    List<InkStroke> strokes,
    double areaWidth,
    double areaHeight,
    double offsetY,
    String preContext,
  ) async {
    if (strokes.isEmpty) return <String>[];
    try {
      final recognizer = _recognizer ??= mlkit.DigitalInkRecognizer(languageCode: languageCode);

      final inkStrokes = <mlkit.Stroke>[];
      for (final s in strokes) {
        final stroke = mlkit.Stroke();
        stroke.points = [
          for (final p in s.points) mlkit.StrokePoint(x: p.x, y: p.y - offsetY, t: p.t)
        ];
        inkStrokes.add(stroke);
      }
      final ink = mlkit.Ink();
      ink.strokes = inkStrokes;

      final context = mlkit.DigitalInkRecognitionContext(
        preContext: preContext,
        writingArea: mlkit.WritingArea(width: areaWidth, height: areaHeight),
      );
      final candidates = await recognizer.recognize(ink, context: context);
      lastError = null;
      return [
        for (final c in candidates)
          if (c.text.trim().isNotEmpty) c.text.trim()
      ];
    } catch (e) {
      lastError = '$e';
      return <String>[];
    }
  }

  void dispose() {
    _recognizer?.close();
    _recognizer = null;
  }
}
