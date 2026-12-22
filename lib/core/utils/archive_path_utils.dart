import 'package:path/path.dart' as p;

/// Resolves an archive entry name against [destDir] and returns the absolute
/// target path, or `null` when the entry would escape [destDir].
///
/// Guards against path-traversal ("zip slip") archives containing absolute
/// paths, Windows drive letters or `..` segments.
String? safeArchiveEntryPath(String destDir, String entryName) {
  if (entryName.isEmpty) return null;

  // Archives may use either separator; treat both as path separators.
  final normalized = entryName.replaceAll('\\', '/');

  // Reject absolute POSIX paths and Windows drive-letter paths outright.
  if (normalized.startsWith('/') || RegExp(r'^[a-zA-Z]:').hasMatch(normalized)) {
    return null;
  }

  final root = p.normalize(p.absolute(destDir));
  final target = p.normalize(p.absolute(p.join(root, normalized)));

  // `p.isWithin` is false for the root itself and for anything outside it.
  if (!p.isWithin(root, target)) return null;
  return target;
}
