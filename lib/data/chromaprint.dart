import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

/// Chromaprint audio fingerprints, the ones AcoustID looks recordings up by.
///
/// A port of the reference library's default algorithm (`TEST2`): the audio
/// is resampled to 11025 Hz, cut into overlapping frames whose spectrum is
/// folded into the 12 notes of the scale, and 16 trained classifiers turn
/// each moment of that chromagram into 32 bits. Pure Dart, so it runs the
/// same on every platform; only decoding the audio file is native.
class Chromaprint {
  const Chromaprint._();

  /// Sample rate the fingerprint is computed at.
  static const sampleRate = 11025;

  /// How much audio AcoustID needs: its own `fpcalc` stops after this.
  static const maxDuration = Duration(seconds: 120);

  /// Identifier of the algorithm, the first byte of [encode]'s output.
  static const algorithm = 1;

  static const _frameSize = 4096;
  static const _frameStep = _frameSize ~/ 3;
  static const _minFreq = 28;
  static const _maxFreq = 3520;
  static const _bands = 12;

  /// The compressed fingerprint AcoustID expects, of mono 16-bit [samples]
  /// at [rate] Hz (at most [maxDuration] of them are used).
  static String fingerprint(Int16List samples, int rate) {
    final limit = rate * maxDuration.inSeconds;
    final audio = samples.length > limit
        ? Int16List.sublistView(samples, 0, limit)
        : samples;
    return encode(compute(resample(audio, rate)));
  }

  /// The raw fingerprint of mono 16-bit [samples] at [sampleRate]: one
  /// 32-bit value per [_frameStep] samples, past the first few frames.
  static Uint32List compute(Int16List samples) {
    final chroma = _chromagram(samples);
    final filtered = _filtered(chroma);
    for (final row in filtered) {
      _normalize(row);
    }
    return _classify(filtered);
  }

  /// [samples] at [rate] Hz brought to [sampleRate], with the reference
  /// library's resampler (a Kaiser-windowed sinc filter bank).
  static Int16List resample(Int16List samples, int rate) {
    if (rate == sampleRate) return samples;
    return _Resampler(sampleRate, rate).run(samples);
  }

  /// [fingerprint] compressed then encoded in URL-safe base64, without
  /// padding: the form AcoustID's lookup takes.
  static String encode(
    Uint32List fingerprint, {
    int algorithm = Chromaprint.algorithm,
  }) {
    final normal = <int>[];
    final exceptional = <int>[];
    void process(int x) {
      var bit = 1, lastBit = 0;
      while (x != 0) {
        if (x & 1 != 0) {
          final value = bit - lastBit;
          if (value >= 7) {
            normal.add(7);
            exceptional.add(value - 7);
          } else {
            normal.add(value);
          }
          lastBit = bit;
        }
        x >>= 1;
        bit++;
      }
      normal.add(0);
    }

    for (var i = 0; i < fingerprint.length; i++) {
      process(i == 0 ? fingerprint[0] : fingerprint[i] ^ fingerprint[i - 1]);
    }
    final size = fingerprint.length;
    final bytes = BytesBuilder()
      ..add([algorithm, (size >> 16) & 255, (size >> 8) & 255, size & 255])
      ..add(_pack(normal, 3))
      ..add(_pack(exceptional, 5));
    return base64Url.encode(bytes.takeBytes()).replaceAll('=', '');
  }

  /// [values] of [bits] bits each, packed least significant bit first.
  static Uint8List _pack(List<int> values, int bits) {
    final out = Uint8List((values.length * bits + 7) ~/ 8);
    var position = 0;
    for (final value in values) {
      for (var b = 0; b < bits; b++, position++) {
        if ((value >> b) & 1 != 0) out[position >> 3] |= 1 << (position & 7);
      }
    }
    return out;
  }

  /// Energy of each of the 12 notes, per frame.
  static List<Float64List> _chromagram(Int16List samples) {
    const half = _frameSize ~/ 2;
    final minIndex = max(1, _freqToIndex(_minFreq));
    final maxIndex = min(half, _freqToIndex(_maxFreq));
    final notes = Int8List(_frameSize);
    for (var i = minIndex; i < maxIndex; i++) {
      final freq = i * sampleRate / _frameSize;
      final octave = log(freq / (440.0 / 16.0)) / ln2;
      notes[i] = (_bands * (octave - octave.floorToDouble())).toInt();
    }

    final window = Float64List(_frameSize);
    for (var i = 0; i < _frameSize; i++) {
      window[i] = (0.54 - 0.46 * cos(i * 2.0 * pi / (_frameSize - 1))) / 32767;
    }

    final fft = _Fft(_frameSize);
    final rows = <Float64List>[];
    for (
      var start = 0;
      start + _frameSize <= samples.length;
      start += _frameStep
    ) {
      final re = fft.re, im = fft.im;
      for (var i = 0; i < _frameSize; i++) {
        re[i] = samples[start + i] * window[i];
        im[i] = 0;
      }
      fft.run();
      final row = Float64List(_bands);
      for (var i = minIndex; i < maxIndex; i++) {
        row[notes[i]] += re[i] * re[i] + im[i] * im[i];
      }
      rows.add(row);
    }
    return rows;
  }

  /// [rows] smoothed over time, 5 frames at a time.
  static List<Float64List> _filtered(List<Float64List> rows) {
    const coefficients = [0.25, 0.75, 1.0, 0.75, 0.25];
    final out = <Float64List>[];
    for (var t = 0; t + coefficients.length <= rows.length; t++) {
      final row = Float64List(_bands);
      for (var j = 0; j < coefficients.length; j++) {
        final source = rows[t + j];
        for (var b = 0; b < _bands; b++) {
          row[b] += source[b] * coefficients[j];
        }
      }
      out.add(row);
    }
    return out;
  }

  /// Scales [row] to unit length, or zeroes it when it is near silence.
  static void _normalize(Float64List row) {
    var squares = 0.0;
    for (final v in row) {
      squares += v * v;
    }
    final norm = sqrt(squares);
    for (var b = 0; b < _bands; b++) {
      row[b] = norm < 0.01 ? 0 : row[b] / norm;
    }
  }

  static Uint32List _classify(List<Float64List> rows) {
    final image = _IntegralImage(rows);
    final width = _classifiers.map((c) => c.width).reduce(max);
    final count = max(0, rows.length - width + 1);
    final out = Uint32List(count);
    for (var x = 0; x < count; x++) {
      var bits = 0;
      for (final classifier in _classifiers) {
        bits = (bits << 2) | _grayCode[classifier.classify(image, x)];
      }
      out[x] = bits;
    }
    return out;
  }

  static const _grayCode = [0, 1, 3, 2];

  static int _freqToIndex(int freq) => (_frameSize * freq / sampleRate).round();

  static const _classifiers = [
    _Classifier(0, 4, 3, 15, 1.98215, 2.35817, 2.63523),
    _Classifier(4, 4, 6, 15, -1.03809, -0.651211, -0.282167),
    _Classifier(1, 0, 4, 16, -0.298702, 0.119262, 0.558497),
    _Classifier(3, 8, 2, 12, -0.105439, 0.0153946, 0.135898),
    _Classifier(3, 4, 4, 8, -0.142891, 0.0258736, 0.200632),
    _Classifier(4, 0, 3, 5, -0.826319, -0.590612, -0.368214),
    _Classifier(1, 2, 2, 9, -0.557409, -0.233035, 0.0534525),
    _Classifier(2, 7, 3, 4, -0.0646826, 0.00620476, 0.0784847),
    _Classifier(2, 6, 2, 16, -0.192387, -0.029699, 0.215855),
    _Classifier(2, 1, 3, 2, -0.0397818, -0.00568076, 0.0292026),
    _Classifier(5, 10, 1, 15, -0.53823, -0.369934, -0.190235),
    _Classifier(3, 6, 2, 10, -0.124877, 0.0296483, 0.139239),
    _Classifier(2, 1, 1, 14, -0.101475, 0.0225617, 0.231971),
    _Classifier(3, 5, 6, 4, -0.0799915, -0.00729616, 0.063262),
    _Classifier(1, 9, 2, 12, -0.272556, 0.019424, 0.302559),
    _Classifier(3, 4, 2, 14, -0.164292, -0.0321188, 0.0846339),
  ];
}

/// Sums of the chromagram over any rectangle of frames (rows) × notes
/// (columns) in constant time.
class _IntegralImage {
  _IntegralImage(List<Float64List> rows)
    : _columns = rows.isEmpty ? 0 : rows.first.length,
      _sums = Float64List((rows.length + 1) * (rows.firstOrNull?.length ?? 0)) {
    for (var r = 0; r < rows.length; r++) {
      var line = 0.0;
      for (var c = 0; c < _columns; c++) {
        line += rows[r][c];
        _sums[(r + 1) * _columns + c] = _sums[r * _columns + c] + line;
      }
    }
  }

  final int _columns;

  /// Row r + 1 holds the sums of rows 0..r; row 0 is all zeros.
  final Float64List _sums;

  double _at(int rows, int columns) =>
      columns == 0 ? 0 : _sums[rows * _columns + columns - 1];

  /// Sum of frames [r1, r2) × notes [c1, c2).
  double area(int r1, int c1, int r2, int c2) =>
      _at(r2, c2) - _at(r1, c2) - _at(r2, c1) + _at(r1, c1);
}

/// One of the trained rules making 2 bits of each subfingerprint: a
/// Haar-like filter compares regions of the chromagram, the result is
/// quantized into 4 levels by three thresholds.
class _Classifier {
  const _Classifier(
    this.type,
    this.y,
    this.height,
    this.width,
    this.t0,
    this.t1,
    this.t2,
  );

  final int type, y, height, width;
  final double t0, t1, t2;

  int classify(_IntegralImage image, int x) {
    final value = _filter(image, x);
    if (value < t1) return value < t0 ? 0 : 1;
    return value < t2 ? 2 : 3;
  }

  double _filter(_IntegralImage image, int x) {
    final w = width, h = height;
    double area(int x1, int y1, int x2, int y2) => image.area(x1, y1, x2, y2);
    double compare(double a, double b) => log((1.0 + a) / (1.0 + b));
    switch (type) {
      case 0:
        return compare(area(x, y, x + w, y + h), 0);
      case 1:
        final h2 = h ~/ 2;
        return compare(
          area(x, y + h2, x + w, y + h),
          area(x, y, x + w, y + h2),
        );
      case 2:
        final w2 = w ~/ 2;
        return compare(
          area(x + w2, y, x + w, y + h),
          area(x, y, x + w2, y + h),
        );
      case 3:
        final w2 = w ~/ 2, h2 = h ~/ 2;
        return compare(
          area(x, y + h2, x + w2, y + h) + area(x + w2, y, x + w, y + h2),
          area(x, y, x + w2, y + h2) + area(x + w2, y + h2, x + w, y + h),
        );
      case 4:
        final h3 = h ~/ 3;
        return compare(
          area(x, y + h3, x + w, y + 2 * h3),
          area(x, y, x + w, y + h3) + area(x, y + 2 * h3, x + w, y + h),
        );
      case 5:
        final w3 = w ~/ 3;
        return compare(
          area(x + w3, y, x + 2 * w3, y + h),
          area(x, y, x + w3, y + h) + area(x + 2 * w3, y, x + w, y + h),
        );
    }
    return 0;
  }
}

/// In-place radix-2 FFT of [re] + i·[im].
class _Fft {
  _Fft(this.size)
    : re = Float64List(size),
      im = Float64List(size),
      _cos = Float64List(size ~/ 2),
      _sin = Float64List(size ~/ 2),
      _reversed = Int32List(size) {
    for (var i = 0; i < size ~/ 2; i++) {
      _cos[i] = cos(2 * pi * i / size);
      _sin[i] = -sin(2 * pi * i / size);
    }
    final bits = (log(size) / ln2).round();
    for (var i = 0; i < size; i++) {
      var r = 0;
      for (var b = 0; b < bits; b++) {
        r |= ((i >> b) & 1) << (bits - 1 - b);
      }
      _reversed[i] = r;
    }
  }

  final int size;
  final Float64List re, im;
  final Float64List _cos, _sin;
  final Int32List _reversed;

  void run() {
    for (var i = 0; i < size; i++) {
      final j = _reversed[i];
      if (j > i) {
        final tr = re[i], ti = im[i];
        re[i] = re[j];
        im[i] = im[j];
        re[j] = tr;
        im[j] = ti;
      }
    }
    for (var length = 2; length <= size; length <<= 1) {
      final half = length >> 1, stride = size ~/ length;
      for (var start = 0; start < size; start += length) {
        for (var k = 0; k < half; k++) {
          final wr = _cos[k * stride], wi = _sin[k * stride];
          final a = start + k, b = a + half;
          final xr = re[b] * wr - im[b] * wi;
          final xi = re[b] * wi + im[b] * wr;
          re[b] = re[a] - xr;
          im[b] = im[a] - xi;
          re[a] += xr;
          im[a] += xi;
        }
      }
    }
  }
}

/// The reference library's resampler (FFmpeg's former `av_resample`): a
/// polyphase bank of Kaiser-windowed sinc filters in 16-bit fixed point.
class _Resampler {
  _Resampler(int outRate, int inRate)
    : _srcIncr = outRate,
      _dstIncr = inRate * _phaseCount {
    final factor = min(outRate * _cutoff / inRate, 1.0);
    _length = max((_filterSize / factor).ceil(), 1);
    _bank = Int16List(_length * _phaseCount);
    _build(factor);
  }

  static const _filterSize = 16;
  static const _phaseShift = 8;
  static const _phaseCount = 1 << _phaseShift;
  static const _cutoff = 0.8;
  static const _filterShift = 15;
  static const _kaiserBeta = 9;

  final int _srcIncr;
  final int _dstIncr;
  late final int _length;
  late final Int16List _bank;

  void _build(double factor) {
    final center = (_length - 1) ~/ 2;
    final tab = Float64List(_length);
    final scale = 1 << _filterShift;
    for (var ph = 0; ph < _phaseCount; ph++) {
      var norm = 0.0;
      for (var i = 0; i < _length; i++) {
        final x = pi * ((i - center) - ph / _phaseCount) * factor;
        var y = x == 0 ? 1.0 : sin(x) / x;
        final w = 2.0 * x / (factor * _length * pi);
        y *= _bessel(_kaiserBeta * sqrt(max(1 - w * w, 0.0)));
        tab[i] = y;
        norm += y;
      }
      for (var i = 0; i < _length; i++) {
        _bank[ph * _length + i] = _roundHalfEven(
          tab[i] * scale / norm,
        ).clamp(-32768, 32767);
      }
    }
  }

  /// Like C's `lrintf`: through a float, ties to even.
  static int _roundHalfEven(double value) {
    final f = (Float32List(1)..[0] = value)[0];
    final floor = f.floorToDouble();
    final diff = f - floor;
    if (diff > 0.5) return floor.toInt() + 1;
    if (diff < 0.5) return floor.toInt();
    return floor.toInt().isEven ? floor.toInt() : floor.toInt() + 1;
  }

  /// 0th order modified Bessel function of the first kind.
  static double _bessel(double x) {
    var v = 1.0, last = 0.0, t = 1.0;
    x = x * x / 4;
    for (var i = 1; v != last; i++) {
      last = v;
      t *= x / (i * i);
      v += t;
    }
    return v;
  }

  Int16List run(Int16List src) {
    final out = Int16List(
      (src.length * _srcIncr * _phaseCount ~/ _dstIncr) + 1,
    );
    final incrFrac = _dstIncr % _srcIncr;
    final incr = _dstIncr ~/ _srcIncr;
    var index = -_phaseCount * ((_length - 1) ~/ 2);
    var frac = 0;
    var n = 0;
    for (; n < out.length; n++) {
      final filter = _length * (index & (_phaseCount - 1));
      final sampleIndex = index >> _phaseShift;
      var value = 0;
      if (sampleIndex < 0) {
        for (var i = 0; i < _length; i++) {
          value +=
              src[(sampleIndex + i).abs() % src.length] * _bank[filter + i];
        }
      } else if (sampleIndex + _length > src.length) {
        break;
      } else {
        for (var i = 0; i < _length; i++) {
          value += src[sampleIndex + i] * _bank[filter + i];
        }
      }
      value = (value + (1 << (_filterShift - 1))) >> _filterShift;
      out[n] = value.clamp(-32768, 32767);
      frac += incrFrac;
      index += incr;
      if (frac >= _srcIncr) {
        frac -= _srcIncr;
        index++;
      }
    }
    return Int16List.sublistView(out, 0, n);
  }
}
