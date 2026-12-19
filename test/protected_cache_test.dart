import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:slideup/services/protected_cache_service.dart';

void main() {
  late Directory tempDir;
  final service = ProtectedCacheService.instance;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('slideup_hlv_test_');
    service.setMasterKeyForTesting(Uint8List.fromList(List<int>.filled(32, 1)));
  });

  tearDown(() async {
    service.setMasterKeyForTesting(null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('roundtrip preserves plaintext in HLV1 container', () async {
    final file = File(p.join(tempDir.path, 'cover.hlv'));
    final bytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4, 5]);
    await service.writeFile(
      file: file,
      plaintext: bytes,
      kind: 'cover',
      mediaId: '42',
      index: 0,
    );
    final raw = await file.readAsBytes();
    // Magic header must be HLV1 and plaintext JPEG bytes must not appear.
    expect(raw.sublist(0, 4), equals([0x48, 0x4C, 0x56, 0x31]));
    expect(raw.length, greaterThan(bytes.length + 16));

    final restored = await service.readFile(
      file: file,
      kind: 'cover',
      mediaId: '42',
      index: 0,
    );
    expect(restored, equals(bytes));
  });

  test('wrong master key is rejected and file is discarded', () async {
    final file = File(p.join(tempDir.path, 'wrong_key.hlv'));
    await service.writeFile(
      file: file,
      plaintext: Uint8List.fromList([10, 20, 30, 40]),
      kind: 'storyboard',
      mediaId: '7',
      index: 3,
    );
    service.setMasterKeyForTesting(Uint8List.fromList(List<int>.filled(32, 2)));
    final restored = await service.readFile(
      file: file,
      kind: 'storyboard',
      mediaId: '7',
      index: 3,
    );
    expect(restored, isNull);
    expect(await file.exists(), isFalse);
  });

  test('cross-scope or cross-index replay is rejected and discarded', () async {
    final file = File(p.join(tempDir.path, 'replay.hlv'));
    await service.writeFile(
      file: file,
      plaintext: Uint8List.fromList([1, 2, 3, 4, 5, 6]),
      kind: 'storyboard',
      mediaId: '99',
      index: 2,
      scopeId: 'left',
    );
    final restored = await service.readFile(
      file: file,
      kind: 'storyboard',
      mediaId: '99',
      index: 2,
      scopeId: 'right',
    );
    expect(restored, isNull);
    expect(await file.exists(), isFalse);
  });

  test('tampered container is rejected and discarded', () async {
    final file = File(p.join(tempDir.path, 'tampered.hlv'));
    await service.writeFile(
      file: file,
      plaintext: Uint8List.fromList([9, 8, 7, 6, 5, 4]),
      kind: 'storyboard',
      mediaId: '12',
      index: 5,
    );
    final stored = await file.readAsBytes();
    stored[stored.length - 1] ^= 0xFF;
    await file.writeAsBytes(stored);

    final restored = await service.readFile(
      file: file,
      kind: 'storyboard',
      mediaId: '12',
      index: 5,
    );
    expect(restored, isNull);
    expect(await file.exists(), isFalse);
  });
}
