import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../settings/app_settings.dart';
import 'menu_document.dart';

class MenuFailure implements Exception {
  const MenuFailure(this.message, {this.code = 'failed'});
  final String message, code;
}

enum MenuSpeechPhase { preparing, listening, finishing }

enum MenuSpeechOutcome { finalText, noSpeech, timeout, cancelled }

class MenuSpeechResult {
  const MenuSpeechResult(this.outcome, {this.text = ''});
  final MenuSpeechOutcome outcome;
  final String text;
  factory MenuSpeechResult.fromMap(Map? value) => value == null
      ? const MenuSpeechResult(MenuSpeechOutcome.cancelled)
      : MenuSpeechResult(
          MenuSpeechOutcome.values.byName(value['outcome'] as String),
          text: value['text'] as String? ?? '',
        );
}

enum MenuImageSource { camera, library, scanner, guided }

abstract class MenuReader {
  bool get supported;
  Future<bool> isVoiceOverRunning();
  Future<MenuDocument?> read(
    MenuImageSource source, {
    required void Function() onRecognizing,
  });
  Future<MenuSpeechResult> listen({
    required bool allowNetwork,
    required void Function(String) onPartial,
    required void Function(MenuSpeechPhase) onPhase,
  });
  Future<void> finishListening();
  Future<void> cancel();
  void dispose();
}

class NativeMenuReader implements MenuReader {
  NativeMenuReader({
    MethodChannel? channel,
    this.includeGeneral = false,
    this.photoOnly = false,
    this.settings,
  }) : _channel = channel ?? const MethodChannel('hk.pathguide/menu') {
    _channel.setMethodCallHandler((call) async {
      final data = call.arguments as Map?;
      if (data != null && data['requestId'] == _requestId) {
        _onEvent?.call(call.method, data);
      }
    });
  }
  final MethodChannel _channel;
  final bool includeGeneral, photoOnly;
  final AppSettings? settings;
  String _requestId = '';
  static int _sequence = 0;
  void Function(String, Map)? _onEvent;

  String _begin(String kind, [void Function(String, Map)? onEvent]) {
    _onEvent = onEvent;
    return _requestId =
        '$kind-${DateTime.now().microsecondsSinceEpoch}-${++_sequence}';
  }

  List<MenuLine> _lines(List rows) =>
      rows.map((row) => MenuLine.fromMap(row as Map)).toList();
  @override
  bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
  @override
  Future<bool> isVoiceOverRunning() async {
    try {
      return await _invoke<bool>('isVoiceOverRunning', {}) ?? false;
    } on MenuFailure {
      return false;
    }
  }

  Future<T?> _invoke<T>(String method, Map<String, Object> data) async {
    if (!supported) throw const MenuFailure('菜單閱讀目前先支援 iPhone。');
    try {
      return await _channel.invokeMethod<T>(method, data);
    } on PlatformException catch (e) {
      throw MenuFailure(e.message ?? '未能完成，請重試。', code: e.code);
    } on MissingPluginException {
      throw const MenuFailure('請重新安裝包含菜單功能的 App。');
    }
  }

  @override
  Future<MenuDocument?> read(
    MenuImageSource source, {
    required void Function() onRecognizing,
  }) async {
    const menu = bool.fromEnvironment('MENU_AI_ENABLED');
    final reading =
        includeGeneral && const bool.fromEnvironment('READING_AI_ENABLED');
    final prepareOnly = includeGeneral && photoOnly;
    final response = await _invoke<Map>('readMenu', {
      'requestId': _begin('menu', (event, _) {
        if (event == 'recognizing') onRecognizing();
      }),
      'source': source.name,
      if (source == MenuImageSource.guided) ...{
        'english': settings?.language == AppLanguage.english,
        'speechRate': (settings?.speechSpeed ?? SpeechSpeed.normal).rate,
      },
      if (includeGeneral) 'includeGeneral': true,
      if (menu || reading || prepareOnly) 'prepareMenuImage': true,
      if (prepareOnly) 'photoOnly': true,
      if (photoAiDetailTrial) 'preferPhotoDetail': true,
    });
    if (response == null) return null;
    final pages = (response['pages'] as num).toInt();
    final image = (menu || reading || prepareOnly)
        ? response['menuImage'] as Uint8List?
        : null;
    final readingLines = _lines(response['readingLines'] as List? ?? const []);
    final readingLimited = response['readingLimited'] == true;
    final warnings = (response['warnings'] as List? ?? const []).cast<String>();
    final truncated = response['truncated'] == true;
    if (prepareOnly) {
      return MenuDocument(
        entries: const [],
        original: '',
        readingLines: readingLines,
        readingLimited: readingLimited,
        warnings: warnings,
        pages: pages,
        truncated: truncated,
        readingPhoto: menuPhotoFromJpeg(image, pages),
      );
    }
    return parseMenu(
      _lines(response['lines'] as List),
      menuImage: menu ? image : null,
      readingImage: reading ? image : null,
      pages: pages,
      truncated: truncated,
      warnings: warnings,
      readingLines: readingLines,
      readingLimited: readingLimited,
      menuUnavailable: response['menuUnavailable'] == true,
      engineVersion: response['ocrVersion'] as String? ?? 'unknown',
    );
  }

  @override
  Future<MenuSpeechResult> listen({
    required bool allowNetwork,
    required void Function(String) onPartial,
    required void Function(MenuSpeechPhase) onPhase,
  }) async {
    final requestId = _begin('voice', (event, data) {
      if (event == 'speechPhase') {
        onPhase(MenuSpeechPhase.values.byName(data['phase'] as String));
      } else if (event == 'speechPartial') {
        onPartial(data['text'] as String? ?? '');
      }
    });
    onPhase(MenuSpeechPhase.preparing);
    return MenuSpeechResult.fromMap(
      await _invoke<Map>('listenMenuQuery', {
        'requestId': requestId,
        'allowNetwork': allowNetwork,
      }),
    );
  }

  @override
  Future<void> finishListening() =>
      _channel.invokeMethod<void>('finishMenuSpeech');
  @override
  Future<void> cancel() async {
    _begin('cancel');
    try {
      await _channel.invokeMethod<void>('cancelMenu');
    } catch (_) {}
  }

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
  }
}
