import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as crypto_gcm;
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;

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
    final generated =
        Uint8List.fromList(List<int>.generate(32, (_) => rng.nextInt(256)));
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
    final box = await _aesGcm.encrypt(
      plaintext,
      secretKey: crypto_gcm.SecretKey(derived),
      nonce: nonce,
      aad: _aad(
        scopeId: scopeId,
        kind: kind,
        mediaId: mediaId,
        index: index,
      ),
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
    final box = crypto_gcm.SecretBox(
      cipherText,
      nonce: nonce,
      mac: crypto_gcm.Mac(macBytes),
    );
    final plain = await _aesGcm.decrypt(
      box,
      secretKey: crypto_gcm.SecretKey(derived),
      aad: _aad(
        scopeId: scopeId,
        kind: kind,
        mediaId: mediaId,
        index: index,
      ),
    );
    return Uint8List.fromList(plain);
  }

  /// Atomically writes an encrypted `.hlv` file using a `.tmp` staging file.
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
    final tempFile = File('${p.withoutExtension(file.path)}.tmp');
    await tempFile.writeAsBytes(encrypted, flush: true);
    if (await file.exists()) {
      await file.delete();
    }
    await tempFile.rename(file.path);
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
    try {
      final stored = await file.readAsBytes();
      return await decrypt(
        stored: stored,
        kind: kind,
        mediaId: mediaId,
        index: index,
        scopeId: scopeId,
      );
    } catch (e) {
      debugPrint('⚠️ Discarding unreadable protected cache file: $e');
      try {
        await file.delete();
      } catch (_) {}
      return null;
    }
  }
}
