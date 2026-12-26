import 'dart:io';

/// Safely resolves local `file://` image URIs emitted by readers (DOCX, MOBI, EPUB).
///
/// Handles:
/// - Properly percent-encoded `file:///` URIs (POSIX and Windows drive paths)
/// - Legacy/malformed Windows `file://C:/...` two-slash URIs without triggering
///   an SMB/UNC lookup (`\\c\...`)
/// - Filenames containing unencoded `#` or `?` characters (where `Uri.toFilePath`
///   throws `UnsupportedError`) by falling back cleanly in `catch`
/// - Optional directory confinement via [allowedRootDir] to block path traversal
class LocalFileUriResolver {
  LocalFileUriResolver._();

  static final RegExp _windowsTwoSlashDrivePattern =
      RegExp(r'^file://([a-zA-Z]:[/\\])');
  static final RegExp _leadingSlashDrivePattern =
      RegExp(r'^/[a-zA-Z]:[/\\]');
  static final RegExp _windowsDrivePattern = RegExp(r'^[a-zA-Z]:');

  /// Normalizes a `file://` URI string before passing it to [Uri.parse].
  /// On Windows, rewrites two-slash drive URIs (`file://C:/...`) into
  /// three-slash URIs (`file:///C:/...`) so Dart does not treat the drive
  /// letter as a UNC host.
  static String normalizeFileUriString(String src, {bool? isWindows}) {
    final trimmed = src.trim();
    final windows = isWindows ?? Platform.isWindows;
    if (windows && _windowsTwoSlashDrivePattern.hasMatch(trimmed)) {
      return 'file:///${trimmed.substring(7)}';
    }
    return trimmed;
  }

  /// Extracts raw filesystem path directly from a `file://` string when
  /// [Uri.toFilePath] throws (e.g. unencoded `#` or `?`) or when the filename
  /// on disk literally contains percent sequences.
  static String? extractFallbackPath(String src, {bool? isWindows}) {
    final normalized = normalizeFileUriString(src, isWindows: isWindows);
    if (!normalized.startsWith('file://')) return null;

    var raw = normalized.substring(7);
    if (raw.isEmpty) return null;

    final windows = isWindows ?? Platform.isWindows;
    if (windows) {
      if (_leadingSlashDrivePattern.hasMatch(raw)) {
        raw = raw.substring(1);
      }
      return raw.replaceAll('/', r'\');
    }
    return raw;
  }

  /// Returns ordered filesystem path candidates for a `file://` URI.
  static List<String> resolveFilePathCandidates(String src, {bool? isWindows}) {
    final normalized = normalizeFileUriString(src, isWindows: isWindows);
    if (!normalized.startsWith('file://')) return const [];

    final windows = isWindows ?? Platform.isWindows;
    final candidates = <String>[];

    try {
      final uri = Uri.parse(normalized);
      if (uri.scheme == 'file') {
        // Guard against a drive letter accidentally parsed as a UNC host.
        final suspiciousWindowsHost =
            windows && uri.host.isNotEmpty && _windowsDrivePattern.hasMatch(uri.host);
        if (!suspiciousWindowsHost) {
          final parsedPath = uri.toFilePath(windows: windows);
          if (parsedPath.isNotEmpty) {
            candidates.add(parsedPath);
          }
        }
      }
    } catch (_) {
      // Fall through to raw path extraction (e.g. UnsupportedError on unencoded '#' or '?').
    }

    final fallback = extractFallbackPath(normalized, isWindows: windows);
    if (fallback != null &&
        fallback.isNotEmpty &&
        !candidates.contains(fallback)) {
      candidates.add(fallback);
    }

    return candidates;
  }

  /// Lexically normalizes a filesystem path by resolving `.` and `..` segments
  /// and standardizing slashes to `/`.
  static String normalizeLexicalPath(String path, {bool? isWindows}) {
    final windows = isWindows ?? Platform.isWindows;
    var p = path.replaceAll('\\', '/');

    String prefix = '';
    if (windows) {
      if (p.startsWith('//')) {
        prefix = '//';
        p = p.substring(2);
      } else if (_windowsDrivePattern.hasMatch(p)) {
        prefix = '${p.substring(0, 2).toLowerCase()}/';
        p = p.substring(2);
        if (p.startsWith('/')) {
          p = p.substring(1);
        }
      } else if (p.startsWith('/')) {
        prefix = '/';
        p = p.substring(1);
      }
    } else if (p.startsWith('/')) {
      prefix = '/';
      p = p.substring(1);
    }

    final stack = <String>[];
    for (final segment in p.split('/')) {
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..') {
        if (stack.isNotEmpty) {
          stack.removeLast();
        }
        continue;
      }
      stack.add(segment);
    }

    final joined = '$prefix${stack.join('/')}';
    return windows ? joined.toLowerCase() : joined;
  }

  /// Returns true if [candidatePath] lies strictly inside [rootPath].
  static bool isPathWithinRoot(
    String candidatePath,
    String rootPath, {
    bool? isWindows,
  }) {
    final normCandidate =
        normalizeLexicalPath(candidatePath, isWindows: isWindows);
    final normRoot = normalizeLexicalPath(rootPath, isWindows: isWindows)
        .replaceFirst(RegExp(r'/+$'), '');
    if (normRoot.isEmpty) return false;
    return normCandidate.startsWith('$normRoot/');
  }

  /// Resolves a `file://` URI to an existing local [File], optionally confined
  /// strictly inside [allowedRootDir] (checked both lexically and via resolved
  /// symlinks).
  static File? resolveExistingFile(
    String src, {
    Directory? allowedRootDir,
    bool? isWindows,
  }) {
    final candidates = resolveFilePathCandidates(src, isWindows: isWindows);
    final rootPath = allowedRootDir?.path;
    String? canonicalRoot;
    if (allowedRootDir != null) {
      try {
        if (allowedRootDir.existsSync()) {
          canonicalRoot = allowedRootDir.resolveSymbolicLinksSync();
        }
      } catch (_) {}
    }

    for (final path in candidates) {
      if (rootPath != null &&
          !isPathWithinRoot(path, rootPath, isWindows: isWindows)) {
        continue;
      }

      try {
        final file = File(path);
        if (!file.existsSync()) continue;

        if (canonicalRoot != null) {
          final canonicalFile = file.resolveSymbolicLinksSync();
          if (!isPathWithinRoot(
            canonicalFile,
            canonicalRoot,
            isWindows: isWindows,
          )) {
            continue;
          }
        }
        return file;
      } catch (_) {
        continue;
      }
    }

    return null;
  }
}
