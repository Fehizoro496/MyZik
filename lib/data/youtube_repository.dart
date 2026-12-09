import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:pretty_dio_logger/pretty_dio_logger.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

/// User agent of [_visionOsClient]. The player sends it when fetching the
/// resolved stream so requests look like they come from the same client.
const youtubeStreamUserAgent =
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 '
    '(KHTML, like Gecko) Version/26.0 Safari/605.1.15';

// YouTube now requires a PO token for the ANDROID/IOS clients that
// youtube_explode_dart 3.1.0 uses by default: their audio URLs only serve the
// first few bytes and answer 403 afterwards, so playback dies right after it
// starts. The visionOS client still returns fully readable streams without a
// PO token (see Hexer10/youtube_explode_dart#389). Drop this once upstream
// ships an equivalent client.
const _visionOsClient = YoutubeApiClient({
  'context': {
    'client': {
      'clientName': 'VISIONOS',
      'clientVersion': '1.02',
      'deviceMake': 'Apple',
      'deviceModel': 'RealityDevice17,1',
      'userAgent': youtubeStreamUserAgent,
      'osName': 'visionOS',
      'osVersion': '26.5.23O471',
      'hl': 'en',
      'timeZone': 'UTC',
      'utcOffsetMinutes': 0,
    },
  },
}, 'https://www.youtube.com/youtubei/v1/player?prettyPrint=false');

/// Lightweight metadata kept by the app before a playable URL is resolved.
/// YouTube stream URLs are deliberately not stored here because they expire.
class YouTubeTrack {
  const YouTubeTrack({
    required this.videoId,
    required this.title,
    required this.artist,
    required this.duration,
    required this.thumbnailUrl,
  });

  final String videoId;
  final String title;
  final String artist;
  final Duration duration;
  final String thumbnailUrl;
}

/// A resolved audio-only stream, as needed to save it to a file.
class YouTubeAudioSource {
  const YouTubeAudioSource({required this.url, required this.extension});

  /// Short-lived (a few hours) direct URL.
  final Uri url;

  /// File extension matching the container (`m4a` or `webm`).
  final String extension;
}

abstract class YouTubeRepository {
  Future<List<YouTubeTrack>> search(String query, {int limit = 20});

  /// Resolves a fresh, short-lived URL for the best audio-only stream.
  Future<Uri> resolveAudio(String videoId);

  /// Resolves the same best audio-only stream as [resolveAudio], with the
  /// file extension to save it under.
  Future<YouTubeAudioSource> resolveAudioSource(String videoId);

  void close();
}

/// Searches through YouTube's InnerTube API with Dio and resolves audio
/// streams with youtube_explode_dart.
class YouTubeRepositoryImpl implements YouTubeRepository {
  YouTubeRepositoryImpl({YoutubeExplode? client, Dio? dio})
    : _client = client ?? YoutubeExplode(),
      _dio = dio ?? _createDio();

  final YoutubeExplode _client;
  final Dio _dio;

  static const _searchUrl =
      'https://www.youtube.com/youtubei/v1/search?prettyPrint=false';

  /// Search filter "Type: Video", so channels, playlists and shorts shelves
  /// are left out.
  static const _videosOnlyParams = 'EgIQAQ==';

  static Dio _createDio() {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 15),
        headers: {'User-Agent': youtubeStreamUserAgent},
        contentType: Headers.jsonContentType,
        responseType: ResponseType.json,
      ),
    );
    if (kDebugMode) {
      dio.interceptors.add(
        PrettyDioLogger(
          requestBody: true,
          // Search responses are several hundred KB of renderer JSON.
          responseBody: true,
          compact: true,
        ),
      );
    }
    return dio;
  }

  @override
  Future<List<YouTubeTrack>> search(String query, {int limit = 20}) async {
    final normalized = query.trim();
    if (normalized.isEmpty) return const [];

    final response = await _dio.post<Map<String, dynamic>>(
      _searchUrl,
      data: {
        'context': {
          'client': {
            'clientName': 'WEB',
            'clientVersion': '2.20241126.01.00',
            'hl': 'en',
            'gl': 'US',
          },
        },
        'query': normalized,
        'params': _videosOnlyParams,
      },
    );
    return parseSearchResults(response.data ?? const {}, limit: limit);
  }

  /// Extracts the video results of an InnerTube search response.
  @visibleForTesting
  static List<YouTubeTrack> parseSearchResults(
    Map<String, dynamic> json, {
    int limit = 20,
  }) {
    final sections =
        _at(json, [
              'contents',
              'twoColumnSearchResultsRenderer',
              'primaryContents',
              'sectionListRenderer',
              'contents',
            ])
            as List? ??
        const [];
    final tracks = <YouTubeTrack>[];
    for (final section in sections) {
      final items =
          _at(section, ['itemSectionRenderer', 'contents']) as List? ??
          const [];
      for (final item in items) {
        final video = _at(item, ['videoRenderer']);
        if (video is! Map) continue;
        final videoId = video['videoId'];
        if (videoId is! String) continue;
        tracks.add(
          YouTubeTrack(
            videoId: videoId,
            title: _text(video['title']),
            artist: _text(video['ownerText'] ?? video['longBylineText']),
            duration: _parseDuration(_text(video['lengthText'])),
            thumbnailUrl: 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg',
          ),
        );
        if (tracks.length >= limit) return tracks;
      }
    }
    return tracks;
  }

  static Object? _at(Object? node, List<String> path) {
    var current = node;
    for (final key in path) {
      if (current is! Map) return null;
      current = current[key];
    }
    return current;
  }

  /// Text of an InnerTube `{simpleText}` or `{runs: [{text}]}` node.
  static String _text(Object? node) {
    if (node is! Map) return '';
    final simple = node['simpleText'];
    if (simple is String) return simple;
    final runs = node['runs'];
    if (runs is! List) return '';
    return runs.map((run) => run is Map ? run['text'] ?? '' : '').join();
  }

  /// Parses "3:45" or "1:02:03"; live streams have no length.
  static Duration _parseDuration(String label) {
    final parts = label.split(':').map(int.tryParse).toList();
    if (parts.isEmpty || parts.contains(null)) return Duration.zero;
    var seconds = 0;
    for (final part in parts) {
      seconds = seconds * 60 + part!;
    }
    return Duration(seconds: seconds);
  }

  @override
  Future<Uri> resolveAudio(String videoId) async =>
      (await _bestAudio(videoId)).url;

  @override
  Future<YouTubeAudioSource> resolveAudioSource(String videoId) async {
    final info = await _bestAudio(videoId);
    return YouTubeAudioSource(
      url: info.url,
      extension: info.container == StreamContainer.mp4
          ? 'm4a'
          : info.container.name,
    );
  }

  Future<AudioOnlyStreamInfo> _bestAudio(String videoId) async {
    StreamManifest manifest;
    try {
      manifest = await _client.videos.streams.getManifest(
        videoId,
        ytClients: [_visionOsClient],
      );
      if (manifest.audioOnly.isEmpty) throw StateError('no audio stream');
    } catch (_) {
      // Fall back to the library's own client selection.
      manifest = await _client.videos.streams.getManifest(videoId);
    }
    return manifest.audioOnly.withHighestBitrate();
  }

  @override
  void close() {
    _client.close();
    _dio.close();
  }
}
