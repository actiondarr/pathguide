import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pathguide/mall/mall_environment_trial.dart';
import 'package:pathguide/route_memory/route_observation_source.dart';
import 'package:pathguide/vision/detection.dart';

SharedRouteRecognitionFrame frame(int sequence, {Duration age = Duration.zero}) =>
    SharedRouteRecognitionFrame(
      sequence: sequence,
      clockEpoch: 'camera-epoch',
      age: age,
      detections: const [
        Detection(id: 7, score: .95, cx: .5, cy: .5, w: .2, h: .2),
      ],
    );

void main() {
  testWidgets('trial is opt-in, bounded, expires, and ignores stopped work', (t) async {
    var clock = Duration.zero;
    var calls = 0;
    var score = .7;
    var reply = Completer<SharedRouteRecognitionFrame?>();
    final trial = MallEnvironmentTrial(
      prepare: () async => true,
      recognize: (_) {
        calls++;
        return reply.future;
      },
      now: () => clock,
      available: () => true,
      threshold: () => score,
    );
    addTearDown(trial.dispose);
    await trial.poll();
    expect(calls, 0);
    await trial.enable();
    expect(trial.ready, isTrue);
    final first = trial.poll();
    await trial.poll();
    expect(calls, 1);
    reply.complete(frame(1, age: const Duration(milliseconds: 600)));
    await first;
    expect(trial.currentFrame?.sequence, 1);
    score = .99;
    expect(trial.currentFrame, isNull);
    score = .7;
    clock += const Duration(milliseconds: 400);
    await t.pump(const Duration(milliseconds: 400));
    expect(trial.currentFrame, isNull);
    await trial.poll();
    expect(calls, 1);
    clock += const Duration(seconds: 2);
    reply = Completer();
    final second = trial.poll();
    trial.disable();
    reply.complete(frame(2));
    await second;
    expect(trial.currentFrame, isNull);
    expect(trial.requested, isFalse);
  });

  testWidgets('failed setup requires explicit retry and never reads old results', (t) async {
    var valid = false;
    var reads = 0;
    final trial = MallEnvironmentTrial(
      prepare: () async => valid,
      recognize: (_) async {
        reads++;
        return frame(1);
      },
      now: () => Duration.zero,
      available: () => true,
      threshold: () => .7,
    );
    addTearDown(trial.dispose);
    await trial.enable();
    expect(trial.failed, isTrue);
    await trial.poll();
    expect(reads, 0);
    valid = true;
    trial.disable();
    await trial.enable();
    await trial.poll();
    expect(reads, 1);
    expect(trial.currentFrame, isNotNull);
    trial.disable();
    expect(trial.currentFrame, isNull);
  });
}
