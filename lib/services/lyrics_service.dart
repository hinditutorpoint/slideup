import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../models/lyric_line.dart';
import 'protected_cache_service.dart';

class LyricsService {
  LyricsService._();
  static final LyricsService instance = LyricsService._();

  static const String _userAgent =
      'SlideUp (https://github.com/hinditutorpoint/slideup)';

  static const Map<String, String> _requestHeaders = {
    'User-Agent': _userAgent,
    'Lrclib-Client': _userAgent,
    'X-User-Agent': _userAgent,
    'Accept': 'application/json',
  };

  // In-memory cache: "title|artist" -> LyricsData
  final Map<String, LyricsData> _cache = {};

  /// Audio file extensions stripped from a title that is really a filename.
  static final RegExp _extensionPattern = RegExp(
    r'\.(mp3|m4a|aac|flac|wav|ogg|opus|wma|amr|aiff|aif|m4b|m4p|m4r|3gp|ape|mid|midi|caf|mka|oga|mp2|wv|spx|tta|dsf|dff|ac3|dts|vorbis)$',
    caseSensitive: false,
  );

  /// Clean song name / title from common tags, extensions, YouTube credits, and file artefacts
  /// (mirrored from desktop `src/services/lyrics.ts`).
  static String cleanQuery(String raw) {
    String cleaned = raw.trim();

    // Strip pipe / double-slash trailing metadata (e.g. "| T-Series", "// Official Video")
    cleaned = cleaned.replaceAll(RegExp(r'\s*\|.*$'), '');
    cleaned = cleaned.replaceAll(RegExp(r'\s*\/\/.*$'), '');

    // Remove file extension
    cleaned = cleaned.replaceAll(_extensionPattern, '');

    // Remove leading track numbers like "01 - ", "01. ", "01 "
    cleaned = cleaned.replaceAll(RegExp(r'^\s*\d{1,3}[\s\.\-_]+\s*'), '');

    // Remove common promotional / video tags in brackets or parentheses
    cleaned = cleaned.replaceAll(
      RegExp(
        r'\s*[\(\[\{]\s*(?:official\s*(?:video|audio|music\s*video|lyric\s*video)?|lyrical|lyrics?(?:\s+video)?|with\s+lyrics?|visualizer|remastered|hd|4k|1080p|flac|mp3|full\s*(?:video|audio)?\s*song|video\s*song|audio\s*song|full\s*song|320kbps|128kbps|pagalworld|djpunjab|ringtone|remix|from\s*["\u201c\u201d\w\s]+)\s*[\)\]\}]',
        caseSensitive: false,
      ),
      '',
    );

    // Strip cast/credit parentheticals like (Starring ...), (Featuring ...)
    cleaned = cleaned.replaceAll(
      RegExp(
        r'\s*[\(\[]\s*(?:starring|featuring|sung\s+by|composed\s+by|music\s+by)\b[^\)\]]*[\)\]]',
        caseSensitive: false,
      ),
      '',
    );

    // Strip trailing promo phrases like "- Full Video Song"
    cleaned = cleaned.replaceAll(
      RegExp(
        r'\s*[-–—]\s*(?:full\s*(?:video|audio)?\s*song|video\s*song|audio\s*song|full\s*video|full\s*audio|full\s*song|official\s*song|lyrical\s*song|lyric\s*video|audio|video)\s*$',
        caseSensitive: false,
      ),
      '',
    );

    // Strip standalone promo keywords
    cleaned = cleaned.replaceAll(
      RegExp(r'\b(?:full\s*(?:video|audio)?\s*song|video\s*song|audio\s*song|full\s*song)\b', caseSensitive: false),
      '',
    );

    // Remove feat / ft
    cleaned = cleaned.replaceAll(RegExp(r'\b(?:feat|ft)\.?\s+.*$', caseSensitive: false), '');

    // Strip any embedded URL / domain (e.g. "Song www.abc.com")
    cleaned = cleaned.replaceAll(_urlPattern, '');

    // Strip surrounding quotes & dangling hyphens
    cleaned = cleaned.replaceAll(RegExp(r'^["\u0027\u201c\u201d\u2018\u2019]+|["\u0027\u201c\u201d\u2018\u2019]+$'), '');
    cleaned = cleaned.replaceAll(RegExp(r'\s+'), ' ').replaceAll(RegExp(r'\s*[-–—]\s*$'), '').trim();

    return cleaned.isNotEmpty ? cleaned : raw.trim();
  }

  /// Extracts primary track & artist from messy "Artist - Title" strings.
  static ({String track, String artist}) _extractArtistAndTrack(
    String cleanedTitle,
    String? existingArtist,
  ) {
    var artist = (existingArtist ?? '').trim();
    var track = cleanedTitle;

    final isGenericArtist = artist.isEmpty ||
        RegExp(r'unknown|various|network stream|stream|torrent', caseSensitive: false)
            .hasMatch(artist);

    if (cleanedTitle.contains(' - ') ||
        cleanedTitle.contains(' – ') ||
        cleanedTitle.contains(' — ')) {
      final parts = cleanedTitle
          .split(RegExp(r'\s+[-–—]\s+'))
          .map(cleanQuery)
          .where((p) => p.isNotEmpty)
          .toList();

      if (parts.length == 2) {
        if (isGenericArtist) {
          artist = parts[0];
          track = parts[1];
        } else if (parts[0].toLowerCase().contains(artist.toLowerCase()) ||
            artist.toLowerCase().contains(parts[0].toLowerCase())) {
          artist = parts[0];
          track = parts[1];
        } else if (parts[1].toLowerCase().contains(artist.toLowerCase())) {
          artist = parts[1];
          track = parts[0];
        } else {
          track = parts[1];
        }
      } else if (parts.length >= 3) {
        if (isGenericArtist) {
          artist = parts[0];
          track = parts[1];
        } else {
          track = parts[1];
        }
      }
    }

    return (
      track: cleanQuery(track),
      artist: isGenericArtist && artist == (existingArtist ?? '').trim()
          ? ''
          : cleanQuery(artist),
    );
  }

  /// Generates query candidates including Hinglish transliteration variants
  /// and track-only fallbacks (matching desktop `generateQueryCandidates`).
  static List<String> _generateQueryCandidates(String track, String artist) {
    final tracks = <String>{track};

    // hum <-> ham (e.g. Humari <-> Hamari)
    if (RegExp(r'\bhum(ari|are|ara|e|ein)?\b', caseSensitive: false).hasMatch(track)) {
      tracks.add(track.replaceAllMapped(
        RegExp(r'\bhum(ari|are|ara|e|ein)?\b', caseSensitive: false),
        (m) => 'ham${m.group(1) ?? ''}',
      ));
    } else if (RegExp(r'\bham(ari|are|ara|e|ein)?\b', caseSensitive: false).hasMatch(track)) {
      tracks.add(track.replaceAllMapped(
        RegExp(r'\bham(ari|are|ara|e|ein)?\b', caseSensitive: false),
        (m) => 'hum${m.group(1) ?? ''}',
      ));
    }

    // adhoori <-> adhuri
    for (final t in tracks.toList()) {
      if (RegExp(r'adhoori', caseSensitive: false).hasMatch(t)) {
        tracks.add(t.replaceAll(RegExp(r'adhoori', caseSensitive: false), 'adhuri'));
      } else if (RegExp(r'adhuri', caseSensitive: false).hasMatch(t)) {
        tracks.add(t.replaceAll(RegExp(r'adhuri', caseSensitive: false), 'adhoori'));
      }
    }

    // Strip trailing "(from ...)"
    for (final t in tracks.toList()) {
      final stripped =
          t.replaceAll(RegExp(r'\s*[\(\[]\s*from\s+[^\]\)]+[\)\]]', caseSensitive: false), '').trim();
      if (stripped.isNotEmpty && stripped != t) {
        tracks.add(stripped);
      }
    }

    final queries = <String>[];
    final seen = <String>{};
    void addQ(String q) {
      final trimmed = q.trim();
      if (trimmed.isNotEmpty && seen.add(trimmed.toLowerCase())) {
        queries.add(trimmed);
      }
    }

    for (final t in tracks) {
      if (artist.isNotEmpty) addQ('$t $artist');
    }
    for (final t in tracks) {
      addQ(t);
    }
    return queries;
  }

  /// Picks the closest duration match among non-instrumental LRCLIB records.
  Map<String, dynamic>? _selectBestRecord(
    List<dynamic> results,
    Duration? duration,
  ) {
    final valid = results
        .whereType<Map<String, dynamic>>()
        .where((r) => r['instrumental'] != true)
        .toList();
    if (valid.isEmpty) return null;
    if (duration == null || duration.inSeconds <= 0) return valid.first;

    final targetSec = duration.inSeconds.toDouble();
    valid.sort((a, b) {
      final da = ((a['duration'] as num?)?.toDouble() ?? targetSec) - targetSec;
      final db = ((b['duration'] as num?)?.toDouble() ?? targetSec) - targetSec;
      return da.abs().compareTo(db.abs());
    });
    return valid.first;
  }

  /// Matches bare domains / URLs (e.g. www.example.com, example.org,
  /// https://site.in) or placeholder metadata ("Unknown Track/Artist/Album").
  static final RegExp _urlPattern = RegExp(
    r'(?:https?://|www\.)|\b[\w-]+\.(?:com|org|net|in|io|co|info|tv|xyz|site|me|us|uk|ru|de|fr|jp|cn|au|ca|biz|eu|download|zip|rar)(?:[/\s]|$)',
    caseSensitive: false,
  );

  /// Returns true when metadata is a placeholder or looks like a URL, so the
  /// lyrics API is not queried with meaningless values.
  static bool isPlaceholderOrUrl(String? value) {
    if (value == null) return true;
    final v = value.trim();
    if (v.isEmpty) return true;
    final lower = v.toLowerCase();
    if (lower == 'unknown track' ||
        lower == 'unknown title' ||
        lower == 'unknown artist' ||
        lower == 'unknown album' ||
        lower == 'unknown') {
      return true;
    }
    return _urlPattern.hasMatch(v);
  }

  Future<File> _cacheFileForKey(String cacheKey) async {
    final support = await getApplicationSupportDirectory();
    final hash = sha256.convert(utf8.encode(cacheKey.toLowerCase())).toString();
    return File(p.join(support.path, 'protected_cache', 'lyrics', '$hash.hlv'));
  }

  Future<LyricsData?> _readDiskCache(String cacheKey) async {
    try {
      final hash = sha256.convert(utf8.encode(cacheKey.toLowerCase())).toString();
      final file = await _cacheFileForKey(cacheKey);
      final bytes = await ProtectedCacheService.instance.readFile(
        file: file,
        kind: 'lyrics',
        mediaId: hash,
        index: 0,
      );
      if (bytes == null || bytes.isEmpty) return null;
      final map = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final rawLines = (map['lines'] as List<dynamic>? ?? []);
      final lines = rawLines
          .whereType<Map<String, dynamic>>()
          .map(
            (l) => LyricLine(
              time: Duration(milliseconds: (l['ms'] as int?) ?? 0),
              text: (l['text'] as String?) ?? '',
            ),
          )
          .toList();
      if (lines.isEmpty) return null;
      return LyricsData(
        isSynced: (map['isSynced'] as bool?) ?? false,
        lines: lines,
        plainLyrics: map['plainLyrics'] as String?,
        source: (map['source'] as String?) ?? 'LRCLIB (Cached)',
        trackName: map['trackName'] as String?,
        artistName: map['artistName'] as String?,
      );
    } catch (e) {
      debugPrint('⚠️ Lyrics disk cache read error: $e');
      return null;
    }
  }

  Future<void> _writeDiskCache(String cacheKey, LyricsData data) async {
    try {
      final hash = sha256.convert(utf8.encode(cacheKey.toLowerCase())).toString();
      final file = await _cacheFileForKey(cacheKey);
      final payload = jsonEncode({
        'isSynced': data.isSynced,
        'plainLyrics': data.plainLyrics,
        'source': data.source,
        'trackName': data.trackName,
        'artistName': data.artistName,
        'lines': data.lines
            .map((l) => {'ms': l.time.inMilliseconds, 'text': l.text})
            .toList(),
      });
      await ProtectedCacheService.instance.writeFile(
        file: file,
        plaintext: Uint8List.fromList(utf8.encode(payload)),
        kind: 'lyrics',
        mediaId: hash,
        index: 0,
      );
    } catch (e) {
      debugPrint('⚠️ Lyrics disk cache write error: $e');
    }
  }

  /// Primary fetch method using LRCLIB with in-memory + encrypted disk cache.
  Future<LyricsData?> fetchLyrics({
    required String rawTitle,
    String? rawArtist,
    Duration? duration,
    bool force = false,
  }) async {
    final title = cleanQuery(rawTitle);
    final artist = (rawArtist != null && !isPlaceholderOrUrl(rawArtist) && rawArtist.toLowerCase() != 'unknown artist')
        ? cleanQuery(rawArtist)
        : null;

    // Skip the lookup entirely when the metadata is meaningless (placeholder
    // like "Unknown Track"/"Unknown Artist" or a promotional URL).
    if (isPlaceholderOrUrl(title)) {
      return null;
    }

    final cacheKey = '$title|${artist ?? ""}';
    if (!force && _cache.containsKey(cacheKey)) {
      return _cache[cacheKey];
    }

    if (!force) {
      final diskCached = await _readDiskCache(cacheKey);
      if (diskCached != null && diskCached.isNotEmpty) {
        _cache[cacheKey] = diskCached;
        return diskCached;
      }
    }

    final result = await _fetchFromLrcLib(title: title, artist: artist, duration: duration);

    if (result != null && result.isNotEmpty) {
      _cache[cacheKey] = result;
      await _writeDiskCache(cacheKey, result);
      return result;
    }

    return null;
  }

  /// LRCLIB API Integration (https://lrclib.net/docs)
  ///
  /// Doc requirements enforced here:
  ///  - Lyrics are always resolved through `/api/search` (max 20 results,
  ///    no pagination). The free-text `q` param matches keywords in ANY field
  ///    (title, artist, album) and takes precedence over the structured
  ///    `track_name`/`artist_name` params — the same search the LRCLIB website
  ///    uses, so results match what users see there.
  ///  - Requests must identify the client via User-Agent.
  ///  - On 429 Too Many Requests, honor the Retry-After header.
  Future<LyricsData?> _fetchFromLrcLib({
    required String title,
    String? artist,
    Duration? duration,
  }) async {
    const timeout = Duration(seconds: 10);
    final extracted = _extractArtistAndTrack(title, artist);
    final queries = _generateQueryCandidates(extracted.track, extracted.artist);

    for (final q in queries) {
      try {
        final searchUri = Uri.https('lrclib.net', '/api/search', {'q': q});
        debugPrint('🎤 LRCLIB request: $searchUri');

        final searchResponse = await http
            .get(searchUri, headers: _requestHeaders)
            .timeout(timeout);
        debugPrint(
          '🎤 LRCLIB response: status=${searchResponse.statusCode} '
          'body=${searchResponse.body.length} chars',
        );

        if (searchResponse.statusCode == 200) {
          final List<dynamic> results = jsonDecode(searchResponse.body) as List<dynamic>;
          final best = _selectBestRecord(results, duration);
          if (best != null) {
            final parsed = await _parseLrcLibResponse(best);
            if (parsed != null && parsed.isNotEmpty) {
              return parsed;
            }
          }
        } else if (searchResponse.statusCode == 429) {
          final retryAfter = searchResponse.headers['retry-after'];
          final seconds = int.tryParse(retryAfter ?? '');
          if (seconds != null && seconds > 0 && seconds <= 30) {
            await Future<void>.delayed(Duration(seconds: seconds));
          }
          break;
        }
      } catch (e) {
        debugPrint('LRCLIB fetch error for "$q": $e');
      }
    }
    return null;
  }

  Future<LyricsData?> _parseLrcLibResponse(
    Map<String, dynamic> data,
  ) async {
    final syncedLyrics = data['syncedLyrics'] as String?;
    final plainLyrics = data['plainLyrics'] as String?;
    final trackName = (data['trackName'] as String?) ??
        (data['name'] as String?); // name is an alias of trackName
    final artistName = data['artistName'] as String?;

    if (syncedLyrics != null && syncedLyrics.trim().isNotEmpty) {
      final lines = parseLrc(syncedLyrics);
      if (lines.isNotEmpty) {
        return LyricsData(
          isSynced: true,
          lines: lines,
          plainLyrics: plainLyrics,
          source: 'LRCLIB (Synced)',
          trackName: trackName,
          artistName: artistName,
        );
      }
    }

    if (plainLyrics != null && plainLyrics.trim().isNotEmpty) {
      final lines = _plainTextToLines(plainLyrics);
      return LyricsData(
        isSynced: false,
        lines: lines,
        plainLyrics: plainLyrics,
        source: 'LRCLIB (Plain)',
        trackName: trackName,
        artistName: artistName,
      );
    }

    // Every LRCLIB record is guaranteed to carry a lyricsfile — fall back to
    // it when the inline lyrics are missing.
    final lyricsFile = data['lyricsfile'] as String?;
    if (lyricsFile != null && lyricsFile.trim().isNotEmpty) {
      try {
        final response = await http
            .get(
              Uri.parse(lyricsFile),
              headers: _requestHeaders,
            )
            .timeout(const Duration(seconds: 10));
        if (response.statusCode == 200) {
          final content = response.body;
          final syncedLines = parseLrc(content);
          if (syncedLines.isNotEmpty) {
            return LyricsData(
              isSynced: true,
              lines: syncedLines,
              plainLyrics: null,
              source: 'LRCLIB (Synced)',
              trackName: trackName,
              artistName: artistName,
            );
          }
          final plainLines = _plainTextToLines(content);
          if (plainLines.isNotEmpty) {
            return LyricsData(
              isSynced: false,
              lines: plainLines,
              plainLyrics: content,
              source: 'LRCLIB (Plain)',
              trackName: trackName,
              artistName: artistName,
            );
          }
        }
      } catch (e) {
        debugPrint('LRCLIB lyricsfile fetch error: $e');
      }
    }

    return null;
  }

  /// Parse standard LRC string format: [mm:ss.xx] Lyric text
  static List<LyricLine> parseLrc(String lrcContent) {
    final List<LyricLine> result = [];
    final lines = lrcContent.split('\n');

    // RegEx for timestamp format: [01:23.45] or [01:23.456] or [01:23]
    final regExp = RegExp(r'\[(\d{1,2}):(\d{1,2})(?:[\.:](\d{1,3}))?\]');

    for (var rawLine in lines) {
      final trimmed = rawLine.trim();
      if (trimmed.isEmpty) continue;

      final matches = regExp.allMatches(trimmed);
      if (matches.isEmpty) continue;

      // The text is after the last timestamp match
      final lastMatch = matches.last;
      final text = trimmed.substring(lastMatch.end).trim();

      for (final match in matches) {
        final min = int.tryParse(match.group(1) ?? '0') ?? 0;
        final sec = int.tryParse(match.group(2) ?? '0') ?? 0;
        final fractionStr = match.group(3) ?? '0';

        int ms = 0;
        if (fractionStr.length == 3) {
          ms = int.tryParse(fractionStr) ?? 0;
        } else if (fractionStr.length == 2) {
          ms = (int.tryParse(fractionStr) ?? 0) * 10;
        } else if (fractionStr.length == 1) {
          ms = (int.tryParse(fractionStr) ?? 0) * 100;
        }

        final duration = Duration(minutes: min, seconds: sec, milliseconds: ms);
        result.add(LyricLine(time: duration, text: text));
      }
    }

    // Sort by timestamp
    result.sort((a, b) => a.time.compareTo(b.time));
    return result;
  }

  static List<LyricLine> _plainTextToLines(String plainText) {
    return plainText
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .map((l) => LyricLine(time: Duration.zero, text: l))
        .toList();
  }
}
