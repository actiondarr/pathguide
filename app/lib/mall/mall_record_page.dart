import 'dart:async';

import 'package:flutter/material.dart';

import '../route_memory/route_observation_source.dart';
import '../route_memory/route_package.dart';
import '../settings/app_settings.dart';
import 'mall_camera.dart';
import 'mall_entrance_alignment.dart';
import 'mall_map.dart';
import 'mall_record_dialogs.dart';
import 'mall_recording.dart';
import 'mall_store.dart';
import 'mall_widgets.dart';

class MallRecordPage extends StatefulWidget {
  const MallRecordPage({
    super.key,
    required this.settings,
    required this.recording,
    required this.store,
    this.previewBuilder,
  });

  final AppSettings settings;
  final MallRecording recording;
  final MallStore store;
  final WidgetBuilder? previewBuilder;

  @override
  State<MallRecordPage> createState() => _MallRecordPageState();
}

class _MallRecordPageState extends State<MallRecordPage> {
  late final _camera = MallCamera()..addListener(_changed);
  bool _busy = false, _reviewing = false, _wasRunning = false;
  String? _notice;
  MallDoorDetails? _recordedDoor;
  String get _destinationPhotoHint => t(
    '企喺目的地外嘅實際停靠點，保持行近時嘅方向，影入左右兩邊有分別嘅固定景物。',
    'Stand at the actual stopping point outside the destination. Keep facing the way you approached and include distinctive fixed features on both sides.',
  );
  MallRecording get draft => widget.recording;
  AppSettings get settings => widget.settings;
  String t(String zh, String en) => mallText(settings, zh, en);

  void _changed() {
    if (!mounted) return;
    if (_wasRunning && !_camera.running) {
      final unfinished = draft.direction != null;
      _recordedDoor = null;
      draft.interruptCapture();
      if (unfinished) {
        _notice = t(
          '相機已停，未完成路段已取消。請返到已錄位置重新核實面向。',
          'Camera stopped. The unfinished passage was discarded. Return to a recorded position and verify your facing.',
        );
      }
    }
    _wasRunning = _camera.running;
    setState(() {});
  }

  @override
  void dispose() {
    _camera.removeListener(_changed);
    _camera.dispose();
    super.dispose();
  }

  Future<void> _act(FutureOr<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      await action();
    } on RouteStoreFailure catch (failure) {
      _notice = switch (failure.problem) {
        RouteProblem.capacity => t(
          '路網儲存空間已滿。',
          'The local mall map storage limit has been reached.',
        ),
        RouteProblem.conflict => t(
          '路網已有更新。請返回商場頁重開最新版本。',
          'This map has been updated. Reopen the latest version from the mall page.',
        ),
        _ => t('儲存未能確認，請重試。', 'Save could not be confirmed. Retry.'),
      };
    } on FormatException catch (failure) {
      _notice = switch (failure.message) {
        'Mall reference limit' => t(
          '呢個商場已達參考相片上限，可以儲存已錄路段。',
          'This mall has reached its reference limit. You can save the recorded passages.',
        ),
        'Check the shop name and unit' => t(
          '請核對目的地名稱。同層同名目的地要填舖號或者附近路標。',
          'Check the destination name. Add a unit number or nearby landmark if another destination on this floor has the same name.',
        ),
        _ => t(
          '請核對位置，對準有分別嘅畫面再拍。',
          'Check the position and capture a different view.',
        ),
      };
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _point(MallPointKind kind) async {
    if (_busy || !_camera.running) return;
    MallCapture? captured;
    await _act(() async {
      final image = await _takePhoto(text: true);
      if (image == null || !mounted) return;
      if (kind == MallPointKind.door) {
        final layout = await MallEntranceAlignment.decode(image.frame.bytes);
        if (!mounted || !_camera.running || !draft.hasApproach) return;
        if (!layout.matches(layout)) {
          _notice = t(
            '呢張相未能分辨左右。$_destinationPhotoHint',
            'This photo cannot distinguish left from right. $_destinationPhotoHint',
          );
          return;
        }
      }
      captured = image;
    });
    final image = captured;
    if (!mounted || image == null) return;
    final values = await showDialog<MallPointEntry>(
      context: context,
      builder: (context) => MallPointDialog(
        settings: settings,
        kind: kind,
        nodes: draft.floorNodes.toList(),
        shops: draft.floorShops.toList(),
        photoLabels: image.recognizedLabels,
        nearbySignLabels: kind == MallPointKind.door
            ? draft.currentPassageSignLabels.toSet().toList()
            : const [],
      ),
    );
    if (!mounted || values == null) return;
    await _act(() async {
      if (kind == MallPointKind.start) {
        draft.recordStart(
          name: values.name,
          facing: mallStartFacing(settings, values.facing),
          capture: image,
          existingNodeId: values.existingNodeId,
        );
        _recordedDoor = null;
        if (!_camera.running) {
          draft.interruptCapture();
          _notice = t(
            '起點已記低。開返相機後，可以由已錄位置繼續。',
            'The start is recorded. Reopen the camera to continue from the recorded position.',
          );
        }
      } else {
        if (!_camera.running || !draft.hasApproach) {
          _notice = t(
            '相機已中斷。請由已錄位置繼續，再拍呢段。',
            'Camera interrupted. Continue from a recorded position and capture this passage again.',
          );
          return;
        }
        draft.finishSegment(
          name: values.name,
          capture: image,
          existingNodeId: values.existingNodeId,
          door: values.door,
        );
        _recordedDoor = values.door;
      }
    });
  }

  Future<MallCapture?> _takePhoto({bool text = false}) async {
    final result = await _camera.photograph(includeText: text);
    if (result == null && mounted && _notice == null) {
      _notice = _camera.running
          ? t(
              '未影到清楚畫面。企定同對準清楚景物，再拍一次。',
              'No usable image. Stand still, face a clear feature and try again.',
            )
          : t(
              '相機已停，請開返相機再拍。',
              'The camera stopped. Reopen it to take the photo.',
            );
    }
    return result;
  }

  Future<void> _continueFrom({String? excludeApproachId}) async {
    final value = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(t('揀你而家所在嘅已錄位置', 'Choose your current recorded position')),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
            child: Text(
              t(
                '請先返回所選位置，面向當初錄製嘅方向。選擇位置唔會自動定位。',
                'Return to the selected position and face the way you did when it was recorded. Selecting a position does not locate you automatically.',
              ),
            ),
          ),
          for (final entry in draft.approaches.entries)
            if (entry.key != excludeApproachId)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, entry.key),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    entry.value.isStart
                        ? '${draft.node(entry.key)!.name}，${entry.value.label}'
                        : t(
                            '${draft.node(entry.key)!.name}，由${entry.value.label}行過嚟嘅方向',
                            '${draft.node(entry.key)!.name}, facing as you approach from ${entry.value.label}',
                          ),
                  ),
                ),
              ),
        ],
      ),
    );
    if (!mounted || !_camera.running || value == null) return;
    await _act(() {
      draft.continueFrom(value);
      _recordedDoor = null;
    });
  }

  Future<void> _photographSign() async {
    MallSignDraft? recorded;
    await _act(() async {
      final image = await _takePhoto(text: true);
      if (image != null && mounted) recorded = draft.recordSign(image);
    });
    final sign = recorded;
    if (!mounted || sign == null) return;
    final name = await _askSignName(sign, duringRecording: true);
    if (!mounted) return;
    setState(() {
      if (name != null) draft.confirmSignName(sign.id, name);
      if (_camera.running) {
        _notice = name == null
            ? t('店招已記低，可以喺儲存前覆核。', 'Sign recorded for review before saving.')
            : t('已記低店招「$name」。', 'Recorded the sign “$name”.');
      }
    });
  }

  Future<String?> _askSignName(
    MallSignDraft sign, {
    bool duringRecording = false,
  }) => showDialog<String>(
    context: context,
    builder: (_) => MallSignNameDialog(
      settings: settings,
      sign: sign,
      duringRecording: duringRecording,
    ),
  );

  Future<void> _reviewSign(MallSignDraft sign) async {
    final name = await _askSignName(sign);
    if (mounted && name != null) {
      await _act(() => draft.reviewSign(sign.id, name));
    }
  }

  Future<void> _connect() async {
    final incoming = draft.incomingId;
    final choice = await showDialog<(String, MallDirection)>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(
          t('面向已核實來向，揀現場出口', 'Face the verified direction and choose the exit'),
        ),
        children: [
          for (final edge in draft.connectionsToVerify)
            for (final (direction, _, _) in mallDirectionButtons)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, (edge.id, direction)),
                child: Text(
                  t(
                    '${mallDirection(settings, direction)}，接往 ${draft.node(edge.id)!.name}',
                    '${mallDirection(settings, direction)} to ${draft.node(edge.id)!.name}',
                  ),
                ),
              ),
        ],
      ),
    );
    if (!mounted ||
        !_camera.running ||
        incoming != draft.incomingId ||
        choice == null) {
      return;
    }
    await _act(() => draft.verifyConnection(choice.$1, choice.$2));
  }

  Widget _button(
    String zh,
    String en,
    VoidCallback? action, {
    bool filled = false,
  }) {
    final child = Text(t(zh, en));
    final onPressed = _busy ? null : action;
    return filled
        ? FilledButton(onPressed: onPressed, child: child)
        : OutlinedButton(onPressed: onPressed, child: child);
  }

  Future<void> _captureApproach() => _act(() async {
    final image = await _takePhoto();
    if (image != null &&
        mounted &&
        _camera.running &&
        draft.direction != null) {
      draft.recordApproach(image);
    }
  });

  Future<void> _moreRecordingActions() async {
    final incoming = draft.incomingId;
    final direction = draft.direction;
    final actions = <(String, String, FutureOr<void> Function())>[
      if (incoming != null) ('拍沿路店招', 'Photograph a sign', _photographSign),
      if (draft.hasApproach)
        ('重新記錄接近位置', 'Record approach again', _captureApproach),
      if (direction != null)
        ('取消呢段', 'Discard this passage', () => _act(draft.cancelSegment)),
      if (direction == null) ...[
        if (incoming != null)
          ('由已錄位置繼續', 'Continue from a recorded position', _continueFrom),
        ('加起點', 'Add starting point', () => _point(MallPointKind.start)),
      ],
    ];
    final choice = await showDialog<FutureOr<void> Function()>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(t('更多操作', 'More actions')),
        children: [
          for (final (zh, en, action) in actions)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, action),
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
              child: Text(t(zh, en)),
            ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(t('返回錄路', 'Back to recording')),
          ),
        ],
      ),
    );
    if (!mounted ||
        _busy ||
        !_camera.running ||
        incoming != draft.incomingId ||
        direction != draft.direction ||
        choice == null) {
      return;
    }
    await choice();
  }

  Widget _nextStep(String zh, String en) => Semantics(
    liveRegion: true,
    child: Text(t(zh, en), style: Theme.of(context).textTheme.titleMedium),
  );

  Widget _chooseDirection() => Row(
    spacing: 8,
    children: [
      for (final (direction, _, _) in mallDirectionButtons)
        Expanded(
          child: OutlinedButton(
            onPressed: _busy
                ? null
                : () => _act(() => draft.beginSegment(direction)),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 48),
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            ),
            child: Text(
              switch (direction) {
                MallDirection.left => t('左轉', 'Turn left'),
                MallDirection.straight => t('直行', 'Straight'),
                MallDirection.right => t('右轉', 'Turn right'),
              },
              textAlign: TextAlign.center,
              semanticsLabel: mallDirection(settings, direction),
            ),
          ),
        ),
    ],
  );

  List<Widget> _recordingStep() {
    final incoming = draft.incomingId;
    final direction = draft.direction;
    if (incoming == null) {
      if (draft.approaches.isEmpty) {
        return [
          _nextStep(
            '企喺實際出發位置，手機向前，對準易認嘅固定景物。',
            'Stand at the actual starting point and aim the phone forward at a distinctive fixed feature.',
          ),
          _button(
            '記錄起點',
            'Record starting point',
            () => _point(MallPointKind.start),
            filled: true,
          ),
        ];
      }
      return [
        _nextStep(
          '返到已錄位置，手機朝返錄路時嘅方向。',
          'Return to a recorded position and face the way you did when recording it.',
        ),
        _button(
          '由已錄位置繼續',
          'Continue from a recorded position',
          _continueFrom,
          filled: true,
        ),
      ];
    }
    final door = _recordedDoor;
    if (direction == null && door != null) {
      final side = mallSide(settings, door.side);
      return [
        _nextStep('已記錄目的地：${door.name}', 'Destination recorded: ${door.name}'),
        Text(t('入口位於行走方向$side。', 'As you approached, the entrance was $side.')),
        _button(
          '由目前位置繼續錄路',
          'Continue recording from here',
          () => setState(() => _recordedDoor = null),
          filled: true,
        ),
        _button(
          '返回其他已錄位置繼續',
          'Continue from another recorded position',
          () => _continueFrom(excludeApproachId: incoming),
        ),
        _button(
          '完成並儲存路網',
          'Finish and save map',
          () => _finishRecording(saveIfReady: true),
        ),
      ];
    }
    final name = draft.node(incoming)!.name;
    return [
      if (!draft.hasApproach) Text(t('已記低 $name', 'Recorded $name')),
      if (direction == null) ...[
        _nextStep(
          '揀下一段要行嘅方向。以目前記錄嘅面向為準。',
          'Choose the direction for the next passage relative to the recorded facing.',
        ),
        _chooseDirection(),
        if (draft.connectionsToVerify.isNotEmpty)
          _button('接駁已錄走廊', 'Connect to a recorded passage', _connect),
      ] else ...[
        if (!draft.hasApproach)
          Text(
            t(
              '錄製方向 ${mallDirection(settings, direction)}',
              'Recording direction: ${mallDirection(settings, direction)}',
            ),
          ),
        if (draft.hasApproach) ...[
          _nextStep(
            '接近位置已記錄。請行到分叉或目的地後停低，保持原本行走方向。',
            'Approach position recorded. Stop at the junction or destination and keep facing the way you approached.',
          ),
          Text(_destinationPhotoHint),
          Row(
            spacing: 8,
            children: [
              Expanded(
                child: _button(
                  '記錄分叉',
                  'Record junction',
                  () => _point(MallPointKind.waypoint),
                  filled: true,
                ),
              ),
              Expanded(
                child: _button(
                  '記錄目的地',
                  'Record destination',
                  () => _point(MallPointKind.door),
                  filled: true,
                ),
              ),
            ],
          ),
        ] else ...[
          _nextStep(
            '離分叉或目的地仲有幾步時，向前拍攝，記錄接近位置。',
            'A few steps before the junction or destination, point the camera forward to record the approach position.',
          ),
          _button(
            '記錄接近位置',
            'Record approach position',
            _captureApproach,
            filled: true,
          ),
        ],
      ],
    ];
  }

  List<Widget> _recording() {
    final cameraBusy =
        _camera.status == RouteCaptureStatus.starting ||
        _camera.status == RouteCaptureStatus.stopping;
    final cameraStatus = mallCameraStatus(settings, _camera.status);
    return [
      Text(
        '${draft.name} · ${draft.floor.label}',
        style: Theme.of(context).textTheme.titleLarge,
      ),
      if (cameraStatus != null)
        Semantics(liveRegion: true, child: Text(cameraStatus)),
      if (_camera.running)
        ..._recordingStep()
      else if (_camera.status == RouteCaptureStatus.stopUnconfirmed)
        _button('重試停止相機', 'Retry stopping camera', _camera.stop, filled: true)
      else if (!cameraBusy)
        _button(
          '開啟錄路相機',
          'Start recording camera',
          !_camera.supported
              ? null
              : () => _camera.start(draft.id, draft.baseRevision + 1),
          filled: true,
        ),
      if (!cameraBusy &&
          draft.hasStart &&
          draft.direction == null &&
          _recordedDoor == null)
        _button('完成錄路', 'Finish recording', _finishRecording),
      if (_camera.running && draft.approaches.isNotEmpty)
        TextButton.icon(
          onPressed: _busy ? null : _moreRecordingActions,
          icon: const Icon(Icons.more_horiz),
          label: Text(t('更多操作', 'More actions')),
        ),
    ];
  }

  Future<void> _finishRecording({bool saveIfReady = false}) => _act(() async {
    if (!await _camera.stop() || !mounted) return;
    // Keep the review page available for recovery if the write fails.
    setState(() => _reviewing = true);
    if (saveIfReady &&
        draft.pendingSigns.every((sign) => sign.confirmedName != null)) {
      await _saveRecording();
    }
  });

  Future<void> _saveRecording() async {
    for (final sign in draft.pendingSigns.toList()) {
      draft.reviewSign(sign.id, sign.confirmedName!);
    }
    final saved = await widget.store.saveRecording(draft);
    if (mounted) Navigator.pop(context, saved);
  }

  List<Widget> _review() {
    final signs = draft.pendingSigns;
    final readyToSave = signs.every((sign) => sign.confirmedName != null);
    return [
      if (readyToSave)
        Text(t('店招已覆核，可以儲存路網。', 'Signs are ready. You can save the map.')),
      for (final sign in signs)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ExcludeSemantics(
                  child: Image.memory(sign.capture.frame.bytes, height: 110),
                ),
                Text(
                  sign.confirmedName != null
                      ? t(
                          '已核對店名 ${sign.suggestion}',
                          'Confirmed name ${sign.suggestion}',
                        )
                      : sign.suggestion.isEmpty
                      ? t('未讀到文字，可補店名。', 'Enter a name for the sign.')
                      : t(
                          '相機讀到 ${sign.suggestion}',
                          'Camera read ${sign.suggestion}',
                        ),
                ),
                _button(
                  sign.confirmedName == null ? '覆核店名' : '修改店名',
                  sign.confirmedName == null
                      ? 'Review sign name'
                      : 'Edit sign name',
                  () => _reviewSign(sign),
                ),
                _button(
                  '略過店招',
                  'Skip sign',
                  () => _act(() => draft.reviewSign(sign.id, null)),
                ),
              ],
            ),
          ),
        ),
      _button(
        '儲存路網',
        'Save map',
        readyToSave ? () => _act(_saveRecording) : null,
        filled: true,
      ),
      _button(
        '返回錄路',
        'Back to recording',
        () => setState(() => _reviewing = false),
      ),
    ];
  }

  Widget _body() {
    final controls = ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SizedBox(
          height: 4,
          child: _busy ? const LinearProgressIndicator() : null,
        ),
        if (_notice != null) Semantics(liveRegion: true, child: Text(_notice!)),
        if (_reviewing)
          ..._review()
        else
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: _recording(),
          ),
      ],
    );
    if (_reviewing || !_camera.running) return controls;
    return LayoutBuilder(
      builder: (context, constraints) {
        final height = constraints.maxHeight;
        final largeText = MediaQuery.textScalerOf(context).scale(16) > 22;
        final fraction = largeText ? 0.45 : 0.65;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: MallPreview(
                key: const ValueKey('mall-record-preview'),
                height: ((height - 8) * fraction).clamp(0.0, height),
                builder: widget.previewBuilder,
              ),
            ),
            Expanded(child: controls),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => PopScope<MallSavedMap>(
    canPop: !_busy,
    onPopInvokedWithResult: (didPop, _) {
      if (didPop) unawaited(_camera.stop());
    },
    child: Scaffold(
      appBar: AppBar(
        title: Text(
          t(
            _reviewing ? '覆核店招' : '錄商場路網',
            _reviewing ? 'Review shop signs' : 'Record mall map',
          ),
        ),
        actions: [
          if (!_reviewing && _camera.running)
            IconButton(
              tooltip: t('暫停相機', 'Pause camera'),
              onPressed: _busy
                  ? null
                  : () => _camera.stop(reason: RouteCaptureStatus.paused),
              icon: const Icon(Icons.pause_circle_outline),
            ),
        ],
      ),
      body: SafeArea(child: _body()),
    ),
  );
}
