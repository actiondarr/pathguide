import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import '../menu/menu_reader.dart';
import '../vision/frame_region.dart';
import '../vision/recognition_question.dart';
import '../vision/question_intent.dart';

typedef RecognitionSelection = ({
  RecognitionQuestion question,
  bool Function()? evidenceCurrent,
});

class RecognitionQuestionDialog extends StatefulWidget {
  const RecognitionQuestionDialog({
    super.key,
    required this.english,
    required this.voiceAvailable,
    this.interpret,
    this.beginEvidence,
  });
  final bool english, voiceAvailable;
  final QuestionInterpreter? interpret;
  final bool Function()? Function()? beginEvidence;

  @override
  State<RecognitionQuestionDialog> createState() => _QuestionState();
}

class _QuestionState extends State<RecognitionQuestionDialog>
    with WidgetsBindingObserver {
  final _input = TextEditingController();
  NativeMenuReader? _reader;
  String? _status, _pendingText;
  bool _listening = false, _analyzing = false;
  bool get _busy => _listening || _analyzing;
  int _request = 0;
  String t(String zh, String en) => widget.english ? en : zh;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _busy) _cancel();
  }

  void _cancel() {
    ++_request;
    if (_listening) unawaited(_reader?.cancel());
    setState(() {
      _status = _listening
          ? t('已停止收音，可再試或用按鍵。', 'Listening stopped. Retry or use the buttons.')
          : t('已取消分析，可用文字或按鍵查詢。', 'Analysis cancelled. Use text or buttons.');
      _listening = _analyzing = false;
      _pendingText = null;
    });
  }

  void _select(
    RecognitionQuestion question, {
    bool Function()? evidenceCurrent,
  }) {
    Navigator.pop<RecognitionSelection>(context, (
      question: question,
      evidenceCurrent: evidenceCurrent,
    ));
  }

  void _submit(String text) {
    if (_busy) return;
    final question = RecognitionQuestion.parse(text);
    if (question != null) {
      _select(question);
      return;
    }
    final trimmed = text.trim();
    if (widget.interpret != null &&
        trimmed.isNotEmpty &&
        trimmed.length <= 120) {
      FocusScope.of(context).unfocus();
      setState(() {
        _status = null;
        _pendingText = trimmed;
      });
      return;
    }
    setState(
      () => _status = t(
        '未能理解。試講「左邊有咩」或「垃圾桶喺邊」。',
        'Try “What is on the left?” or “Where is the bin?”',
      ),
    );
  }

  Future<void> _sendQuestion() async {
    final text = _pendingText, interpret = widget.interpret;
    if (_busy || text == null || interpret == null) return;
    final evidenceCurrent = widget.beginEvidence?.call();
    if (evidenceCurrent == null) {
      setState(() {
        _pendingText = null;
        _status = t(
          '暫未有可核對嘅物件，請保持手機穩定再試。',
          'No current objects to verify. Hold the phone steady and retry.',
        );
      });
      return;
    }
    final id = ++_request;
    bool sameRequest() =>
        mounted &&
        _analyzing &&
        id == _request &&
        ModalRoute.of(context)?.isCurrent == true;
    setState(() {
      _analyzing = true;
      _pendingText = null;
      _status = t('正在理解問題文字…', 'Interpreting the question…');
    });
    try {
      final raw = await interpret(
        text,
        () => sameRequest() && evidenceCurrent(),
      ).timeout(const Duration(seconds: 8));
      if (!sameRequest()) return;
      if (!evidenceCurrent()) {
        setState(() => _status = _staleEvidence);
        return;
      }
      final result = checkedQuestionIntent(raw);
      switch (result.status) {
        case QuestionIntentStatus.objects:
          _select(result.question!, evidenceCurrent: evidenceCurrent);
        case QuestionIntentStatus.clarify:
          setState(
            () => _status = t(
              '請講清楚想搵邊一類物件，或者想查畫面邊一邊。',
              'Specify one object type or one area of the frame.',
            ),
          );
        case QuestionIntentStatus.unsupported:
          setState(
            () => _status = t(
              '呢個問題超出畫面物件查詢範圍。',
              'That question is outside the scope of visible object queries.',
            ),
          );
      }
    } catch (error) {
      if (!sameRequest()) return;
      setState(
        () => _status = !evidenceCurrent()
            ? _staleEvidence
            : error is FirebaseFunctionsException &&
                  error.code == 'resource-exhausted'
            ? t(
                '文字分析額度暫不可用，可用離線文字或按鍵。',
                'Analysis quota is unavailable. Use offline text or buttons.',
              )
            : t(
                '暫時未能分析文字，可用離線文字或按鍵。',
                'Text analysis unavailable. Use offline text or buttons.',
              ),
      );
    } finally {
      if (sameRequest()) setState(() => _analyzing = false);
    }
  }

  String get _staleEvidence => questionViewExpired(widget.english);

  Future<void> _listen() async {
    final id = ++_request;
    bool current() =>
        mounted && id == _request && ModalRoute.of(context)?.isCurrent == true;
    FocusScope.of(context).unfocus();
    setState(() {
      _pendingText = null;
      _listening = true;
      _status = t('準備收音…', 'Preparing microphone…');
    });
    try {
      final reader = _reader ??= NativeMenuReader();
      final result = await reader.listen(
        allowNetwork: false,
        onPartial: (_) {},
        onPhase: (phase) {
          if (current() && phase == MenuSpeechPhase.listening) {
            setState(() => _status = t('請用廣東話提問。', 'Ask in Cantonese now.'));
          }
        },
      );
      if (!current()) return;
      setState(() => _listening = false);
      if (result.outcome == MenuSpeechOutcome.finalText) {
        _submit(result.text);
      } else {
        setState(
          () => _status = t(
            '未聽清楚，請再試或用按鍵。',
            'No clear question. Retry or use the buttons.',
          ),
        );
      }
    } catch (_) {
      if (!current()) return;
      setState(() {
        _listening = false;
        _status = t(
          '未能使用離線粵語辨識，請檢查權限或用按鍵。',
          'Offline Cantonese unavailable. Check permissions or use the buttons.',
        );
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_listening) unawaited(_reader?.cancel());
    _reader?.dispose();
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(t('問一下', 'Ask')),
    content: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          t(
            '只查詢相機畫面物件，最多三項。位置唔代表行走方向。',
            'Up to three objects in the camera image. Positions do not indicate where to walk.',
          ),
        ),
        if (_status != null) Semantics(liveRegion: true, child: Text(_status!)),
        if (widget.voiceAvailable && !_analyzing)
          FilledButton.icon(
            onPressed: _listening ? _cancel : _listen,
            icon: Icon(_listening ? Icons.stop : Icons.mic),
            label: Text(
              _listening
                  ? t('停止收音', 'Cancel listening')
                  : t('粵語提問（離線）', 'Ask in Cantonese (offline)'),
            ),
          ),
        if (_analyzing)
          OutlinedButton(
            onPressed: _cancel,
            child: Text(t('取消文字分析', 'Cancel text analysis')),
          ),
        if (!_busy && _pendingText != null) ...[
          Text(
            t(
              '同意後，以下問題文字會經 Firebase 傳到新加坡嘅 Qwen，用嚟理解今次提問。畫面物件會喺手機核對。',
              'With your consent, Firebase sends the question text below to Qwen in Singapore to interpret this question. Objects are checked on this phone.',
            ),
          ),
          Text(_pendingText!),
          FilledButton(
            onPressed: _sendQuestion,
            child: Text(t('同意傳送問題文字', 'Send question text')),
          ),
          TextButton(
            onPressed: () => setState(() => _pendingText = null),
            child: Text(t('取消傳送', 'Do not send')),
          ),
        ],
        if (!_busy && _pendingText == null) ...[
          for (final region in [
            FrameRegion.left,
            FrameRegion.center,
            FrameRegion.right,
          ])
            OutlinedButton(
              onPressed: () => _select(RecognitionQuestion(region: region)),
              child: Text(switch (region) {
                FrameRegion.left => t('左邊有咩？', 'What’s on the left?'),
                FrameRegion.right => t('右邊有咩？', 'What’s on the right?'),
                _ => t('中間有咩？', 'What’s in the centre?'),
              }),
            ),
          TextField(
            controller: _input,
            maxLength: 120,
            textInputAction: TextInputAction.send,
            onSubmitted: _submit,
            decoration: InputDecoration(
              labelText: t('文字提問', 'Type a question'),
              hintText: t('垃圾桶喺邊？', 'Where is the bin?'),
            ),
          ),
          FilledButton(
            onPressed: () => _submit(_input.text),
            child: Text(t('查詢', 'Ask now')),
          ),
        ],
      ],
    ),
    actions: [
      TextButton(
        onPressed: () {
          if (_busy) _cancel();
          Navigator.pop(context);
        },
        child: Text(t('返回辨識', 'Back to recognition')),
      ),
    ],
  );
}
