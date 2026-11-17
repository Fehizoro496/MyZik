import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:path_provider/path_provider.dart';

import 'desktop/desktop_shell.dart';
import 'providers/audio_handler.dart';
import 'data/app_database.dart';
import 'data/app_database_migration.dart';
import 'providers/app_database_provider.dart';
import 'providers/now_playing_panel_provider.dart';
import 'providers/navigation_provider.dart';
import 'providers/shared_preferences_provider.dart';
import 'providers/sync_providers.dart';
import 'screens/collection_screen.dart';
import 'screens/home_screen.dart';
import 'screens/my_music_screen.dart';
import 'screens/now_playing_screen.dart';
import 'screens/discover_screen.dart';
import 'screens/liked_screen.dart';
import 'screens/playlist_screen.dart';
import 'screens/search_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/background_playback_prompt.dart';
import 'screens/delete_song_dialog.dart';
import 'screens/edit_song_screen.dart';
import 'screens/song_detail_screen.dart';
import 'screens/sync_screen.dart';
import 'theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  final database = await AppDatabase.open();
  await database.migrateLegacy(
    preferences: prefs,
    supportDirectory: await getApplicationSupportDirectory(),
  );
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
    JustAudioMediaKit.ensureInitialized(windows: true, linux: false);
    JustAudioMediaKit.title = 'My Zik';
  }

  // Only mobile platforms have an OS media session in this app. Desktop uses
  // the same handler API as a no-op sink until desktop controls are added.
  final MyZikAudioHandler audioHandler;
  if (!kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS)) {
    // Tells the OS this is music, so just_audio holds the audio focus the
    // way a music app should instead of losing it for good to a notification.
    await (await AudioSession.instance).configure(
      const AudioSessionConfiguration.music(),
    );
    audioHandler = await AudioService.init<MyZikAudioHandler>(
      builder: MyZikAudioHandler.new,
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.example.my_zik.audio',
        androidNotificationChannelName: 'Playback',
        androidNotificationOngoing: true,
        androidStopForegroundOnPause: true,
      ),
    );
  } else {
    audioHandler = NoopAudioHandler();
  }
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      appDatabaseProvider.overrideWithValue(database),
      audioHandlerProvider.overrideWithValue(audioHandler),
    ],
  );
  // Synchronization runs with the app: the computer serves paired phones,
  // a paired phone syncs on launch and whenever it comes back to the
  // foreground. Started here rather than by the shells, so widget tests never
  // open sockets.
  if (_isDesktop) {
    container.read(syncServerProvider.notifier).start();
  } else if (!kIsWeb) {
    container.read(syncClientProvider);
  }
  runApp(
    UncontrolledProviderScope(container: container, child: const MyZikApp()),
  );
}

/// Windows, macOS and Linux get the desktop layout; phones and the web keep
/// the mobile one.
bool get _isDesktop =>
    !kIsWeb &&
    switch (defaultTargetPlatform) {
      TargetPlatform.windows ||
      TargetPlatform.macOS ||
      TargetPlatform.linux => true,
      _ => false,
    };

class MyZikApp extends StatelessWidget {
  const MyZikApp({super.key, this.desktop});

  /// Forces the desktop ([DesktopShell]) or mobile ([PlayerShell]) layout;
  /// null picks it from the platform.
  final bool? desktop;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'My Zik',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.dark(),
      home: desktop ?? _isDesktop ? const DesktopShell() : const PlayerShell(),
    );
  }
}

/// Swaps between the app's screens based on [navigationProvider]. On wide
/// viewports (the web) the app is framed inside a 390×844 phone mockup; on a
/// phone it fills the screen edge to edge.
class PlayerShell extends ConsumerWidget {
  const PlayerShell({super.key});

  Widget _screenFor(AppScreen screen) {
    switch (screen) {
      case AppScreen.home:
        return const HomeScreen();
      case AppScreen.nowPlaying:
        return const NowPlayingScreen();
      case AppScreen.myMusic:
        return const MyMusicScreen();
      case AppScreen.liked:
        return const LikedScreen();
      case AppScreen.search:
        return const SearchScreen();
      case AppScreen.discover:
        return const DiscoverScreen();
      case AppScreen.collection:
        return const CollectionScreen();
      case AppScreen.playlist:
        return const PlaylistScreen();
      case AppScreen.songDetail:
        return const SongDetailScreen();
      case AppScreen.songEdit:
        return const EditSongScreen();
      case AppScreen.sync:
        return const SyncScreen();
      case AppScreen.settings:
        return const SettingsScreen();
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final screen = ref.watch(navigationProvider);
    final canGoBack = ref.read(navigationProvider.notifier).canGoBack;
    final app = AnimatedSwitcher(
      duration: const Duration(milliseconds: 320),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, animation) =>
          FadeTransition(opacity: animation, child: child),
      child: KeyedSubtree(key: ValueKey(screen), child: _screenFor(screen)),
    );

    // Route the system/hardware back gesture through the in-app history stack:
    // pop to the previous screen while there is one, and only let the pop reach
    // the OS (closing the app) once we're back at the root.
    return PopScope(
      canPop: !canGoBack,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        // Now Playing's lyrics or queue close before the screen goes back.
        if (screen == AppScreen.nowPlaying &&
            ref.read(nowPlayingPanelProvider) != null) {
          ref.read(nowPlayingPanelProvider.notifier).close();
          return;
        }
        ref.read(navigationProvider.notifier).back();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: DeleteAccessPrompt(
          child: BackgroundPlaybackPrompt(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final wide =
                    constraints.maxWidth > 500 || constraints.maxHeight > 900;
                if (!wide) return app;
                // Phone-frame presentation for desktop / web.
                return Container(
                  decoration: const BoxDecoration(
                    gradient: RadialGradient(
                      center: Alignment(-0.6, -1),
                      radius: 1.4,
                      colors: [Color(0xFF1A1730), Color(0xFF08080C)],
                    ),
                  ),
                  alignment: Alignment.center,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(46),
                    child: SizedBox(
                      width: 390,
                      height: 844,
                      child: MediaQuery(
                        // Give the framed app a realistic notch inset.
                        data: MediaQuery.of(context).copyWith(
                          padding: const EdgeInsets.only(top: 0, bottom: 0),
                        ),
                        child: app,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
