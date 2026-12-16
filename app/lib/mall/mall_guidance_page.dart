import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kDebugMode;

import '../l10n/app_language.dart';
import '../vision/result_summary.dart';
import '../scene/scene_backend.dart';
import '../secure_id.dart';
import '../tts/announcer.dart';
import '../tts/speech_coordinator.dart';
import 'mall_stationary_scene_trial.dart';
import 'mall_environment_trial.dart';

import '../ui/screen_reader.dart';
import '../ui/walking_action_button.dart';
import '../route_memory/route_observation_source.dart';
import '../navigation/navigation_help.dart';
import '../navigation/route_speech.dart';
import '../settings/app_settings.dart';
import '../tts/flutter_tts_speaker.dart';
import 'mall_camera.dart';
import 'mall_map.dart';
import 'mall_navigation.dart';
import 'mall_recording.dart';
import 'mall_store.dart';
import 'mall_widgets.dart';

class MallGuidancePage extends StatefulWidget {
  const MallGuidancePage({
    super.key,
    required this.settings,
    required this.store,
    required this.saved,
    required this.startId,
    required this.shopId,
    this.previewBuilder,
  });

  final AppSettings settings;
  final MallStore store;
  final MallSavedMap saved;
  final String startId, shopId;
  final WidgetBuilder? previewBuilder;

  @override
  State<MallGuidancePage> createState() => _MallGuidancePageState();
}

class _MallGuidancePageState extends State<MallGuidancePage>
    with WidgetsBindingObserver, RouteSpeech<MallGuidancePage> {
  late MallSavedMap _saved = widget.saved;
  late final _navigation = MallNavigation(
    _saved.map,
    startId: widget.startId,
    shopId: widget.shopId,
  );
  late final _camera = MallCamera();
  static const _trialBuild = kDebugMode &&
      bool.fromEnvironment('PATHGUIDE_SHARED_MALL_TRIAL');
  late final _environmentTrial = MallEnvironmentTrial(
    prepare: _camera.prepareSharedRecognition,
    recognize: _camera.recognizeSharedFrame,
    now: () => _camera.now,
    available: () => _trialAvailable && !_sceneTrial.active && _camera.recentlyStationary,
    threshold: () => settings.speakThreshold,
  );

  static const _sceneTrialBuild = _trialBuild &&
      bool.fromEnvironment('SCENE_DESCRIPTION_ENABLED');
  bool get _trialAvailable =>
      mounted && _camera.running && !_helpOpen && !_ending &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  late final _sceneTrial = MallStationarySceneTrial(
    capture: () async {
      await _pollSettled?.future;
      if (!_trialAvailable || !_sceneTrial.active) return null;
      return _camera.captureTrialScene();
    },
    describe: (photo, current) async {
      final reply = await FirebaseSceneBackend().describe(
        photo, newSecureId(), isCurrent: current,
      );
      return reply.text;
    },
    available: () => _trialAvailable,
  );
  Completer<void>? _pollSettled;
  late final _trialVoice = SpeechCoordinator(_MallTrialOutput(this));
  late final _trialAnnouncer = Announcer(
    speaker: _MallTrialEnvironmentOutput(this),
    minSpeakScore: settings.speakThreshold,
  );
  int _trialSpeechEpoch = 0;
  int? _lastTrialSpokenSequence;
  bool _autoTrialObjects = false;
  String? _trialSpeechText, _environmentNotice;

  void _environmentChanged() {
    if (!mounted) return;
    final frame = _environmentTrial.currentFrame;
    if (frame == null) {
      _trialAnnouncer.enabled = false;
      unawaited(_trialVoice.stopOwned(SpeechChannel.environment));
      if (!_environmentTrial.requested) {
        _autoTrialObjects = false;
        _lastTrialSpokenSequence = null;
        _trialAnnouncer.reset();
      }
    } else if (_autoTrialObjects && settings.objectSpeech &&
        !MediaQuery.accessibleNavigationOf(context) &&
        !_sceneTrial.active &&
        _lastTrialSpokenSequence != frame.sequence) {
      _lastTrialSpokenSequence = frame.sequence;
      _trialAnnouncer.minSpeakScore = settings.speakThreshold;
      _trialAnnouncer.enabled = true;
      _trialAnnouncer.onFrame(frame.detections);
      final speech = _trialAnnouncer.lastSpeech;
      if (speech != null) unawaited(speech.catchError((Object _) {}));
    }
    setState(() {});
  }

  void _sceneChanged() {
    if (mounted) setState(() {});
  }

  @override
  Future<void> say(String message, {bool Function()? isCurrent}) async {
    if (!_trialBuild) {
      await super.say(message, isCurrent: isCurrent);
      return;
    }
    final epoch = ++_trialSpeechEpoch;
    invalidateSpeech();
    try {
      await _trialVoice.speakNavigation(
        message,
        isCurrent: () => mounted && !_helpOpen && !_ending &&
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
            epoch == _trialSpeechEpoch && (isCurrent?.call() ?? true),
      );
    } catch (_) {}
  }

  @override
  Future<void> stopSpeech() async {
    if (!_trialBuild) {
      await super.stopSpeech();
      return;
    }
    ++_trialSpeechEpoch;
    invalidateSpeech();
    await _trialVoice.stop();
  }

  Future<void> _trialOutputSpeak(String text) async {
    if (!mounted || _helpOpen || _ending ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
    if (MediaQuery.accessibleNavigationOf(context)) {
      if (MediaQuery.supportsAnnounceOf(context)) {
        await context.announceToScreenReader(text);
      } else {
        setState(() => _trialSpeechText = text);
      }
      return;
    }
    await routeSpeaker.speak(text);
  }

  Future<void> _trialOutputStop() async {
    if (mounted && _trialSpeechText != null) {
      setState(() => _trialSpeechText = null);
    }
    await routeSpeaker.stop();
  }

  bool _environmentCurrent(SharedRouteRecognitionFrame frame) =>
      _trialAvailable && !_sceneTrial.active &&
      identical(_environmentTrial.currentFrame, frame);

  Future<void> _readTrialEnvironment() async {
    final frame = _environmentTrial.currentFrame;
    if (frame == null || !_environmentCurrent(frame)) return;
    if (_trialVoice.owner == SpeechChannel.navigation) {
      setState(() => _environmentNotice = t(
        '導航提示優先，請稍後重聽。',
        'Navigation speech has priority. Try again shortly.',
      ));
      return;
    }
    setState(() => _environmentNotice = null);
    final summary = appText(
      resultSummary(frame.detections, minScore: settings.speakThreshold),
      settings.language,
    );
    try {
      await _trialVoice.channel(SpeechChannel.environment).trySpeak(
        summary,
        isCurrent: () => _environmentCurrent(frame),
      );
    } catch (_) {}
  }

  void _openSceneTrial() {
    if (!_sceneTrialBuild || !_camera.recentlyStationary || !_sceneTrial.open()) return;
    _environmentTrial.disable();
    _navigation.cameraPaused();
    _refresh(force: true);
  }

  void _closeSceneTrial({required bool resume}) {
    if (!_sceneTrial.active) return;
    _sceneTrial.close();
    unawaited(_trialVoice.stopOwned(SpeechChannel.scene));
    if (resume && _trialAvailable) {
      _navigation.seekPosition(now: _camera.now);
      _refresh(force: true);
    }
  }

  Future<void> _readSceneTrial() async {
    final text = _sceneTrial.description;
    final generation = _sceneTrial.generation;
    if (text == null || !_sceneTrial.active || !_trialAvailable) return;
    try {
      await _trialVoice.speakScene(
        '${t('拍攝時相片描述，唔係目前環境或導航指示。', 'Description of the captured photo, not current surroundings or directions.')} $text',
        isCurrent: () => _trialAvailable && _sceneTrial.active &&
            _sceneTrial.generation == generation &&
            _sceneTrial.description == text,
        onEvent: (_) {},
      );
    } catch (_) {}
  }

  Widget _sceneTrialPanel() {
    final scene = _sceneTrial;
    if (!scene.active) {
      return walkingActionButton(
        onPressed: _trialAvailable && _camera.recentlyStationary && !scene.busy
            ? _openSceneTrial : null,
        label: Text(t('停步場景試驗', 'Stationary scene trial')),
      );
    }
    return Column(
      key: const ValueKey('mall-stationary-scene-trial'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(t(
          '導航已暫停。請保持停步。按同意後，只拍攝一張相片交現有 Qwen 服務分析，受帳號及費用限制。相片描述唔代表目前環境。',
          'Guidance is paused. Stay still. If you agree, one photo is sent to the existing Qwen service, subject to account and cost limits. The description does not represent current surroundings.',
        )),
        if (!scene.attempted)
          walkingActionButton(
            onPressed: _trialAvailable && !scene.busy
                ? () => unawaited(scene.submitWithConsent())
                : null,
            label: Text(t('同意並拍攝一張相片', 'Agree and capture one photo')),
          ),
        if (scene.busy)
          Text(t('相片描述處理中；可以返回導航。', 'Analysing the photo; you may return to guidance.')),
        if (scene.failed)
          Text(t('未能取得相片描述。', 'Photo description unavailable.')),
        if (scene.description case final description?) ...[
          Text(t('拍攝時相片描述', 'Captured photo description')),
          Text(description),
          walkingActionButton(
            onPressed: _readSceneTrial,
            label: Text(t('重聽相片描述', 'Hear photo description')),
          ),
        ],
        walkingActionButton(
          primary: true,
          onPressed: () => _closeSceneTrial(resume: true),
          label: Text(t('返回導航並重新定位', 'Return to guidance and recheck position')),
        ),
      ],
    );
  }
  late final Map<String, Uint8List> _references;
  late final Map<String, Uint8List> _entranceImages;
  @override
  late final FlutterTtsSpeaker routeSpeaker;
  late MallCue _displayCue;
  late Timer _timer;
  bool _helpOpen = false;
  Future<bool>? _helpStop;
  bool _polling = false, _wasRunning = false, _ending = false, _saving = false;
  String? _walkingStatus, _unsavedClosure;
  @override
  bool get speechAllowed => !_helpOpen;
  AppSettings get settings => widget.settings;
  MallShop get shop => _saved.map.shops[widget.shopId]!;
  String t(String zh, String en) => mallText(settings, zh, en);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _displayCue = _navigation.cue;
    final features = {
      for (final view in _saved.views) view.viewId: view.featureSha,
    };
    _references = {
      for (final id in _navigation.referenceIds)
        id: _saved.media[features[id]]!,
    };
    final doorViews = {
      for (final edgeId in shop.entrances.keys)
        _saved.map.segments[edgeId]!.endViewId,
    };
    _entranceImages = {
      for (final v in _saved.views)
        if (doorViews.contains(v.viewId)) v.viewId: _saved.media[v.imageSha]!,
    };
    routeSpeaker = FlutterTtsSpeaker(
      cantoneseOnly: settings.language == AppLanguage.chinese,
      language: settings.language,
      speechRate: settings.speechSpeed.rate,
    );
    _camera.addListener(_cameraChanged);
    if (_trialBuild) {
      _environmentTrial.addListener(_environmentChanged);
      _sceneTrial.addListener(_sceneChanged);
    }
    _timer = Timer.periodic(const Duration(milliseconds: 800), (_) => _poll());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_start());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer.cancel();
    if (_trialBuild) {
      _environmentTrial.removeListener(_environmentChanged);
      _environmentTrial.dispose();
      _sceneTrial.removeListener(_sceneChanged);
      _sceneTrial.dispose();
    }
    _camera.removeListener(_cameraChanged);
    _camera.dispose();
    unawaited(stopSpeech());
    super.dispose();
  }

  Future<void> _start() async {
    await _camera.start(_saved.map.id, _saved.version, walking: true);
    if (!mounted || _ending) return;
    if (!_camera.running) {
      final status = mallCameraStatus(settings, _camera.status);
      if (status != null) await say(status);
      return;
    }
    _navigation.seekPosition(restartCamera: true, now: _camera.now);
    _walkingStatus = null;
    _refresh(force: true);
  }

  void _cameraChanged() {
    if (!mounted) return;
    final hadScene = _trialBuild && _sceneTrial.active;
    if (_trialBuild && !_camera.running) {
      if (_environmentTrial.requested) _environmentTrial.disable();
      if (hadScene) _closeSceneTrial(resume: false);
    }
    if (_wasRunning && !_camera.running && !_ending) {
      _navigation.cameraPaused();
      _refresh(force: hadScene);
    }
    _wasRunning = _camera.running;
    setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_trialBuild && state != AppLifecycleState.resumed) {
      final hadScene = _sceneTrial.active;
      if (_environmentTrial.requested) _environmentTrial.disable();
      _closeSceneTrial(resume: false);
      unawaited(stopSpeech());
      // Inactive alone does not necessarily release MallCamera. Do not leave
      // the scene's paused localisation state with a still-running camera.
      if (hadScene && _camera.running) {
        unawaited(_camera.stop(reason: RouteCaptureStatus.paused));
      }
    }
    if (state == AppLifecycleState.resumed &&
        mounted &&
        _displayCue.kind == MallCueKind.cameraPaused) {
      unawaited(say(_message(_displayCue)));
    }
  }

  String? get _walkingWarning => switch (_walkingStatus) {
    'denied' => t(
      '步行訊號未能使用，導航已暫停。請喺設定允許動作與健身，再重新辨認位置，或返回。',
      'Guidance paused. Allow Motion & Fitness in Settings, then recheck your position, or go back.',
    ),
    'unavailable' => t(
      '步行訊號未能使用，導航已暫停。可暫停再開相機重試，或返回。',
      'Walking data unavailable. Guidance paused. Restart the camera to retry, or go back.',
    ),
    'pending' => t(
      '等候動作與健身授權，暫時未能導航。',
      'Waiting for Motion & Fitness permission. Guidance paused.',
    ),
    _ => null,
  };

  Future<void> _poll() async {
    if (!mounted || !_camera.running || _ending ||
        (_trialBuild && (_sceneTrial.active ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed))) return;
    if (_walkingWarning == null) {
      _navigation.tick(_camera.now);
      _refresh();
    }
    if (_polling) return;
    _polling = true;
    final settled = Completer<void>();
    _pollSettled = settled;
    try {
      final result = await _camera.observe(
        _references,
        entranceImages: _entranceImages,
        hasSigns: _navigation.hasSigns,
      );
      if (!mounted || _ending || !_camera.running || result == null ||
          (_trialBuild && (_sceneTrial.active ||
            WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed))) return;
      final previousWarning = _walkingWarning;
      final status = switch (result.walkingStatus) {
        'available' || 'pending' || 'denied' => result.walkingStatus,
        _ => 'unavailable',
      };
      if (_walkingStatus != status) {
        setState(() => _walkingStatus = status);
      }
      if (_walkingWarning != previousWarning) {
        _navigation.seekPosition(now: _camera.now);
        _refresh(force: true);
        return;
      }
      if (_walkingWarning != null) return;
      _navigation.observe(result.observation, now: _camera.now);
      _refresh();
    } finally {
      _polling = false;
      _pollSettled = null;
      settled.complete();
      if (_trialBuild && mounted && !_ending && !_helpOpen &&
          !_sceneTrial.active) {
        if (!_camera.recentlyStationary && _environmentTrial.requested) {
          _environmentTrial.disable();
        } else {
          unawaited(_environmentTrial.poll());
        }
        setState(() {});
      }
    }
  }

  Widget _environmentTrialPanel() {
    final trial = _environmentTrial;
    final frame = trial.currentFrame;
    return Column(
      key: const ValueKey('mall-environment-trial'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(t(
          '工程試驗：只供停步、有人陪同的測試。不可依賴結果出行或避障。',
          'Engineering trial: stationary, supervised testing only. Do not rely on results for travel or obstacle avoidance.',
        )),
        SwitchListTile(
          title: Text(t('同幀物件辨識試驗', 'Shared-frame recognition trial')),
          value: trial.requested,
          onChanged: _ending || _helpOpen || !_camera.running ||
                  _sceneTrial.active || (!trial.requested &&
                      (trial.busy || !_camera.recentlyStationary))
              ? null
              : (enabled) {
                  if (enabled) {
                    unawaited(trial.enable());
                  } else {
                    trial.disable();
                  }
                },
        ),
        if (trial.requested)
          Text(trial.failed
              ? t('模型未能準備，請關閉試驗再試。', 'Model unavailable. Turn the trial off and retry.')
              : !trial.ready
              ? t('正在準備模型。', 'Preparing model.')
              : frame == null
              ? t('暫時未有有效辨識結果。', 'No current recognition result.')
              : appText(resultSummary(frame.detections,
                  minScore: settings.speakThreshold), settings.language)),
        if (trial.requested) ...[
          walkingActionButton(
            onPressed: frame != null ? _readTrialEnvironment : null,
            label: Text(t('重聽環境（試驗）', 'Hear surroundings (trial)')),
          ),
          if (_environmentNotice != null) Text(_environmentNotice!),
          if (!MediaQuery.accessibleNavigationOf(context))
            SwitchListTile(
              title: Text(t('自動物件播報（試驗）', 'Automatic object prompts (trial)')),
              value: _autoTrialObjects,
              onChanged: trial.ready ? (enabled) {
                setState(() => _autoTrialObjects = enabled);
                if (!enabled) {
                  unawaited(_trialAnnouncer.cancel().catchError((Object _) {}));
                }
              } : null,
            ),
        ],
        if (_sceneTrialBuild) _sceneTrialPanel(),
      ],
    );
  }

  void _repeatGuidance() {
    if (_ending) return;
    if (_trialBuild && _sceneTrial.active) {
      unawaited(say(_message(_displayCue)));
      return;
    }
    String? status;
    if (_camera.running) {
      if (_walkingWarning == null) _navigation.tick(_camera.now);
      if (_navigation.cue != _displayCue) {
        _refresh();
        return;
      }
    } else {
      status = _camera.status == RouteCaptureStatus.paused
          ? _pausedHint
          : mallCameraStatus(settings, _camera.status);
    }
    unawaited(say(status ?? _message(_displayCue)));
  }

  String _lastPositionMessage() {
    final last = _navigation.lastConfirmed;
    return last == null
        ? t('暫時未確認你喺邊。', 'Your position has not been confirmed.')
        : t(
            '最近確認位置係 ${last.name}。',
            'Last confirmed position was ${last.name}.',
          );
  }

  void _readPosition() {
    if (_ending || _helpOpen) return;
    if (_trialBuild && _sceneTrial.active) {
      unawaited(say(_lastPositionMessage()));
      return;
    }
    if (_camera.running && _walkingWarning == null) {
      _navigation.tick(_camera.now);
      if (_navigation.cue != _displayCue) {
        // Prefer the new loss-of-position announcement to an older readback.
        _refresh();
        return;
      }
    }
    final sign = _camera.running && _walkingWarning == null
        ? _navigation.visibleSign
        : null;
    unawaited(say([
      _lastPositionMessage(),
      if (sign != null)
        t('鏡頭見到店招 $sign。', 'The camera sees the sign $sign.'),
    ].join(' ')));
  }

  void _pauseForHelp() {
    _helpOpen = true;
    if (_trialBuild) {
      _environmentTrial.disable();
      _closeSceneTrial(resume: false);
    }
    unawaited(stopSpeech());
    _navigation.cameraPaused();
    _refresh();
    _helpStop = _camera.stop(reason: RouteCaptureStatus.paused);
  }

  String get _pausedHint => t(
    '相機已暫停。請停低，按「開相機辨認位置」重新核對位置同面向。',
    'Camera paused. Stop and tap “Start camera to check position” to verify your position and facing.',
  );

  void _closeHelp() {
    _helpOpen = false;
    final ticket = speechEpoch;
    final stopped = _helpStop;
    _helpStop = null;
    // Let the underlying route regain focus and wait for the camera stop
    // acknowledgement. A newer interaction supersedes this announcement.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await stopped;
      if (!mounted ||
          _ending ||
          _helpOpen ||
          _camera.running ||
          ticket != speechEpoch ||
          ModalRoute.of(context)?.isCurrent != true ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      _repeatGuidance();
    });
  }

  void _refresh({bool force = false}) {
    final next = _navigation.cue;
    if (!mounted || (!force && next == _displayCue)) return;
    final oldDirection = _displayCue.direction;
    setState(() => _displayCue = next);
    invalidateSpeech();
    if (_trialBuild) ++_trialSpeechEpoch;
    if (oldDirection != null && next.kind == MallCueKind.checking) {
      final paused = t(
        '方向提示已暫停。請企定，保持鏡頭向前，等候重新辨認。',
        'Directions paused. Stand still with the camera facing forward while your position is checked.',
      );
      unawaited(say(paused));
    } else if (next.kind == MallCueKind.checking ||
        next.kind == MallCueKind.ended) {
      if (_trialBuild) {
        unawaited(stopSpeech());
      } else if (!MediaQuery.accessibleNavigationOf(context)) {
        unawaited(routeSpeaker.stop());
      }
    } else {
      unawaited(say(_message(next)));
    }
  }

  String _message(MallCue cue) {
    if (_trialBuild && _sceneTrial.active) {
      return t(
        '導航已暫停。請保持停步，場景試驗結束後重新定位。',
        'Guidance is paused. Stay still and recheck your position after the scene trial.',
      );
    }
    if (cue.kind == MallCueKind.seeking && _walkingWarning != null) {
      return _walkingWarning!;
    }
    final point = cue.landmark;
    String startLabel() => mallStartLabel(settings, _saved.map, widget.startId);
    final turn = cue.direction == null
        ? ''
        : mallDirection(settings, cue.direction!);
    return switch (cue.kind) {
      MallCueKind.cameraPaused => t(
        '方向提示已暫停，相機已中斷。請停低，按「開相機辨認位置」重新開始核對。',
        'Directions paused. The camera was interrupted. Stop and tap “Start camera to check position”.',
      ),
      MallCueKind.seeking =>
        point == null
            ? t(
                '正核對起點：${startLabel()}。請企定，保持鏡頭向前。',
                'Checking the recorded start: ${startLabel()}. Stand still with the camera facing forward.',
              )
            : t(
                '方向提示已暫停，正重新辨認位置同面向。最近確認位置係 $point。',
                'Directions paused. Checking your position and facing. Last confirmed at $point.',
              ),
      MallCueKind.alignmentHelp => t(
        '未認到起點。錄製資料係${startLabel()}。請停低，核對樓層同面向，確保鏡頭冇遮擋。可以按重新辨認位置，或者返回再揀起點。',
        'Start not confirmed. Recorded start: ${startLabel()}. Stop, check the floor and facing, and uncover the camera. Recheck position or go back to choose another start.',
      ),
      MallCueKind.recovered => t(
        '已重新確認 $point 同面向。恢復去 ${shop.name} 嘅導航。',
        'Position and facing confirmed again at $point. Guidance to ${shop.name} resumed.',
      ),
      MallCueKind.located => t(
        '已確認 $point。開始去 ${shop.name}。',
        'Confirmed $point. Guidance to ${shop.name} has started.',
      ),
      MallCueKind.checking => t('正核對沿途畫面。', 'Checking the recorded views.'),
      MallCueKind.prepareTurn => t(
        '就到 $point，準備$turn。',
        'Approaching $point. Prepare to $turn.',
      ),
      MallCueKind.turn => t(
        '到 $point，喺呢度$turn。',
        'At $point. ${turn.substring(0, 1).toUpperCase()}${turn.substring(1)} here.',
      ),
      MallCueKind.rerouted => t(
        '已確認 $point，改用另一條已錄路線去 ${shop.name}。喺呢度$turn。',
        'Confirmed $point. Using another recorded route to ${shop.name}. ${turn.substring(0, 1).toUpperCase()}${turn.substring(1)} here.',
      ),
      MallCueKind.unmapped =>
        point == null
            ? t(
                '由所揀起點去 ${shop.name} 嘅路段未錄齊。',
                'The recorded route from this starting point to ${shop.name} is incomplete.',
              )
            : t(
                '已確認 $point。由呢度去 ${shop.name} 嘅後段未錄。方向提示已暫停。',
                'Confirmed $point. The rest of the route to ${shop.name} is unrecorded. Directions paused.',
              ),
      MallCueKind.lost => t(
        '方向提示已暫停。請企定，確認鏡頭冇遮擋，向前等候重新辨認。如果仍然未認到，按「重新辨認位置」，或請同行者協助。',
        'Directions paused. Stand still, uncover the camera and face forward while your position is checked. If it is still not confirmed, tap “Recheck position” or ask your companion for help.',
      ),
      MallCueKind.passageClosed => t(
        '有路段封閉。方向提示已暫停，請停低重新辨認位置。',
        'A passage is closed. Directions paused. Stop and recheck your position.',
      ),
      MallCueKind.arrived => t(
        '已到 ${shop.name} 記錄嘅入口位置。入口喺${mallSide(settings, cue.side!)}。',
        'You have reached the recorded entrance for ${shop.name}. It is ${mallSide(settings, cue.side!)}.',
      ),
      MallCueKind.checkingEntrance => t(
        '請停低，保持行近店門時嘅面向，等候核對入口。',
        'Stop and stay facing in the direction of approach while the entrance is checked.',
      ),
      MallCueKind.ended => t('導航已結束。', 'Guidance ended.'),
    };
  }

  Future<void> _block(String id) async {
    setState(() => _unsavedClosure = id);
    _navigation.blockPassage(id, now: _camera.now);
    _refresh();
    await _saveClosure();
  }

  Future<void> _saveClosure() async {
    final id = _unsavedClosure;
    if (id == null || _saving) return;
    setState(() => _saving = true);
    try {
      final saved = await widget.store.setPassageStatus(
        _saved,
        id,
        blocked: true,
      );
      if (mounted) {
        setState(() {
          _saved = saved;
          _unsavedClosure = null;
        });
        _navigation.updatePassages(saved.map, now: _camera.now);
        _refresh();
      }
    } catch (_) {
      // The live navigation engine already excludes this passage.
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _end() async {
    if (_ending || _saving) return;
    setState(() => _ending = true);
    if (_trialBuild) {
      _environmentTrial.disable();
      _closeSceneTrial(resume: false);
    }
    _navigation.end();
    _refresh();
    final stopped = await _camera.stop();
    if (!mounted) return;
    if (!stopped) {
      setState(() => _ending = false);
      return;
    }
    if (_unsavedClosure case final id?) {
      _saved = MallSavedMap(
        _saved.map.withPassageStatus(id, blocked: true),
        _saved.version,
        _saved.revision,
        _saved.views,
        _saved.media,
      );
    }
    Navigator.of(context).pop(_saved);
  }

  @override
  Widget build(BuildContext context) {
    final waitingForCamera = [
      RouteCaptureStatus.starting,
      RouteCaptureStatus.stopping,
    ].contains(_camera.status);
    final cameraStatus = mallCameraStatus(settings, _camera.status);
    final reportId = _navigation.passageToReport;
    final report = _saved.map.segments[reportId];
    return PopScope<MallSavedMap>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_end());
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(shop.name),
          actions: [
            if (!_ending)
              NavigationHelpButton(
                pause: _pauseForHelp,
                onClose: _closeHelp,
                resumeHint: '關閉求助後，按「開相機辨認位置」重新核對位置同面向。',
              ),
          ],
          leading: IconButton(
            tooltip: t('結束導航並返回', 'End guidance and go back'),
            onPressed: _end,
            icon: const Icon(Icons.arrow_back),
          ),
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (cameraStatus != null) Text(cameraStatus),
              Semantics(
                liveRegion: !_trialBuild && context.needsLiveRegion,
                child: Text(
                  _message(_displayCue),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              if (_trialBuild && context.needsLiveRegion &&
                  _trialSpeechText != null)
                Semantics(liveRegion: true, child: Text(_trialSpeechText!)),
              Text(
                _lastPositionMessage(),
                key: const ValueKey('mall-last-confirmed-position'),
              ),
              // Primary actions precede the optional visual preview and route
              // maintenance actions in both reading and keyboard traversal.
              FocusTraversalGroup(
                child: Column(
                  key: const ValueKey('mall-walking-actions'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    walkingActionButton(
                      onPressed: _ending ? null : _repeatGuidance,
                      icon: Icons.replay,
                      label: Text(t('重聽下一步', 'Repeat next instruction')),
                    ),
                    walkingActionButton(
                      onPressed: _ending ? null : _readPosition,
                      label: Text(t('我喺邊', 'Where am I?')),
                    ),
                    if (_camera.running)
                      walkingActionButton(
                        onPressed: _ending
                            ? null
                            : () => _camera.stop(
                                reason: RouteCaptureStatus.paused,
                              ),
                        label: Text(t('暫停導航相機', 'Pause guidance camera')),
                      )
                    else if (_camera.status ==
                        RouteCaptureStatus.stopUnconfirmed)
                      walkingActionButton(
                        onPressed: _ending ? null : _camera.stop,
                        label: Text(t('重試停止相機', 'Retry stopping camera')),
                      )
                    else if (!waitingForCamera &&
                        !_ending &&
                        _displayCue.kind != MallCueKind.ended)
                      walkingActionButton(
                        onPressed: _camera.supported ? _start : null,
                        label: Text(
                          t('開相機辨認位置', 'Start camera to check position'),
                        ),
                      ),
                    if (_camera.running &&
                        !(_trialBuild && _sceneTrial.active))
                      if (_displayCue.kind == MallCueKind.arrived)
                        walkingActionButton(
                          primary: true,
                          onPressed: _ending
                              ? null
                              : () {
                                  _navigation.recheckEntrance(_camera.now);
                                  _refresh();
                                },
                          label: Text(t('再確認入口', 'Check entrance again')),
                        )
                      else
                        walkingActionButton(
                          onPressed: _ending
                              ? null
                              : () {
                                  _navigation.seekPosition(now: _camera.now);
                                  _refresh(force: true);
                                },
                          label: Text(t('重新辨認位置', 'Recheck position')),
                        ),
                    walkingActionButton(
                      onPressed: _ending || _saving ? null : _end,
                      label: Text(t('結束導航', 'End guidance')),
                    ),
                  ],
                ),
              ),
              if (_trialBuild) ...[
                _environmentTrialPanel(),
                ExpansionTile(
                  title: Text(t('室內定位工程診斷', 'Indoor localisation diagnostics')),
                  children: [
                    Text('Camera: ${_camera.status.name}'),
                    Text('Position cue: ${_displayCue.kind.name}'),
                    Text('Motion: ${_walkingStatus ?? "unknown"}'),
                    Text('Stationary sample: ${_camera.recentlyStationary}'),
                    Text('Observation: ${_camera.lastDiagnostic?.stage.name ?? "none"}'),
                    if (_camera.lastDiagnostic?.status case final status?)
                      Text('Capture status: $status'),
                    if (_camera.lastDiagnostic case final diagnostic?)
                      Text('Observation elapsed: ${diagnostic.elapsed.inMilliseconds} ms'),
                  ],
                ),
              ],
              if (_camera.running)
                MallPreview(
                  key: const ValueKey('mall-guidance-preview'),
                  builder: widget.previewBuilder,
                ),
              if (_camera.running &&
                  !(_trialBuild && _sceneTrial.active) &&
                  _displayCue.kind != MallCueKind.arrived &&
                  report != null &&
                  _unsavedClosure == null)
                OutlinedButton(
                  onPressed: _ending ? null : () => _block(report.id),
                  child: Text(
                    t(
                      '標記 ${_saved.map.nodes[report.fromId]!.name} 至 ${_saved.map.nodes[report.toId]!.name} 封閉',
                      'Mark ${_saved.map.nodes[report.fromId]!.name} to ${_saved.map.nodes[report.toId]!.name} closed',
                    ),
                  ),
                ),
              if (_unsavedClosure != null) ...[
                Text(
                  t(
                    '封路紀錄未能儲存。請重試，保留到下次開 App。',
                    'The closure could not be saved. Retry to retain it after reopening the app.',
                  ),
                ),
                OutlinedButton(
                  onPressed: _saving || _ending ? null : _saveClosure,
                  child: Text(t('重試儲存封路', 'Retry saving closure')),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}


/// One output adapter for the explicitly enabled engineering build.
class _MallTrialOutput implements Speaker {
  _MallTrialOutput(this.page);
  final _MallGuidancePageState page;

  @override
  Future<void> speak(String text) => page._trialOutputSpeak(text);
  @override
  Future<void> stop() => page._trialOutputStop();
  @override
  Future<List<String>> languages() => page.routeSpeaker.languages();
}

/// Automatic readouts retain the exact frame and cannot preempt navigation.
class _MallTrialEnvironmentOutput implements CoordinatedSpeaker {
  _MallTrialEnvironmentOutput(this.page);
  final _MallGuidancePageState page;

  @override
  Future<bool> trySpeak(String text, {required bool Function() isCurrent}) async {
    final frame = page._environmentTrial.currentFrame;
    if (frame == null) return false;
    return page._trialVoice.channel(SpeechChannel.environment).trySpeak(
      appText(text, page.settings.language),
      isCurrent: () => isCurrent() && page._autoTrialObjects &&
          page.settings.objectSpeech && page._environmentCurrent(frame) &&
          !MediaQuery.accessibleNavigationOf(page.context),
    );
  }

  @override
  Future<void> speak(String text) async {
    await trySpeak(text, isCurrent: () => true);
  }

  @override
  Future<void> stop() => page._trialVoice.stopOwned(SpeechChannel.environment);
  @override
  Future<List<String>> languages() => page.routeSpeaker.languages();
}
