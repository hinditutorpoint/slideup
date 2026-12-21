import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slideup/services/protected_cache_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final service = ProtectedCacheService.instance;
  final masterKey = Uint8List.fromList(
    List<int>.generate(32, (i) => (i * 7 + 1) & 0xFF),
  );

  setUp(() {
    service.setMasterKeyForTesting(Uint8List.fromList(masterKey));
  });

  tearDown(() {
    service.setMasterKeyForTesting(null);
  });

  test('encrypt/decrypt round-trips through the crypto worker', () async {
    final plaintext = Uint8List.fromList(
      List<int>.generate(4096, (i) => (i * 37) % 256),
    );

    final stored = await service.encrypt(
      plaintext: plaintext,
      kind: 'thumbnail',
      mediaId: 'video:test',
      index: 7,
    );

    expect(stored.sublist(0, 4), <int>[0x48, 0x4C, 0x56, 0x31]);
    final out = await service.decrypt(
      stored: stored,
      kind: 'thumbnail',
      mediaId: 'video:test',
      index: 7,
    );
    expect(out, plaintext);
  });

  test('decrypt rejects a different cache identity (AAD mismatch)', () async {
    final stored = await service.encrypt(
      plaintext: Uint8List.fromList(<int>[1, 2, 3, 4, 5]),
      kind: 'thumbnail',
      mediaId: 'video:a',
      index: 0,
    );

    await expectLater(
      service.decrypt(
        stored: stored,
        kind: 'thumbnail',
        mediaId: 'video:b',
        index: 0,
      ),
      throwsA(isA<SecretBoxAuthenticationError>()),
    );
  });

  test('tampered ciphertext is rejected', () async {
    final stored = await service.encrypt(
      plaintext: Uint8List.fromList(<int>[9, 8, 7, 6]),
      kind: 'storyboard',
      mediaId: 'video:c',
      index: 2,
    );

    final tampered = Uint8List.fromList(stored);
    tampered[tampered.length - 1] ^= 0xFF;

    await expectLater(
      service.decrypt(
        stored: tampered,
        kind: 'storyboard',
        mediaId: 'video:c',
        index: 2,
      ),
      throwsA(isA<SecretBoxAuthenticationError>()),
    );
  });
}
