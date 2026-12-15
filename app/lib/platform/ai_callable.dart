import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';

import 'app_attestation.dart';

class AiCallableFailure implements Exception {
  const AiCallableFailure(this.code, {required this.beforeProvider});

  final String code;
  final bool beforeProvider;
}

Future<Map> callFirebaseAi({
  required bool enabled,
  required String name,
  required Duration timeout,
  required Map<String, Object?> Function() payload,
  bool Function()? isCurrent,
  String? requestId,
  bool retainSettledReply = false,
}) {
  if (!enabled || Firebase.apps.isEmpty) {
    throw const AiCallableFailure('not-configured', beforeProvider: true);
  }
  final auth = FirebaseAuth.instance;
  return runAiCallable(
    account: () => auth.currentUser?.uid,
    attest: activateAppAttestation,
    isCurrent: isCurrent,
    requestId: requestId,
    retainSettledReply: retainSettledReply,
    send: (uid) async {
      final reply = await FirebaseFunctions.instanceFor(region: 'asia-east2')
          .httpsCallable(name, options: HttpsCallableOptions(timeout: timeout))
          .call<dynamic>({
            ...payload(),
            'expectedUid': uid,
            'requestId': ?requestId,
          });
      return reply.data;
    },
  );
}

/// Pin the account before attestation. A downstream check of expectedUid
/// also covers an account change between local validation and Firebase auth.
Future<Map> runAiCallable({
  required String? Function() account,
  required Future<bool> Function() attest,
  required Future<Object?> Function(String uid) send,
  bool Function()? isCurrent,
  String? requestId,
  bool retainSettledReply = false,
}) async {
  final uid = account();
  if (uid == null) {
    throw const AiCallableFailure('not-configured', beforeProvider: true);
  }
  void ensureAccount({required bool beforeProvider}) {
    if (account() != uid) {
      throw AiCallableFailure('stale-account', beforeProvider: beforeProvider);
    }
  }

  void ensureCurrent({required bool beforeProvider}) {
    if (!(isCurrent?.call() ?? true)) {
      throw AiCallableFailure('cancelled', beforeProvider: beforeProvider);
    }
    ensureAccount(beforeProvider: beforeProvider);
  }

  ensureCurrent(beforeProvider: true);
  final attested = await attest();
  ensureCurrent(beforeProvider: true);
  if (!attested) {
    throw const AiCallableFailure(
      'app-check-unavailable',
      beforeProvider: true,
    );
  }
  Object? response;
  try {
    response = await send(uid);
  } finally {
    ensureAccount(beforeProvider: false);
  }
  // Scene consumes confirmed settlement before its own freshness guard for
  // speech. Other callers can discard a stale success immediately.
  if (!retainSettledReply && !(isCurrent?.call() ?? true)) {
    throw const AiCallableFailure('cancelled', beforeProvider: false);
  }
  if (response is! Map) {
    throw const AiCallableFailure('invalid-answer', beforeProvider: false);
  }
  if (requestId != null && response['requestId'] != requestId) {
    throw const AiCallableFailure('wrong-request', beforeProvider: false);
  }
  return response;
}
