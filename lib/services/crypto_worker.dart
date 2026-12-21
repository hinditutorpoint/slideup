import 'dart:async';
import 'dart:isolate';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

/// Runs the AES-256-GCM work for `.hlv` thumbnail/storyboard caches on a
/// long-lived worker isolate so encrypting or decrypting frames never blocks
/// the UI isolate during playback or seek previews.
///
/// The master key is still loaded on the main isolate (it lives in Android
/// Keystore-backed secure storage, which is not available from a background
/// isolate). Only the derived 32-byte subkey and the payload are sent to the
/// worker.
///
/// Every method returns `null` when the worker cannot run. Callers must then
/// fall back to inline cryptography - a cache write must never fail just
/// because the isolate did.
class CryptoWorker {
  CryptoWorker._();

  static final CryptoWorker instance = CryptoWorker._();

  SendPort? _sendPort;
  ReceivePort? _receivePort;
  Future<SendPort?>? _starting;
  final Map<int, Completer<Uint8List?>> _pending = {};
  int _nextId = 1;

  /// Encrypts [plaintext] and returns `nonce || ciphertext || mac`, or null
  /// when the worker is unavailable.
  Future<Uint8List?> encrypt({
    required Uint8List key,
    required Uint8List plaintext,
    required Uint8List aad,
  }) => _run(0, key, plaintext, aad);

  /// Decrypts a `nonce || ciphertext || mac` [box], or returns null when the
  /// worker is unavailable (authentication failures also return null).
  Future<Uint8List?> decrypt({
    required Uint8List key,
    required Uint8List box,
    required Uint8List aad,
  }) => _run(1, key, box, aad);

  Future<Uint8List?> _run(
    int op,
    Uint8List key,
    Uint8List payload,
    Uint8List aad,
  ) async {
    final port = await _ensureStarted();
    if (port == null) return null;

    final id = _nextId++;
    final completer = Completer<Uint8List?>();
    _pending[id] = completer;
    port.send(<Object?>[id, op, key, payload, aad]);
    return completer.future.timeout(
      const Duration(seconds: 30),
      onTimeout: () {
        _pending.remove(id);
        return null;
      },
    );
  }

  Future<SendPort?> _ensureStarted() {
    final port = _sendPort;
    if (port != null) return Future.value(port);
    final pending = _starting;
    if (pending != null) return pending;
    final started = _start();
    _starting = started.whenComplete(() => _starting = null);
    return started;
  }

  Future<SendPort?> _start() async {
    final receive = ReceivePort();
    _receivePort = receive;
    final ready = Completer<SendPort?>();

    receive.listen((message) {
      if (message is SendPort) {
        _sendPort = message;
        if (!ready.isCompleted) ready.complete(message);
        return;
      }
      if (message == null) {
        _handleExit(ready);
        return;
      }
      if (message is List) {
        final id = message.isNotEmpty ? message[0] : null;
        if (id is int) {
          final completer = _pending.remove(id);
          if (completer != null && !completer.isCompleted) {
            completer.complete(
              message.length > 1 ? message[1] as Uint8List? : null,
            );
          }
        } else if (!ready.isCompleted) {
          // Isolate.spawn onError payload: [error, stackTrace].
          debugPrint('⚠️ Crypto worker error: ${message.first}');
          ready.complete(null);
        }
      }
    });

    try {
      await Isolate.spawn(
        _cryptoWorkerEntry,
        receive.sendPort,
        onExit: receive.sendPort,
        onError: receive.sendPort,
      );
    } catch (e) {
      debugPrint('⚠️ Crypto worker failed to start: $e');
      if (!ready.isCompleted) ready.complete(null);
    }

    return ready.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        debugPrint('⚠️ Crypto worker did not become ready in time.');
        return null;
      },
    );
  }

  void _handleExit([Completer<SendPort?>? ready]) {
    _sendPort = null;
    _starting = null;
    _receivePort?.close();
    _receivePort = null;
    if (ready != null && !ready.isCompleted) ready.complete(null);
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.complete(null);
    }
    _pending.clear();
  }
}

/// Worker isolate entry point: owns the AES-GCM implementation for the whole
/// app session.
void _cryptoWorkerEntry(SendPort mainPort) {
  final commands = ReceivePort();
  mainPort.send(commands.sendPort);

  final aes = AesGcm.with256bits();
  final rng = Random.secure();

  commands.listen((message) async {
    if (message is! List || message.length < 5) return;
    final id = message[0] as int;
    final op = message[1] as int;
    final key = message[2] as Uint8List;
    final payload = message[3] as Uint8List;
    final aad = message[4] as Uint8List;

    try {
      final secretKey = SecretKey(key);
      if (op == 0) {
        final nonce = Uint8List.fromList(
          List<int>.generate(12, (_) => rng.nextInt(256)),
        );
        final box = await aes.encrypt(
          payload,
          secretKey: secretKey,
          nonce: nonce,
          aad: aad,
        );
        final out = Uint8List(12 + box.cipherText.length + box.mac.bytes.length)
          ..setRange(0, 12, nonce)
          ..setRange(12, 12 + box.cipherText.length, box.cipherText)
          ..setRange(
            12 + box.cipherText.length,
            12 + box.cipherText.length + box.mac.bytes.length,
            box.mac.bytes,
          );
        mainPort.send(<Object?>[id, out]);
      } else {
        if (payload.length < 12 + 16) {
          throw const FormatException('Ciphertext is truncated.');
        }
        final nonce = payload.sublist(0, 12);
        final macStart = payload.length - 16;
        final box = SecretBox(
          payload.sublist(12, macStart),
          nonce: nonce,
          mac: Mac(payload.sublist(macStart)),
        );
        final plain = await aes.decrypt(box, secretKey: secretKey, aad: aad);
        mainPort.send(<Object?>[id, Uint8List.fromList(plain)]);
      }
    } catch (_) {
      // Authentication/format errors are reported as null; callers decide
      // whether a null means "worker unavailable" or "unreadable file".
      mainPort.send(<Object?>[id, null]);
    }
  });
}
