import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as crypto_gcm;
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'crypto_worker.dart';

/// Encrypted `.hlv` cache container mirroring desktop `protected_cache.rs`.
///
/// Format: `"HLV1" (4 bytes) || nonce (12 bytes) || AES-256-GCM ciphertext || MAC (16 bytes)`.
///
/// Each cached thumbnail or storyboard frame gets its own SHA-256 derived
/// subkey and AAD bound to `(scopeId, kind, mediaId, index)` so frames cannot
/// be read outside the app or replayed across media items / indices.
///
/// A missing, corrupted, or tampered `.hlv` file is automatically deleted on
/// read and returns `null` so the caller can regenerate it lazily.
class ProtectedCacheService {
  ProtectedCacheService._();
  static final ProtectedCacheService instance = ProtectedCacheService._();

  static const List<int> _magic = [0x48, 0x4C, 0x56, 0x31]; // "HLV1"
  static const int _nonceLen = 12;
  static const int _macLen = 16;
  static const String _masterKeyStorageKey = 'hlv_protected_cache_master_key';
  static const String defaultScopeId = 'android_default';

  static final crypto_gcm.AesGcm _aesGcm = crypto_gcm.AesGcm.with256bits();
  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage();

  Uint8List? _cachedMasterKey;

  /// Allows unit tests to inject a deterministic/ephemeral 32-byte master key
  /// without needing platform channels for `flutter_secure_storage`.
  @visibleForTesting
  void setMasterKeyForTesting(Uint8List? key) {
    assert(key == null || key.length == 32);
    _cachedMasterKey = key;
  }

  /// Loads or lazily creates the 32-byte device-bound cache master key in
  /// Android Keystore-backed `FlutterSecureStorage`.
  Future<Uint8List> _getMasterKey() async {
    final existing = _cachedMasterKey;
    if (existing != null && existing.length == 32) return existing;

    final storedB64 = await _secureStorage.read(key: _masterKeyStorageKey);
    if (storedB64 != null && storedB64.isNotEmpty) {
      final decoded = base64Decode(storedB64);
      if (decoded.length == 32) {
        _cachedMasterKey = decoded;
        return decoded;
      }
    }

    final rng = Random.secure();
    final generated = Uint8List.fromList(
      List<int>.generate(32, (_) => rng.nextInt(256)),
    );
    await _secureStorage.write(
      key: _masterKeyStorageKey,
      value: base64Encode(generated),
    );
    _cachedMasterKey = generated;
    return generated;
  }

  Uint8List _deriveKey({
    required Uint8List masterKey,
    required String scopeId,
    required String kind,
    required String mediaId,
    required int index,
  }) {
    final builder = BytesBuilder(copy: false)
      ..add(utf8.encode('slideup.hlv.image.v1'))
      ..add(utf8.encode(scopeId))
      ..addByte(0)
      ..add(masterKey)
      ..add(utf8.encode(kind))
      ..add(utf8.encode(mediaId))
      ..add(_uint64Be(index));
    return Uint8List.fromList(sha256.convert(builder.toBytes()).bytes);
  }

  List<int> _aad({
    required String scopeId,
    required String kind,
    required String mediaId,
    required int index,
  }) {
    return utf8.encode('$scopeId|$kind|$mediaId|$index');
  }

  List<int> _uint64Be(int value) {
    final out = List<int>.filled(8, 0);
    var v = value;
    for (int i = 7; i >= 0; i--) {
      out[i] = v & 0xFF;
      v = v >> 8;
    }
    return out;
  }

  Uint8List _randomNonce() {
    final rng = Random.secure();
    return Uint8List.fromList(
      List<int>.generate(_nonceLen, (_) => rng.nextInt(256)),
    );
  }

  /// Encrypts raw image bytes into the `.hlv` container format.
  Future<Uint8List> encrypt({
    required Uint8List plaintext,
    required String kind,
    required String mediaId,
    required int index,
    String scopeId = defaultScopeId,
  }) async {
    final masterKey = await _getMasterKey();
    final derived = _deriveKey(
      masterKey: masterKey,
      scopeId: scopeId,
      kind: kind,
      mediaId: mediaId,
      index: index,
    );
    final nonce = _randomNonce();
    final aad = Uint8List.fromList(
      _aad(scopeId: scopeId, kind: kind, mediaId: mediaId, index: index),
    );

    // Keep AES-GCM off the UI isolate. The worker returns
    // nonce || ciphertext || mac, which is exactly the container payload.
    final sealed = await CryptoWorker.instance.encrypt(
      key: derived,
      plaintext: plaintext,
      aad: aad,
    );
    if (sealed != null) {
      return (BytesBuilder(copy: false)
            ..add(_magic)
            ..add(sealed))
          .toBytes();
    }

    // Fallback when the crypto isolate is unavailable: encrypt inline.
    final box = await _aesGcm.encrypt(
      plaintext,
      secretKey: crypto_gcm.SecretKey(derived),
      nonce: nonce,
      aad: aad,
    );
    final output = BytesBuilder(copy: false)
      ..add(_magic)
      ..add(nonce)
      ..add(box.cipherText)
      ..add(box.mac.bytes);
    return output.toBytes();
  }

  /// Decrypts an `.hlv` container and verifies its GCM authentication tag.
  Future<Uint8List> decrypt({
    required Uint8List stored,
    required String kind,
    required String mediaId,
    required int index,
    String scopeId = defaultScopeId,
  }) async {
    const headerLen = 4 + _nonceLen;
    if (stored.length < headerLen + _macLen) {
      throw const FormatException('Protected cache container is truncated.');
    }
    for (int i = 0; i < _magic.length; i++) {
      if (stored[i] != _magic[i]) {
        throw const FormatException('Protected cache magic mismatch.');
      }
    }
    final nonce = stored.sublist(4, headerLen);
    final macStart = stored.length - _macLen;
    final cipherText = stored.sublist(headerLen, macStart);
    final macBytes = stored.sublist(macStart);

    final masterKey = await _getMasterKey();
    final derived = _deriveKey(
      masterKey: masterKey,
      scopeId: scopeId,
      kind: kind,
      mediaId: mediaId,
      index: index,
    );
    final aad = Uint8List.fromList(
      _aad(scopeId: scopeId, kind: kind, mediaId: mediaId, index: index),
    );

    // Decrypt on the crypto worker: stored[4..] is nonce || ciphertext || mac.
    final plain = await CryptoWorker.instance.decrypt(
      key: derived,
      box: Uint8List.fromList(stored.sublist(4)),
      aad: aad,
    );
    if (plain != null) return plain;

    // Fallback (worker unavailable, or the box failed authentication there).
    // A tampered container still throws from the local path, which callers
    // rely on to discard the unreadable file.
    final box = crypto_gcm.SecretBox(
      cipherText,
      nonce: nonce,
      mac: crypto_gcm.Mac(macBytes),
    );
    final localPlain = await _aesGcm.decrypt(
      box,
      secretKey: crypto_gcm.SecretKey(derived),
      aad: aad,
    );
    return Uint8List.fromList(localPlain);
  }

  int _tempSeq = 0;

  /// Atomically writes an encrypted `.hlv` file using a unique `.tmp` staging
  /// file. The unique name matters: two writers for the same cache key (e.g.
  /// concurrent thumbnail requests) used to share one `.tmp` path, so one
  /// writer renamed it away while the other was still writing and the second
  /// rename failed with PathNotFoundException.
  Future<void> writeFile({
    required File file,
    required Uint8List plaintext,
    required String kind,
    required String mediaId,
    required int index,
    String scopeId = defaultScopeId,
  }) async {
    final encrypted = await encrypt(
      plaintext: plaintext,
      kind: kind,
      mediaId: mediaId,
      index: index,
      scopeId: scopeId,
    );
    final parent = file.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    final tempFile = File(
      '${file.path}.${DateTime.now().microsecondsSinceEpoch}_${_tempSeq++}.tmp',
    );
    try {
      await tempFile.writeAsBytes(encrypted, flush: true);
      try {
        // POSIX (Android) rename replaces the destination atomically.
        await tempFile.rename(file.path);
      } on FileSystemException {
        if (await file.exists()) {
          await file.delete();
        }
        await tempFile.rename(file.path);
      }
    } finally {
      try {
        if (await tempFile.exists()) await tempFile.delete();
      } catch (_) {
        // Best-effort cleanup of the staging file.
      }
    }
  }

  /// Reads and decrypts a `.hlv` file. Missing files return `null`.
  /// Unreadable or tampered files are discarded immediately and return `null`.
  Future<Uint8List?> readFile({
    required File file,
    required String kind,
    required String mediaId,
    required int index,
    String scopeId = defaultScopeId,
  }) async {
    if (!await file.exists()) return null;
    Uint8List? stored;
    try {
      stored = await file.readAsBytes();
      return await decrypt(
        stored: stored,
        kind: kind,
        mediaId: mediaId,
        index: index,
        scopeId: scopeId,
      );
    } catch (e) {
      debugPrint(
        '⚠️ Discarding unreadable protected cache file ${file.path}: $e',
      );
      try {
        // A concurrent writer may have replaced the file while the failed
        // bytes were authenticated; only delete exactly what we read.
        final current = await file.exists() ? await file.readAsBytes() : null;
        if (stored != null && current != null && listEquals(current, stored)) {
          await file.delete();
        }
      } catch (_) {}
      return null;
    }
  }
}
