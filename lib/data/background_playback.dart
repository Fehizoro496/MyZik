import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

/// Whether Android lets playback go on with the app in the background.
///
/// Battery optimization alone lets the OS kill the app once it's out of
/// sight; the "Restricted" battery mode (that One UI applies on its own to
/// apps it deems heavy) kills it even while it plays.
class BackgroundPlayback {
  const BackgroundPlayback();

  static const _channel = MethodChannel('my_zik/battery');

  /// Whether nothing stands in the way of background playback.
  Future<bool> allowed() async =>
      await Permission.ignoreBatteryOptimizations.isGranted &&
      !await _restricted();

  /// Asks to be left out of battery optimization (a system dialog), then,
  /// when the app is still restricted, opens its settings page: only the user
  /// can switch its battery use to "Unrestricted". Answers whether background
  /// playback is allowed once the dialog is answered.
  Future<bool> request() async {
    await Permission.ignoreBatteryOptimizations.request();
    if (!await _restricted()) {
      return Permission.ignoreBatteryOptimizations.isGranted;
    }
    await _channel.invokeMethod<void>('openAppSettings');
    return false;
  }

  Future<bool> _restricted() async =>
      await _channel.invokeMethod<bool>('isBackgroundRestricted') ?? false;
}
