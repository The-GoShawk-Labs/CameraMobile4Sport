import 'dart:ui';
import 'package:volleylive/domain/models/recording_result.dart';

enum VideoResolution {
  res720p('720p HD', 1280, 720),
  res1080p('1080p Full HD', 1920, 1080),
  res4k('4K Ultra HD', 3840, 2160);

  final String label;
  final int width;
  final int height;
  const VideoResolution(this.label, this.width, this.height);

  /// Zwraca wymiary klatki w formacie 16:9 (poziomo) lub 9:16 (pionowo)
  String getDimensionsForOrientation(bool isLandscape) {
    if (isLandscape) {
      return '${width}x$height (16:9)';
    } else {
      return '${height}x$width (9:16)';
    }
  }

  /// Zwraca etykietę proporcji
  String getAspectRatioLabel(bool isLandscape) => isLandscape ? '16:9' : '9:16';
}

enum VideoFps {
  fps30('30 FPS', 30),
  fps60('60 FPS', 60);

  final String label;
  final int fps;
  const VideoFps(this.label, this.fps);
}

enum CameraLens {
  ultraWide('0.5x Ultra Wide', 0.5),
  wide('1x Standard', 1.0),
  telephoto('2x Telephoto', 2.0);

  final String label;
  final double zoomRatio;
  const CameraLens(this.label, this.zoomRatio);
}

class CameraSettings {
  final VideoResolution resolution;
  final VideoFps fps;
  final CameraLens lens;
  final double zoom;
  final double minZoomLevel;
  final double maxZoomLevel;
  final bool hasUltraWide;
  final double exposureOffset;
  final double minExposureOffset;
  final double maxExposureOffset;
  final double exposureStep;
  final bool isFocusLocked;
  final bool isExposureLocked;
  final bool isManualFocusMode;
  final Offset? focusPoint;
  final Offset? exposurePoint;
  final bool isStabilizationEnabled;
  final bool isMicrophoneEnabled;
  final double bitrateMbps;
  final bool isHudVisible;
  final String storageFolder;

  const CameraSettings({
    this.resolution = VideoResolution.res1080p,
    this.fps = VideoFps.fps60,
    this.lens = CameraLens.wide,
    this.zoom = 1.0,
    this.minZoomLevel = 1.0,
    this.maxZoomLevel = 8.0,
    this.hasUltraWide = true,
    this.exposureOffset = 0.0,
    this.minExposureOffset = -2.0,
    this.maxExposureOffset = 2.0,
    this.exposureStep = 0.1,
    this.isFocusLocked = false,
    this.isExposureLocked = false,
    this.isManualFocusMode = false,
    this.focusPoint,
    this.exposurePoint,
    this.isStabilizationEnabled = true,
    this.isMicrophoneEnabled = true,
    this.bitrateMbps = 8.0,
    this.isHudVisible = true,
    this.storageFolder = 'Movies/CameraMobile4Sport/mecze',
  });

  CameraSettings copyWith({
    VideoResolution? resolution,
    VideoFps? fps,
    CameraLens? lens,
    double? zoom,
    double? minZoomLevel,
    double? maxZoomLevel,
    bool? hasUltraWide,
    double? exposureOffset,
    double? minExposureOffset,
    double? maxExposureOffset,
    double? exposureStep,
    bool? isFocusLocked,
    bool? isExposureLocked,
    bool? isManualFocusMode,
    Offset? focusPoint,
    Offset? exposurePoint,
    bool clearFocusPoint = false,
    bool clearExposurePoint = false,
    bool? isStabilizationEnabled,
    bool? isMicrophoneEnabled,
    double? bitrateMbps,
    bool? isHudVisible,
    String? storageFolder,
  }) {
    return CameraSettings(
      resolution: resolution ?? this.resolution,
      fps: fps ?? this.fps,
      lens: lens ?? this.lens,
      zoom: zoom ?? this.zoom,
      minZoomLevel: minZoomLevel ?? this.minZoomLevel,
      maxZoomLevel: maxZoomLevel ?? this.maxZoomLevel,
      hasUltraWide: hasUltraWide ?? this.hasUltraWide,
      exposureOffset: exposureOffset ?? this.exposureOffset,
      minExposureOffset: minExposureOffset ?? this.minExposureOffset,
      maxExposureOffset: maxExposureOffset ?? this.maxExposureOffset,
      exposureStep: exposureStep ?? this.exposureStep,
      isFocusLocked: isFocusLocked ?? this.isFocusLocked,
      isExposureLocked: isExposureLocked ?? this.isExposureLocked,
      isManualFocusMode: isManualFocusMode ?? this.isManualFocusMode,
      focusPoint: clearFocusPoint ? null : (focusPoint ?? this.focusPoint),
      exposurePoint: clearExposurePoint ? null : (exposurePoint ?? this.exposurePoint),
      isStabilizationEnabled: isStabilizationEnabled ?? this.isStabilizationEnabled,
      isMicrophoneEnabled: isMicrophoneEnabled ?? this.isMicrophoneEnabled,
      bitrateMbps: bitrateMbps ?? this.bitrateMbps,
      isHudVisible: isHudVisible ?? this.isHudVisible,
      storageFolder: storageFolder ?? this.storageFolder,
    );
  }

  Map<String, dynamic> toJson() => {
    'resolution': resolution.name,
    'fps': fps.name,
    'lens': lens.name,
    'zoom': zoom,
    'minZoomLevel': minZoomLevel,
    'maxZoomLevel': maxZoomLevel,
    'hasUltraWide': hasUltraWide,
    'exposureOffset': exposureOffset,
    'minExposureOffset': minExposureOffset,
    'maxExposureOffset': maxExposureOffset,
    'exposureStep': exposureStep,
    'isFocusLocked': isFocusLocked,
    'isExposureLocked': isExposureLocked,
    'isManualFocusMode': isManualFocusMode,
    'focusPoint': focusPoint != null ? {'dx': focusPoint!.dx, 'dy': focusPoint!.dy} : null,
    'exposurePoint': exposurePoint != null ? {'dx': exposurePoint!.dx, 'dy': exposurePoint!.dy} : null,
    'isStabilizationEnabled': isStabilizationEnabled,
    'isMicrophoneEnabled': isMicrophoneEnabled,
    'bitrateMbps': bitrateMbps,
    'isHudVisible': isHudVisible,
    'storageFolder': storageFolder,
  };

  factory CameraSettings.fromMap(Map<String, dynamic> map) {
    final resStr = map['resolution'] as String?;
    final fpsStr = map['fps'] as String?;
    final lensStr = map['lens'] as String?;
    final focusMap = map['focusPoint'] as Map?;
    final expMap = map['exposurePoint'] as Map?;

    return CameraSettings(
      resolution: VideoResolution.values.firstWhere(
        (r) => r.name == resStr || r.label.contains(resStr ?? ''),
        orElse: () => VideoResolution.res1080p,
      ),
      fps: VideoFps.values.firstWhere(
        (f) => f.name == fpsStr || f.fps == (map['fps'] is num ? (map['fps'] as num).toInt() : -1),
        orElse: () => VideoFps.fps60,
      ),
      lens: CameraLens.values.firstWhere(
        (l) => l.name == lensStr,
        orElse: () => CameraLens.wide,
      ),
      zoom: (map['zoom'] as num?)?.toDouble() ?? 1.0,
      minZoomLevel: (map['minZoomLevel'] as num?)?.toDouble() ?? 1.0,
      maxZoomLevel: (map['maxZoomLevel'] as num?)?.toDouble() ?? 8.0,
      hasUltraWide: map['hasUltraWide'] as bool? ?? true,
      exposureOffset: (map['exposureOffset'] as num?)?.toDouble() ?? 0.0,
      minExposureOffset: (map['minExposureOffset'] as num?)?.toDouble() ?? -2.0,
      maxExposureOffset: (map['maxExposureOffset'] as num?)?.toDouble() ?? 2.0,
      exposureStep: (map['exposureStep'] as num?)?.toDouble() ?? 0.1,
      isFocusLocked: map['isFocusLocked'] as bool? ?? false,
      isExposureLocked: map['isExposureLocked'] as bool? ?? false,
      isManualFocusMode: map['isManualFocusMode'] as bool? ?? false,
      focusPoint: focusMap != null
          ? Offset(
              (focusMap['dx'] as num?)?.toDouble() ?? 0.5,
              (focusMap['dy'] as num?)?.toDouble() ?? 0.5,
            )
          : null,
      exposurePoint: expMap != null
          ? Offset(
              (expMap['dx'] as num?)?.toDouble() ?? 0.5,
              (expMap['dy'] as num?)?.toDouble() ?? 0.5,
            )
          : null,
      isStabilizationEnabled: map['isStabilizationEnabled'] as bool? ?? true,
      isMicrophoneEnabled: map['isMicrophoneEnabled'] as bool? ?? true,
      bitrateMbps: (map['bitrateMbps'] as num?)?.toDouble() ?? 8.0,
      isHudVisible: map['isHudVisible'] as bool? ?? true,
      storageFolder: map['storageFolder'] as String? ?? 'Movies/CameraMobile4Sport/mecze',
    );
  }
}

typedef CameraConfig = CameraSettings;

/// Natywne możliwości sprzętowe aparatu smartfona odczytane z Camera2 API
class NativeCameraCapabilities {
  final double minZoom;
  final double maxZoom;
  final bool hasUltraWide;
  final bool supportsVideoStabilization;
  final bool supportsOpticalStabilization;
  final double minExposureOffset;
  final double maxExposureOffset;
  final double exposureStep;
  final bool supports1080p60;
  final bool supports4k30;
  final bool supports4k60;

  const NativeCameraCapabilities({
    this.minZoom = 1.0,
    this.maxZoom = 8.0,
    this.hasUltraWide = false,
    this.supportsVideoStabilization = true,
    this.supportsOpticalStabilization = false,
    this.minExposureOffset = -2.0,
    this.maxExposureOffset = 2.0,
    this.exposureStep = 0.1,
    this.supports1080p60 = true,
    this.supports4k30 = true,
    this.supports4k60 = false,
  });

  factory NativeCameraCapabilities.fromMap(Map<String, dynamic> map) {
    return NativeCameraCapabilities(
      minZoom: (map['minZoom'] as num?)?.toDouble() ?? 1.0,
      maxZoom: (map['maxZoom'] as num?)?.toDouble() ?? 8.0,
      hasUltraWide: map['hasUltraWide'] as bool? ?? false,
      supportsVideoStabilization:
          map['supportsVideoStabilization'] as bool? ?? true,
      supportsOpticalStabilization:
          map['supportsOpticalStabilization'] as bool? ?? false,
      minExposureOffset: (map['minExposureOffset'] as num?)?.toDouble() ?? -2.0,
      maxExposureOffset: (map['maxExposureOffset'] as num?)?.toDouble() ?? 2.0,
      exposureStep: (map['exposureStep'] as num?)?.toDouble() ?? 0.1,
      supports1080p60: map['supports1080p60'] as bool? ?? true,
      supports4k30: map['supports4k30'] as bool? ?? true,
      supports4k60: map['supports4k60'] as bool? ?? false,
    );
  }
}

/// Predefiniowane profile nagrywania meczu łączące tryb tablicy i natywne parametry kamery
enum MatchRecordingPreset {
  matchProgramFhd60(
    id: 'match_program_fhd60',
    label: 'Mecz z tablicą (1080p 60 FPS)',
    shortLabel: 'Z tablicą 1080p60',
    description:
        'Wypalona tablica wyników na żywo, płynne 60 FPS i włączona stabilizacja.',
    recordingType: RecordingType.programWithScoreboard,
    resolution: VideoResolution.res1080p,
    fps: VideoFps.fps60,
    bitrateMbps: 12.0,
    stabilizationEnabled: true,
  ),
  matchRawFhd60(
    id: 'match_raw_fhd60',
    label: 'Mecz bez tablicy (1080p 60 FPS)',
    shortLabel: 'Bez tablicy 1080p60',
    description:
        'Czysty obraz z aparatu bez tablicy wyników w 1080p 60 FPS ze stabilizacją.',
    recordingType: RecordingType.rawCamera,
    resolution: VideoResolution.res1080p,
    fps: VideoFps.fps60,
    bitrateMbps: 12.0,
    stabilizationEnabled: true,
  ),
  matchRaw4k30(
    id: 'match_raw_4k30',
    label: 'Mecz bez tablicy (4K Ultra HD)',
    shortLabel: 'Bez tablicy 4K',
    description:
        'Maksymalna szczegółowość 4K (30 FPS) bez nakładki graficznej do późniejszego montażu.',
    recordingType: RecordingType.rawCamera,
    resolution: VideoResolution.res4k,
    fps: VideoFps.fps30,
    bitrateMbps: 20.0,
    stabilizationEnabled: true,
  ),
  trainingEco720p30(
    id: 'training_eco_720p30',
    label: 'Trening / Oszczędny (720p 30 FPS)',
    shortLabel: 'Eco 720p30',
    description:
        'Mniejszy rozmiar pliku i niższe zużycie baterii z wypaloną tablicą wyników.',
    recordingType: RecordingType.programWithScoreboard,
    resolution: VideoResolution.res720p,
    fps: VideoFps.fps30,
    bitrateMbps: 5.0,
    stabilizationEnabled: true,
  ),
  dualBroadcast(
    id: 'dual_broadcast',
    label: 'Dual REC (RAW + Z tablicą)',
    shortLabel: 'Dual 1080p30',
    description:
        'Równoległy zapis czystego pliku RAW oraz wersji z wypaloną tablicą wyników.',
    recordingType: RecordingType.dual,
    resolution: VideoResolution.res1080p,
    fps: VideoFps.fps30,
    bitrateMbps: 10.0,
    stabilizationEnabled: true,
  );

  final String id;
  final String label;
  final String shortLabel;
  final String description;
  final RecordingType recordingType;
  final VideoResolution resolution;
  final VideoFps fps;
  final double bitrateMbps;
  final bool stabilizationEnabled;

  const MatchRecordingPreset({
    required this.id,
    required this.label,
    required this.shortLabel,
    required this.description,
    required this.recordingType,
    required this.resolution,
    required this.fps,
    required this.bitrateMbps,
    required this.stabilizationEnabled,
  });
}

