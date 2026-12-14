// Verifies the AcoustID tag lookup: what is sent (the song's fingerprint and
// length), how the answer becomes tags to offer (best first, no duplicates,
// the studio album preferred), and the failures the listener is told about.

import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:my_zik/data/acoustid_repository.dart';
import 'package:my_zik/data/chromaprint.dart';
import 'package:my_zik/models.dart';

/// Hands out [audio] for any file, recording what it was asked for.
class _FakeDecoder extends AudioDecoder {
  _FakeDecoder(this.audio);

  final DecodedAudio audio;
  final sources = <String>[];

  @override
  bool get isSupported => true;

  @override
  Future<DecodedAudio> decode(String source, {required Duration length}) async {
    sources.add(source);
    return audio;
  }
}

/// Answers every request with [respond]'s status and body, keeping the
/// requests.
Dio _dio(
  List<RequestOptions> requests,
  (int, Object?) Function(RequestOptions) respond,
) => Dio()
  ..interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        requests.add(options);
        final (status, body) = respond(options);
        final response = Response(
          requestOptions: options,
          statusCode: status,
          data: body,
        );
        if (status >= 400) {
          handler.reject(
            DioException.badResponse(
              statusCode: status,
              requestOptions: options,
              response: response,
            ),
          );
        } else {
          handler.resolve(response);
        }
      },
    ),
  );

Map<String, dynamic> _recording(
  String title,
  List<Map<String, dynamic>> artists, {
  List<Map<String, dynamic>> groups = const [],
  num? duration,
}) => {
  'id': title,
  'title': title,
  'artists': artists,
  'releasegroups': groups,
  'duration': ?duration,
};

/// Ten seconds of a chord, enough audio to fingerprint.
DecodedAudio _audio() {
  const rate = 11025;
  final samples = Int16List(rate * 12);
  for (var i = 0; i < samples.length; i++) {
    final t = i / rate;
    samples[i] = (3000 * (sin(2 * pi * 220 * t) + sin(2 * pi * 277 * t)))
        .round();
  }
  return DecodedAudio(samples, rate);
}

const _song = Song(
  id: 1,
  title: 'track01',
  artist: 'Unknown',
  duration: Duration(seconds: 215),
  uri: 'content://media/external/audio/media/1',
  filePath: '/storage/emulated/0/Music/track01.mp3',
);

void main() {
  test('ranks matches by score, then by how close their length is', () {
    final matches = AcoustIdRepository.parseMatches({
      'status': 'ok',
      'results': [
        {
          'score': 0.62,
          'recordings': [
            _recording('Low', [
              {'name': 'B'},
            ]),
          ],
        },
        {
          'score': 0.95,
          'recordings': [
            _recording('Far', [
              {'name': 'A'},
            ], duration: 300),
            _recording('Close', [
              {'name': 'A'},
            ], duration: 214),
            // No metadata on MusicBrainz: nothing to offer.
            {'id': 'bare'},
          ],
        },
      ],
    }, duration: const Duration(seconds: 215));

    expect(matches.map((m) => m.title), ['Close', 'Far', 'Low']);
    expect(matches.first.score, 0.95);
  });

  test('joins credited artists and prefers the studio album', () {
    final matches = AcoustIdRepository.parseMatches({
      'status': 'ok',
      'results': [
        {
          'score': 0.9,
          'recordings': [
            _recording(
              'Song',
              [
                {'name': 'Main', 'joinphrase': ' feat. '},
                {'name': 'Guest'},
              ],
              groups: [
                {'id': 'single', 'title': 'Song', 'type': 'Single'},
                {
                  'id': 'best-of',
                  'title': 'Greatest Hits',
                  'type': 'Album',
                  'secondarytypes': ['Compilation'],
                },
                {'id': 'album', 'title': 'The Album', 'type': 'Album'},
              ],
            ),
            // The same tags under another recording id: offered once.
            _recording(
              'Song',
              [
                {'name': 'Main', 'joinphrase': ' feat. '},
                {'name': 'Guest'},
              ],
              groups: [
                {'id': 'album-2', 'title': 'The Album', 'type': 'Album'},
              ],
            ),
          ],
        },
      ],
    });

    expect(matches, hasLength(1));
    final match = matches.single;
    expect(match.artist, 'Main feat. Guest');
    expect(match.album, 'The Album');
    expect(
      match.coverUrl(),
      'https://coverartarchive.org/release-group/album/front-500',
    );
  });

  test('looks the song up with its fingerprint and length', () async {
    final requests = <RequestOptions>[];
    final decoder = _FakeDecoder(_audio());
    final repository = AcoustIdRepository(
      clientKey: 'key',
      decoder: decoder,
      dio: _dio(
        requests,
        (_) => (
          200,
          {
            'status': 'ok',
            'results': [
              {
                'score': 0.9,
                'recordings': [
                  _recording('Found', [
                    {'name': 'Artist'},
                  ]),
                ],
              },
            ],
          },
        ),
      ),
    );

    final matches = await repository.identify(_song);

    expect(matches.single.title, 'Found');
    // The MediaStore uri, readable without file access.
    expect(decoder.sources, [_song.uri]);
    final form = requests.single.data as Map<String, dynamic>;
    expect(form['client'], 'key');
    expect(form['duration'], 215);
    expect(
      form['fingerprint'],
      Chromaprint.fingerprint(_audio().samples, 11025),
    );
  });

  test('tells why the lookup failed', () async {
    final repository = AcoustIdRepository(
      clientKey: 'bad',
      decoder: _FakeDecoder(_audio()),
      dio: _dio(
        [],
        (_) => (
          400,
          {
            'status': 'error',
            'error': {'code': 4, 'message': 'invalid API key'},
          },
        ),
      ),
    );

    expect(
      () => repository.identify(_song),
      throwsA(
        isA<TagLookupException>().having(
          (e) => e.message,
          'message',
          'AcoustID rejected the application key.',
        ),
      ),
    );
  });

  test('refuses audio too short to identify', () async {
    final repository = AcoustIdRepository(
      clientKey: 'key',
      decoder: _FakeDecoder(DecodedAudio(Int16List(11025 * 3), 11025)),
      dio: _dio([], (_) => (500, null)),
    );

    expect(
      () => repository.identify(_song),
      throwsA(isA<TagLookupException>()),
    );
  });

  test('only offers the lookup for files, with a key', () {
    final decoder = _FakeDecoder(_audio());
    final withKey = AcoustIdRepository(clientKey: 'key', decoder: decoder);
    final withoutKey = AcoustIdRepository(clientKey: '', decoder: decoder);
    const stream = Song(
      id: 2,
      title: 'Streamed',
      artist: 'A',
      uri: 'https://example.com/audio',
      youtubeVideoId: 'abc',
    );

    expect(withKey.canIdentify(_song), isTrue);
    expect(withKey.canIdentify(stream), isFalse);
    expect(withoutKey.canIdentify(_song), isFalse);
  });
}
