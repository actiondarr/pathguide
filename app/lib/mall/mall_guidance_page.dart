import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kDebugMode;

import '../l10n/app_language.dart';
import '../vision/result_summary.dart';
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
    available: () => mounted && _camera.running && !_helpOpen && !_ending &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
    threshold: () => settings.speakThreshold,
  );

  void _environmentChanged() {
    if (mounted) setState(() {});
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
    if (_trialBuild) _environmentTrial.addListener(_environmentChanged);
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
    if (_trialBuild && !_camera.running && _environmentTrial.requested) {
      _environmentTrial.disable();
    }
    if (_wasRunning && !_camera.running && !_ending) {
      _navigation.cameraPaused();
      _refresh();
    }
    _wasRunning = _camera.running;
    setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_trialBuild && state != AppLifecycleState.resumed &&
        _environmentTrial.requested) {
      _environmentTrial.disable();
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
    if (!mounted || !_camera.running || _ending) return;
    if (_walkingWarning == null) {
      _navigation.tick(_camera.now);
      _refresh();
    }
    if (_polling) return;
    _polling = true;
    try {
      final result = await _camera.observe(
        _references,
        entranceImages: _entranceImages,
        hasSigns: _navigation.hasSigns,
      );
      if (!mounted || _ending || !_camera.running || result == null) return;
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
      if (_trialBuild && mounted && !_ending && !_helpOpen) {
        unawaited(_environmentTrial.poll());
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
                  (trial.busy && !trial.requested)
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
      ],
    );
  }

  void _repeatGuidance() {
    if (_ending) return;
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
    if (_trialBuild) _environmentTrial.disable();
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
    if (oldDirection != null && next.kind == MallCueKind.checking) {
      final paused = t(
        '方向提示已暫停。請企定，保持鏡頭向前，等候重新辨認。',
        'Directions paused. Stand still with the camera facing forward while your position is checked.',
      );
      unawaited(say(paused));
    } else if (next.kind == MallCueKind.checking ||
        next.kind == MallCueKind.ended) {
      if (!MediaQuery.accessibleNavigationOf(context)) {
        unawaited(routeSpeaker.stop());
      }
    } else {
      unawaited(say(_message(next)));
    }
  }

  String _message(MallCue cue) {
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
    if (_trialBuild) _environmentTrial.disable();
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
                liveRegion: context.needsLiveRegion,
                child: Text(
                  _message(_displayCue),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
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
                    if (_camera.running)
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
                      primary: true,
                      onPressed: _ending || _saving ? null : _end,
                      label: Text(t('結束導航', 'End guidance')),
                    ),
                  ],
                ),
              ),
              if (_trialBuild) _environmentTrialPanel(),
              if (_camera.running)
                MallPreview(
                  key: const ValueKey('mall-guidance-preview'),
                  builder: widget.previewBuilder,
                ),
              if (_camera.running &&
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
