import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Stan zasilania i termiki urządzenia odczytany z warstwy natywnej (Android / iOS).
class DevicePowerHealth {
  final int batteryLevel;
  final bool isCharging;
  final double batteryTempC;
  final String thermalState;
  final bool isIgnoringBatteryOptimizations;

  const DevicePowerHealth({
    this.batteryLevel = 85,
    this.isCharging = false,
    this.batteryTempC = 0.0,
    this.thermalState = 'nominal',
    this.isIgnoringBatteryOptimizations = true,
  });

  bool get isThermalWarning =>
      thermalState == 'severe' ||
      thermalState == 'critical' ||
      thermalState == 'emergency';

  bool get isLowBatteryWarning => !isCharging && batteryLevel > 0 && batteryLevel <= 15;

  factory DevicePowerHealth.fromMap(Map<dynamic, dynamic> map) {
    return DevicePowerHealth(
      batteryLevel: ((map['batteryLevel'] as num?)?.toInt() ?? 85).clamp(0, 100),
      isCharging: map['isCharging'] as bool? ?? false,
      batteryTempC: (map['batteryTempC'] as num?)?.toDouble() ?? 0.0,
      thermalState: (map['thermalState'] as String?)?.trim().isNotEmpty == true
          ? (map['thermalState'] as String).trim()
          : 'nominal',
      isIgnoringBatteryOptimizations:
          map['isIgnoringBatteryOptimizations'] as bool? ?? true,
    );
  }
}

/// Serwis komunikujący się z natywną warstwą ochrony procesu (ForegroundService, WakeLock, WifiLock,
/// ustawienia optymalizacji baterii, odczyt baterii/termiki i przyciemnianie ekranu).
class PowerGuardService {
  static const MethodChannel _channel = MethodChannel(
    'com.goshawk.volleylive/power_guard',
  );

  static DevicePowerHealth? _mockHealthForTesting;
  static bool? _mockBatteryOptIgnoredForTesting;
  static bool _mockKeepAliveActive = false;
  static bool _mockDimmed = false;

  static bool get _shouldSkipPlatformCall =>
      kIsWeb || Platform.environment.containsKey('FLUTTER_TEST');

  @visibleForTesting
  static void setMockForTesting({
    DevicePowerHealth? health,
    bool? isIgnoringBatteryOptimizations,
  }) {
    _mockHealthForTesting = health;
    _mockBatteryOptIgnoredForTesting = isIgnoringBatteryOptimizations;
  }

  @visibleForTesting
  static void resetMocksForTesting() {
    _mockHealthForTesting = null;
    _mockBatteryOptIgnoredForTesting = null;
    _mockKeepAliveActive = false;
    _mockDimmed = false;
  }

  @visibleForTesting
  static bool get mockKeepAliveActive => _mockKeepAliveActive;

  @visibleForTesting
  static bool get mockDimmed => _mockDimmed;

  static Future<bool> startBroadcastGuard({
    required bool withCameraMic,
    String title = 'VolleyLive — Transmisja aktywna',
    String subtitle = 'Utrzymywanie ciągłości transmisji i sterowania P2P',
  }) async {
    if (_shouldSkipPlatformCall) {
      _mockKeepAliveActive = true;
      return true;
    }
    try {
      final res = await _channel.invokeMethod<bool>('startKeepAlive', {
        'withCameraMic': withCameraMic,
        'title': title,
        'subtitle': subtitle,
      });
      return res ?? true;
    } catch (e) {
      debugPrint('[PowerGuardService] startBroadcastGuard ignored: $e');
      return false;
    }
  }

  static Future<bool> stopBroadcastGuard() async {
    if (_shouldSkipPlatformCall) {
      _mockKeepAliveActive = false;
      return true;
    }
    try {
      final res = await _channel.invokeMethod<bool>('stopKeepAlive');
      return res ?? true;
    } catch (e) {
      debugPrint('[PowerGuardService] stopBroadcastGuard ignored: $e');
      return false;
    }
  }

  static Future<bool> isIgnoringBatteryOptimizations() async {
    if (_mockBatteryOptIgnoredForTesting != null) {
      return _mockBatteryOptIgnoredForTesting!;
    }
    if (_shouldSkipPlatformCall) {
      return true;
    }
    try {
      final res = await _channel.invokeMethod<bool>(
        'isIgnoringBatteryOptimizations',
      );
      return res ?? true;
    } catch (e) {
      debugPrint('[PowerGuardService] isIgnoringBatteryOptimizations error: $e');
      return true;
    }
  }

  static Future<bool> openBatteryOptimizationSettings() async {
    if (_shouldSkipPlatformCall) {
      return true;
    }
    try {
      final res = await _channel.invokeMethod<bool>(
        'openBatteryOptimizationSettings',
      );
      return res ?? false;
    } catch (e) {
      debugPrint('[PowerGuardService] openBatteryOptimizationSettings error: $e');
      return false;
    }
  }

  static Future<DevicePowerHealth> getDeviceHealth() async {
    if (_mockHealthForTesting != null) {
      return _mockHealthForTesting!;
    }
    if (_shouldSkipPlatformCall) {
      return const DevicePowerHealth();
    }
    try {
      final res = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'getDeviceHealth',
      );
      if (res != null) {
        return DevicePowerHealth.fromMap(res);
      }
    } catch (e) {
      debugPrint('[PowerGuardService] getDeviceHealth error: $e');
    }
    return const DevicePowerHealth();
  }

  static Future<void> setScreenDimmed(bool dimmed) async {
    if (_shouldSkipPlatformCall) {
      _mockDimmed = dimmed;
      return;
    }
    try {
      await _channel.invokeMethod<bool>('setScreenDimmed', {'dimmed': dimmed});
    } catch (e) {
      debugPrint('[PowerGuardService] setScreenDimmed error: $e');
    }
  }
}
