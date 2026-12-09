import 'package:flutter_test/flutter_test.dart';
import 'package:my_zik/data/youtube_repository.dart';

Map<String, dynamic> _response(List<Map<String, dynamic>> items) => {
  'contents': {
    'twoColumnSearchResultsRenderer': {
      'primaryContents': {
        'sectionListRenderer': {
          'contents': [
            {
              'itemSectionRenderer': {'contents': items},
            },
            {'continuationItemRenderer': <String, dynamic>{}},
          ],
        },
      },
    },
  },
};

Map<String, dynamic> _video(
  String id, {
  String title = 'Title',
  String? length = '3:45',
}) => {
  'videoRenderer': {
    'videoId': id,
    'title': {
      'runs': [
        {'text': title},
      ],
    },
    'ownerText': {
      'runs': [
        {'text': 'Artist'},
      ],
    },
    if (length != null) 'lengthText': {'simpleText': length},
  },
};

void main() {
  test('parses the video results of an InnerTube search', () {
    final tracks = YouTubeRepositoryImpl.parseSearchResults(
      _response([
        _video('abc', title: 'Song', length: '1:02:03'),
        {'shelfRenderer': <String, dynamic>{}},
        _video('live', length: null),
      ]),
    );

    expect(tracks.map((t) => t.videoId), ['abc', 'live']);
    expect(tracks.first.title, 'Song');
    expect(tracks.first.artist, 'Artist');
    expect(
      tracks.first.duration,
      const Duration(hours: 1, minutes: 2, seconds: 3),
    );
    expect(
      tracks.first.thumbnailUrl,
      'https://i.ytimg.com/vi/abc/hqdefault.jpg',
    );
    expect(tracks.last.duration, Duration.zero);
  });

  test('stops at the limit and tolerates an empty response', () {
    final tracks = YouTubeRepositoryImpl.parseSearchResults(
      _response([_video('a'), _video('b'), _video('c')]),
      limit: 2,
    );
    expect(tracks.map((t) => t.videoId), ['a', 'b']);
    expect(YouTubeRepositoryImpl.parseSearchResults(const {}), isEmpty);
  });
}
