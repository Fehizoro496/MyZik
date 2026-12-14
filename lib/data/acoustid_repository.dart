import 'dart:io' show Platform;
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pretty_dio_logger/pretty_dio_logger.dart';

import '../models.dart';
import 'chromaprint.dart';

/// AcoustID application key, compiled in from `.env` via
/// `fvm flutter run --dart-define-from-file=.env`. Free, registered at
/// https://acoustid.org/new-application. Empty when not provided, which
/// hides the tag lookup.
const acoustIdClientKey = String.fromEnvironment('ACOUSTID_CLIENT_KEY');

/// The start of an audio file as mono 16-bit samples.
class DecodedAudio {
  const DecodedAudio(this.samples, this.sampleRate, {this.duration});

  final Int16List samples;
  final int sampleRate;

  /// Length of the whole file, when its container tells.
  final Duration? duration;
}

/// Decodes audio files natively (MediaCodec, see `AudioDecoderChannel.kt`).
/// Android only for now.
class AudioDecoder {
  const AudioDecoder();

  static const _channel = MethodChannel('my_zik/audio_decoder');

  bool get isSupported => !kIsWeb && Platform.isAndroid;

  /// The first [length] of the audio at [source] (a content:// uri or a file
  /// path). Throws a [TagLookupException] when it can't be read.
  Future<DecodedAudio> decode(String source, {required Duration length}) async {
    try {
      final result = await _channel.invokeMapMethod<String, Object?>('decode', {
        'source': source,
        'maxSeconds': length.inSeconds,
      });
      final bytes = result?['samples'], rate = result?['sampleRate'];
      if (bytes is! Uint8List || rate is! int) {
        throw const TagLookupException('The audio file could not be read.');
      }
      final durationMs = result?['durationMs'];
      return DecodedAudio(
        Int16List.sublistView(Uint8List.fromList(bytes)),
        rate,
        duration: durationMs is int ? Duration(milliseconds: durationMs) : null,
      );
    } on PlatformException catch (e) {
      debugPrint('AudioDecoder: cannot decode $source: ${e.message}');
      throw const TagLookupException('The audio file could not be read.');
    } on MissingPluginException {
      throw const TagLookupException(
        'Identifying songs is not available on this device.',
      );
    }
  }
}

/// A recording AcoustID matched a song with: the tags to give the song.
class TagMatch {
  const TagMatch({
    required this.title,
    required this.artist,
    required this.score,
    this.album,
    this.releaseGroupId,
    this.duration,
  });

  final String title;
  final String artist;
  final String? album;

  /// How sure AcoustID is that the audio is this recording, from 0 to 1.
  final double score;

  /// MusicBrainz release group of [album], for its cover.
  final String? releaseGroupId;

  final Duration? duration;

  /// The album's front cover on the Cover Art Archive, at about [size]
  /// pixels (250, 500 or 1200). May not exist.
  String? coverUrl({int size = 500}) => releaseGroupId == null
      ? null
      : 'https://coverartarchive.org/release-group/$releaseGroupId/front-$size';

  String get _identity =>
      '${title.toLowerCase()}|${artist.toLowerCase()}|${album?.toLowerCase()}';
}

class TagLookupException implements Exception {
  const TagLookupException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Finds the real tags of a song from its audio, for files with missing or
/// wrong ones: its Chromaprint fingerprint is looked up on AcoustID, which
/// answers with MusicBrainz recordings. Free for non-commercial use.
class AcoustIdRepository {
  AcoustIdRepository({
    Dio? dio,
    String clientKey = acoustIdClientKey,
    AudioDecoder decoder = const AudioDecoder(),
  }) : _dio = dio ?? _createDio(),
       _clientKey = clientKey,
       _decoder = decoder;

  final Dio _dio;
  final String _clientKey;
  final AudioDecoder _decoder;

  static Dio _createDio() {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 15),
        headers: {'User-Agent': _userAgent},
      ),
    );
    if (kDebugMode) {
      dio.interceptors.add(
        PrettyDioLogger(requestBody: false, responseBody: true, compact: true),
      );
    }
    return dio;
  }

  static const _userAgent = 'MyZik 1.0.0 (Flutter music player)';
  static const _lookupUrl = 'https://api.acoustid.org/v2/lookup';
  static const _maxMatches = 10;

  /// Whether [song] can be identified here: a key is set, audio decodes on
  /// this platform and the song is a file (streams have their tags).
  bool canIdentify(Song song) =>
      _clientKey.isNotEmpty && _decoder.isSupported && _source(song) != null;

  static String? _source(Song song) {
    final uri = song.uri;
    if (uri != null && uri.startsWith('content://')) return uri;
    return song.filePath;
  }

  /// The recordings [song]'s audio matches, most likely first. Empty when
  /// AcoustID knows none. Throws a [TagLookupException] on failure.
  Future<List<TagMatch>> identify(Song song) async {
    final source = _source(song);
    if (source == null) {
      throw const TagLookupException('This song has no audio file.');
    }
    final audio = await _decoder.decode(
      source,
      length: Chromaprint.maxDuration,
    );
    final samples = audio.samples, rate = audio.sampleRate;
    if (samples.length < rate * 10) {
      throw const TagLookupException('The song is too short to identify.');
    }
    final fingerprint = await Isolate.run(
      () => Chromaprint.fingerprint(samples, rate),
    );
    final duration = song.duration > Duration.zero
        ? song.duration
        : audio.duration ??
              Duration(milliseconds: samples.length * 1000 ~/ rate);
    return lookup(fingerprint, duration);
  }

  /// The recordings AcoustID knows for [fingerprint], of audio lasting
  /// [duration], most likely first.
  Future<List<TagMatch>> lookup(String fingerprint, Duration duration) async {
    final Map<String, dynamic>? body;
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        _lookupUrl,
        data: {
          'client': _clientKey,
          'duration': duration.inSeconds,
          'fingerprint': fingerprint,
          'meta': 'recordings releasegroups compress',
        },
        options: Options(contentType: Headers.formUrlEncodedContentType),
      );
      body = response.data;
    } on DioException catch (e) {
      throw TagLookupException(_errorMessage(e));
    }
    if (body?['status'] != 'ok') {
      throw TagLookupException(_apiError(body));
    }
    return parseMatches(body!, duration: duration);
  }

  /// The tags in an AcoustID lookup [response], best first: by score, then
  /// by how close the recording's length is to [duration]. Recordings
  /// without a title or artist are left out, and duplicates kept once.
  @visibleForTesting
  static List<TagMatch> parseMatches(
    Map<String, dynamic> response, {
    Duration? duration,
  }) {
    final matches = <TagMatch>[];
    for (final result in _maps(response['results'])) {
      final score = (result['score'] as num?)?.toDouble() ?? 0;
      for (final recording in _maps(result['recordings'])) {
        final title = (recording['title'] as String?)?.trim() ?? '';
        final artist = _artistName(recording['artists']);
        if (title.isEmpty || artist.isEmpty) continue;
        final group = _bestReleaseGroup(_maps(recording['releasegroups']));
        final seconds = recording['duration'] as num?;
        matches.add(
          TagMatch(
            title: title,
            artist: artist,
            album: (group?['title'] as String?)?.trim(),
            releaseGroupId: group?['id'] as String?,
            score: score,
            duration: seconds == null
                ? null
                : Duration(milliseconds: (seconds * 1000).round()),
          ),
        );
      }
    }
    int gap(TagMatch m) => duration == null || m.duration == null
        ? 1 << 30
        : (m.duration! - duration).inSeconds.abs();
    matches.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      return byScore != 0 ? byScore : gap(a).compareTo(gap(b));
    });
    final seen = <String>{};
    return [
      for (final match in matches)
        if (seen.add(match._identity)) match,
    ].take(_maxMatches).toList();
  }

  /// The front cover of [match]'s album, or null when it has none.
  Future<Uint8List?> cover(TagMatch match) async {
    final url = match.coverUrl();
    if (url == null) return null;
    try {
      final response = await _dio.get<List<int>>(
        url,
        options: Options(responseType: ResponseType.bytes),
      );
      final data = response.data;
      return data == null || data.isEmpty ? null : Uint8List.fromList(data);
    } on DioException {
      return null;
    }
  }

  static Iterable<Map<String, dynamic>> _maps(Object? list) =>
      list is List ? list.whereType<Map<String, dynamic>>() : const [];

  /// The credited artists, joined as MusicBrainz writes them ("A feat. B").
  static String _artistName(Object? artists) {
    final buffer = StringBuffer();
    for (final artist in _maps(artists)) {
      buffer
        ..write(artist['name'] ?? '')
        ..write(artist['joinphrase'] ?? '');
    }
    return buffer.toString().trim();
  }

  /// The release group to take the album from: a plain studio album first,
  /// then any album, then whatever comes (single, EP…).
  static Map<String, dynamic>? _bestReleaseGroup(
    Iterable<Map<String, dynamic>> groups,
  ) {
    bool album(Map<String, dynamic> g) => g['type'] == 'Album';
    bool plain(Map<String, dynamic> g) =>
        (g['secondarytypes'] as List?)?.isEmpty ?? true;
    return groups.where((g) => album(g) && plain(g)).firstOrNull ??
        groups.where(album).firstOrNull ??
        groups.firstOrNull;
  }

  static String _errorMessage(DioException e) {
    final data = e.response?.data;
    if (data is Map<String, dynamic>) return _apiError(data);
    return switch (e.type) {
      DioExceptionType.connectionError ||
      DioExceptionType.connectionTimeout ||
      DioExceptionType.receiveTimeout => 'No connection to AcoustID.',
      _ => 'AcoustID could not be reached.',
    };
  }

  static String _apiError(Map<String, dynamic>? body) {
    final error = body?['error'];
    final code = error is Map ? error['code'] : null;
    return switch (code) {
      4 => 'AcoustID rejected the application key.',
      14 => 'AcoustID is busy. Try again in a moment.',
      _ => 'AcoustID could not identify the song.',
    };
  }
}
