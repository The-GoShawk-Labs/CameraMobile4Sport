import 'package:camera/camera.dart';
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:volleylive/core/utils/camera_frame_converter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.goshawk.volleylive/yuv_converter');

  group('CameraFrameConverter Unit Tests', () {
    test('JPEG format returns plane bytes directly without MethodChannel invocation', () async {
      final fakeJpegBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]);
      final cameraImage = CameraImage.fromPlatformInterface(
        CameraImageData(
          format: const CameraImageFormat(ImageFormatGroup.jpeg, raw: 256),
          planes: [
            CameraImagePlane(
              bytes: fakeJpegBytes,
              bytesPerRow: 1920,
              bytesPerPixel: 1,
            ),
          ],
          width: 1920,
          height: 1080,
        ),
      );

      final result = await CameraFrameConverter.convertYuvToJpeg(cameraImage);
      expect(result, equals(fakeJpegBytes));
    });

    test('Single-plane NV21 (CameraX) invokes convertNv21ToJpeg and returns JPEG bytes', () async {
      final fakeNv21Bytes = Uint8List(1920 * 1080 * 3 ~/ 2);
      final fakeExpectedJpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xEE, 0x01]);
      String? invokedMethod;
      Map<dynamic, dynamic>? invokedArgs;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
        invokedMethod = methodCall.method;
        invokedArgs = methodCall.arguments as Map<dynamic, dynamic>?;
        if (methodCall.method == 'convertNv21ToJpeg') {
          return fakeExpectedJpeg;
        }
        return null;
      });

      final cameraImage = CameraImage.fromPlatformInterface(
        CameraImageData(
          format: const CameraImageFormat(ImageFormatGroup.nv21, raw: 17),
          planes: [
            CameraImagePlane(
              bytes: fakeNv21Bytes,
              bytesPerRow: 1920,
              bytesPerPixel: 1,
            ),
          ],
          width: 1920,
          height: 1080,
        ),
      );

      final result = await CameraFrameConverter.convertYuvToJpeg(cameraImage, quality: 65);
      expect(result, equals(fakeExpectedJpeg));
      expect(invokedMethod, equals('convertNv21ToJpeg'));
      expect(invokedArgs?['width'], equals(1920));
      expect(invokedArgs?['height'], equals(1080));
      expect(invokedArgs?['quality'], equals(65));
      expect(invokedArgs?['nv21'], equals(fakeNv21Bytes));
    });

    test('Two-plane semi-planar NV21 invokes convertNv21TwoPlanesToJpeg', () async {
      final fakeYBytes = Uint8List(1920 * 1080);
      final fakeUvBytes = Uint8List(1920 * 1080 ~/ 2);
      final fakeExpectedJpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xEE, 0x02]);
      String? invokedMethod;
      Map<dynamic, dynamic>? invokedArgs;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
        invokedMethod = methodCall.method;
        invokedArgs = methodCall.arguments as Map<dynamic, dynamic>?;
        if (methodCall.method == 'convertNv21TwoPlanesToJpeg') {
          return fakeExpectedJpeg;
        }
        return null;
      });

      final cameraImage = CameraImage.fromPlatformInterface(
        CameraImageData(
          format: const CameraImageFormat(ImageFormatGroup.nv21, raw: 17),
          planes: [
            CameraImagePlane(
              bytes: fakeYBytes,
              bytesPerRow: 1920,
              bytesPerPixel: 1,
            ),
            CameraImagePlane(
              bytes: fakeUvBytes,
              bytesPerRow: 1920,
              bytesPerPixel: 2,
            ),
          ],
          width: 1920,
          height: 1080,
        ),
      );

      final result = await CameraFrameConverter.convertYuvToJpeg(cameraImage, quality: 70);
      expect(result, equals(fakeExpectedJpeg));
      expect(invokedMethod, equals('convertNv21TwoPlanesToJpeg'));
      expect(invokedArgs?['y'], equals(fakeYBytes));
      expect(invokedArgs?['uv'], equals(fakeUvBytes));
      expect(invokedArgs?['quality'], equals(70));
    });

    test('Three-plane YUV_420_888 invokes convertYuvToJpeg', () async {
      final fakeY = Uint8List(1920 * 1080);
      final fakeU = Uint8List(1920 * 1080 ~/ 4);
      final fakeV = Uint8List(1920 * 1080 ~/ 4);
      final fakeExpectedJpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xEE, 0x03]);
      String? invokedMethod;
      Map<dynamic, dynamic>? invokedArgs;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
        invokedMethod = methodCall.method;
        invokedArgs = methodCall.arguments as Map<dynamic, dynamic>?;
        if (methodCall.method == 'convertYuvToJpeg') {
          return fakeExpectedJpeg;
        }
        return null;
      });

      final cameraImage = CameraImage.fromPlatformInterface(
        CameraImageData(
          format: const CameraImageFormat(ImageFormatGroup.yuv420, raw: 35),
          planes: [
            CameraImagePlane(bytes: fakeY, bytesPerRow: 1920, bytesPerPixel: 1),
            CameraImagePlane(bytes: fakeU, bytesPerRow: 960, bytesPerPixel: 1),
            CameraImagePlane(bytes: fakeV, bytesPerRow: 960, bytesPerPixel: 1),
          ],
          width: 1920,
          height: 1080,
        ),
      );

      final result = await CameraFrameConverter.convertYuvToJpeg(cameraImage, quality: 65);
      expect(result, equals(fakeExpectedJpeg));
      expect(invokedMethod, equals('convertYuvToJpeg'));
      expect(invokedArgs?['y'], equals(fakeY));
      expect(invokedArgs?['u'], equals(fakeU));
      expect(invokedArgs?['v'], equals(fakeV));
    });

    test('MethodChannel failure returns null safely without throwing', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
        throw PlatformException(code: 'CONVERSION_FAILED', message: 'Simulated native error');
      });

      final cameraImage = CameraImage.fromPlatformInterface(
        CameraImageData(
          format: const CameraImageFormat(ImageFormatGroup.nv21, raw: 17),
          planes: [
            CameraImagePlane(bytes: Uint8List(100), bytesPerRow: 10, bytesPerPixel: 1),
          ],
          width: 10,
          height: 10,
        ),
      );

      final result = await CameraFrameConverter.convertYuvToJpeg(cameraImage);
      expect(result, isNull);
    });

    test('computeRotationDegrees calculates correct clockwise rotation for rear and front cameras', () {
      // Rear camera (sensorOrientation = 90)
      expect(
        CameraFrameConverter.computeRotationDegrees(
          sensorOrientation: 90,
          lensDirection: CameraLensDirection.back,
          deviceOrientation: DeviceOrientation.portraitUp,
        ),
        90,
      );
      expect(
        CameraFrameConverter.computeRotationDegrees(
          sensorOrientation: 90,
          lensDirection: CameraLensDirection.back,
          deviceOrientation: DeviceOrientation.landscapeLeft,
        ),
        0,
      );
      expect(
        CameraFrameConverter.computeRotationDegrees(
          sensorOrientation: 90,
          lensDirection: CameraLensDirection.back,
          deviceOrientation: DeviceOrientation.landscapeRight,
        ),
        180,
      );
      expect(
        CameraFrameConverter.computeRotationDegrees(
          sensorOrientation: 90,
          lensDirection: CameraLensDirection.back,
          deviceOrientation: DeviceOrientation.portraitDown,
        ),
        270,
      );

      // Front camera (sensorOrientation = 270)
      expect(
        CameraFrameConverter.computeRotationDegrees(
          sensorOrientation: 270,
          lensDirection: CameraLensDirection.front,
          deviceOrientation: DeviceOrientation.portraitUp,
        ),
        270,
      );
      expect(
        CameraFrameConverter.computeRotationDegrees(
          sensorOrientation: 270,
          lensDirection: CameraLensDirection.front,
          deviceOrientation: DeviceOrientation.landscapeLeft,
        ),
        0,
      );
      expect(
        CameraFrameConverter.computeRotationDegrees(
          sensorOrientation: 270,
          lensDirection: CameraLensDirection.front,
          deviceOrientation: DeviceOrientation.landscapeRight,
        ),
        180,
      );
    });

    test('convertYuvToJpeg forwards rotationDegrees and mirrorHorizontal to native channel', () async {
      Map<dynamic, dynamic>? capturedArgs;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
        capturedArgs = methodCall.arguments as Map<dynamic, dynamic>?;
        return Uint8List.fromList([0xFF, 0xD8]);
      });

      final cameraImage = CameraImage.fromPlatformInterface(
        CameraImageData(
          format: const CameraImageFormat(ImageFormatGroup.nv21, raw: 17),
          planes: [
            CameraImagePlane(bytes: Uint8List(640 * 360 * 3 ~/ 2), bytesPerRow: 640, bytesPerPixel: 1),
          ],
          width: 640,
          height: 360,
        ),
      );

      await CameraFrameConverter.convertYuvToJpeg(
        cameraImage,
        quality: 60,
        rotationDegrees: 180,
        mirrorHorizontal: true,
      );

      expect(capturedArgs?['rotationDegrees'], 180);
      expect(capturedArgs?['mirrorHorizontal'], isTrue);
    });

    test('readJpegAspectRatio parses portrait (9:16) and landscape (16:9) SOF0 JPEG headers', () {
      // Minimal valid JPEG with SOF0 marker (0xFFC0): height=1920 (0x0780), width=1080 (0x0438)
      final portraitJpeg = Uint8List.fromList([
        0xFF, 0xD8, // SOI
        0xFF, 0xC0, // SOF0
        0x00, 0x0B, // length = 11
        0x08, // precision
        0x07, 0x80, // height = 1920
        0x04, 0x38, // width = 1080
        0x03, 0x01, 0x11, 0x00,
        0xFF, 0xD9, // EOI
      ]);
      expect(
        CameraFrameConverter.readJpegAspectRatio(portraitJpeg),
        closeTo(1080 / 1920, 0.0001),
      );

      // Landscape SOF0: height=1080 (0x0438), width=1920 (0x0780)
      final landscapeJpeg = Uint8List.fromList([
        0xFF, 0xD8,
        0xFF, 0xC0,
        0x00, 0x0B,
        0x08,
        0x04, 0x38, // height = 1080
        0x07, 0x80, // width = 1920
        0x03, 0x01, 0x11, 0x00,
        0xFF, 0xD9,
      ]);
      expect(
        CameraFrameConverter.readJpegAspectRatio(landscapeJpeg),
        closeTo(1920 / 1080, 0.0001),
      );

      // Invalid bytes return null safely
      expect(CameraFrameConverter.readJpegAspectRatio(Uint8List.fromList([1, 2, 3])), isNull);
    });
  });
}
