// Verifies the Dart port of Chromaprint against the reference library's own
// test vectors (acoustid/chromaprint, tests/test_api.cpp): the fingerprints
// must match bit for bit, or AcoustID would not find the recordings.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:my_zik/data/chromaprint.dart';

void main() {
  test('fingerprints the reference recording like the C library', () {
    // 16-bit little-endian PCM, fed to the library as mono at 44.1 kHz.
    final bytes = File(
      'test/fixtures/chromaprint/test_stereo_44100.raw',
    ).readAsBytesSync();
    final samples = Int16List.sublistView(
      ByteData.sublistView(bytes).buffer.asUint8List(),
    );

    expect(
      Chromaprint.fingerprint(samples, 44100),
      'AQAAC0kkZUqYREkUnFAXHk8uuMZl6EfO4zu-4ABKFGESWIIMEQE',
    );
  });

  test('fingerprints silence like the C library', () {
    final silence = Int16List(130 * 1024);

    final raw = Chromaprint.compute(Chromaprint.resample(silence, 44100));

    expect(raw, [627964279, 627964279, 627964279]);
    expect(Chromaprint.fingerprint(silence, 44100), 'AQAAA0mUaEkSRZEGAA');
  });

  test('encodes a fingerprint like the C library', () {
    expect(
      Chromaprint.encode(Uint32List.fromList([1, 0]), algorithm: 55),
      'NwAAAkEA',
    );
  });

  test('uses at most two minutes of audio', () {
    final long = Int16List(Chromaprint.sampleRate * 150);
    final limited = Int16List(Chromaprint.sampleRate * 120);

    expect(
      Chromaprint.fingerprint(long, Chromaprint.sampleRate),
      Chromaprint.fingerprint(limited, Chromaprint.sampleRate),
    );
  });
}
