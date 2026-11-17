import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/background_playback_provider.dart';
import '../providers/playback_provider.dart';
import '../providers/shared_preferences_provider.dart';

/// Wraps the phone app and, the first time music plays in a session while
/// Android's battery settings would kill it in the background, offers to lift
/// them. Asked again on later launches until the user allows it or turns the
/// question off.
class BackgroundPlaybackPrompt extends ConsumerStatefulWidget {
  const BackgroundPlaybackPrompt({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<BackgroundPlaybackPrompt> createState() =>
      _BackgroundPlaybackPromptState();
}

class _BackgroundPlaybackPromptState
    extends ConsumerState<BackgroundPlaybackPrompt> {
  static const _dismissedPreference = 'playback.backgroundPromptDismissed';

  ProviderSubscription<bool>? _playing;

  @override
  void initState() {
    super.initState();
    if (kIsWeb || !Platform.isAndroid) return;
    if (ref.read(sharedPreferencesProvider).getBool(_dismissedPreference) ??
        false) {
      return;
    }
    _playing = ref.listenManual(playbackProvider.select((s) => s.playing), (
      _,
      playing,
    ) {
      if (!playing) return;
      // Once per session.
      _playing?.close();
      _playing = null;
      _ask();
    });
  }

  @override
  void dispose() {
    _playing?.close();
    super.dispose();
  }

  Future<void> _ask() async {
    final playback = ref.read(backgroundPlaybackProvider);
    try {
      if (await playback.allowed() || !mounted) return;
    } catch (_) {
      return; // No answer from the platform: nothing to offer.
    }
    final answer = await showDialog<_Answer>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Keep the music playing?'),
        content: const Text(
          'Android may stop MyZik in the background to save battery, cutting '
          'the music. Allow it to run in the background. If its settings '
          'open, go to Battery and choose "Unrestricted".',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, _Answer.never),
            child: const Text("Don't ask again"),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, _Answer.later),
            child: const Text('Not now'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, _Answer.allow),
            child: const Text('Allow'),
          ),
        ],
      ),
    );
    switch (answer) {
      case _Answer.allow:
        try {
          await playback.request();
        } catch (_) {
          // Best-effort: the music keeps playing either way.
        }
      case _Answer.never:
        await ref
            .read(sharedPreferencesProvider)
            .setBool(_dismissedPreference, true);
      case _Answer.later || null:
        break;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

enum _Answer { allow, later, never }
