import 'package:cloud_functions/cloud_functions.dart';

import '../platform/ai_callable.dart';

import 'package:flutter/foundation.dart';

import 'menu_document.dart';
import 'menu_ai.dart';
import 'menu_reader.dart';
import 'menu_question.dart';
import 'reading_question.dart';

enum MenuState {
  ready,
  acquiring,
  recognizing,
  analyzing,
  preparing,
  listening,
  finishing,
  result,
  failed,
}

class MenuReadingController extends ChangeNotifier {
  MenuReadingController(this.reader);
  final MenuReader reader;
  MenuState state = MenuState.ready;
  MenuDocument? document;
  MenuDocument? _suggestions;
  bool _showAi = false;
  bool get showingAi => _showAi;
  bool get hasSuggestions => _suggestions != null;
  MenuDocument? get activeMenu => _showAi ? _suggestions : document;

  void showSuggestions(bool value) {
    if (busy || (value && !hasSuggestions)) return;
    _showAi = value;
    section = null;
    _clearSpeech();
    _report(MenuState.result, value ? 'AI 配對可能有誤，請核對原文。只顯示部分菜式。' : '已返回本機菜單。');
  }

  Future<void> requestAnalysis(MenuAnalyzer analyze) async {
    final photo = document?.photo;
    if (busy || photo == null || hasSuggestions || _disposed) return;
    final generation = ++_generation;
    _clearSpeech();
    _report(MenuState.analyzing, 'AI 正在分析餐牌，可取消。');
    try {
      final entries = await analyze(photo, () => _current(generation));
      if (!_current(generation)) return;
      if (entries.isNotEmpty) {
        _suggestions = MenuDocument(
          entries: entries,
          original: document!.original,
          pages: 1,
          truncated: true,
        );
        _showAi = true;
        section = null;
        _report(MenuState.result, 'AI 配對可能有誤，請核對原文。只顯示部分菜式。');
      } else {
        _report(MenuState.result, '未能核對 AI 配對，保留本機結果。');
      }
    } catch (_) {
      if (_current(generation)) {
        _report(MenuState.result, '未能使用 AI，保留本機結果。請檢查登入、網絡及試驗權限。');
      }
    }
  }

  static const _questionComplete = '餐牌問題已處理。';
  static const questionFailure = '未能核對餐牌問題，可用本機搜尋或查看原文。';
  MenuQuestionAnswer? questionAnswer;
  bool get announcesQuestionAnswer =>
      questionAnswer != null &&
      state == MenuState.result &&
      message == _questionComplete;
  List<Object?>? _previousQuote;

  ReadingAnswer? readingAnswer;
  List<int>? _previousPassages;
  bool photoFailed = false;

  static String _photoError(Object error) {
    final code = switch (error) {
      FirebaseFunctionsException e => e.code,
      AiCallableFailure e => e.code,
      FormatException() => 'data-loss',
      _ => '',
    };
    return switch (code) {
      'data-loss' ||
      'invalid-answer' ||
      'wrong-request' => '未能核對 AI 回覆，請試下分開提問。',
      'resource-exhausted' => 'AI 暫時受用量限制，請稍後再試。',
      'unauthenticated' ||
      'permission-denied' ||
      'app-check-unavailable' ||
      'stale-account' => '未能確認 AI 使用權限，請檢查登入帳戶。',
      'unavailable' || 'deadline-exceeded' => '未能連接 AI 服務，請檢查網絡或稍後再試。',
      'failed-precondition' || 'not-configured' => 'AI 閱讀試驗暫時未能使用。',
      _ => photoReadingFailure,
    };
  }

  static const photoReadingFailure = 'AI 未能讀呢張相，可以重試或重新拍攝。';
  static const readingFailure = '未能核對圖片問題，可以繼續閱讀本機原文。';

  Future<ReadingAnswer?> requestReadingQuestion(
    String question,
    MenuQuestionAnalyzer ask,
  ) => _ask<ReadingAnswer>(
    document?.readingPhoto,
    question,
    ask,
    _previousPassages,
    start: '正在核對圖片問題，可取消。',
    done: '圖片問題已處理。',
    failure: readingFailure,
    check: (photo, reply) {
      final answer = checkedReadingAnswer(
        photo,
        reply,
        limited: document!.readingLimited || document!.warnings.isNotEmpty,
      );
      readingAnswer = answer;
      if (answer.ids.isNotEmpty) _previousPassages = answer.ids;
      return answer;
    },
  );

  Future<ReadingAnswer?> requestPhotoReading(
    String? question,
    MenuQuestionAnalyzer ask,
  ) => _ask<ReadingAnswer>(
    document?.readingPhoto,
    question ?? '',
    ask,
    null,
    requireOcr: false,
    start: 'AI 正在讀相片，可取消。',
    done: 'AI 已完成讀相片。',
    failure: photoReadingFailure,
    check: (_, reply) => readingAnswer = checkedPhotoReading(
      reply,
      asking: question != null,
      full: question == null && fullPhotoReadingTrial,
    ),
  );

  Future<MenuQuestionAnswer?> requestQuestion(
    String question,
    MenuQuestionAnalyzer ask,
  ) => _ask<MenuQuestionAnswer>(
    document?.photo,
    question,
    ask,
    _previousQuote,
    start: '正在核對餐牌問題，可取消。',
    done: _questionComplete,
    failure: questionFailure,
    check: (photo, reply) {
      final answer = checkedMenuQuestion(photo, reply);
      questionAnswer = answer;
      if (answer.previous != null) _previousQuote = answer.previous;
      return answer;
    },
  );

  Future<T?> _ask<T>(
    MenuPhoto? photo,
    String question,
    MenuQuestionAnalyzer ask,
    List<Object?>? previous, {
    bool requireOcr = true,
    required String start,
    required String done,
    required String failure,
    required T Function(MenuPhoto, Object?) check,
  }) async {
    if (!canSearch ||
        photo == null ||
        !(requireOcr ? fitsMenuAnalysis(photo) : fitsPhotoReading(photo)) ||
        _disposed ||
        (requireOcr && question.trim().isEmpty) ||
        question.length > 120) {
      return null;
    }
    final generation = ++_generation;
    _clearSpeech();
    readingAnswer = null;
    questionAnswer = null;
    _report(MenuState.analyzing, start);
    try {
      final reply = await ask(
        photo,
        question,
        previous,
        () => _current(generation),
      );
      if (!_current(generation)) return null;
      final answer = check(photo, reply);
      _report(MenuState.result, done);
      return answer;
    } catch (error) {
      if (_current(generation)) {
        _report(
          MenuState.result,
          requireOcr ? failure : _photoError(error),
          photoFailed: !requireOcr,
        );
      }
      return null;
    }
  }

  String query = '', partial = '', message = '先拍攝或選取一張菜單。';
  String? section;
  String? voiceReadout;
  String rawTranscript = '';
  int _generation = 0;
  bool _disposed = false;
  static const _speechPreparing = '正在準備咪高峰，震動後請講出想食的菜式。';
  bool get busy => switch (state) {
    MenuState.ready || MenuState.result || MenuState.failed => false,
    _ => true,
  };
  bool get canSearch => document != null && !busy;
  List<MenuEntry> get results =>
      activeMenu?.search(query, section: section) ?? [];
  bool _current(int generation) => !_disposed && generation == _generation;

  void _clearSpeech() {
    voiceReadout = null;
    rawTranscript = '';
    partial = '';
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _report(MenuState next, String text, {bool photoFailed = false}) {
    this.photoFailed = photoFailed;
    state = next;
    message = text;
    _notify();
  }

  Future<void> read(MenuImageSource source) async {
    if (busy) return;
    final generation = ++_generation;
    document = null;
    _suggestions = null;
    _previousQuote = null;
    _previousPassages = null;
    readingAnswer = null;
    questionAnswer = null;
    _showAi = false;
    _setQuery('');
    _clearSpeech();
    _report(
      MenuState.acquiring,
      source == MenuImageSource.library ? '正在開啟照片選取。' : '正在開啟菜單拍攝。',
    );
    try {
      final d = await reader.read(
        source,
        onRecognizing: () {
          if (!_current(generation)) return;
          _report(MenuState.recognizing, '正在手機上辨識菜單文字。');
        },
      );
      if (!_current(generation)) return;
      document = d;
      var status = d == null
          ? '已取消，請重新拍攝或選取菜單。'
          : d.entries.isEmpty
          ? '暫未讀到可用文字，請調整光線或重拍。'
          : '辨識到 ${d.sections.length} 個分類、${d.entries.length} 段內容。請先選分類，或講出想食的菜式。${d.truncated ? "只處理首三頁或部分文字，請分開重拍。" : ""}';
      final warnings = d?.warnings ?? const [];
      if (warnings.isNotEmpty) status += ' ${warnings.join(' ')}';
      _report(d == null ? MenuState.ready : MenuState.result, status);
    } catch (e) {
      if (!_current(generation)) return;
      _report(MenuState.failed, e is MenuFailure ? e.message : '未能讀取照片，請重試。');
    }
  }

  void _setQuery(String value) {
    query = value;
    section = null;
  }

  void search(String value) {
    _setQuery(value);
    _notify();
  }

  void selectSection(String? value) {
    section = value;
    _notify();
  }

  Future<String?> listen({
    bool allowNetwork = false,
    bool forQuestion = false,
  }) async {
    if (!canSearch) return null;
    final generation = ++_generation;
    _clearSpeech();
    final preparing = forQuestion ? '正在準備咪高峰，震動後請講出問題。' : _speechPreparing;
    _report(MenuState.preparing, preparing);
    try {
      final response = await reader.listen(
        allowNetwork: allowNetwork,
        onPhase: (phase) {
          if (!_current(generation)) return;
          final (nextState, nextMessage) = switch (phase) {
            MenuSpeechPhase.preparing => (MenuState.preparing, preparing),
            MenuSpeechPhase.listening => (
              MenuState.listening,
              forQuestion ? '正在聆聽你嘅問題。' : '正在聆聽，講完稍停便會自動搜尋。',
            ),
            MenuSpeechPhase.finishing => (MenuState.finishing, '收音完成，正在整理語音。'),
          };
          _report(nextState, nextMessage);
        },
        onPartial: (s) {
          if (!_current(generation) || s.trim().isEmpty) return;
          partial = s;
          _notify();
        },
      );
      if (!_current(generation)) return null;
      if (response.outcome == MenuSpeechOutcome.cancelled) {
        partial = '';
        _report(
          MenuState.result,
          forQuestion ? '已取消收音。' : '已取消收音。可用文字搜尋，或重新啟動語音搜尋。',
        );
        return null;
      }
      if (forQuestion) {
        final text = response.outcome == MenuSpeechOutcome.finalText
            ? response.text.trim()
            : '';
        if (text.isEmpty) voiceReadout = '未收到問題，可以重試或打字。';
        _report(MenuState.result, voiceReadout ?? '語音已填入問題框。');
        return text.isEmpty ? null : text;
      }
      rawTranscript = response.text;
      final hasSpeech = rawTranscript.trim().isNotEmpty;
      if (hasSpeech) _setQuery(menuQueryFromSpeech(rawTranscript));
      final summary = hasSpeech
          ? '聽到：$rawTranscript。搜尋：$query。'
          : '未收到可用語音，請重試或輸入菜式。';
      voiceReadout = hasSpeech ? searchReadout : summary;
      _report(MenuState.result, summary);
      return hasSpeech ? query : null;
    } catch (e) {
      if (!_current(generation)) return null;
      final failure = e is MenuFailure
          ? e.message
          : forQuestion
          ? '語音輸入失敗，請重試或打字提問。'
          : '語音輸入失敗，可用文字搜尋。';
      final needsConsent =
          e is MenuFailure && e.code == 'offline_speech_unavailable';
      if (!needsConsent) voiceReadout = failure;
      _report(MenuState.result, failure);
      if (needsConsent) rethrow;
      return null;
    }
  }

  String get searchReadout {
    if (query.trim().isEmpty) return '請講出或輸入想食的菜式。';
    final matches = activeMenu?.search(query) ?? [];
    if (_showAi && matches.isEmpty) return 'AI 配對未搵到相關菜式，可返回本機菜單搜尋。';
    if (matches.isEmpty) return '呢次菜單辨識結果搵唔到$query。可能未拍齊或文字未讀清，可修改搜尋或重拍。';
    return '搵到 ${matches.length} 項$query。${matches.take(3).map((e) => e.spoken).join(" ")}${matches.length > 3 ? "其餘結果請在畫面逐項瀏覽。" : ""}';
  }

  Future<void> cancel() async {
    final generation = ++_generation;
    voiceReadout = null;
    partial = '';
    await reader.cancel();
    if (!_current(generation)) return;
    _report(document == null ? MenuState.ready : MenuState.result, '已取消操作。');
  }

  @override
  void dispose() {
    _disposed = true;
    ++_generation;
    reader.cancel();
    reader.dispose();
    super.dispose();
  }
}
