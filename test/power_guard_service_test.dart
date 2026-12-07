import 'package:flutter_test/flutter_test.dart';
import 'package:volleylive/core/services/power_guard_service.dart';
import 'package:volleylive/presentation/providers/camera_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    PowerGuardService.resetMocksForTesting();
  });

  group('PowerGuardService & DevicePowerHealth Tests', () {
    test('DevicePowerHealth parses map and evaluates thermal/battery warnings', () {
      final health = DevicePowerHealth.fromMap({
        'batteryLevel': 12,
        'isCharging': false,
        'batteryTempC': 43.2,
        'thermalState': 'severe',
        'isIgnoringBatteryOptimizations': false,
      });

      expect(health.batteryLevel, 12);
      expect(health.isCharging, isFalse);
      expect(health.batteryTempC, 43.2);
      expect(health.thermalState, 'severe');
      expect(health.isIgnoringBatteryOptimizations, isFalse);
      expect(health.isThermalWarning, isTrue);
      expect(health.isLowBatteryWarning, isTrue);

      final chargingHealth = DevicePowerHealth.fromMap({
        'batteryLevel': 10,
        'isCharging': true,
        'thermalState': 'nominal',
      });
      expect(chargingHealth.isLowBatteryWarning, isFalse);
      expect(chargingHealth.isThermalWarning, isFalse);
    });

    test('PowerGuardService operates safely in test environment and honors mocks', () async {
      expect(await PowerGuardService.startBroadcastGuard(withCameraMic: true), isTrue);
      expect(PowerGuardService.mockKeepAliveActive, isTrue);

      await PowerGuardService.setScreenDimmed(true);
      expect(PowerGuardService.mockDimmed, isTrue);

      await PowerGuardService.setScreenDimmed(false);
      expect(PowerGuardService.mockDimmed, isFalse);

      expect(await PowerGuardService.stopBroadcastGuard(), isTrue);
      expect(PowerGuardService.mockKeepAliveActive, isFalse);

      PowerGuardService.setMockForTesting(
        isIgnoringBatteryOptimizations: false,
        health: const DevicePowerHealth(
          batteryLevel: 64,
          isCharging: true,
          thermalState: 'light',
          isIgnoringBatteryOptimizations: false,
        ),
      );

      expect(await PowerGuardService.isIgnoringBatteryOptimizations(), isFalse);
      final health = await PowerGuardService.getDeviceHealth();
      expect(health.batteryLevel, 64);
      expect(health.isCharging, isTrue);
      expect(health.thermalState, 'light');
    });

    test('CameraProvider tripod lock dims and restores screen and refreshes health', () async {
      PowerGuardService.setMockForTesting(
        isIgnoringBatteryOptimizations: false,
        health: const DevicePowerHealth(
          batteryLevel: 14,
          isCharging: false,
          batteryTempC: 44.0,
          thermalState: 'severe',
          isIgnoringBatteryOptimizations: false,
        ),
      );

      final camera = CameraProvider(enableAudioSim: false);
      await camera.refreshDeviceHealth();

      expect(camera.batteryLevel, 14);
      expect(camera.isLowBatteryWarning, isTrue);
      expect(camera.isThermalWarning, isTrue);
      expect(camera.isIgnoringBatteryOptimizations, isFalse);

      camera.toggleTripodLock();
      expect(camera.isTripodLocked, isTrue);
      expect(PowerGuardService.mockDimmed, isTrue);

      camera.toggleTripodLock();
      expect(camera.isTripodLocked, isFalse);
      expect(PowerGuardService.mockDimmed, isFalse);

      camera.dispose();
    });
  });
}
