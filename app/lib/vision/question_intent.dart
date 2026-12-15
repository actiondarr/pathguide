import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';

import '../platform/ai_callable.dart';
import '../secure_id.dart';
import 'frame_region.dart';
import 'labels.dart';
import 'recognition_question.dart';

const _questionAiEnabled = bool.fromEnvironment('QUESTION_AI_ENABLED');

bool get questionAiAvailable =>
    _questionAiEnabled &&
    Firebase.apps.isNotEmpty &&
    FirebaseAuth.instance.currentUser != null;

String questionViewExpired(bool english) => english
    ? 'The view changed or detections expired. Hold the phone steady and retry.'
    : '畫面已改變或辨識結果已過期，請保持手機穩定再試。';

typedef QuestionInterpreter = Future<Object?> Function(
  String text,
  bool Function() isCurrent,
);

enum QuestionIntentStatus { objects, clarify, unsupported }

typedef QuestionIntent = ({
  QuestionIntentStatus status,
  RecognitionQuestion? question,
});

const _trialLabelIds = {1, 6, 7, 8, 9, 11, 18, 24, 26, 49, 50, 51};

QuestionIntent checkedQuestionIntent(Object? wire) {
  if (wire is! Map) throw const FormatException('Invalid question intent');
  final result = wire['intent'];
  if (wire.length == 1 && result == 'clarify') {
    return (status: QuestionIntentStatus.clarify, question: null);
  }
  if (wire.length == 1 && result == 'unsupported') {
    return (status: QuestionIntentStatus.unsupported, question: null);
  }
  if (result != 'objects' ||
      wire.length != 3 ||
      !wire.containsKey('labelId') ||
      !wire.containsKey('region')) {
    throw const FormatException('Invalid question intent');
  }
  final labelId = wire['labelId'];
  if (labelId != null &&
      (labelId is! int || !_trialLabelIds.contains(labelId))) {
    throw const FormatException('Invalid object class');
  }
  final region = switch (wire['region']) {
    'left' => FrameRegion.left,
    'center' => FrameRegion.center,
    'right' => FrameRegion.right,
    null => null,
    _ => throw const FormatException('Invalid frame region'),
  };
  final label = labelId == null ? null : labelOf(labelId as int);
  if (labelId != null && (label == null || !label.announced)) {
    throw const FormatException('Invalid object class');
  }
  return (
    status: QuestionIntentStatus.objects,
    question: RecognitionQuestion(region: region, label: label),
  );
}

Future<Object?> interpretRecognitionQuestion(
  String text,
  bool Function() current,
) async {
  final question = text.trim();
  if (question.isEmpty || question.length > 120) {
    throw const FormatException('Invalid question');
  }
  final reply = await callFirebaseAi(
    enabled: _questionAiEnabled,
    name: 'interpretRecognitionQuestion',
    timeout: const Duration(seconds: 10),
    requestId: newSecureId(),
    isCurrent: current,
    payload: () => {'schemaVersion': 1, 'consent': true, 'question': question},
  );
  return reply['result'];
}
