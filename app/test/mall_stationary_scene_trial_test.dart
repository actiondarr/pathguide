import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pathguide/mall/mall_stationary_scene_trial.dart';

void main() {
  test('scene requires explicit consent, is single-shot and cancels late capture', () async {
    var captures = 0, sends = 0;
    final pending = Completer<Uint8List?>();
    final scene = MallStationarySceneTrial(
      capture: () {
        captures++;
        return pending.future;
      },
      describe: (_, __) async {
        sends++;
        return 'description';
      },
      available: () => true,
    );
    addTearDown(scene.dispose);
    await scene.submitWithConsent();
    expect(captures, 0);
    expect(scene.open(), isTrue);
    expect(captures, 0);
    final work = scene.submitWithConsent();
    await scene.submitWithConsent();
    expect(captures, 1);
    scene.close();
    expect(scene.open(), isFalse);
    pending.complete(Uint8List.fromList([1]));
    await work;
    expect(sends, 0);
    expect(scene.description, isNull);
    expect(scene.open(), isTrue);
  });

  test('late provider response after return to navigation is discarded', () async {
    final answer = Completer<String?>();
    final entered = Completer<void>();
    bool Function()? current;
    final scene = MallStationarySceneTrial(
      capture: () async => Uint8List.fromList([1]),
      describe: (_, valid) {
        current = valid;
        entered.complete();
        return answer.future;
      },
      available: () => true,
    );
    addTearDown(scene.dispose);
    scene.open();
    final work = scene.submitWithConsent();
    await entered.future;
    expect(current!(), isTrue);
    scene.close();
    expect(current!(), isFalse);
    answer.complete('old photograph');
    await work;
    expect(scene.description, isNull);
    expect(scene.active, isFalse);
    expect(scene.busy, isFalse);
  });

  test('blank response is not exposed as a description', () async {
    final scene = MallStationarySceneTrial(
      capture: () async => Uint8List.fromList([1]),
      describe: (_, __) async => '  ',
      available: () => true,
    );
    addTearDown(scene.dispose);
    scene.open();
    await scene.submitWithConsent();
    expect(scene.failed, isTrue);
    expect(scene.description, isNull);
  });

  test('accepted result is labelled as snapshot state until closed', () async {
    var calls = 0;
    final scene = MallStationarySceneTrial(
      capture: () async => Uint8List.fromList([1]),
      describe: (_, current) async {
        expect(current(), isTrue);
        calls++;
        return 'photo result';
      },
      available: () => true,
    );
    addTearDown(scene.dispose);
    scene.open();
    await scene.submitWithConsent();
    await scene.submitWithConsent();
    expect(calls, 1);
    expect(scene.description, 'photo result');
    scene.close();
    expect(scene.description, isNull);
  });
}
