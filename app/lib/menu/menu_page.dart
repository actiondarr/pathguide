import '../ui/screen_reader.dart';
import '../l10n/app_language.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../settings/app_settings.dart';
import '../tts/announcer.dart' show Speaker;
import '../tts/flutter_tts_speaker.dart';
import 'menu_controller.dart';
import 'menu_ai.dart';
import 'menu_document.dart';
import 'menu_question.dart';
import 'reading_sections.dart';
import 'menu_reader.dart';

class MenuPage extends StatefulWidget {
  const MenuPage({
    super.key,
    required this.settings,
    required this.onBack,
    this.generalReading = false,
    this.openCameraOnEntry = false,
    this.photoOnly = photoOnlyReadingTrial,
    this.reader,
    this.speaker,
    this.analyzer,
    this.questionAnalyzer,
    this.readingAnalyzer,
    this.photoReadingAnalyzer,
  });
  final AppSettings settings;
  final VoidCallback onBack;
  final bool generalReading, openCameraOnEntry, photoOnly;
  final MenuReader? reader;
  final Speaker? speaker;
  final MenuAnalyzer? analyzer;
  final MenuQuestionAnalyzer? questionAnalyzer,
      readingAnalyzer,
      photoReadingAnalyzer;
  @override
  State<MenuPage> createState() => _MenuPageState();
}

class _MenuPageState extends State<MenuPage> with WidgetsBindingObserver {
  late final MenuReadingController _menu = MenuReadingController(
    widget.reader ??
        NativeMenuReader(
          includeGeneral: widget.generalReading,
          photoOnly: widget.generalReading && _photoOnly,
          settings: widget.settings,
        ),
  );
  late final Speaker _speaker =
      widget.speaker ??
      FlutterTtsSpeaker(speechRate: widget.settings.speechSpeed.rate);
  final _query = TextEditingController();
  final _photoQuestion = TextEditingController();
  final _searchFocus = FocusNode();
  bool _outputBusy = false, _foreground = true;
  int _speechGeneration = 0;
  String? _speechMessage;
  String? _pendingReadout;
  List<String> _localContinuation = const [];
  int _voiceGeneration = 0;
  int _visibleLimit = 30;
  late bool _showMenu = !widget.generalReading;
  String _word = '';
  bool get _photoOnly =>
      widget.photoReadingAnalyzer != null || widget.photoOnly;
  bool get _menuQuestions =>
      widget.questionAnalyzer != null || canUseMenuQuestions;
  bool _canReadPhoto(MenuDocument? document) {
    final photo = document?.readingPhoto;
    return photo != null &&
        (widget.photoReadingAnalyzer != null ||
            widget.readingAnalyzer != null ||
            canUseReadingQuestions) &&
        (_photoOnly ? fitsPhotoReading(photo) : fitsMenuAnalysis(photo));
  }

  bool _canCheckPrice(MenuDocument? document) {
    final photo = document?.photo;
    return _menuQuestions && photo != null && fitsMenuAnalysis(photo);
  }

  String? _photoReadout;
  bool _voiceOver = false;

  Future<void> _refreshCaptureMode({bool open = false}) async {
    if (!mounted || !widget.generalReading || !_menu.reader.supported) return;
    final active = await _menu.reader.isVoiceOverRunning();
    if (!mounted || !_foreground) return;
    if (_voiceOver != active) setState(() => _voiceOver = active);
    if (open &&
        !_menu.busy &&
        _menu.document == null &&
        ModalRoute.of(context)?.isCurrent == true) {
      await _read(active ? MenuImageSource.guided : MenuImageSource.camera);
    }
  }

  @override
  void didChangeAccessibilityFeatures() {
    unawaited(_refreshCaptureMode());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _menu.addListener(_changed);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_refreshCaptureMode(open: widget.openCameraOnEntry));
    });
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) {
      unawaited(_refreshCaptureMode());
      final pending = _pendingReadout;
      _pendingReadout = null;
      if (pending != null) unawaited(_say(pending, literal: true));
    } else {
      unawaited(_stop());
      // An iOS permission sheet uses inactive. Keep its eventual response until resumed.
      if (state == AppLifecycleState.paused ||
          state == AppLifecycleState.detached ||
          state == AppLifecycleState.hidden) {
        _invalidateVoice();
        // Native camera/picker presentation can hide Flutter. iOS cancels a
        // pending acquisition on UIApplication.didEnterBackgroundNotification.
        // Do not dismiss its camera merely because Flutter became hidden.
        if (_menu.state != MenuState.acquiring) unawaited(_menu.cancel());
      }
    }
  }

  Future<void> _stop() async {
    _pendingReadout = null;
    _localContinuation = const [];
    ++_speechGeneration;
    _outputBusy = false;
    try {
      await _speaker.stop();
    } catch (_) {
      // A speech service failure must not block cancelling or taking a photo.
    }
    _changed();
  }

  Future<void> _say(
    String text, {
    bool literal = false,
    List<String> localTail = const [],
  }) async {
    if (!literal) text = context.tr(text);
    final stopping = _stop();
    final generation = _speechGeneration;
    await stopping;
    if (!mounted || generation != _speechGeneration) return;
    if (!_foreground) {
      _pendingReadout = text;
      return;
    }
    _outputBusy = true;
    var failed = false;
    try {
      if (MediaQuery.accessibleNavigationOf(context) &&
          MediaQuery.supportsAnnounceOf(context)) {
        // An announcement completes on dispatch, not when VoiceOver finishes.
        if (localTail.isNotEmpty) {
          text = '$text。 ${context.tr('仲有內容，請按「繼續讀手機原文」。')}';
        }
        await context.announceToScreenReader(text);
        if (mounted && generation == _speechGeneration) {
          _localContinuation = localTail;
        }
      } else {
        if (_speaker is FlutterTtsSpeaker) {
          final tts = _speaker;
          await tts.setSpeechRate(widget.settings.speechSpeed.rate);
          await tts.setAppLanguage(widget.settings.language);
          await tts.initialize();
          if (!mounted || generation != _speechGeneration) return;
          if (tts.resolvedLanguage == null) {
            throw StateError('speech unavailable');
          }
          _speechMessage =
              widget.settings.language == AppLanguage.english || tts.isCantonese
              ? null
              : '此裝置未提供粵語，正使用其他中文語音。';
        }
        _changed();
        await _speaker.speak(text);
        for (final batch in localTail) {
          if (!mounted ||
              !_foreground ||
              generation != _speechGeneration ||
              ModalRoute.of(context)?.isCurrent == false) {
            return;
          }
          await _speaker.speak(batch);
        }
      }
    } catch (_) {
      failed = true;
    } finally {
      if (mounted && generation == _speechGeneration) {
        if (failed) _speechMessage = '未能朗讀，可用 VoiceOver 或畫面查看結果。';
        _outputBusy = false;
        _changed();
      }
    }
  }

  int _invalidateVoice() {
    _pendingReadout = null;
    return ++_voiceGeneration;
  }

  bool _voiceCurrent(int generation) =>
      mounted && generation == _voiceGeneration;

  Future<void> _read(MenuImageSource source) async {
    final generation = _invalidateVoice();
    await _stop();
    if (!_voiceCurrent(generation) || !_foreground) return;
    _query.clear();
    _photoQuestion.clear();
    _word = '';
    _photoReadout = null;
    _showMenu =
        !widget.generalReading ||
        source == MenuImageSource.scanner ||
        (source == MenuImageSource.guided && _showMenu);
    _visibleLimit = 30;
    FocusManager.instance.primaryFocus?.unfocus();
    await _menu.read(source);
    if (!_voiceCurrent(generation)) return;
    if (widget.generalReading) return;
    if (_menu.state == MenuState.failed ||
        _menu.document?.entries.isEmpty == true) {
      await _say(_menu.message);
    } else if (_menu.document?.warnings.isNotEmpty == true) {
      await _say(_menu.document!.warnings.join(' '));
    }
  }

  Future<void> _voice({
    bool allowNetwork = false,
    bool photoQuestion = false,
  }) async {
    final original = _menu.document;
    final generation = _invalidateVoice();
    await _stop();
    if (!_voiceCurrent(generation) || !_foreground) return;
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      final query = await _menu.listen(
        allowNetwork: allowNetwork,
        forQuestion: photoQuestion,
      );
      if (!_voiceCurrent(generation)) return;
      if (query != null) {
        (photoQuestion ? _photoQuestion : _query).text = query;
        if (!photoQuestion) _visibleLimit = 30;
      }
      final readout = _menu.voiceReadout;
      if (photoQuestion && query != null && mounted) {
        await _say('${context.tr('已填入問題，可以核對後再送出。')} $query', literal: true);
      } else if (readout != null) {
        await _say(readout);
      }
    } on MenuFailure catch (e) {
      if (!mounted ||
          !_voiceCurrent(generation) ||
          !_foreground ||
          e.code != 'offline_speech_unavailable') {
        return;
      }
      final yes = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: AppText(
            photoQuestion ? '使用 Apple 線上語音輸入？' : '使用 Apple 線上語音搜尋？',
          ),
          content: const AppText(
            '這部手機未提供離線粵語辨識。繼續後，今次錄音可能會由 Apple 線上處理，但相片唔會傳俾 Apple。你亦可以改用打字。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const AppText('取消，改用文字'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const AppText('這次使用線上語音'),
            ),
          ],
        ),
      );
      if (yes == true &&
          _voiceCurrent(generation) &&
          _foreground &&
          original == _menu.document) {
        await _voice(allowNetwork: true, photoQuestion: photoQuestion);
      }
    }
  }

  Widget _reviewPrices(MenuEntry entry) {
    final english = widget.settings.language == AppLanguage.english;
    final label = english ? 'Read price markings on this row' : '讀出同一行嘅價錢標記';
    final amounts = entry.unpairedPrices.join(english ? ', ' : '、');
    return OutlinedButton(
      onPressed: _menu.busy
          ? null
          : () => _say(
              english
                  ? 'Price unconfirmed. On the same row as ${entry.name}, I read $amounts. Check the original or retake the photo.'
                  : '未能確認價錢。喺${entry.name}同一行讀到$amounts。請核對原文或重拍。',
              literal: true,
            ),
      child: Text(label, semanticsLabel: '$label ${entry.name}'),
    );
  }

  Future<void> _analyze() async {
    final original = _menu.document;
    final generation = _invalidateVoice();
    await _stop();
    if (!mounted ||
        !_voiceCurrent(generation) ||
        !_foreground ||
        !_menu.canSearch) {
      return;
    }
    if (_menu.hasSuggestions) {
      _menu.showSuggestions(!_menu.showingAi);
      return;
    }
    final consent = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const AppText('用 AI 分析呢張餐牌？'),
        content: const AppText(
          '只限已獲准試驗嘅登入帳戶。今次會將整張相片及辨識文字經 Firebase 傳到新加坡 Qwen，協助配對菜式同價錢。請避免私人資料。PathGuide 唔會將相片加入訓練。取消已送出嘅請求仍可能計費。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const AppText('保留本機結果'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const AppText('同意傳送今次餐牌'),
          ),
        ],
      ),
    );
    if (consent != true ||
        !_voiceCurrent(generation) ||
        !_foreground ||
        !_showMenu ||
        original != _menu.document) {
      return;
    }
    await _menu.requestAnalysis(widget.analyzer ?? analyzeMenu);
    if (mounted &&
        _voiceCurrent(generation) &&
        _foreground &&
        _showMenu &&
        !MediaQuery.accessibleNavigationOf(context)) {
      await _say(_menu.message);
    }
  }

  Future<void> _askPhotoQuestion({String? inlineQuestion}) async {
    final reading = !_showMenu;
    final photoOnly = inlineQuestion != null;
    if (photoOnly != (reading && _photoOnly) ||
        (inlineQuestion?.length ?? 0) > 120) {
      return;
    }
    final readPhoto = inlineQuestion == '';
    final original = _menu.document;
    final generation = _invalidateVoice();
    bool current() =>
        _voiceCurrent(generation) &&
        _foreground &&
        reading == !_showMenu &&
        original == _menu.document;
    await _stop();
    if (!mounted ||
        !current() ||
        !_menu.canSearch ||
        (reading ? !_canReadPhoto(original) : !_canCheckPrice(original))) {
      return;
    }
    final uid = photoQuestionUid;
    var question =
        inlineQuestion ?? (reading ? '' : _menu.rawTranscript.trim());
    if (question.length > 120) question = '';
    // Only the arrow submits a photo-only request. Legacy flows still ask.
    final text =
        inlineQuestion ??
        await showDialog<String>(
          context: context,
          builder: (ctx) => StatefulBuilder(
            builder: (ctx, change) => AlertDialog(
              scrollable: true,
              title: AppText(reading ? '問呢張相' : '問今次餐牌'),
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppText(
                    reading
                        ? '同意後，整張相、辨識原文、問題同上次引用嘅段落編號會經 Firebase 傳到新加坡 Qwen，搵出相關原文。請避免私人資料。送出後取消仍可能計費。'
                        : '同意後，今次餐牌相片、OCR 原文、問題同上次核對嘅配對（如有）會經 Firebase 傳到新加坡 Qwen。',
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    initialValue: question,
                    maxLength: 120,
                    onChanged: (value) => change(() => question = value),
                    decoration: InputDecoration(
                      labelText: ctx.tr(reading ? '圖片問題' : '餐牌問題'),
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const AppText('保留本機結果'),
                ),
                FilledButton(
                  onPressed: question.trim().isEmpty || question.length > 120
                      ? null
                      : () => Navigator.pop(ctx, question.trim()),
                  child: AppText(reading ? '同意傳送今次問題同相片' : '同意傳送今次問題同餐牌'),
                ),
              ],
            ),
          ),
        );
    if (!current() || text == null) return;
    final custom = !reading
        ? widget.questionAnalyzer
        : photoOnly
        ? widget.photoReadingAnalyzer
        : widget.readingAnalyzer;
    if (custom == null && (uid == null || uid != photoQuestionUid)) return;
    final ask =
        custom ??
        (photoOnly
            ? readPhotoWithAi
            : (photo, question, previous, current) => askPhoto(
                photo,
                question,
                previous,
                current,
                reading: reading,
              ));
    final english = widget.settings.language == AppLanguage.english;
    final answer = !reading
        ? (await _menu.requestQuestion(text, ask))?.spoken(english)
        : photoOnly
        ? (await _menu.requestPhotoReading(
            readPhoto ? null : text,
            ask,
          ))?.spoken(english)
        : (await _menu.requestReadingQuestion(text, ask))?.spoken(english);
    if (!mounted || !current()) return;
    if (answer != null) {
      if (readPhoto && _menu.readingAnswer?.excerpts != null) {
        setState(() => _photoReadout = answer);
      }
      await _say(answer, literal: true);
    } else if (!MediaQuery.accessibleNavigationOf(context)) {
      if (photoOnly && original!.readingLines.isNotEmpty) {
        await _say(
          '${context.tr(_menu.message)} ${context.tr('可按「讀手機原文」離線朗讀。')}',
          literal: true,
        );
      } else {
        await _say(_menu.message);
      }
    }
  }

  void _search() {
    _invalidateVoice();
    _visibleLimit = 30;
    _menu.search(_query.text);
    FocusManager.instance.primaryFocus?.unfocus();
    unawaited(_say(_menu.searchReadout));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _menu.removeListener(_changed);
    _menu.dispose();
    unawaited(_speaker.stop());
    _query.dispose();
    _photoQuestion.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  String _readingStatus(MenuDocument? document) {
    if (_menu.state == MenuState.acquiring) return '正在開啟相機或相簿。';
    if (_menu.state == MenuState.recognizing) {
      return _photoOnly ? '正在準備相片。' : '正在手機上辨識文字。';
    }
    if (_photoOnly &&
        (_menu.state == MenuState.preparing ||
            _menu.state == MenuState.listening ||
            _menu.state == MenuState.finishing)) {
      return _menu.message;
    }
    if (_menu.state == MenuState.failed ||
        _menu.state == MenuState.analyzing ||
        _menu.message == MenuReadingController.readingFailure ||
        _menu.message == MenuReadingController.questionFailure ||
        _menu.photoFailed) {
      return _menu.message;
    }
    if (document == null) return '拍攝或選取一張照片。拍攝時將鏡頭對準文字，保持平穩，避免反光。';
    if (_photoOnly) {
      if (document.readingPhoto == null) return '未能準備相片，請重拍或選相。';
      return _canReadPhoto(document)
          ? '相片已準備好。可以用 AI 讀相或者問問題。'
          : '請登入已獲准試驗嘅帳戶先用到 AI 閱讀。';
    }
    if (document.readingLines.isEmpty) return '手機未讀到文字。';
    return '辨識完成。可以聽手機原文。';
  }

  Future<void> _findWord(MenuDocument document) async {
    await _stop();
    if (!mounted || !_foreground || document != _menu.document) return;
    var draft = _word;
    final word = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const AppText('找字詞'),
        content: TextFormField(
          autofocus: true,
          initialValue: draft,
          decoration: InputDecoration(labelText: ctx.tr('輸入要找的字詞')),
          textInputAction: TextInputAction.search,
          onChanged: (value) => draft = value,
          onFieldSubmitted: (value) => Navigator.pop(ctx, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const AppText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, draft),
            child: const AppText('搜尋'),
          ),
        ],
      ),
    );
    if (!mounted ||
        !_foreground ||
        word == null ||
        document != _menu.document) {
      return;
    }
    _word = word.trim();
    if (_word.isEmpty) return;
    final query = _word.toLowerCase();
    final matches = document.readingLines.where(
      (line) =>
          line.confidence >= .5 && line.text.toLowerCase().contains(query),
    );
    final snippets = matches
        .map((line) => line.text.trim())
        .toSet()
        .take(3)
        .join('。');
    await _say(
      snippets.isEmpty
          ? context.tr('找不到相符字詞。')
          : '${context.tr('手機辨識，可能有錯漏。')} $snippets',
      literal: true,
    );
  }

  Future<void> _readLocal(
    ({List<MenuLine> lines, bool uncertainOrder}) result,
  ) {
    if (result.uncertainOrder) {
      return _say('未能確認閱讀次序，請靠近啲分開影。');
    }
    final remaining = _localContinuation;
    if (remaining.isNotEmpty) {
      return _say(
        remaining.first,
        literal: true,
        localTail: remaining.sublist(1),
      );
    }
    // Keep OCR lines intact; limit each utterance, not the document.
    final batches = <String>[];
    final batch = StringBuffer();
    var count = 0;
    for (final line in result.lines.where((line) => line.confidence >= .5)) {
      final text = line.text.trim();
      if (count == 8 || (count > 0 && batch.length + 1 + text.length > 1000)) {
        batches.add(batch.toString());
        batch.clear();
        count = 0;
      }
      if (count > 0) batch.write('。');
      batch.write(text);
      count++;
    }
    if (batch.isNotEmpty) batches.add(batch.toString());
    if (batches.isEmpty) return _say('手機未讀到可靠文字。');
    final introduction = _menu.document?.readingLimited == true
        ? '可能只讀到部分文字，可查看現有內容或重拍。'
        : '手機辨識，可能有錯漏。';
    return _say(
      '${context.tr(introduction)} ${batches.first}',
      literal: true,
      localTail: batches.sublist(1),
    );
  }

  VoidCallback? _captureAction(MenuImageSource source) =>
      _menu.reader.supported && !_menu.busy ? () => _read(source) : null;

  Widget _photoComposer(BuildContext context) {
    final listening = _menu.state == MenuState.listening;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(24),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: ValueListenableBuilder<TextEditingValue>(
          valueListenable: _photoQuestion,
          builder: (context, value, _) {
            final question = value.text.trim();
            final limitHit = question.length > 120;
            final replay = question.isEmpty && _photoReadout != null;
            final action = replay
                ? '重聽 AI 讀相結果'
                : (question.isEmpty ? '完整朗讀' : '送出問題');
            return Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('photo-question-input'),
                    controller: _photoQuestion,
                    enabled: _menu.canSearch,
                    maxLines: 2,
                    minLines: 1,
                    textInputAction: TextInputAction.done,
                    decoration: InputDecoration(
                      labelText: context.tr('想問咩？'),
                      hintText: context.tr('留空可直接讀相'),
                      errorText: limitHit ? context.tr('問題最多 120 字。') : null,
                      border: InputBorder.none,
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('photo-question-mic'),
                  tooltip: context.tr(listening ? '停止收音' : '語音輸入問題'),
                  onPressed: listening
                      ? _menu.reader.finishListening
                      : (_menu.canSearch
                            ? () => _voice(photoQuestion: true)
                            : null),
                  icon: Icon(
                    listening ? Icons.stop_circle_outlined : Icons.mic_none,
                  ),
                ),
                IconButton.filled(
                  key: const ValueKey('photo-question-submit'),
                  tooltip: context.tr(action),
                  onPressed: !_menu.canSearch || limitHit
                      ? null
                      : () {
                          FocusManager.instance.primaryFocus?.unfocus();
                          if (replay) {
                            unawaited(_say(_photoReadout!, literal: true));
                          } else {
                            unawaited(
                              _askPhotoQuestion(inlineQuestion: question),
                            );
                          }
                        },
                  icon: const Icon(Icons.arrow_upward),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _withPhotoComposer({required bool show, required Widget results}) =>
      show
      ? Column(
          children: [
            Expanded(child: results),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: _photoComposer(context),
            ),
          ],
        )
      : results;

  @override
  Widget build(BuildContext context) {
    final document = _menu.document;
    final results = _menu.results;
    final reading = widget.generalReading && !_showMenu;
    final sections = reading && document != null
        ? readingSections(document.readingLines)
        : null;
    final canReadPhoto = reading && _canReadPhoto(document);
    final showPhotoComposer = canReadPhoto && _photoOnly;
    final offerOffline =
        reading &&
        _photoOnly &&
        document != null &&
        (!canReadPhoto || _menu.photoFailed);
    final hasLocalText = sections != null && sections.lines.isNotEmpty;
    final readLabel = _localContinuation.isEmpty ? '讀手機原文' : '繼續讀手機原文';
    final readOriginal = hasLocalText && _menu.canSearch
        ? () => _readLocal(sections)
        : null;
    final english = widget.settings.language == AppLanguage.english;
    final guidedDefault = reading && _voiceOver;
    final status = [
      if (reading) _readingStatus(document) else _menu.message,
      if (offerOffline && !_menu.busy)
        hasLocalText ? '可按「讀手機原文」離線朗讀。' : '手機未讀到文字。',
      if (!_photoOnly && hasLocalText && document != null) ...[
        if (document.readingLimited ||
            document.truncated ||
            document.warnings.isNotEmpty ||
            sections.lines.any((line) => line.confidence < .5))
          '可能只讀到部分文字，可查看現有內容或重拍。',
        if (sections.uncertainOrder) '未能確認閱讀次序，請靠近啲分開影。',
      ],
    ];
    return Scaffold(
      appBar: AppBar(
        title: AppText(widget.generalReading ? 'AI 智能閱讀' : '菜單閱讀'),
        leading: BackButton(onPressed: widget.onBack),
      ),
      bottomNavigationBar: widget.generalReading
          ? null
          : SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: OutlinedButton.icon(
                  onPressed: _outputBusy ? _stop : null,
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: const AppText('停止 App 朗讀'),
                ),
              ),
            ),
      body: SafeArea(
        child: _withPhotoComposer(
          show: showPhotoComposer,
          results: ListView(
            key: const ValueKey('menu-page'),
            padding: const EdgeInsets.all(20),
            children: [
              if (!widget.generalReading)
                const AppText('先拍攝菜單，再講「我想食牛腩飯」。App 會搜尋已辨識文字，讀出可確認的標示價錢。'),
              const SizedBox(height: 12),
              if (!_menu.reader.supported)
                AppText(
                  widget.generalReading
                      ? 'AI 智能閱讀支援 iOS 16 或以上的 iPhone。'
                      : '本輪菜單閱讀先支援 iPhone，繁體中文辨識需要 iOS 16 或以上。',
                ),
              Semantics(
                key: const ValueKey('menu-status'),
                liveRegion:
                    (reading && _menu.readingAnswer == null) ||
                    (_showMenu &&
                        document?.photo != null &&
                        (_menu.state == MenuState.analyzing ||
                            _menu.state == MenuState.result) &&
                        _menu.voiceReadout == null &&
                        !_menu.announcesQuestionAnswer),
                excludeSemantics: true,
                label: status.map(context.tr).join(' '),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [for (final line in status) AppText(line)],
                ),
              ),
              if (_menu.readingAnswer case final answer? when reading)
                Text(answer.spoken(english)),
              if (_speechMessage != null) AppText(_speechMessage!),
              if (_menu.state == MenuState.listening) ...[
                const SizedBox(height: 12),
                AppText(
                  _menu.partial.isEmpty
                      ? (showPhotoComposer
                            ? '正在聆聽，只在你開始語音輸入後錄音。'
                            : '正在聆聽，只在這次搜尋錄音。')
                      : '聽到：${_menu.partial}',
                ),
                if (!showPhotoComposer)
                  FilledButton.icon(
                    onPressed: _menu.reader.finishListening,
                    icon: const Icon(Icons.done),
                    label: const AppText('提早完成這次輸入'),
                  ),
              ],
              if (_menu.busy)
                OutlinedButton(
                  onPressed: () async {
                    _invalidateVoice();
                    final cancelling = _menu.cancel();
                    await _stop();
                    await cancelling;
                  },
                  child: const AppText('取消目前操作'),
                ),
              if (canReadPhoto && !_photoOnly)
                OutlinedButton.icon(
                  key: const ValueKey('reading-question'),
                  onPressed: _menu.canSearch ? _askPhotoQuestion : null,
                  icon: const Icon(Icons.question_answer_outlined),
                  label: const AppText('問呢張相'),
                ),
              if (hasLocalText && (!_photoOnly || offerOffline))
                FilledButton.icon(
                  onPressed: readOriginal,
                  icon: const Icon(Icons.volume_up_outlined),
                  label: AppText(readLabel),
                ),
              const SizedBox(height: 12),
              FilledButton.icon(
                key: const ValueKey('capture-menu'),
                onPressed: _captureAction(
                  guidedDefault
                      ? MenuImageSource.guided
                      : MenuImageSource.camera,
                ),
                icon: const Icon(Icons.document_scanner_outlined),
                label: AppText(
                  widget.generalReading
                      ? (document == null ? '拍攝文字' : '重新拍攝文字')
                      : (document == null ? '拍攝菜單' : '重新拍攝菜單'),
                ),
              ),
              const SizedBox(height: 8),
              if (!widget.generalReading && _menu.reader.supported) ...[
                OutlinedButton.icon(
                  key: const ValueKey('guided-capture-menu'),
                  onPressed: _captureAction(MenuImageSource.guided),
                  icon: const Icon(Icons.record_voice_over_outlined),
                  label: const AppText('語音取景拍攝'),
                ),
                const SizedBox(height: 8),
              ],
              if (!widget.generalReading)
                OutlinedButton.icon(
                  onPressed: _captureAction(MenuImageSource.library),
                  icon: const Icon(Icons.photo_library_outlined),
                  label: const AppText('選取一張菜單照片'),
                ),
              if (_showMenu)
                TextButton(
                  key: const ValueKey('scan-menu'),
                  onPressed: _captureAction(MenuImageSource.scanner),
                  child: const AppText('文件掃描（選用，可拍多頁）'),
                ),
              if (!widget.generalReading)
                const AppText(
                  '拍攝時將菜單文字放入鏡頭，盡量保持平穩及避免反光。密集菜單可近距離分區拍攝。使用系統相機拍照，再選擇使用照片；照片只用於本次讀字，不加入訓練上傳。',
                ),
              if (_menu.questionAnswer case final answer? when reading) ...[
                Text(
                  answer.spoken(english),
                  key: const ValueKey('reading-menu-answer'),
                ),
                if (answer.totalCents != null)
                  TextButton(
                    onPressed: () =>
                        _say(answer.totalReadout(english), literal: true),
                    child: const AppText('按以上兩項各一份讀出小計'),
                  ),
              ],
              if (widget.generalReading && _outputBusy)
                OutlinedButton(
                  onPressed: _stop,
                  child: const AppText('停止 App 朗讀'),
                ),
              if (widget.generalReading && _menu.reader.supported)
                ExpansionTile(
                  key: ValueKey(_showMenu ? 'menu-options' : 'reading-options'),
                  title: const AppText('更多選項'),
                  children: [
                    ListTile(
                      key: guidedDefault
                          ? null
                          : const ValueKey('guided-capture-menu'),
                      title: AppText(guidedDefault ? '一般相機' : '語音取景拍攝'),
                      onTap: _captureAction(
                        guidedDefault
                            ? MenuImageSource.camera
                            : MenuImageSource.guided,
                      ),
                    ),
                    ListTile(
                      title: const AppText('選取照片'),
                      onTap: _captureAction(MenuImageSource.library),
                    ),
                    if (document != null && !_photoOnly)
                      ListTile(
                        title: AppText(_showMenu ? '返回文字結果' : '菜單查價'),
                        onTap: _menu.busy
                            ? null
                            : () {
                                _invalidateVoice();
                                unawaited(_stop());
                                setState(() {
                                  _showMenu = !_showMenu;
                                  _visibleLimit = 30;
                                });
                              },
                      ),
                    if (_menu.readingAnswer case final answer? when reading)
                      ListTile(
                        title: const AppText('重聽答案'),
                        onTap: _menu.busy
                            ? null
                            : () => _say(answer.spoken(english), literal: true),
                      ),
                    if (_photoOnly && hasLocalText && !offerOffline)
                      ListTile(
                        title: AppText(readLabel),
                        onTap: readOriginal,
                      ),
                    if (!_photoOnly && hasLocalText)
                      ListTile(
                        title: const AppText('找字詞'),
                        onTap: _menu.busy ? null : () => _findWord(document!),
                      ),
                  ],
                ),
              if (widget.generalReading &&
                  _showMenu &&
                  document?.menuUnavailable == true)
                const AppText('部分菜單內容未能辨識。'),
              if (document != null && _showMenu) ...[
                if (document.photo case final photo?)
                  if (fitsMenuAnalysis(photo))
                    OutlinedButton.icon(
                      key: const ValueKey('menu-ai'),
                      onPressed: _menu.canSearch ? _analyze : null,
                      icon: const Icon(Icons.auto_awesome_outlined),
                      label: AppText(
                        _menu.showingAi
                            ? '返回本機菜單'
                            : _menu.hasSuggestions
                            ? '查看今次 AI 配對'
                            : 'AI 分析餐牌（需傳送相片）',
                      ),
                    )
                  else
                    const AppText('餐牌文字太多，請分區拍攝再用 AI。'),
                if (_canCheckPrice(document))
                  OutlinedButton.icon(
                    key: const ValueKey('menu-question'),
                    onPressed: _menu.canSearch ? _askPhotoQuestion : null,
                    icon: const Icon(Icons.question_answer_outlined),
                    label: const AppText('問今次餐牌'),
                  ),
                if (_menu.questionAnswer case final answer?) ...[
                  Text(
                    answer.spoken(english),
                    key: const ValueKey('menu-question-answer'),
                  ),
                  if (answer.totalCents != null)
                    OutlinedButton(
                      onPressed: _menu.canSearch
                          ? () => _say(
                              answer.totalReadout(english),
                              literal: true,
                            )
                          : null,
                      child: const AppText('按以上兩項各一份讀出小計'),
                    ),
                ],
                if (_menu.showingAi)
                  const AppText('AI 配對待核對，未必包括所有菜式。可查看菜單原文。'),
                const SizedBox(height: 20),
                FilledButton.icon(
                  key: const ValueKey('voice-menu-search'),
                  onPressed: _menu.canSearch ? () => _voice() : null,
                  icon: const Icon(Icons.mic_none),
                  label: const AppText('語音搜尋菜式'),
                ),
                const SizedBox(height: 12),
                const ExcludeSemantics(child: AppText('想食的菜式')),
                const SizedBox(height: 8),
                Semantics(
                  label: context.tr('想食的菜式'),
                  child: TextField(
                    controller: _query,
                    focusNode: _searchFocus,
                    enabled: _menu.canSearch,
                    decoration: InputDecoration(
                      hintText: context.tr('例如：牛腩飯'),
                      border: OutlineInputBorder(),
                    ),
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _search(),
                  ),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: _menu.canSearch ? _search : null,
                  child: const AppText('文字搜尋'),
                ),
                TextButton(
                  onPressed: !_menu.busy
                      ? () {
                          _query.clear();
                          _menu.search('');
                        }
                      : null,
                  child: const AppText('清除搜尋，返回全部分類'),
                ),
                Semantics(
                  header: true,
                  child: AppText(
                    '菜單分類',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final section in [null, ..._menu.activeMenu!.sections])
                      ChoiceChip(
                        label: section == null
                            ? const AppText('全部')
                            : Text(section),
                        selected: _menu.section == section,
                        onSelected: _menu.busy
                            ? null
                            : (_) => _menu.selectSection(section),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                AppText('目前 ${results.length} 項。分類及價錢按照片文字整理，多欄或反光可能影響配對。'),
                if (results.isEmpty) const AppText('呢次辨識結果搵唔到相符內容，可修改搜尋或重拍。'),
                ...results
                    .take(_visibleLimit)
                    .map(
                      (entry) => Card(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              AppText(
                                entry.text,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              AppText(
                                '第 ${entry.page} 頁 · ${entry.section}${entry.uncertain ? " · 文字待核對" : ""}',
                              ),
                              if (entry.prices.isEmpty) const AppText('未能確認價錢'),
                              if (entry.unpairedPrices.isNotEmpty)
                                _reviewPrices(entry),
                              OutlinedButton(
                                onPressed: _menu.busy
                                    ? null
                                    : () => _say(entry.spoken),
                                child: AppText('重播 ${entry.name}'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                if (results.length > _visibleLimit)
                  OutlinedButton(
                    onPressed: () => setState(() => _visibleLimit += 30),
                    child: const AppText('顯示更多菜單內容'),
                  ),
                TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      scrollable: true,
                      title: const AppText('菜單辨識原文'),
                      content: SelectableText(document.original),
                      actions: [
                        TextButton(
                          onPressed: () async {
                            await Clipboard.setData(
                              ClipboardData(text: document.diagnostics),
                            );
                            if (ctx.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: AppText('已複製辨識排查資料。')),
                              );
                            }
                          },
                          child: const AppText('複製排查資料'),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: const AppText('關閉'),
                        ),
                      ],
                    ),
                  ),
                  child: const AppText('查看辨識原文'),
                ),
              ],
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
  }
}
