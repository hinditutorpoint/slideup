import 'dart:collection';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../services/protected_cache_service.dart';

/// Displays either a normal local image file or an encrypted `.hlv` cache file
/// directly from memory (`Image.memory`) without writing any plaintext image
/// to disk.
class HlvImage extends StatelessWidget {
  final String filePath;
  final BoxFit fit;
  final double? width;
  final double? height;
  final WidgetBuilder? placeholder;
  final Widget Function(BuildContext, Object, StackTrace?)? errorBuilder;
  final int? cacheWidth;
  final int? cacheHeight;
  final String kind;
  final int index;

  const HlvImage({
    super.key,
    required this.filePath,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.placeholder,
    this.errorBuilder,
    this.cacheWidth,
    this.cacheHeight,
    this.kind = 'cover',
    this.index = 0,
  });

  static const int _maxMemEntries = 80;
  static final LinkedHashMap<String, Uint8List> _memCache =
      LinkedHashMap<String, Uint8List>();

  static void clearMemoryCache() => _memCache.clear();

  static Future<Uint8List?> loadBytes(
    String hlvPath, {
    String kind = 'cover',
    int index = 0,
  }) async {
    final cacheKey = '$hlvPath|$kind|$index';
    final hit = _memCache[cacheKey];
    if (hit != null) return hit;

    final mediaId = p.basenameWithoutExtension(hlvPath);
    final bytes = await ProtectedCacheService.instance.readFile(
      file: File(hlvPath),
      kind: kind,
      mediaId: mediaId,
      index: index,
    );
    if (bytes != null && bytes.isNotEmpty) {
      if (_memCache.length >= _maxMemEntries) {
        _memCache.remove(_memCache.keys.first);
      }
      _memCache[cacheKey] = bytes;
    }
    return bytes;
  }

  @override
  Widget build(BuildContext context) {
    final isHlv = filePath.toLowerCase().endsWith('.hlv');
    if (!isHlv) {
      return Image.file(
        File(filePath),
        fit: fit,
        width: width,
        height: height,
        cacheWidth: cacheWidth,
        cacheHeight: cacheHeight,
        errorBuilder: errorBuilder,
      );
    }

    final memHit = _memCache['$filePath|$kind|$index'];
    if (memHit != null) {
      return Image.memory(
        memHit,
        fit: fit,
        width: width,
        height: height,
        cacheWidth: cacheWidth,
        cacheHeight: cacheHeight,
        gaplessPlayback: true,
        errorBuilder: errorBuilder,
      );
    }

    return FutureBuilder<Uint8List?>(
      future: loadBytes(filePath, kind: kind, index: index),
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        if (bytes != null && bytes.isNotEmpty) {
          return Image.memory(
            bytes,
            fit: fit,
            width: width,
            height: height,
            cacheWidth: cacheWidth,
            cacheHeight: cacheHeight,
            gaplessPlayback: true,
            errorBuilder: errorBuilder,
          );
        }
        if (snapshot.connectionState == ConnectionState.waiting) {
          return placeholder?.call(context) ??
              SizedBox(width: width, height: height);
        }
        if (errorBuilder != null) {
          return errorBuilder!(
            context,
            StateError('Unable to decode protected thumbnail'),
            null,
          );
        }
        return SizedBox(width: width, height: height);
      },
    );
  }
}
