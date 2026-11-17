import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/background_playback.dart';

/// Android's battery settings standing in the way of background playback.
/// Overridden in tests, where no platform answers.
final backgroundPlaybackProvider = Provider<BackgroundPlayback>(
  (ref) => const BackgroundPlayback(),
);
