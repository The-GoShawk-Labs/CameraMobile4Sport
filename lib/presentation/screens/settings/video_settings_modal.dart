import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:volleylive/core/theme/app_theme.dart';
import 'package:volleylive/domain/models/camera_config.dart';
import 'package:volleylive/domain/models/recording_result.dart';
import 'package:volleylive/presentation/providers/camera_provider.dart';
import 'package:volleylive/presentation/providers/p2p_connection_provider.dart';
import 'package:volleylive/presentation/screens/settings/storage_folder_picker_modal.dart';
import 'package:volleylive/presentation/screens/settings/stream_settings_modal.dart';

class VideoSettingsModal extends StatelessWidget {
  const VideoSettingsModal({super.key});

  void _syncToPhoneA(
    P2PConnectionProvider p2p,
    CameraProvider camera, {
    bool switchLensDirection = false,
  }) {
    if (!p2p.isSinglePhoneMode) {
      unawaited(
        p2p.sendUpdateCameraConfig(
          camera.settings,
          switchLensDirection: switchLensDirection,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final camera = context.watch<CameraProvider>();
    final p2p = context.watch<P2PConnectionProvider>();
    final settings = camera.settings;

    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF141923),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
      child: SafeArea(
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // UCHWYT DOLNEGO ARKUSZA
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),

              // NAGŁÓWEK
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Expanded(
                    child: Row(
                      children: [
                        Icon(Icons.video_settings, color: AppTheme.cyanAccent, size: 24),
                        SizedBox(width: 10),
                        Flexible(
                          child: Text(
                            'Konfiguracja Wideo i Transmisji',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white60),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              const Text(
                'Dostosuj rodzaj nagrywania, jakość kodowania oraz przepustowość transmisji na żywo.',
                style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
              ),
              const SizedBox(height: 14),

              // SZYBKI DOSTĘP: KONFIGURACJA TRANSMISJI RTMP / YOUTUBE
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.amberAccent.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppTheme.amberAccent.withValues(alpha: 0.35)),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: AppTheme.amberAccent.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(Icons.stream, color: AppTheme.amberAccent, size: 20),
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Transmisja RTMP / YouTube Live',
                            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold, color: Colors.white),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'Klucze platform, adresy URL i parametry enkodera',
                            style: TextStyle(fontSize: 10, color: AppTheme.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    ElevatedButton(
                      onPressed: () {
                        showModalBottomSheet(
                          context: context,
                          isScrollControlled: true,
                          useRootNavigator: true,
                          backgroundColor: Colors.transparent,
                          builder: (_) => const StreamSettingsModal(),
                        );
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.amberAccent,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        minimumSize: const Size(60, 34),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                      child: const Text('USTAW', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900)),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // SEKCJA 0A: PREDEFINIOWANE PROFILE NAGRYWANIA MECZU
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.auto_fix_high, color: AppTheme.cyanAccent, size: 16),
                      SizedBox(width: 6),
                      Text(
                        'PREDEFINIOWANE PROFILE NAGRYWANIA',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.cyanAccent),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: MatchRecordingPreset.values.map((preset) {
                      final isSelected = camera.activePreset == preset;
                      final caps = camera.nativeCapabilities;
                      final isSupported = preset.resolution != VideoResolution.res4k || caps.supports4k30;
                      return InkWell(
                        onTap: isSupported && !camera.isRecording
                            ? () async {
                                await camera.applyRecordingPreset(preset);
                                _syncToPhoneA(p2p, camera);
                              }
                            : null,
                        borderRadius: BorderRadius.circular(10),
                        child: Opacity(
                          opacity: isSupported ? 1.0 : 0.45,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? AppTheme.cyanAccent.withValues(alpha: 0.18)
                                  : AppTheme.surfaceCard,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: isSelected ? AppTheme.cyanAccent : Colors.white12,
                                width: isSelected ? 1.6 : 1,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  preset.shortLabel,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                    color: isSelected ? AppTheme.cyanAccent : Colors.white,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  preset.recordingType == RecordingType.rawCamera
                                      ? 'Bez tablicy'
                                      : (preset.recordingType == RecordingType.programWithScoreboard
                                          ? 'Z wypaloną tablicą'
                                          : 'RAW + Tablica'),
                                  style: const TextStyle(fontSize: 9.5, color: AppTheme.textSecondary),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  if (camera.activePreset != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      camera.activePreset!.description,
                      style: const TextStyle(fontSize: 10.5, color: Colors.white70, fontStyle: FontStyle.italic),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 18),

              // SEKCJA 0: WYBÓR RODZAJU NAGRYWANIA (RAW vs PROGRAM+SCOREBOARD)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.layers_outlined, color: AppTheme.amberAccent, size: 16),
                      SizedBox(width: 6),
                      Text(
                        'RODZAJ NAGRYWANIA WIDEO (TRYB SINGLE / PRO)',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.amberAccent),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: RecordingType.values.map((type) {
                      final isSelected = camera.recordingType == type;
                      return Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 3),
                          child: InkWell(
                            onTap: () => camera.setRecordingType(type),
                            borderRadius: BorderRadius.circular(10),
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? AppTheme.amberAccent.withValues(alpha: 0.2)
                                    : AppTheme.surfaceCard,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: isSelected ? AppTheme.amberAccent : Colors.white12,
                                  width: isSelected ? 1.8 : 1,
                                ),
                              ),
                              child: Column(
                                children: [
                                  Icon(
                                    type == RecordingType.rawCamera
                                        ? Icons.videocam_outlined
                                        : (type == RecordingType.programWithScoreboard
                                            ? Icons.live_tv
                                            : Icons.auto_awesome_motion),
                                    size: 18,
                                    color: isSelected ? AppTheme.amberAccent : Colors.white60,
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    type.shortLabel,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: isSelected ? AppTheme.amberAccent : Colors.white,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    type == RecordingType.rawCamera
                                        ? 'Czysty sensor'
                                        : (type == RecordingType.programWithScoreboard
                                            ? 'Z tablicą wyników'
                                            : 'RAW + Program'),
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(fontSize: 8.5, color: AppTheme.textSecondary),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    camera.recordingType.description,
                    style: const TextStyle(fontSize: 10.5, color: Colors.white70, fontStyle: FontStyle.italic),
                  ),
                ],
              ),
              const SizedBox(height: 20),

              // SEKCJA 1: ROZDZIELCZOŚĆ WIDEO
              Builder(
                builder: (context) {
                  final isLandscape = MediaQuery.of(context).orientation == Orientation.landscape;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'ROZDZIELCZOŚĆ KADRU',
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.cyanAccent),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: isLandscape
                                  ? AppTheme.cyanAccent.withValues(alpha: 0.2)
                                  : Colors.deepPurpleAccent.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: isLandscape ? AppTheme.cyanAccent : Colors.purpleAccent,
                                width: 0.8,
                              ),
                            ),
                            child: Text(
                              isLandscape ? '16:9 (STREAMING)' : '9:16 (PION)',
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.bold,
                                color: isLandscape ? AppTheme.cyanAccent : Colors.purpleAccent,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: VideoResolution.values.map((res) {
                          final isSelected = settings.resolution == res;
                          return Expanded(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 4),
                              child: InkWell(
                                onTap: () {
                                  camera.setResolution(res);
                                  _syncToPhoneA(p2p, camera);
                                },
                                borderRadius: BorderRadius.circular(12),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(vertical: 12),
                                  decoration: BoxDecoration(
                                    color: isSelected ? AppTheme.cyanAccent.withValues(alpha: 0.2) : AppTheme.surfaceCard,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: isSelected ? AppTheme.cyanAccent : Colors.white12,
                                      width: isSelected ? 2 : 1,
                                    ),
                                  ),
                                  child: Column(
                                    children: [
                                      Text(
                                        res.label,
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.bold,
                                          color: isSelected ? AppTheme.cyanAccent : Colors.white,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        res.getDimensionsForOrientation(isLandscape),
                                        style: const TextStyle(fontSize: 10, color: AppTheme.textSecondary),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 20),

              // SEKCJA 2: KLATKAŻ (FPS)
              const Text(
                'PŁYNNOŚĆ OBRAZU (FPS)',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.cyanAccent),
              ),
              const SizedBox(height: 10),
              Row(
                children: VideoFps.values.map((fps) {
                  final isSelected = settings.fps == fps;
                  return Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: InkWell(
                        onTap: () {
                          camera.setFps(fps);
                          _syncToPhoneA(p2p, camera);
                        },
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          decoration: BoxDecoration(
                            color: isSelected ? AppTheme.cyanAccent.withValues(alpha: 0.2) : AppTheme.surfaceCard,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isSelected ? AppTheme.cyanAccent : Colors.white12,
                              width: isSelected ? 2 : 1,
                            ),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.speed,
                                size: 16,
                                color: isSelected ? AppTheme.cyanAccent : Colors.white60,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                fps.label,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: isSelected ? AppTheme.cyanAccent : Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 20),

              // SEKCJA 3: BITRATE (PRZEPŁYWNOŚĆ)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'PRZEPUSTOWOŚĆ (BITRATE)',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.cyanAccent),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: AppTheme.cyanAccent.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '${settings.bitrateMbps.toStringAsFixed(1)} Mbps',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.cyanAccent),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 4,
                  activeTrackColor: AppTheme.cyanAccent,
                  inactiveTrackColor: Colors.white24,
                  thumbColor: Colors.white,
                  overlayColor: AppTheme.cyanAccent.withValues(alpha: 0.2),
                ),
                child: Slider(
                  value: settings.bitrateMbps.clamp(2.0, 16.0),
                  min: 2.0,
                  max: 16.0,
                  divisions: 14,
                  label: '${settings.bitrateMbps.toStringAsFixed(1)} Mbps',
                  onChanged: (val) {
                    camera.setBitrate(val);
                    _syncToPhoneA(p2p, camera);
                  },
                ),
              ),
              const Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('2 Mbps (Oszczędny)', style: TextStyle(fontSize: 10, color: AppTheme.textSecondary)),
                  Text('8 Mbps (Zalecany)', style: TextStyle(fontSize: 10, color: AppTheme.cyanAccent)),
                  Text('16 Mbps (HQ)', style: TextStyle(fontSize: 10, color: AppTheme.textSecondary)),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceCard,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white10),
                ),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Row(
                          children: [
                            Icon(Icons.sd_storage_outlined, size: 14, color: AppTheme.amberAccent),
                            SizedBox(width: 6),
                            Text('Estymacja rozmiaru pliku:', style: TextStyle(fontSize: 11, color: Colors.white70)),
                          ],
                        ),
                        Text(
                          '~${((settings.bitrateMbps * 3600) / (8 * 1024)).toStringAsFixed(2)} GB / godz.',
                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.amberAccent),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Row(
                          children: [
                            Icon(Icons.sports_volleyball, size: 14, color: AppTheme.cyanAccent),
                            SizedBox(width: 6),
                            Text('Typowy mecz (2 godz.):', style: TextStyle(fontSize: 11, color: Colors.white70)),
                          ],
                        ),
                        Text(
                          '~${((settings.bitrateMbps * 7200) / (8 * 1024)).toStringAsFixed(1)} GB',
                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.cyanAccent),
                        ),
                      ],
                    ),
                    const Divider(color: Colors.white10, height: 16),
                    const Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.info_outline, size: 13, color: Colors.white54),
                        SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Wskazówka: Przy małej ilości miejsca obniż rozdzielczość do 720p i bitrate do 3–4 Mbps, co pozwoli zaoszczędzić ponad 60% miejsca zachowując dobrą płynność analizy.',
                            style: TextStyle(fontSize: 10, color: AppTheme.textSecondary),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),

              // SEKCJA 3B: ZDALNA OPTYKA KAMERY (OBIEKTYW, ZOOM, EKSPOZYCJA, FOKUS)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'OPTYKA KAMERY (OBIEKTYW, ZOOM, EV, AF)',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.cyanAccent),
                  ),
                  TextButton.icon(
                    onPressed: () {
                      camera.switchCamera();
                      _syncToPhoneA(p2p, camera, switchLensDirection: true);
                    },
                    icon: const Icon(Icons.cameraswitch_outlined, size: 15, color: AppTheme.cyanAccent),
                    label: const Text(
                      'PRZÓD / TYŁ',
                      style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: AppTheme.cyanAccent),
                    ),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: CameraLens.values.where((lens) {
                  if (lens == CameraLens.ultraWide) {
                    return !p2p.isSinglePhoneMode
                        ? (p2p.phoneAStatus?.hasUltraWide ??
                            settings.hasUltraWide)
                        : (settings.hasUltraWide ||
                            settings.minZoomLevel < 1.0);
                  }
                  if (lens == CameraLens.telephoto) {
                    return !p2p.isSinglePhoneMode || settings.maxZoomLevel >= 2.0;
                  }
                  return true;
                }).map((lens) {
                  final isSelected = settings.lens == lens;
                  final ultraWideValue = settings.minZoomLevel < 1.0
                      ? settings.minZoomLevel
                      : 0.5;
                  final lensLabel = lens == CameraLens.ultraWide
                      ? '${ultraWideValue.toStringAsFixed(1)}x Ultra Wide'
                      : lens.label;
                  return Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: InkWell(
                        onTap: () async {
                          await camera.setLens(lens);
                          _syncToPhoneA(p2p, camera);
                        },
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          decoration: BoxDecoration(
                            color: isSelected ? AppTheme.cyanAccent.withValues(alpha: 0.2) : AppTheme.surfaceCard,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: isSelected ? AppTheme.cyanAccent : Colors.white12,
                              width: isSelected ? 1.6 : 1,
                            ),
                          ),
                          child: Center(
                            child: Text(
                              lensLabel,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: isSelected ? AppTheme.cyanAccent : Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Zoom cyfrowy / optyczny',
                    style: TextStyle(fontSize: 11, color: Colors.white70),
                  ),
                  Text(
                    '${settings.zoom.toStringAsFixed(1)}x',
                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.cyanAccent),
                  ),
                ],
              ),
              Slider(
                value: settings.zoom.clamp(settings.minZoomLevel, settings.maxZoomLevel),
                min: settings.minZoomLevel,
                max: settings.maxZoomLevel,
                divisions: 28,
                activeColor: AppTheme.cyanAccent,
                onChanged: (val) async {
                  await camera.setZoom(val);
                  _syncToPhoneA(p2p, camera);
                },
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Kompensacja ekspozycji (EV)',
                    style: TextStyle(fontSize: 11, color: Colors.white70),
                  ),
                  Text(
                    '${settings.exposureOffset >= 0 ? "+" : ""}${settings.exposureOffset.toStringAsFixed(1)} EV',
                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.amberAccent),
                  ),
                ],
              ),
              Slider(
                value: settings.exposureOffset.clamp(settings.minExposureOffset, settings.maxExposureOffset),
                min: settings.minExposureOffset,
                max: settings.maxExposureOffset,
                divisions: 16,
                activeColor: AppTheme.amberAccent,
                onChanged: (val) async {
                  await camera.setExposureOffset(val);
                  _syncToPhoneA(p2p, camera);
                },
              ),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        await camera.toggleFocusLock();
                        _syncToPhoneA(p2p, camera);
                      },
                      icon: Icon(
                        settings.isFocusLocked ? Icons.lock : Icons.center_focus_strong,
                        size: 14,
                        color: settings.isFocusLocked ? AppTheme.amberAccent : Colors.white70,
                      ),
                      label: Text(
                        settings.isFocusLocked ? 'AF ZABLOKOWANY' : 'BLOKADA AF',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.bold,
                          color: settings.isFocusLocked ? AppTheme.amberAccent : Colors.white70,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        await camera.toggleExposureLock();
                        _syncToPhoneA(p2p, camera);
                      },
                      icon: Icon(
                        settings.isExposureLocked ? Icons.lock : Icons.wb_sunny_outlined,
                        size: 14,
                        color: settings.isExposureLocked ? AppTheme.amberAccent : Colors.white70,
                      ),
                      label: Text(
                        settings.isExposureLocked ? 'AE ZABLOKOWANY' : 'BLOKADA AE',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.bold,
                          color: settings.isExposureLocked ? AppTheme.amberAccent : Colors.white70,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // SEKCJA: FOLDER ZAPISU MASTER REC
              const Text(
                'FOLDER ZAPISU MASTER REC',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.cyanAccent),
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceCard,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.white10),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: AppTheme.cyanAccent.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(Icons.folder_outlined, color: AppTheme.cyanAccent, size: 20),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            settings.storageFolder.startsWith('Movies/')
                                ? '[Pamięć Telefonu] / ${settings.storageFolder}'
                                : '[Pamięć Aplikacji] / ${settings.storageFolder}',
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.white),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          const Text(
                            'Lokalizacja plików MP4 na urządzeniu',
                            style: TextStyle(fontSize: 10, color: AppTheme.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    OutlinedButton(
                      onPressed: () {
                        showModalBottomSheet(
                          context: context,
                          isScrollControlled: true,
                          backgroundColor: Colors.transparent,
                          builder: (_) => const StorageFolderPickerModal(),
                        );
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppTheme.cyanAccent,
                        side: const BorderSide(color: AppTheme.cyanAccent),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                      child: const Text('ZMIEŃ', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // SEKCJA 4: PRZEŁĄCZNIKI FUNKCJONALNE
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceCard,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.white10),
                ),
                child: Column(
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'Stabilizacja optyczna/cyfrowa',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white),
                      ),
                      subtitle: const Text(
                        'Redukuje drgania przy montażu na statywach teleskopowych',
                        style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                      ),
                      value: settings.isStabilizationEnabled,
                      activeThumbColor: AppTheme.cyanAccent,
                      activeTrackColor: AppTheme.cyanAccent.withValues(alpha: 0.4),
                      onChanged: (_) {
                        camera.toggleStabilization();
                        _syncToPhoneA(p2p, camera);
                      },
                    ),
                    const Divider(color: Colors.white10),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'Rejestracja dźwięku z hali',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white),
                      ),
                      subtitle: const Text(
                        'Wbudowany mikrofon smartfona jako źródło dźwięku transmisji',
                        style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                      ),
                      value: settings.isMicrophoneEnabled,
                      activeThumbColor: AppTheme.cyanAccent,
                      activeTrackColor: AppTheme.cyanAccent.withValues(alpha: 0.4),
                      onChanged: (_) {
                        camera.toggleMicrophone();
                        _syncToPhoneA(p2p, camera);
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),

              // PRZYCISK ZAMKNIĘCIA I ZATWIERDZENIA
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () {
                    _syncToPhoneA(p2p, camera);
                    Navigator.of(context).pop();
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.cyanAccent,
                    foregroundColor: Colors.black,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  child: const Text(
                    'ZASTOSUJ USTAWIENIA',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
