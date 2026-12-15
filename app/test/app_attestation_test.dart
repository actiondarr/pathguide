import 'dart:async';

import 'package:pathguide/platform/ai_callable.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pathguide/platform/app_attestation.dart';

void main() {
  test(
    'cancellation during attestation prevents a later paid upload',
    () async {
      final activation = Completer<bool>();
      var current = true, uploads = 0;
      final work = runAiCallable(
        account: () => 'first',
        attest: () => activation.future,
        isCurrent: () => current,
        send: (_) async {
          uploads++;
          return {};
        },
      );
      final result = expectLater(work, throwsA(aiFailure('cancelled', true)));
      current = false;
      activation.complete(true);
      await result;
      expect(uploads, 0);
    },
  );
  test('failed attestation is reported distinctly before any upload', () async {
    await expectLater(
      runAiCallable(
        account: () => 'first',
        attest: () async => false,
        send: (_) async => fail('must not send when attestation fails'),
      ),
      throwsA(aiFailure('app-check-unavailable', true)),
    );
  });

  test(
    'account switch during attestation prevents another account uploading',
    () async {
      final activation = Completer<bool>();
      var uid = 'first';
      final work = runAiCallable(
        account: () => uid,
        attest: () => activation.future,
        send: (_) async => fail('must not upload the former account data'),
      );
      final result = expectLater(
        work,
        throwsA(aiFailure('stale-account', true)),
      );
      uid = 'second';
      activation.complete(true);
      await result;
    },
  );

  test(
    'account change or cancellation while in flight discards its reply',
    () async {
      for (final code in ['stale-account', 'cancelled']) {
        final response = Completer<Object?>();
        final sent = Completer<void>();
        var uid = 'first', current = true;
        final work = runAiCallable(
          account: () => uid,
          attest: () async => true,
          isCurrent: () => current,
          requestId: 'r1',
          send: (expectedUid) {
            expect(expectedUid, 'first');
            sent.complete();
            return response.future;
          },
        );
        final result = expectLater(work, throwsA(aiFailure(code, false)));
        await sent.future;
        if (code == 'stale-account') {
          uid = 'second';
        } else {
          current = false;
        }
        response.complete({'requestId': 'r1', 'items': []});
        await result;
      }
    },
  );

  test('scene can account for a paid reply after local cancellation', () async {
    final response = Completer<Object?>();
    final sent = Completer<void>();
    var current = true;
    final work = runAiCallable(
      account: () => 'first',
      attest: () async => true,
      isCurrent: () => current,
      retainSettledReply: true,
      requestId: 'r1',
      send: (_) {
        sent.complete();
        return response.future;
      },
    );
    await sent.future;
    current = false;
    response.complete({
      'requestId': 'r1',
      'metrics': {'modelMs': 12},
    });
    expect((await work)['metrics'], {'modelMs': 12});
  });

  test('local cancellation preserves a confirmed pre-provider error', () async {
    final response = Completer<Object?>();
    final sent = Completer<void>();
    var current = true;
    const denied = AiCallableFailure('permission-denied', beforeProvider: true);
    final work = runAiCallable(
      account: () => 'first',
      attest: () async => true,
      isCurrent: () => current,
      send: (_) {
        sent.complete();
        return response.future;
      },
    );
    final result = expectLater(work, throwsA(same(denied)));
    await sent.future;
    current = false;
    response.completeError(denied);
    await result;
  });

  test('reply correlation rejects unrelated results and permits status without an ID', () async {
    Future<Map> request(Object? response, {String? id}) => runAiCallable(
      account: () => 'first',
      attest: () async => true,
      requestId: id,
      send: (_) async => response,
    );

    await expectLater(
      request({'requestId': 'wrong'}, id: 'r1'),
      throwsA(aiFailure('wrong-request', false)),
    );
    await expectLater(
      request([], id: 'r1'),
      throwsA(aiFailure('invalid-answer', false)),
    );
    expect(await request({'limits': {}}), {'limits': {}});
    expect(await request({'requestId': 'r1'}, id: 'r1'), {'requestId': 'r1'});
  });

  test('release cannot select a debug provider even with trial flags and credential', () {
    expect(
      appAttestationMode(
        release: true,
        debugRequested: true,
        trial: true,
        credentialConfigured: true,
      ),
      AppAttestationMode.device,
    );
  });
  test('private trial fails closed when its credential is missing', () {
    expect(
      appAttestationMode(
        release: false,
        debugRequested: true,
        trial: true,
        credentialConfigured: false,
      ),
      AppAttestationMode.unavailable,
    );
  });
  test('engineering profile can select a registered debug credential', () {
    expect(
      appAttestationMode(
        release: false,
        debugRequested: true,
        trial: true,
        credentialConfigured: true,
      ),
      AppAttestationMode.debug,
    );
  });
  test('ordinary builds keep device verification unless debug explicitly requested', () {
    expect(
      appAttestationMode(
        release: false,
        debugRequested: false,
        trial: true,
        credentialConfigured: true,
      ),
      AppAttestationMode.device,
    );
    expect(
      appAttestationMode(
        release: true,
        debugRequested: false,
        trial: false,
        credentialConfigured: false,
      ),
      AppAttestationMode.device,
    );
  });
}

Matcher aiFailure(String code, bool beforeProvider) => isA<AiCallableFailure>()
    .having((error) => error.code, 'code', code)
    .having((error) => error.beforeProvider, 'beforeProvider', beforeProvider);
