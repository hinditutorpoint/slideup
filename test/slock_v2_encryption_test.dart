import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:slideup/services/security_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('slideup_slock_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('SLOCK_V2 encrypts and decrypts multi-chunk payload accurately', () async {
    final service = SecurityService.instance;
    final src = File(p.join(tempDir.path, 'sample.bin'));
    // > 140 KiB so multiple 64 KiB GCM chunks are exercised.
    final payload = List<int>.generate(150 * 1024, (i) => (i * 31 + 17) & 0xFF);
    await src.writeAsBytes(payload);
    final origHash = sha256.convert(payload);

    final slockPath = p.join(tempDir.path, 'sample.slock');
    final locked = await service.writeSlockFileWithHeader(
      inputFile: src,
      targetPath: slockPath,
      origExt: '.bin',
      password: 'TestPassword#2026',
      origName: 'sample.bin',
    );
    expect(locked, isNotNull);
    expect(await locked!.exists(), isTrue);

    final meta = await service.readSlockEmbeddedHeader(slockPath);
    expect(meta, isNotNull);
    expect(meta!['_formatVersion'], equals(2));
    expect(meta['alg'], equals('AES-256-GCM'));

    // Wrong password must fail authentication without deleting source.
    final wrongPath = p.join(tempDir.path, 'wrong.bin');
    final wrongResult = await service.restoreSlockFileFromHeader(
      slockFile: locked,
      restoredPath: wrongPath,
      password: 'WrongPassword',
      deleteOriginal: false,
    );
    expect(wrongResult, isNull);
    expect(await locked.exists(), isTrue);

    // Correct password must restore exact bytes.
    final restoredPath = p.join(tempDir.path, 'restored.bin');
    final restored = await service.restoreSlockFileFromHeader(
      slockFile: locked,
      restoredPath: restoredPath,
      password: 'TestPassword#2026',
      deleteOriginal: false,
    );
    expect(restored, isNotNull);
    final restoredBytes = await restored!.readAsBytes();
    expect(sha256.convert(restoredBytes), equals(origHash));
  });

  test('SLOCK_V2 rejects tampered ciphertext via GCM MAC', () async {
    final service = SecurityService.instance;
    final src = File(p.join(tempDir.path, 'secret.txt'));
    await src.writeAsString('SlideUp confidential vault content');

    final slockPath = p.join(tempDir.path, 'secret.slock');
    final locked = await service.writeSlockFileWithHeader(
      inputFile: src,
      targetPath: slockPath,
      origExt: '.txt',
      password: 'VaultKey123!',
      origName: 'secret.txt',
    );
    expect(locked, isNotNull);

    // Flip one byte inside the encrypted payload near the end of the file.
    final bytes = await locked!.readAsBytes();
    bytes[bytes.length - 5] ^= 0xFF;
    await locked.writeAsBytes(bytes);

    final restoredPath = p.join(tempDir.path, 'tampered.txt');
    final restored = await service.restoreSlockFileFromHeader(
      slockFile: locked,
      restoredPath: restoredPath,
      password: 'VaultKey123!',
      deleteOriginal: false,
    );
    expect(restored, isNull);
    expect(await File(restoredPath).exists(), isFalse);
  });

  test('Legacy SLOCK_V1 remains readable and migrates safely to SLOCK_V2', () async {
    final service = SecurityService.instance;
    const password = 'LegacyPassword99';
    const salt = '1700000000000';
    final plainBytes = utf8.encode('Legacy V1 vault payload 0123456789');
    final expectedHash = sha256.convert(plainBytes);

    // Construct an exact SLOCK_V1 file matching the legacy format.
    final magic = utf8.encode('SLOCK_V1');
    final meta = {
      'v': 1,
      'name': 'legacy.txt',
      'ext': '.txt',
      'salt': salt,
      'hash': service.hashPassword('$password:$salt'),
      'lockType': 'password',
      'enc': true,
      'created': '2025-01-01T00:00:00.000Z',
    };
    final jsonBytes = utf8.encode(jsonEncode(meta));
    final lenBytes = [(jsonBytes.length >> 8) & 0xFF, jsonBytes.length & 0xFF];
    final key = sha256.convert(utf8.encode('$password:$salt:slock_vault_cipher_v1')).bytes;
    final encrypted = List<int>.generate(
      plainBytes.length,
      (i) => plainBytes[i] ^ key[i % key.length],
    );

    final v1File = File(p.join(tempDir.path, 'legacy.slock'));
    await v1File.writeAsBytes([...magic, ...lenBytes, ...jsonBytes, ...encrypted]);

    // Verify V1 header is detected and readable.
    final metaV1 = await service.readSlockEmbeddedHeader(v1File.path);
    expect(metaV1, isNotNull);
    expect(metaV1!['_formatVersion'], equals(1));

    // Safely migrate V1 -> V2 (using direct restore + write + verify flow
    // since PathProvider isn't mocked in unit tests).
    final plainOut = File(p.join(tempDir.path, 'legacy_plain.txt'));
    final restoredV1 = await service.restoreSlockFileFromHeader(
      slockFile: v1File,
      restoredPath: plainOut.path,
      password: password,
      deleteOriginal: false,
    );
    expect(restoredV1, isNotNull);
    expect(sha256.convert(await restoredV1!.readAsBytes()), equals(expectedHash));

    final v2Path = p.join(tempDir.path, 'legacy_v2.slock');
    final migratedV2 = await service.writeSlockFileWithHeader(
      inputFile: restoredV1,
      targetPath: v2Path,
      origExt: '.txt',
      password: password,
      origName: 'legacy.txt',
    );
    expect(migratedV2, isNotNull);

    final metaV2 = await service.readSlockEmbeddedHeader(v2Path);
    expect(metaV2, isNotNull);
    expect(metaV2!['_formatVersion'], equals(2));

    final verifyOut = File(p.join(tempDir.path, 'legacy_verify.txt'));
    final restoredV2 = await service.restoreSlockFileFromHeader(
      slockFile: migratedV2!,
      restoredPath: verifyOut.path,
      password: password,
      deleteOriginal: false,
    );
    expect(restoredV2, isNotNull);
    expect(sha256.convert(await restoredV2!.readAsBytes()), equals(expectedHash));
  });
}
