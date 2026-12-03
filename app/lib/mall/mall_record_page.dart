import 'dart:async';

import 'package:flutter/material.dart';

import '../route_memory/route_observation_source.dart';
import '../route_memory/route_package.dart';
import '../settings/app_settings.dart';
import 'mall_camera.dart';
import 'mall_entrance_alignment.dart';
import 'mall_map.dart';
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

enum _PointKind { start, waypoint, door }

typedef _PointEntry = ({
  String name,
  String? existingNodeId,
  String facing,
  MallDoorDetails? door,
});

class _MallRecordPageState extends State<MallRecordPage> {
  late final _camera = MallCamera()..addListener(_changed);
  bool _busy = false, _reviewing = false, _wasRunning = false;
  String? _notice;
  MallRecording get draft => widget.recording;
  AppSettings get settings => widget.settings;
  String t(String zh, String en) => mallText(settings, zh, en);

  void _changed() {
    if (!mounted) return;
    if (_wasRunning && !_camera.running) {
      final unfinished = draft.direction != null;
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
          '請核對店名。同層同名店舖要填舖號或者附近路標。',
          'Check the shop name. Use a unit number or nearby landmark for same-floor namesakes.',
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

  Future<void> _point(_PointKind kind) async {
    final values = await showDialog<_PointEntry>(
      context: context,
      builder: (context) =>
          _PointDialog(settings: settings, kind: kind, draft: draft),
    );
    if (!mounted || values == null || !_camera.running) return;
    await _act(() async {
      final image = await _takePhoto();
      if (image == null || !mounted) return;
      if (kind == _PointKind.start) {
        draft.recordStart(
          name: values.name,
          facing: values.facing,
          capture: image,
          existingNodeId: values.existingNodeId,
        );
      } else {
        if (kind == _PointKind.door) {
          final layout = await MallEntranceAlignment.decode(image.frame.bytes);
          if (!mounted || !_camera.running || !draft.hasApproach) return;
          if (!layout.matches(layout)) {
            _notice = t(
              '門外畫面未能分辨左右。企喺實際停靠點，保持來向，將有分別嘅固定景物一併影入畫面再拍。',
              'The entrance view cannot distinguish facing. At the stopping point, keep the approach direction and include distinctive fixed features on both sides.',
            );
            return;
          }
        }
        draft.finishSegment(
          name: values.name,
          capture: image,
          existingNodeId: values.existingNodeId,
          door: values.door,
        );
      }
    });
  }

  Future<MallCapture?> _takePhoto({bool text = false}) async {
    final result = await _camera.photograph(includeText: text);
    if (result == null && mounted) {
      _notice = t(
        '未取得可用畫面。企定、對準清楚路標再試。',
        'No usable image. Stand still, face a clear landmark and try again.',
      );
    }
    return result;
  }

  Future<void> _continueFrom() async {
    final value = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(t('選擇已核實位置同來向', 'Choose a verified position and approach')),
        children: [
          for (final entry in draft.approaches.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, entry.key),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  t(
                    '${draft.node(entry.key)!.name}，來向或面向 ${entry.value}',
                    '${draft.node(entry.key)!.name}, approach or facing ${entry.value}',
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    if (!mounted || value == null) return;
    await _act(() => draft.continueFrom(value));
  }

  Future<void> _reviewSign(MallSignDraft sign) async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) =>
          _SignNameDialog(settings: settings, suggestion: sign.suggestion),
    );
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
            for (final direction in MallDirection.values)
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

  List<Widget> _recording() {
    final incoming = draft.incomingId;
    final cameraBusy =
        _camera.status == RouteCaptureStatus.starting ||
        _camera.status == RouteCaptureStatus.stopping;
    final cameraStatus = mallCameraStatus(settings, _camera.status);
    return [
      Text(
        t(
          '${draft.name} · ${draft.floor.label}',
          '${draft.name} · ${draft.floor.label}',
        ),
        style: Theme.of(context).textTheme.titleLarge,
      ),
      if (cameraStatus != null) Text(cameraStatus),
      if (_camera.running) ...[
        MallPreview(
          key: const ValueKey('mall-record-preview'),
          builder: widget.previewBuilder,
        ),
        if (incoming != null)
          Text(
            t(
              '已核實位置 ${draft.node(incoming)!.name}',
              'Verified position ${draft.node(incoming)!.name}',
            ),
          ),
        if (draft.direction == null) ...[
          _button(
            '記錄起點同面向',
            'Record start and facing',
            () => _point(_PointKind.start),
          ),
          if (draft.approaches.isNotEmpty)
            _button(
              '已返到舊位置，核實面向後繼續錄',
              'Continue from an existing position and verified approach',
              _continueFrom,
            ),
          if (incoming != null) ...[
            if (draft.connectionsToVerify.isNotEmpty)
              _button(
                '核實接往已錄走廊嘅出口',
                'Verify a turn onto a recorded passage',
                _connect,
              ),
            Text(
              t(
                '喺實際分叉或起步位置，揀呢段要行嘅方向。',
                'At the actual junction or start, choose the direction you will walk.',
              ),
            ),
            Wrap(
              spacing: 8,
              children: [
                for (final direction in [
                  MallDirection.straight,
                  MallDirection.left,
                  MallDirection.right,
                ])
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _act(() => draft.beginSegment(direction)),
                    child: Text(mallDirection(settings, direction)),
                  ),
              ],
            ),
          ],
        ] else ...[
          Text(
            t(
              '錄製方向 ${mallDirection(settings, draft.direction!)}',
              'Recording direction: ${mallDirection(settings, draft.direction!)}',
            ),
          ),
          if (!draft.hasApproach)
            Text(
              t(
                '行到離下一個轉位或店門仲有幾步時，對準固定路標記一張。',
                'A few steps before the next junction or door, capture a fixed landmark.',
              ),
            ),
          _button(
            draft.hasApproach ? '重拍沿路畫面' : '記低沿路畫面',
            draft.hasApproach
                ? 'Retake approach view'
                : 'Capture approach view',
            () => _act(() async {
              final image = await _takePhoto();
              if (image != null && mounted) draft.recordApproach(image);
            }),
          ),
          if (draft.hasApproach) ...[
            _button(
              '核實轉位或接返舊走廊',
              'Verify junction or reconnect to corridor',
              () => _point(_PointKind.waypoint),
            ),
            _button(
              '記為店舖入口',
              'Record shop entrance',
              () => _point(_PointKind.door),
              filled: true,
            ),
          ],
          _button(
            '取消未完成路段',
            'Discard unfinished segment',
            () => _act(draft.cancelSegment),
          ),
        ],
        if (incoming != null)
          _button(
            '影店招',
            'Photograph shop sign',
            () => _act(() async {
              final image = await _takePhoto(text: true);
              if (image != null && mounted) {
                draft.recordSign(image);
                _notice = t(
                  '已影店招，行完一併覆核。',
                  'Sign recorded for end-of-walk review.',
                );
              }
            }),
          ),
        _button(
          '暫停相機',
          'Pause camera',
          () => _camera.stop(reason: RouteCaptureStatus.paused),
        ),
      ] else if (_camera.status == RouteCaptureStatus.stopUnconfirmed)
        _button('重試停止相機', 'Retry stopping camera', _camera.stop)
      else
        _button(
          '開啟錄路相機',
          'Start recording camera',
          cameraBusy || !_camera.supported
              ? null
              : () => _camera.start(draft.id, draft.baseRevision + 1),
          filled: true,
        ),
      _button(
        '覆核店招及儲存',
        'Review signs and save',
        !cameraBusy && draft.hasStart && draft.direction == null
            ? () => _act(() async {
                if (await _camera.stop() && mounted) {
                  setState(() => _reviewing = true);
                }
              })
            : null,
        filled: true,
      ),
    ];
  }

  List<Widget> _review() => [
    if (draft.pendingSigns.isEmpty)
      Text(t('店招已覆核，可以儲存路網。', 'Signs are ready. You can save the map.')),
    for (final sign in draft.pendingSigns)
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
                sign.suggestion.isEmpty
                    ? t('未讀到文字，可補店名。', 'Enter a name for the sign.')
                    : t(
                        '相機讀到 ${sign.suggestion}',
                        'Camera read ${sign.suggestion}',
                      ),
              ),
              _button('覆核店名', 'Review sign name', () => _reviewSign(sign)),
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
      draft.pendingSigns.isEmpty
          ? () => _act(() async {
              final saved = await widget.store.saveRecording(draft);
              if (mounted) Navigator.pop(context, saved);
            })
          : null,
      filled: true,
    ),
    _button(
      '返回錄路',
      'Back to recording',
      () => setState(() => _reviewing = false),
    ),
  ];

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
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            SizedBox(
              height: 4,
              child: _busy ? const LinearProgressIndicator() : null,
            ),
            if (_notice != null)
              Semantics(liveRegion: true, child: Text(_notice!)),
            ...(_reviewing ? _review() : _recording()),
          ],
        ),
      ),
    ),
  );
}

class _PointDialog extends StatefulWidget {
  const _PointDialog({
    required this.settings,
    required this.kind,
    required this.draft,
  });
  final AppSettings settings;
  final _PointKind kind;
  final MallRecording draft;
  @override
  State<_PointDialog> createState() => _PointDialogState();
}

class _PointDialogState extends State<_PointDialog> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController(), _facing = TextEditingController();
  final _shopName = TextEditingController(), _detail = TextEditingController();
  final _aliases = TextEditingController();
  static const _new = 'new';
  String _node = _new, _shop = _new;
  MallSide? _side;
  bool get _start => widget.kind == _PointKind.start;
  bool get _door => widget.kind == _PointKind.door;
  String t(String zh, String en) => mallText(widget.settings, zh, en);

  @override
  void dispose() {
    for (final controller in [_name, _facing, _shopName, _detail, _aliases]) {
      controller.dispose();
    }
    super.dispose();
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    bool required = true,
  }) => TextFormField(
    controller: controller,
    decoration: InputDecoration(labelText: label),
    maxLength: 120,
    validator: (value) => required && !MallMap.validLabel(value!.trim())
        ? t('請填寫', 'Required')
        : null,
  );

  void _submit() {
    if (!_form.currentState!.validate()) return;
    final shopName = _shopName.text.trim();
    Navigator.pop(context, (
      name: _door ? shopName : _name.text.trim(),
      facing: _facing.text.trim(),
      existingNodeId: _node == _new ? null : _node,
      door: !_door
          ? null
          : MallDoorDetails(
              name: shopName,
              side: _side!,
              detail: _detail.text.trim(),
              aliases: _aliases.text
                  .split(RegExp('[,，、]'))
                  .map((value) => value.trim())
                  .where((value) => value.isNotEmpty)
                  .toSet()
                  .toList(),
              existingShopId: _shop == _new ? null : _shop,
            ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final nodes = widget.draft.floorNodes;
    final shops = widget.draft.floorShops;
    return AlertDialog(
      title: Text(switch (widget.kind) {
        _PointKind.start => t('核實起點同面向', 'Verify start and facing'),
        _PointKind.waypoint => t('核實實際位置', 'Verify physical position'),
        _PointKind.door => t('核實實際店門', 'Verify actual shop entrance'),
      }),
      scrollable: true,
      content: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _door
                  ? t(
                      '企喺實際店門外，朝行近時嘅方向。',
                      'Stand outside the actual entrance, facing in the direction of approach.',
                    )
                  : t(
                      '企喺實際位置，保持記錄方向。',
                      'Stand at the physical position and keep the recorded orientation.',
                    ),
            ),
            if (nodes.isNotEmpty)
              DropdownButtonFormField<String>(
                initialValue: _node,
                isExpanded: true,
                decoration: InputDecoration(labelText: t('位置', 'Position')),
                items: [
                  DropdownMenuItem(
                    value: _new,
                    child: Text(t('新位置', 'New position')),
                  ),
                  for (final node in nodes)
                    DropdownMenuItem(value: node.id, child: Text(node.name)),
                ],
                onChanged: (value) => setState(() => _node = value!),
              ),
            if (!_door && _node == _new)
              _field(
                _name,
                _start ? t('起點名稱', 'Start name') : t('位置名稱', 'Position name'),
              ),
            if (_start)
              _field(_facing, t('面向邊個現場地標', 'Landmark you are facing')),
            if (_door) ...[
              if (shops.isNotEmpty)
                DropdownButtonFormField<String>(
                  initialValue: _shop,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: t('店舖', 'Shop')),
                  items: [
                    DropdownMenuItem(
                      value: _new,
                      child: Text(t('新店舖', 'New shop')),
                    ),
                    for (final shop in shops)
                      DropdownMenuItem(
                        value: shop.id,
                        child: Text(
                          shop.detail.isEmpty
                              ? shop.name
                              : '${shop.name} · ${shop.detail}',
                        ),
                      ),
                  ],
                  onChanged: (id) {
                    final shop = shops
                        .where((shop) => shop.id == id)
                        .firstOrNull;
                    setState(() {
                      _shop = id!;
                      _shopName.text = shop?.name ?? '';
                      _detail.text = shop?.detail ?? '';
                      _aliases.text = shop?.aliases.join(', ') ?? '';
                    });
                  },
                ),
              _field(_shopName, t('店名', 'Shop name')),
              _field(
                _detail,
                t('舖號或附近路標', 'Unit or nearby landmark'),
                required: false,
              ),
              _field(
                _aliases,
                t('別名，用逗號分隔', 'Aliases, separated by commas'),
                required: false,
              ),
              DropdownButtonFormField<MallSide>(
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: t('入口喺邊一側', 'Entrance side'),
                ),
                items: [
                  for (final side in MallSide.values)
                    DropdownMenuItem(
                      value: side,
                      child: Text(mallSide(widget.settings, side)),
                    ),
                ],
                onChanged: (value) => _side = value,
                validator: (value) => value == null
                    ? t('請揀入口一側', 'Choose the entrance side')
                    : null,
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t('取消', 'Cancel')),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(t('核實並拍攝', 'Verify and capture')),
        ),
      ],
    );
  }
}

class _SignNameDialog extends StatefulWidget {
  const _SignNameDialog({required this.settings, required this.suggestion});
  final AppSettings settings;
  final String suggestion;
  @override
  State<_SignNameDialog> createState() => _SignNameDialogState();
}

class _SignNameDialogState extends State<_SignNameDialog> {
  late final _value = TextEditingController(text: widget.suggestion);
  String t(String zh, String en) => mallText(widget.settings, zh, en);

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(t('覆核店名', 'Review sign name')),
    content: TextField(
      controller: _value,
      maxLength: 120,
      decoration: InputDecoration(labelText: t('店名', 'Shop name')),
      onChanged: (_) => setState(() {}),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(t('取消', 'Cancel')),
      ),
      FilledButton(
        onPressed: MallMap.validLabel(_value.text.trim())
            ? () => Navigator.pop(context, _value.text.trim())
            : null,
        child: Text(t('採用店名', 'Use this name')),
      ),
    ],
  );
}
