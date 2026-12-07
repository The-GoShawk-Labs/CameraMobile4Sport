import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class CameraFrameConverter {
  static const MethodChannel _channel = MethodChannel('com.goshawk.volleylive/yuv_converter');

  /// Szybki, bezalokacyjny odczyt proporcji (width / height) z nagłówka JPEG SOF0/SOF1/SOF2.
  /// Zwraca null, jeśli bufor nie jest poprawnym JPEG lub brakuje segmentu SOF.
  static double? readJpegAspectRatio(Uint8List bytes) {
    if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) {
      return null;
    }
    int offset = 2;
    while (offset + 4 < bytes.length) {
      if (bytes[offset] != 0xFF) {
        offset++;
        continue;
      }
      while (offset < bytes.length && bytes[offset] == 0xFF) {
        offset++;
      }
      if (offset >= bytes.length) break;
      final marker = bytes[offset++];
      // Standalone markers without length
      if (marker == 0xD8 || marker == 0xD9 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
        continue;
      }
      if (offset + 2 > bytes.length) break;
      final segmentLength = (bytes[offset] << 8) | bytes[offset + 1];
      if (segmentLength < 2 || offset + segmentLength > bytes.length) break;

      // SOF0 (0xC0), SOF1 (0xC1), SOF2 (0xC2)
      if ((marker == 0xC0 || marker == 0xC1 || marker == 0xC2) && segmentLength >= 7) {
        final height = (bytes[offset + 3] << 8) | bytes[offset + 4];
        final width = (bytes[offset + 5] << 8) | bytes[offset + 6];
        if (width > 0 && height > 0) {
          return width / height;
        }
        return null;
      }
      offset += segmentLength;
    }
    return null;
  }

  /// Oblicza kąt obrotu (0, 90, 180, 270 stopni zgodnie ze wskazówkami zegara)
  /// wymagany do wyprostowania surowego bufora sensora kamery Android Camera2/CameraX.
  static int computeRotationDegrees({
    required int sensorOrientation,
    required CameraLensDirection lensDirection,
    required DeviceOrientation deviceOrientation,
  }) {
    final int deviceDegrees = switch (deviceOrientation) {
      DeviceOrientation.portraitUp => 0,
      DeviceOrientation.landscapeLeft => 90,
      DeviceOrientation.portraitDown => 180,
      DeviceOrientation.landscapeRight => 270,
    };
    final int raw = lensDirection == CameraLensDirection.front
        ? (sensorOrientation + deviceDegrees) % 360
        : (sensorOrientation - deviceDegrees + 360) % 360;
    return ((raw ~/ 90) * 90) % 360;
  }

  /// Konwertuje obiekt CameraImage do tablicy bajtów JPEG z opcjonalną korektą rotacji.
  /// Obsługuje akcelerację sprzętową Android YuvImage dla wszystkich formatów:
  /// - JPEG (format bezpośredni z 1 płaszczyzną)
  /// - NV21 (CameraX z 1 płaszczyzną zawierającą pełny bufor NV21)
  /// - Semi-planar NV21/NV12 (2 płaszczyzny: Y oraz VU/UV)
  /// - YUV_420_888 (3 płaszczyzny: Y, U, V)
  static Future<Uint8List?> convertYuvToJpeg(
    CameraImage image, {
    int quality = 55,
    int rotationDegrees = 0,
    bool mirrorHorizontal = false,
  }) async {
    final normalizedRotation = ((rotationDegrees % 360) + 360) % 360;
    try {
      if (image.format.group == ImageFormatGroup.jpeg) {
        return image.planes.first.bytes;
      }

      // Przypadek 1: CameraX z ImageFormatGroup.nv21 dostarcza pojedynczą płaszczyznę ze scalonym buforem NV21
      if (image.planes.length == 1) {
        final result = await _channel.invokeMethod<Uint8List>('convertNv21ToJpeg', {
          'nv21': image.planes[0].bytes,
          'width': image.width,
          'height': image.height,
          'quality': quality,
          'rotationDegrees': normalizedRotation,
          'mirrorHorizontal': mirrorHorizontal,
        });
        return result;
      }

      // Przypadek 2: Format dwupłaszczyznowy (Y + splecione VU)
      if (image.planes.length == 2) {
        final result = await _channel.invokeMethod<Uint8List>('convertNv21TwoPlanesToJpeg', {
          'y': image.planes[0].bytes,
          'uv': image.planes[1].bytes,
          'width': image.width,
          'height': image.height,
          'yRowStride': image.planes[0].bytesPerRow,
          'uvRowStride': image.planes[1].bytesPerRow,
          'quality': quality,
          'rotationDegrees': normalizedRotation,
          'mirrorHorizontal': mirrorHorizontal,
        });
        return result;
      }

      // Przypadek 3: Format trójpłaszczyznowy YUV_420_888 (Y, U, V)
      if (image.planes.length >= 3) {
        final result = await _channel.invokeMethod<Uint8List>('convertYuvToJpeg', {
          'y': image.planes[0].bytes,
          'u': image.planes[1].bytes,
          'v': image.planes[2].bytes,
          'width': image.width,
          'height': image.height,
          'yRowStride': image.planes[0].bytesPerRow,
          'uvRowStride': image.planes[1].bytesPerRow,
          'uvPixelStride': image.planes[1].bytesPerPixel ?? 2,
          'quality': quality,
          'rotationDegrees': normalizedRotation,
          'mirrorHorizontal': mirrorHorizontal,
        });
        return result;
      }
    } catch (e) {
      debugPrint('[CameraFrameConverter] Błąd konwersji klatki do JPEG: $e');
    }
    return null;
  }
}
