import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pathguide/mall/mall_adaptation_store.dart';
import 'package:pathguide/mall/mall_camera.dart';
import 'package:pathguide/mall/mall_navigation.dart';
import 'package:pathguide/route_memory/encrypted_route_store.dart';
import 'package:pathguide/route_memory/route_localizer.dart';

import 'support/mall_fixture.dart';

class _MemoryVault implements RouteKeyVault {
  List<int>? _bytes;

  @override
  Future<List<int>?> read() async => _bytes;

  @override
  Future<void> write(List<int> bytes) async {
    _bytes = List<int>.from(bytes);
  }
}

Uint8List _vec(int tag) => Uint8List.fromList([tag, tag + 1, tag + 2, tag + 3]);

void main() {
  late Directory tempDir;
  late _MemoryVault vault;
  late MallAdaptationStore store;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('mall_adapt_test_');
    vault = _MemoryVault();
    store = await MallAdaptationStore.open(root: tempDir, vault: vault);
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('encrypts snapshot on disk and round-trips views and step medians', () async {
    final session = <String>{};
    final validDist = RouteLocalizer.minGap * 0.75;
    await store.recordConfirmation(
      mallId: 'mall_1',
      viewId: 'view_a',
      feature: _vec(10),
      distance: validDist,
      completedSegmentId: 'seg_1',
      segmentSteps: 18,
      sessionAdmittedViews: session,
    );

    final encFile = File('${tempDir.path}${Platform.pathSeparator}mall_1.enc');
    expect(encFile.existsSync(), isTrue);
    final rawText = String.fromCharCodes(encFile.readAsBytesSync());
    expect(rawText.contains('view_a'), isFalse);
    expect(rawText.contains('seg_1'), isFalse);

    final reloaded = await MallAdaptationStore.open(root: tempDir, vault: vault);
    final snap = await reloaded.load('mall_1');
    expect(snap.extraViews['view_a']?.length, 1);
    expect(snap.extraViews['view_a']!.single, _vec(10));
    expect(snap.medianSteps('seg_1'), 18);

    final merged = snap.mergeWithBase({'view_a': _vec(0), 'view_b': _vec(1)});
    expect(merged['view_a'], [_vec(0), _vec(10)]);
    expect(merged['view_b'], [_vec(1)]);
  });

  test('enforces admission gate, per-session dedupe, and FIFO cap while keeping base', () async {
    final base = {'v1': _vec(0)};
    final validDist = RouteLocalizer.minGap * 0.75;

    // Too far (> maxDistance) -> rejected
    final s1 = await store.recordConfirmation(
      mallId: 'mall_gate',
      viewId: 'v1',
      feature: _vec(1),
      distance: RouteLocalizer.maxDistance + 0.1,
      sessionAdmittedViews: <String>{},
    );
    expect(s1.extraViews, isEmpty);

    // Near-duplicate (< minGap * 0.5) -> rejected
    final s2 = await store.recordConfirmation(
      mallId: 'mall_gate',
      viewId: 'v1',
      feature: _vec(2),
      distance: RouteLocalizer.minGap * 0.2,
      sessionAdmittedViews: <String>{},
    );
    expect(s2.extraViews, isEmpty);

    // Same session admitted once; second call in same session ignored
    final sameSession = <String>{};
    await store.recordConfirmation(
      mallId: 'mall_gate',
      viewId: 'v1',
      feature: _vec(11),
      distance: validDist,
      sessionAdmittedViews: sameSession,
    );
    final afterDup = await store.recordConfirmation(
      mallId: 'mall_gate',
      viewId: 'v1',
      feature: _vec(12),
      distance: validDist,
      sessionAdmittedViews: sameSession,
    );
    expect(afterDup.extraViews['v1'], [_vec(11)]);

    // Fill 3 more distinct sessions -> FIFO evicts v11, keeps [13, 14, 15]
    for (final tag in [13, 14, 15]) {
      await store.recordConfirmation(
        mallId: 'mall_gate',
        viewId: 'v1',
        feature: _vec(tag),
        distance: validDist,
        sessionAdmittedViews: <String>{},
      );
    }
    final finalSnap = await store.load('mall_gate');
    expect(finalSnap.extraViews['v1'], [_vec(13), _vec(14), _vec(15)]);
    expect(
      finalSnap.mergeWithBase(base)['v1'],
      [_vec(0), _vec(13), _vec(14), _vec(15)],
    );
  });

  test('ignores cached adaptations when feature revision does not match', () async {
    await store.recordConfirmation(
      mallId: 'mall_rev',
      viewId: 'v1',
      feature: _vec(20),
      distance: RouteLocalizer.minGap * 0.75,
      sessionAdmittedViews: <String>{},
    );
    // Overwrite encrypted file with a mismatched featureRevision
    final key = SecretKey((await vault.read())!);
    final cipher = AesGcm.with256bits();
    final box = await cipher.encrypt(
      utf8.encode(
        jsonEncode({
          'schema': 1,
          'mallId': 'mall_rev',
          'featureRevision': 'legacy-incompatible-v0',
          'preprocessRevision': RouteLocalizer.preprocessRevision,
          'extraViews': {
            'v1': [base64Encode(_vec(20))],
          },
          'segmentSteps': <String, List<int>>{},
        }),
      ),
      secretKey: key,
    );
    await File(
      '${tempDir.path}${Platform.pathSeparator}mall_rev.enc',
    ).writeAsBytes(box.concatenation(), flush: true);

    final reloaded = await store.load('mall_rev');
    expect(reloaded.extraViews, isEmpty);
    expect(reloaded.segmentSteps, isEmpty);
  });

  test('records valid segment steps, caps at 10 samples, computes median, and clears', () async {
    for (final bad in [0, -5, 2001]) {
      await store.recordConfirmation(
        mallId: 'mall_steps',
        viewId: 'v1',
        feature: _vec(1),
        distance: RouteLocalizer.maxDistance + 1,
        completedSegmentId: 'seg_x',
        segmentSteps: bad,
        sessionAdmittedViews: <String>{},
      );
    }
    expect((await store.load('mall_steps')).medianSteps('seg_x'), isNull);

    for (var s = 1; s <= 12; s++) {
      await store.recordConfirmation(
        mallId: 'mall_steps',
        viewId: 'v1',
        feature: _vec(1),
        distance: RouteLocalizer.maxDistance + 1,
        completedSegmentId: 'seg_x',
        segmentSteps: s,
        sessionAdmittedViews: <String>{},
      );
    }
    final snap = await store.load('mall_steps');
    expect(snap.segmentSteps['seg_x'], [3, 4, 5, 6, 7, 8, 9, 10, 11, 12]);
    expect(snap.medianSteps('seg_x'), 7);

    await store.clear('mall_steps');
    final cleared = await store.load('mall_steps');
    expect(cleared.segmentSteps, isEmpty);
    expect(cleared.extraViews, isEmpty);
  });

  test('MallNavigation.lastConfirmation fires only on verified matches with step deltas', () {
    final f = MallFork(alternateRoute: true);
    final nav = MallNavigation(f.map, startId: f.start.id, shopId: f.bookShop.id);
    var seq = 0;
    var t = Duration.zero;
    final good = RouteLocalizer.minGap * 0.75;
    final far = RouteLocalizer.maxDistance * 2.5;

    void observe(String? view, int steps, {String? competes, double? bestDist}) {
      final d = bestDist ?? good;
      t += const Duration(seconds: 1);
      nav.observe(
        MallObservation(
          sequence: ++seq,
          capturedAt: t,
          walkingSteps: steps,
          distances: {
            for (final id in nav.referenceIds)
              id: id == view
                  ? d
                  : id == competes
                  ? d + RouteLocalizer.minGap * 0.2
                  : far,
          },
        ),
        now: t,
      );
    }

    observe(f.start.viewId, 0);
    expect(nav.lastConfirmation, isNull);

    observe(f.start.viewId, 0, bestDist: good * 0.9);
    expect(nav.lastConfirmation, isNotNull);
    expect(nav.lastConfirmation!.viewId, f.start.viewId);
    expect(nav.lastConfirmation!.completedSegmentId, isNull);
    expect(nav.lastConfirmation!.segmentSteps, isNull);

    observe(f.corridor.approachViewId, 4, bestDist: good);
    expect(nav.lastConfirmation?.viewId, f.corridor.approachViewId);
    expect(nav.lastConfirmation?.completedSegmentId, isNull);

    observe(f.corridor.endViewId, 10, bestDist: good);
    expect(nav.lastConfirmation?.viewId, f.corridor.endViewId);
    expect(nav.lastConfirmation?.completedSegmentId, f.corridor.id);
    expect(nav.lastConfirmation?.segmentSteps, 10);

    observe(f.book.approachViewId, 12, competes: f.glasses.approachViewId);
    expect(nav.cue.kind, MallCueKind.lost);
    expect(nav.lastConfirmation, isNull);
  });

  test('MallCamera.compareMultiViewTemplates chunks >64 templates and reduces per-view min', () async {
    final refs = <String, List<Uint8List>>{
      for (var v = 0; v < 25; v++)
        'v$v': [
          for (var k = 0; k < 4; k++) Uint8List.fromList([v, k]),
        ],
    };
    final batchSizes = <int>[];
    final result = await MallCamera.compareMultiViewTemplates(
      _vec(99),
      refs,
      (query, batch) async {
        batchSizes.add(batch.length);
        return [
          for (final item in batch)
            item[0] * 0.01 + (item[1] == 2 ? 0.001 : 0.5),
        ];
      },
    );

    expect(batchSizes, [64, 36]);
    expect(result.length, 25);
    expect(result['v0'], closeTo(0.001, 1e-6));
    expect(result['v12'], closeTo(0.121, 1e-6));
    expect(result['v24'], closeTo(0.241, 1e-6));
  });
}
