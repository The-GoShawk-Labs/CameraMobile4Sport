import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:volleylive/core/router/app_router.dart';
import 'package:volleylive/core/services/power_guard_service.dart';
import 'package:volleylive/core/services/wakelock_service.dart';
import 'package:volleylive/core/theme/app_theme.dart';
import 'package:volleylive/core/utils/camera_frame_converter.dart';
import 'package:volleylive/data/models/p2p_message.dart';
import 'package:volleylive/domain/models/connection_state.dart';
import 'package:volleylive/domain/models/match_session.dart';
import 'package:volleylive/domain/models/recording_result.dart';
import 'package:volleylive/presentation/providers/camera_provider.dart';
import 'package:volleylive/presentation/providers/match_provider.dart';
import 'package:volleylive/presentation/providers/p2p_connection_provider.dart';
import 'package:volleylive/presentation/providers/streamer_provider.dart';
import 'package:volleylive/presentation/providers/youtube_broadcast_provider.dart';
import 'package:volleylive/domain/services/native_stream_burner_bridge.dart';
import 'package:volleylive/domain/services/video_overlay_burner_service.dart';
import 'package:volleylive/presentation/services/program_widget_capture.dart';
import 'package:volleylive/presentation/screens/settings/camera_connection_modal.dart';
import 'package:volleylive/presentation/screens/settings/scoreboard_customizer_modal.dart';
import 'package:volleylive/presentation/screens/settings/storage_folder_picker_modal.dart';
import 'package:volleylive/presentation/screens/settings/stream_settings_modal.dart';
import 'package:volleylive/presentation/screens/settings/video_settings_modal.dart';
import 'package:volleylive/presentation/widgets/adaptive_camera_preview.dart';
import 'package:volleylive/presentation/widgets/match_timer_pill.dart';
import 'package:volleylive/presentation/widgets/recording_summary_dialog.dart';
import 'package:volleylive/presentation/widgets/recovery_banner.dart';
import 'package:volleylive/presentation/widgets/scorer_unified_controls.dart';
import 'package:volleylive/presentation/widgets/scoreboard_overlay.dart';
import 'package:volleylive/presentation/widgets/tactile_score_pad.dart';
import 'package:volleylive/presentation/widgets/youtube_live_session_banner.dart';

class PhoneBScorerScreen extends StatefulWidget {
  const PhoneBScorerScreen({super.key});

  @override
  State<PhoneBScorerScreen> createState() => _PhoneBScorerScreenState();
}

class _PhoneBScorerScreenState extends State<PhoneBScorerScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  int _selectedNavIndex = 0;
  AnimationController? _unlockHoldController;
  bool _showLocalCameraPreview = true;
  bool _isControlsHidden = false;
  bool _isLandscapeFullScreenPreview = false;
  Timer? _streamTimeoutTimer;
  StreamerProvider? _streamerRef;
  P2PConnectionProvider? _p2pRef;
  StreamingState _previousStreamingState = StreamingState.idle;
  bool? _lastKeepAwakeState;
  bool? _lastOrientationIsPortrait;
  PhoneAStatusSyncPayload? _lastHandledPhoneAStatus;
  String? _lastDisplayedPhoneAError;
  bool _isBatteryOptIgnored = true;
  bool _dismissedBatteryBanner = false;
  final GlobalKey _broadcastStreamSurfaceKey = GlobalKey(
    debugLabel: 'broadcast_stream_surface_key',
  );
  late final ProgramWidgetCapture _programCapture = ProgramWidgetCapture(
    boundaryKey: GlobalKey(),
    isSourceAvailable: _isProgramVideoSourceAvailable,
  );

  bool _isCameraToggling = false;

  /// Płynne, bezpieczne przejście na Tryb Solo (Kamera Lokalna) z bezwzględnym zachowaniem stanu meczu
  Future<void> _switchToSoloMode() async {
    if (_isCameraToggling) return;
    _isCameraToggling = true;
    try {
      final p2p = context.read<P2PConnectionProvider>();
      final camera = context.read<CameraProvider>();
      final isStreamingLive =
          NativeStreamBurnerBridge().isStreaming ||
          NativeStreamBurnerBridge().isRecording;

      HapticFeedback.mediumImpact();
      await p2p.switchToSoloMode();
      setState(() {
        _showLocalCameraPreview = true;
      });

      if (!isStreamingLive &&
          !camera.isCameraInitialized &&
          !camera.isSimulationMode) {
        await camera.initializeCamera();
      }

      if (mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Row(
              children: [
                Icon(Icons.phone_android, color: Colors.black, size: 18),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Aktywowano Tryb Solo (Kamera Lokalna). Wynik meczu zachowany!',
                    style: TextStyle(
                      color: Colors.black,
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
            backgroundColor: AppTheme.cyanAccent,
            behavior: SnackBarBehavior.floating,
            duration: Duration(seconds: 3),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isCameraToggling = false);
      }
    }
  }

  /// Płynne przejście na Tryb Dwóch Smartfonów (Dual - Phone B Scorer + Phone A Kamera)
  Future<void> _switchToDualMode() async {
    if (_isCameraToggling) return;
    _isCameraToggling = true;
    try {
      final p2p = context.read<P2PConnectionProvider>();
      final camera = context.read<CameraProvider>();

      HapticFeedback.mediumImpact();
      if (camera.isCameraInitialized) {
        await camera.releaseCameraForExternalStreamer();
      }
      p2p.switchToDualMode(role: DeviceRole.scorerPhoneB);
      setState(() {
        _showLocalCameraPreview = true;
      });

      if (mounted) {
        _openCameraConnectionModal(context);
      }
    } finally {
      if (mounted) {
        setState(() => _isCameraToggling = false);
      }
    }
  }

  /// Dialog potwierdzenia awaryjnego przełączenia na Tryb Solo (np. gdy Phone A się rozładuje)
  Future<void> _showEmergencySwitchToSoloDialog() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF161F2E),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: AppTheme.amberAccent, width: 1.5),
        ),
        title: const Row(
          children: [
            Icon(
              Icons.warning_amber_rounded,
              color: AppTheme.amberAccent,
              size: 22,
            ),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Awaryjne przełączenie na Solo',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        content: const Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Telefon A (kamera na statywie) utracił łączność lub rozładowała się bateria.',
              style: TextStyle(color: Colors.white70, fontSize: 13),
            ),
            SizedBox(height: 12),
            Text(
              '• Przełączenie aktywuje lokalną kamerę w tym telefonie.\n'
              '• Aktualny wynik meczu, sety i zegar zostaną w 100% zachowane.\n'
              '• Po powrocie zasilania w Phone A możesz w każdej chwili wrócić do trybu Dual.',
              style: TextStyle(color: Colors.white, fontSize: 12, height: 1.4),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text(
              'ANULUJ',
              style: TextStyle(color: Colors.white60),
            ),
          ),
          ElevatedButton.icon(
            onPressed: () => Navigator.of(ctx).pop(true),
            icon: const Icon(Icons.videocam, size: 16),
            label: const Text('PRZEŁĄCZ NA SOLO'),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.amberAccent,
              foregroundColor: Colors.black,
              textStyle: const TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await _switchToSoloMode();
    }
  }

  /// Dialog potwierdzenia zmiany trybu (z Solo na Dual lub odwrotnie)
  Future<void> _showModeSwitchConfirmationDialog({required bool toSolo}) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF161F2E),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: toSolo ? AppTheme.cyanAccent : AppTheme.greenLive,
            width: 1.5,
          ),
        ),
        title: Row(
          children: [
            Icon(
              toSolo ? Icons.phone_android : Icons.phonelink,
              color: toSolo ? AppTheme.cyanAccent : AppTheme.greenLive,
              size: 22,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                toSolo ? 'Przełącz na Tryb Solo' : 'Przełącz na Tryb Dual',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              toSolo
                  ? 'Czy na pewno chcesz przełączyć się na Tryb Jednego Telefonu (Solo)? Transmisja będzie prowadzona z kamery tego telefonu.'
                  : 'Czy na pewno chcesz połączyć z kamerą Phone A na statywie (Tryb Dwóch Telefonów)?',
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.white10,
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Row(
                children: [
                  Icon(
                    Icons.check_circle_outline,
                    color: AppTheme.greenLive,
                    size: 16,
                  ),
                  SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Wynik meczu, czas gry i sety pozostaną bez zmian.',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text(
              'ANULUJ',
              style: TextStyle(color: Colors.white60),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: toSolo
                  ? AppTheme.cyanAccent
                  : AppTheme.greenLive,
              foregroundColor: Colors.black,
              textStyle: const TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 12,
              ),
            ),
            child: Text(toSolo ? 'WŁĄCZ TRYB SOLO' : 'WŁĄCZ TRYB DUAL'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      if (toSolo) {
        await _switchToSoloMode();
      } else {
        await _switchToDualMode();
      }
    }
  }

  /// Informacyjny BottomSheet / Centrum Sterowania Trybem (Solo vs Dual)
  void _showModeDetailsModal(
    BuildContext context,
    bool isSingleMode,
    P2PConnectionProvider p2p,
    StreamerProvider streamer,
    CameraProvider camera,
  ) {
    final isConnected = p2p.connectionState == CameraConnectionState.connected;
    final remoteStreamLabel = p2p.isRemoteStreamLive
        ? 'AKTYWNY LIVE'
        : (p2p.isRemoteStreamConnecting ? 'ŁĄCZENIE...' : 'GOTOWY');
    final remoteStreamColor = p2p.isRemoteStreamLive
        ? AppTheme.redLive
        : (p2p.isRemoteStreamConnecting
              ? AppTheme.amberAccent
              : AppTheme.greenLive);

    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF101726),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        side: BorderSide(color: Colors.white12),
      ),
      builder: (ctx) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            color: isSingleMode
                                ? AppTheme.cyanAccent
                                : (isConnected
                                      ? AppTheme.greenLive
                                      : Colors.redAccent),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            isSingleMode
                                ? 'TRYB SOLO (1 SMARTFON)'
                                : 'CENTRUM TRYBU DUAL (PHONE A)',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w900,
                              fontSize: 15,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    icon: const Icon(
                      Icons.close,
                      color: Colors.white70,
                      size: 20,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF162133),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isSingleMode
                          ? 'Wszystko w jednym: ten telefon nagrywa / transmituje przez kamerę wbudowaną oraz steruje tablicą wyników.'
                          : 'Podział ról: ten telefon to Panel Sędziego (Phone B), a obraz i strumień Live realizowane są przez kamerę Phone A (${p2p.remoteDeviceName}).',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Divider(color: Colors.white12, height: 1),
                    const SizedBox(height: 10),
                    if (isSingleMode) ...[
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'Kamera lokalna:',
                            style: TextStyle(color: Colors.white60, fontSize: 12),
                          ),
                          Text(
                            '${camera.settings.resolution.label} • ${camera.settings.fps.label}',
                            style: const TextStyle(
                              color: AppTheme.cyanAccent,
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'Enkoder sprzętowy:',
                            style: TextStyle(color: Colors.white60, fontSize: 12),
                          ),
                          Text(
                            NativeStreamBurnerBridge().isStreaming ||
                                    NativeStreamBurnerBridge().isRecording
                                ? 'AKTYWNY (RootEncoder)'
                                : 'GOTOWY',
                            style: const TextStyle(
                              color: AppTheme.greenLive,
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ] else ...[
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'Stan połączenia z Phone A:',
                            style: TextStyle(color: Colors.white60, fontSize: 12),
                          ),
                          Text(
                            isConnected
                                ? 'POŁĄCZONO (${p2p.healthMetrics.latencyMs} ms)'
                                : 'ROZŁĄCZONO',
                            style: TextStyle(
                              color: isConnected
                                  ? AppTheme.greenLive
                                  : Colors.redAccent,
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'Adres nadajnika Phone A:',
                            style: TextStyle(color: Colors.white60, fontSize: 12),
                          ),
                          Text(
                            p2p.hostAddress.isNotEmpty
                                ? p2p.hostAddress
                                : 'Brak',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'Status transmisji Live (Phone A):',
                            style: TextStyle(color: Colors.white60, fontSize: 12),
                          ),
                          Text(
                            remoteStreamLabel,
                            style: TextStyle(
                              color: remoteStreamColor,
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'Aktywny profil RTMP:',
                            style: TextStyle(color: Colors.white60, fontSize: 12),
                          ),
                          Flexible(
                            child: Text(
                              '${streamer.config.preset.label} • ${streamer.config.resolution}',
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: AppTheme.amberAccent,
                                fontWeight: FontWeight.bold,
                                fontSize: 11.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 16),
              if (isSingleMode)
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      _showModeSwitchConfirmationDialog(toSolo: false);
                    },
                    icon: const Icon(Icons.phonelink, size: 18),
                    label: const Text(
                      'PRZEŁĄCZ NA TRYB DWÓCH TELEFONÓW (DUAL)',
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.greenLive,
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      textStyle: const TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 13,
                      ),
                    ),
                  ),
                )
              else ...[
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      unawaited(_openStreamSettings(context));
                    },
                    icon: const Icon(Icons.stream, size: 18),
                    label: const Text('KONFIGURACJA TRANSMISJI RTMP / YOUTUBE'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.amberAccent,
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      textStyle: const TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      _openCameraConnectionModal(context);
                    },
                    icon: const Icon(Icons.settings_remote, size: 18),
                    label: const Text('POŁĄCZENIE Z KAMERĄ PHONE A (IP / PAROWANIE)'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.cyanAccent,
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      textStyle: const TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                const Divider(color: Colors.white12, height: 1),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      _showModeSwitchConfirmationDialog(toSolo: true);
                    },
                    icon: const Icon(Icons.phone_android, size: 16),
                    label: const Text('Przełącz awaryjnie na Tryb Solo (kamera lokalna)'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white70,
                      side: const BorderSide(color: Colors.white24),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      textStyle: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _onStreamerStateChanged() {
    if (!mounted || _streamerRef == null) return;
    final current = _streamerRef!.streamingState;
    if (_previousStreamingState != current) {
      if (current == StreamingState.failed &&
          _previousStreamingState != StreamingState.failed) {
        if (_streamerRef!.programRecState != RecordingState.recording) {
          _programCapture.stop();
        }
        final errorMsg =
            _streamerRef!.streamingErrorMessage ??
            'Transmisja na żywo została przerwana. Sprawdź połączenie z serwerem RTMP i sieć Wi-Fi.';
        _showRecordingErrorNotice(context, errorMsg);
      }
      _previousStreamingState = current;
    }
  }

  void _evaluateStreamTimeout(P2PConnectionProvider p2p) {
    final shouldMonitor =
        !p2p.isSinglePhoneMode &&
        p2p.connectionState == CameraConnectionState.connected &&
        p2p.currentVideoFrame == null;

    if (!shouldMonitor) {
      if (_streamTimeoutTimer != null) {
        _streamTimeoutTimer?.cancel();
        _streamTimeoutTimer = null;
      }
      if (p2p.hasStreamTimeout) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            context.read<P2PConnectionProvider>().clearStreamTimeout();
          }
        });
      }
      return;
    }

    if (_streamTimeoutTimer == null && !p2p.hasStreamTimeout) {
      _streamTimeoutTimer = Timer(const Duration(seconds: 12), () {
        if (!mounted) return;
        final currentP2p = context.read<P2PConnectionProvider>();
        if (currentP2p.connectionState == CameraConnectionState.connected &&
            currentP2p.currentVideoFrame == null) {
          currentP2p.setStreamTimeout(true);
        }
      });
    }
  }

  bool _isProgramVideoSourceAvailable() {
    if (!mounted) return false;
    final p2p = context.read<P2PConnectionProvider>();
    if (p2p.currentRole == DeviceRole.singlePhoneAllInOne) {
      return true;
    }
    return (p2p.connectionState == CameraConnectionState.connected &&
            p2p.hasFreshVideoFrame) ||
        context.read<CameraProvider>().isCameraInitialized;
  }

  YouTubeBroadcastProvider? _maybeReadYouTube(BuildContext context) {
    try {
      return Provider.of<YouTubeBroadcastProvider>(context, listen: false);
    } on ProviderNotFoundException {
      return null;
    }
  }

  Future<void> _onToggleLiveStream(
    BuildContext context,
    StreamerProvider streamer,
    MatchProvider match,
  ) async {
    final p2p = context.read<P2PConnectionProvider>();
    final camera = context.read<CameraProvider>();
    final yt = _maybeReadYouTube(context);
    final isPortrait =
        MediaQuery.orientationOf(context) == Orientation.portrait;

    // TRYB DUO (MASTER -> SLAVE): Zdalne sterowanie strumieniem RTMP na Phone A
    if (!p2p.isSinglePhoneMode) {
      final isRemoteLive =
          p2p.isRemoteStreamLive || p2p.isRemoteStreamConnecting;
      if (isRemoteLive) {
        await p2p.sendCommandStream(action: 'stop');
        yt?.markStreamPaused();
        if (context.mounted) {
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                (yt?.hasOpenBroadcast ?? false)
                    ? 'Zatrzymano wysyłanie strumienia na Phone A (transmisja YouTube pozostaje otwarta).'
                    : 'Wysłano komendę STOP LIVE do kamery Phone A.',
              ),
              duration: const Duration(seconds: 2),
            ),
          );
        }
        return;
      }

      final config = streamer.config;
      final streamKey = await config.resolveEffectiveStreamKey();
      final phoneAHasKey = p2p.phoneAStatus?.hasStreamKey == true;
      final effectiveStreamKey = streamKey.isNotEmpty
          ? streamKey
          : (p2p.phoneAStatus?.streamKey?.trim() ?? '');
      if (config.serverUrl.trim().isEmpty ||
          (config.requiresStreamKey &&
              effectiveStreamKey.isEmpty &&
              !phoneAHasKey)) {
        if (context.mounted) {
          unawaited(_openStreamSettings(context));
        }
        return;
      }

      if (p2p.connectionState != CameraConnectionState.connected) {
        if (context.mounted) {
          _showRecordingErrorNotice(
            context,
            'Brak połączenia P2P z kamerą Phone A. Połącz urządzenia przed uruchomieniem transmisji Live.',
          );
        }
        return;
      }

      final configWithResolvedKey = config.copyWith(
        streamKey: effectiveStreamKey,
      );
      await p2p.sendUpdateOverlayConfig(
        streamer.buildOverlayBurnInState(match.session),
        useThreeLetterAcronyms: streamer.useThreeLetterAcronyms,
        showServeIndicator: streamer.showServeIndicator,
        showTimeoutCountdown: streamer.showTimeoutCountdown,
      );
      await p2p.sendUpdateStreamConfig(configWithResolvedKey);
      await p2p.sendCommandStream(
        action: 'start',
        config: configWithResolvedKey,
      );
      yt?.markStreamStarted();
      if (context.mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            backgroundColor: Color(0xFF00B0FF),
            content: Text(
              'Wysłano konfigurację RTMP i komendę START LIVE do Phone A.',
            ),
            duration: Duration(seconds: 2),
          ),
        );
      }
      return;
    }

    final isLive =
        streamer.streamingState == StreamingState.live ||
        streamer.streamingState == StreamingState.connecting ||
        streamer.streamingState == StreamingState.reconnecting;
    if (isLive) {
      await streamer.toggleLiveStream(
        matchSession: match.session,
        isPortrait: isPortrait,
      );
      yt?.markStreamPaused();
      _programCapture.stop();
      if (p2p.currentRole == DeviceRole.singlePhoneAllInOne &&
          !camera.isCameraInitialized &&
          !camera.isSimulationMode) {
        await camera.initializeCamera();
      }
      return;
    }

    // JEŚLI TRANSMISJA NIE JEST SKONFIGUROWANA, NATYCHMIAST OTWÓRZ OKNO KONFIGURACJI RTMP
    final config = streamer.config;
    final streamKey = await config.resolveEffectiveStreamKey();
    if (config.serverUrl.trim().isEmpty ||
        (config.requiresStreamKey && streamKey.isEmpty)) {
      if (context.mounted) {
        _openStreamSettings(context);
      }
      return;
    }

    if (!context.mounted) return;

    // Pobierz identyfikator współdzielonej tekstury OpenGL przed zwolnieniem lokalnego kontrolera CameraX/Camera2
    await streamer.ensurePreviewTextureId();
    await streamer.updateStreamOrientation(isPortrait: isPortrait);

    // Zatrzymaj całkowicie przechwytywanie PNG na CPU oraz zwolnij sensor Camera2 dla natywnego RootEncoder
    _programCapture.stop();
    if (camera.isCameraInitialized) {
      await camera.releaseCameraForExternalStreamer();
    }

    // Prześlij aktualny stan wyniku i pozycję tablicy do natywnego mostka przed startem
    await NativeStreamBurnerBridge().setScoreboardPosition(
      streamer.scoreboardAnchorPosition.name,
    );
    streamer.updateMatchSession(match.session);

    final started = await streamer.toggleLiveStream(
      matchSession: match.session,
      isPortrait: isPortrait,
    );
    if (started) {
      yt?.markStreamStarted();
    }
    if (!started && context.mounted) {
      if (p2p.currentRole == DeviceRole.singlePhoneAllInOne &&
          !camera.isCameraInitialized &&
          !camera.isSimulationMode) {
        await camera.initializeCamera();
      }
      if (!context.mounted) return;
      final errorMsg =
          streamer.streamingErrorMessage ??
          'Nie udało się uruchomić sprzętowego strumieniowania RTMP (RootEncoder). Sprawdź ustawienia RTMP i klucz transmisji.';
      _showRecordingErrorNotice(context, errorMsg);
      if (errorMsg.toLowerCase().contains('klucz') ||
          errorMsg.toLowerCase().contains('rtmp') ||
          errorMsg.toLowerCase().contains('ustawieniach') ||
          errorMsg.toLowerCase().contains('brak adresu')) {
        _openStreamSettings(context);
      }
    }
  }

  String _formatDuration(Duration d) {
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    final minutes = twoDigits(d.inMinutes.remainder(60));
    final seconds = twoDigits(d.inSeconds.remainder(60));
    return '${d.inHours > 0 ? '${twoDigits(d.inHours)}:' : ''}$minutes:$seconds';
  }

  void _showRecordingSummaryDialog(
    BuildContext context,
    MasterRecordingResult result,
  ) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => RecordingSummaryDialog(
        initialResult: result,
        onMoveFolder: (newFolder) async {
          final p2p = context.read<P2PConnectionProvider>();
          final isSingleMode =
              p2p.currentRole == DeviceRole.singlePhoneAllInOne;
          if (isSingleMode) {
            return await context.read<CameraProvider>().moveLastRecording(
              newFolder,
            );
          } else {
            return await context
                .read<StreamerProvider>()
                .moveLastProgramRecording(newFolder);
          }
        },
        onRecordNext: () {
          // Gotowy na następne nagranie
        },
      ),
    );
  }

  void _showRecordingErrorNotice(BuildContext context, String rawError) {
    if (rawError.toLowerCase().contains('przestrzeni') ||
        rawError.toLowerCase().contains('folderu') ||
        rawError.toLowerCase().contains('uprawnień')) {
      _showStorageIssueDialog(context, rawError);
      return;
    }

    final isStreamIssue =
        rawError.toLowerCase().contains('klucz') ||
        rawError.toLowerCase().contains('rtmp') ||
        rawError.toLowerCase().contains('transmisj') ||
        rawError.toLowerCase().contains('połączeni') ||
        rawError.toLowerCase().contains('odrzucono') ||
        rawError.toLowerCase().contains('serwer');

    // Oczyszczamy nagłówki kompilatora FFmpeg jeśli trafiły do błędu
    final displayError = VideoOverlayBurnerService.extractCleanFfmpegError(
      rawError,
    );

    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: const Color(0xFFE53935),
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        duration: const Duration(seconds: 6),
        action: isStreamIssue
            ? SnackBarAction(
                label: 'USTAWIENIA',
                textColor: Colors.white,
                onPressed: () => _openStreamSettings(context),
              )
            : null,
        content: Row(
          children: [
            const Icon(Icons.error_outline, color: Colors.white, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                displayError,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  height: 1.25,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showStorageIssueDialog(BuildContext context, String error) {
    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: const Color(0xFF141A26),
        title: const Row(
          children: [
            Icon(
              Icons.folder_off_outlined,
              color: AppTheme.amberAccent,
              size: 24,
            ),
            SizedBox(width: 8),
            Text(
              'Wymagany Folder Zapisu',
              style: TextStyle(color: Colors.white, fontSize: 16),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              error,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 13,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Aplikacja spróbuje zapisać plik w bezpiecznym folderze tymczasowym. '
              'Możesz też wskazać inny folder w pamięci telefonu.',
              style: TextStyle(
                color: Colors.white54,
                fontSize: 11,
                height: 1.3,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: const Text(
              'ANULUJ',
              style: TextStyle(color: Colors.white60),
            ),
          ),
          ElevatedButton.icon(
            onPressed: () async {
              Navigator.pop(dialogCtx);
              await showModalBottomSheet<String>(
                context: context,
                backgroundColor: Colors.transparent,
                isScrollControlled: true,
                builder: (_) => const StorageFolderPickerModal(),
              );
            },
            icon: const Icon(Icons.folder_open, size: 16),
            label: const Text('WYBIERZ FOLDER'),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.amberAccent,
              foregroundColor: Colors.black,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _handleToggleRecording(BuildContext context) async {
    final p2p = context.read<P2PConnectionProvider>();
    final match = context.read<MatchProvider>();
    final camera = context.read<CameraProvider>();
    final streamer = context.read<StreamerProvider>();

    final isSingleMode = p2p.currentRole == DeviceRole.singlePhoneAllInOne;

    if (isSingleMode) {
      // W trybie All-in-One nagrywamy przez CameraProvider (RAW / PROGRAM / DUAL wg wybranego camera.recordingType)
      final wasRecording = camera.recordingState == RecordingState.recording;
      if (camera.recordingState == RecordingState.stopping) return;

      final selectedType = wasRecording
          ? camera.activeRecordingType ?? camera.recordingType
          : camera.recordingType;
      final isLandscape =
          MediaQuery.of(context).orientation == Orientation.landscape;
      final currentOrientation = isLandscape
          ? DeviceOrientation.landscapeLeft
          : DeviceOrientation.portraitUp;

      if (!wasRecording) {
        final isNativeActive =
            NativeStreamBurnerBridge().isStreaming ||
            NativeStreamBurnerBridge().isRecording;
        if (!isNativeActive &&
            !camera.isCameraInitialized &&
            !camera.isSimulationMode) {
          setState(() {
            _showLocalCameraPreview = true;
          });
          await camera.initializeCamera();
        }
      }

      await camera.toggleMasterRecording(
        p2pProvider: p2p,
        deviceOrientation: currentOrientation,
        matchSession: match.session,
        recordingType: selectedType,
      );

      if (!context.mounted) return;

      if (wasRecording) {
        if (camera.recordingState == RecordingState.saved &&
            camera.lastRecordingResult != null) {
          _showRecordingSummaryDialog(context, camera.lastRecordingResult!);
        } else if (camera.recordingState == RecordingState.failed) {
          _showRecordingErrorNotice(
            context,
            camera.recordingErrorMessage ??
                'Nie udało się zapisać pliku wideo.',
          );
        }
      } else {
        if (camera.recordingState == RecordingState.failed) {
          _showRecordingErrorNotice(
            context,
            camera.recordingErrorMessage ??
                'Nie udało się rozpocząć nagrywania.',
          );
        }
      }
    } else {
      // W trybie Duo (Phone B -> Phone A): zdalne sterowanie lokalnym nagrywaniem MP4 na kamerze Phone A
      final isConnected =
          p2p.connectionState == CameraConnectionState.connected;
      final isRemoteRecording =
          p2p.phoneAStatus?.isRecording ??
          (streamer.programRecState == RecordingState.recording);

      if (!isRemoteRecording && !isConnected) {
        _showRecordingErrorNotice(
          context,
          'Brak aktywnego połączenia P2P z kamerą Phone A. Połącz urządzenia przed rozpoczęciem zdalnego nagrywania.',
        );
        return;
      }

      final nextAction = isRemoteRecording ? 'stop' : 'start';
      await p2p.sendCommandRecording(
        action: nextAction,
        recordingType: camera.recordingType.name,
        storageFolder: camera.settings.storageFolder,
        cameraConfig: camera.settings,
      );

      if (!context.mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: isRemoteRecording
              ? Colors.black87
              : const Color(0xFFDC2626),
          duration: const Duration(seconds: 2),
          content: Text(
            isRemoteRecording
                ? 'Wysłano komendę STOP REC do kamery Phone A.'
                : 'Wysłano komendę START REC (${camera.recordingType.shortLabel}) do kamery Phone A.',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      );
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _unlockHoldController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    );
    unawaited(_refreshBatteryOptimizationStatus());

    WidgetsBinding.instance.addPostFrameCallback((_) {
      final p2p = context.read<P2PConnectionProvider>();
      final camera = context.read<CameraProvider>();
      final match = context.read<MatchProvider>();
      final streamer = context.read<StreamerProvider>();

      camera.attachMatchProvider(
        match.scoreEventsStream,
        currentSession: match.session,
        sessionStream: match.sessionStream,
      );
      streamer.attachMatchProvider(
        match.scoreEventsStream,
        currentSession: match.session,
        sessionStream: match.sessionStream,
        matchClockStream: match.matchClockStream,
        initialMatchClock: match.formattedMatchDuration,
        initialShowMatchClock: match.shouldShowScoreboardClock,
        isMatchClockVisible: () => match.shouldShowScoreboardClock,
      );
      unawaited(streamer.ensurePreviewTextureId());

      if (p2p.currentRole == DeviceRole.singlePhoneAllInOne &&
          !camera.isCameraInitialized &&
          !camera.isSimulationMode) {
        camera.initializeCamera();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final streamer = context.read<StreamerProvider>();
    if (_streamerRef != streamer) {
      _streamerRef?.removeListener(_onStreamerStateChanged);
      _streamerRef = streamer;
      _previousStreamingState = streamer.streamingState;
      _streamerRef?.addListener(_onStreamerStateChanged);
    }
    final p2p = context.read<P2PConnectionProvider>();
    if (_p2pRef != p2p) {
      _p2pRef?.removeListener(_onP2pStateChanged);
      _p2pRef = p2p;
      _p2pRef?.addListener(_onP2pStateChanged);
    }
  }

  void _onP2pStateChanged() {
    if (!mounted || _p2pRef == null) return;
    final p2p = _p2pRef!;
    if (p2p.isSinglePhoneMode) return;
    final status = p2p.phoneAStatus;
    if (status == null) return;
    if (status.minZoomLevel != null ||
        status.maxZoomLevel != null ||
        status.zoom != null ||
        status.hasUltraWide != null) {
      context.read<CameraProvider>().syncRemoteZoomCapabilities(
        minZoom: status.minZoomLevel,
        maxZoom: status.maxZoomLevel,
        currentZoom: status.zoom,
        hasUltraWide: status.hasUltraWide,
      );
    }
  }

  Future<void> _refreshBatteryOptimizationStatus() async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    final ignored = await PowerGuardService.isIgnoringBatteryOptimizations();
    if (mounted && ignored != _isBatteryOptIgnored) {
      setState(() {
        _isBatteryOptIgnored = ignored;
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state == AppLifecycleState.resumed) {
      WakelockService.setEnabled(_lastKeepAwakeState ?? true);
      unawaited(_refreshBatteryOptimizationStatus());
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      final p2p = context.read<P2PConnectionProvider>();
      final streamer = context.read<StreamerProvider>();
      final camera = context.read<CameraProvider>();
      final hasActiveSession =
          !p2p.isSinglePhoneMode ||
          camera.isRecording ||
          streamer.streamingState == StreamingState.live ||
          streamer.programRecState == RecordingState.recording;
      if (hasActiveSession) {
        unawaited(
          PowerGuardService.startBroadcastGuard(
            withCameraMic: p2p.isSinglePhoneMode &&
                (camera.isRecording || streamer.streamingState == StreamingState.live),
            title: 'VolleyLive — Kontroler meczu',
            subtitle: 'Podtrzymywanie łączności P2P i sesji transmisji',
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scoreBroadcastDebounce?.cancel();
    _streamerRef?.removeListener(_onStreamerStateChanged);
    _streamerRef = null;
    _p2pRef?.removeListener(_onP2pStateChanged);
    _p2pRef = null;
    _streamTimeoutTimer?.cancel();
    _streamTimeoutTimer = null;
    WakelockService.disable();
    _unlockHoldController?.dispose();
    unawaited(_programCapture.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final match = context.watch<MatchProvider>();
    final streamer = context.watch<StreamerProvider>();
    final camera = context.watch<CameraProvider>();
    final p2p = context.watch<P2PConnectionProvider>();
    final remoteStatus = p2p.phoneAStatus;
    if (!p2p.isSinglePhoneMode &&
        remoteStatus != null &&
        !identical(remoteStatus, _lastHandledPhoneAStatus)) {
      _lastHandledPhoneAStatus = remoteStatus;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        streamer.syncFromPhoneAStatus(remoteStatus);
        final remoteErr = remoteStatus.errorMessage?.trim();
        if (remoteErr != null &&
            remoteErr.isNotEmpty &&
            remoteErr != _lastDisplayedPhoneAError) {
          _lastDisplayedPhoneAError = remoteErr;
          _showRecordingErrorNotice(context, remoteErr);
        } else if (remoteErr == null || remoteErr.isEmpty) {
          _lastDisplayedPhoneAError = null;
        }
      });
    }
    _evaluateStreamTimeout(p2p);
    final isOutdoor = match.isOutdoorModeEnabled;
    final isPortrait =
        MediaQuery.of(context).orientation == Orientation.portrait;
    if (_lastOrientationIsPortrait != isPortrait) {
      _lastOrientationIsPortrait = isPortrait;
      if (p2p.isSinglePhoneMode) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            unawaited(streamer.updateStreamOrientation(isPortrait: isPortrait));
          }
        });
      }
    }

    // Phone B: blokada wygaszania ekranu podczas trwania meczu, aktywnego P2P i nagrywania/streamingu
    final isStreamingOrRecording =
        camera.isRecording ||
        streamer.programRecState == RecordingState.recording ||
        streamer.streamingState == StreamingState.live ||
        streamer.streamingState == StreamingState.connecting ||
        streamer.streamingState == StreamingState.reconnecting ||
        p2p.isRemoteStreamLive ||
        p2p.isRemoteStreamConnecting ||
        (!p2p.isSinglePhoneMode &&
            p2p.connectionState == CameraConnectionState.connected);
    final shouldKeepAwake =
        !match.session.isMatchOver || isStreamingOrRecording;
    if (_lastKeepAwakeState != shouldKeepAwake) {
      _lastKeepAwakeState = shouldKeepAwake;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          WakelockService.setEnabled(shouldKeepAwake);
        }
      });
    }

    final hud = _computeBroadcastHudState(streamer, camera, p2p);
    final screenHeight = MediaQuery.sizeOf(context).height;

    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (context.canPop()) {
          context.pop();
        } else {
          context.go(AppRouter.initialRoute);
        }
      },
      child: Scaffold(
        backgroundColor: isOutdoor ? Colors.black : const Color(0xFF070A10),
        body: SafeArea(
          child: Stack(
            fit: StackFit.expand,
            children: [
              // =============================================================
              // STRUKTURA GŁÓWNA: ZUNIFIKOWANY UKŁAD PIONOWY I POZIOMY
              // =============================================================
              if (isPortrait)
                Column(
                  children: [
                    // 1. JEDNOLITY GÓRNY PASEK NARZĘDZI I STATUSU TRYBU (SOLO / DUAL)
                    ScorerTopUtilityBar(
                      isLandscape: false,
                      isOutdoor: isOutdoor,
                      isSingleMode: p2p.isSinglePhoneMode,
                      isConnected:
                          p2p.connectionState == CameraConnectionState.connected,
                      latencyMs: p2p.healthMetrics.latencyMs,
                      cameraResolutionLabel: camera.settings.resolution.label,
                      onBack: () => _handleBackNavigation(context),
                      onOpenModeDetails: () => _showModeDetailsModal(
                        context,
                        p2p.isSinglePhoneMode,
                        p2p,
                        streamer,
                        camera,
                      ),
                      onEmergencySwitchToSolo: _showEmergencySwitchToSoloDialog,
                      onOpenScoreboardStudio: () =>
                          _openScoreboardStudio(context),
                      onOpenStreamSettings: () =>
                          unawaited(_openStreamSettings(context)),
                      onOpenVideoSettings: () => _openVideoSettings(context),
                      onOpenStatistician: () =>
                          context.push(AppRouter.statisticianRoute),
                      onToggleOutdoor: match.toggleOutdoorMode,
                      onToggleScreenLock: match.toggleScreenLock,
                    ),

                    // 2. AWARYJNY BANER PRZYWRACANIA POŁĄCZENIA (DUAL ROZŁĄCZONY)
                    if (p2p.currentRole != DeviceRole.singlePhoneAllInOne &&
                        p2p.connectionState != CameraConnectionState.connected)
                      RecoveryBanner(
                        connectionState: p2p.connectionState,
                        onManualReconnect: () =>
                            _handleManualReconnect(context, p2p),
                      ),

                    if (!_isBatteryOptIgnored && !_dismissedBatteryBanner)
                      _buildBatteryOptimizationBanner(),

                    // PASEK AKTYWNEJ SESJI YOUTUBE LIVE W LANDSCAPE (KROKI 4 -> 5 -> 6 -> 7)
                    YouTubeLiveSessionBanner(
                      isStreamLive: hud.isLive,
                      compact: true,
                      onStartOrResumeStream: () =>
                          _onToggleLiveStream(context, streamer, match),
                      onStopStreamOnly: () =>
                          _onToggleLiveStream(context, streamer, match),
                    ),

                    // 3. WIDOK STRUMIENIA WIDEO (16:9 Z TABLICĄ WYNIKÓW, BEZ KOLIZJI PRZYCISKÓW)
                    if (_isControlsHidden)
                      Expanded(
                        child: Center(
                          child: _buildBroadcastStreamView(
                            context: context,
                            match: match,
                            camera: camera,
                            streamer: streamer,
                            p2p: p2p,
                            isOutdoor: isOutdoor,
                            isPortrait: true,
                          ),
                        ),
                      )
                    else
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: (screenHeight * 0.30).clamp(150.0, 260.0),
                        ),
                        child: _buildBroadcastStreamView(
                          context: context,
                          match: match,
                          camera: camera,
                          streamer: streamer,
                          p2p: p2p,
                          isOutdoor: isOutdoor,
                          isPortrait: true,
                        ),
                      ),

                    // 4. DEDYKOWANY PASEK STEROWANIA KAMERĄ I NAKŁADKĄ (BEZ NAKŁADANIA NA TABLICĘ)
                    _buildUnifiedCameraQuickStrip(
                      context: context,
                      match: match,
                      camera: camera,
                      streamer: streamer,
                      p2p: p2p,
                      isOutdoor: isOutdoor,
                      compact: false,
                    ),

                    // 5. BELKA TRANSPORTU TRANSMISJI I STOPERA MECZU (LIVE + REC + CZAS MECZU)
                    ScorerBroadcastTransportBar(
                      isLive: hud.isLive,
                      isRecActive: hud.isRecActive,
                      isRecStopping: hud.isRecStopping,
                      recLabel: hud.recLabel,
                      formattedMatchDuration: match.formattedMatchDuration,
                      matchDuration: match.matchDuration,
                      isMatchTimerRunning: match.isMatchTimerRunning,
                      compact: false,
                      isOutdoor: isOutdoor,
                      onToggleLive: () =>
                          unawaited(_onToggleLiveStream(context, streamer, match)),
                      onLongPressLive: () =>
                          unawaited(_openStreamSettings(context)),
                      onToggleRec: hud.isRecStopping
                          ? null
                          : () => unawaited(_handleToggleRecording(context)),
                      onToggleMatchTimer: () =>
                          _onToggleMatchTimer(context, match, p2p),
                      onResetMatchTimer: () =>
                          _onResetMatchTimer(context, match, p2p),
                    ),

                    // PASEK AKTYWNEJ SESJI YOUTUBE LIVE (KROKI 4 -> 5 -> 6 -> 7)
                    YouTubeLiveSessionBanner(
                      isStreamLive: hud.isLive,
                      compact: false,
                      onStartOrResumeStream: () =>
                          _onToggleLiveStream(context, streamer, match),
                      onStopStreamOnly: () =>
                          _onToggleLiveStream(context, streamer, match),
                    ),

                    // 6. KOKPIT SĘDZIEGO (PŁYNNIE CHOWANY / ROZWIJANY)
                    if (!_isControlsHidden)
                      Expanded(
                        child: _buildTactileScorePadWidget(
                          context,
                          match,
                          isOutdoor,
                          isCompactLandscape: false,
                        ),
                      )
                    else
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: _buildFloatingRestoreControlsButton(),
                      ),

                    // 7. STAŁY DOK DOLNY W PORTRAIT (STREFA KCIUKA)
                    _buildBottomModernNavBar(context, streamer, p2p),
                  ],
                )
              else if (_isLandscapeFullScreenPreview)
                _buildUnifiedLandscapeFullscreenPreview(
                  context: context,
                  match: match,
                  camera: camera,
                  streamer: streamer,
                  p2p: p2p,
                  isOutdoor: isOutdoor,
                )
              else
                Column(
                  children: [
                    // 1. JEDNORZĘDOWY GÓRNY PASEK LANDSCAPE: MENU + TRYB + LIVE + REC + STOPER + NARZĘDZIA
                    ScorerTopUtilityBar(
                      isLandscape: true,
                      isOutdoor: isOutdoor,
                      isSingleMode: p2p.isSinglePhoneMode,
                      isConnected:
                          p2p.connectionState == CameraConnectionState.connected,
                      latencyMs: p2p.healthMetrics.latencyMs,
                      cameraResolutionLabel: camera.settings.resolution.label,
                      onBack: () => _handleBackNavigation(context),
                      onOpenModeDetails: () => _showModeDetailsModal(
                        context,
                        p2p.isSinglePhoneMode,
                        p2p,
                        streamer,
                        camera,
                      ),
                      onEmergencySwitchToSolo: _showEmergencySwitchToSoloDialog,
                      onOpenScoreboardStudio: () =>
                          _openScoreboardStudio(context),
                      onOpenStreamSettings: () =>
                          unawaited(_openStreamSettings(context)),
                      onOpenVideoSettings: () => _openVideoSettings(context),
                      onOpenStatistician: () =>
                          context.push(AppRouter.statisticianRoute),
                      onToggleOutdoor: match.toggleOutdoorMode,
                      onToggleScreenLock: match.toggleScreenLock,
                      inlineTransportSection: ScorerBroadcastTransportBar(
                        isLive: hud.isLive,
                        isRecActive: hud.isRecActive,
                        isRecStopping: hud.isRecStopping,
                        recLabel: hud.recLabel,
                        formattedMatchDuration: match.formattedMatchDuration,
                        matchDuration: match.matchDuration,
                        isMatchTimerRunning: match.isMatchTimerRunning,
                        compact: true,
                        isOutdoor: isOutdoor,
                        onToggleLive: () => unawaited(
                          _onToggleLiveStream(context, streamer, match),
                        ),
                        onLongPressLive: () =>
                            unawaited(_openStreamSettings(context)),
                        onToggleRec: hud.isRecStopping
                            ? null
                            : () => unawaited(_handleToggleRecording(context)),
                        onToggleMatchTimer: () =>
                            _onToggleMatchTimer(context, match, p2p),
                        onResetMatchTimer: () =>
                            _onResetMatchTimer(context, match, p2p),
                      ),
                    ),

                    if (p2p.currentRole != DeviceRole.singlePhoneAllInOne &&
                        p2p.connectionState != CameraConnectionState.connected)
                      RecoveryBanner(
                        connectionState: p2p.connectionState,
                        onManualReconnect: () =>
                            _handleManualReconnect(context, p2p),
                      ),

                    if (!_isBatteryOptIgnored && !_dismissedBatteryBanner)
                      _buildBatteryOptimizationBanner(),

                    // PASEK AKTYWNEJ SESJI YOUTUBE LIVE W LANDSCAPE (KROKI 4 -> 5 -> 6 -> 7)
                    YouTubeLiveSessionBanner(
                      isStreamLive: hud.isLive,
                      compact: true,
                      onStartOrResumeStream: () =>
                          _onToggleLiveStream(context, streamer, match),
                      onStopStreamOnly: () =>
                          _onToggleLiveStream(context, streamer, match),
                    ),

                    // 2. ZUNIFIKOWANY SPLIT-VIEW LANDSCAPE (LEWO: PiP + KAMERA | PRAWO: PEŁNY KOKPIT)
                    Expanded(
                      child: _buildUnifiedLandscapeSplitView(
                        context: context,
                        match: match,
                        streamer: streamer,
                        camera: camera,
                        p2p: p2p,
                        isOutdoor: isOutdoor,
                      ),
                    ),
                  ],
                ),

              // =============================================================
              // EKRAN ZWYCIĘSTWA W MECZU
              // =============================================================
              if (match.session.isMatchOver) _buildVictoryOverlay(match),

              // =============================================================
              // OVERLAY BLOKADY DOTYKU SĘDZIEGO (GHOST TOUCH LOCK)
              // =============================================================
              if (match.isScreenLocked) _buildScreenLockOverlay(match),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBatteryOptimizationBanner() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF1F160A),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppTheme.amberAccent.withValues(alpha: 0.7)),
      ),
      child: Row(
        children: [
          const Icon(Icons.battery_alert, color: AppTheme.amberAccent, size: 16),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'Optymalizacja baterii może rozłączyć sterowanie P2P w trakcie długiego meczu.',
              style: TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 6),
          ElevatedButton(
            onPressed: () => unawaited(PowerGuardService.openBatteryOptimizationSettings()),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.amberAccent,
              foregroundColor: Colors.black,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              minimumSize: const Size(0, 26),
            ),
            child: const Text('USTAWIENIA', style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w900)),
          ),
          const SizedBox(width: 4),
          InkWell(
            onTap: () => setState(() => _dismissedBatteryBanner = true),
            child: const Padding(
              padding: EdgeInsets.all(2),
              child: Icon(Icons.close, color: Colors.white54, size: 15),
            ),
          ),
        ],
      ),
    );
  }

  ({bool isLive, bool isRecActive, bool isRecStopping, String recLabel})
  _computeBroadcastHudState(
    StreamerProvider streamer,
    CameraProvider camera,
    P2PConnectionProvider p2p,
  ) {
    final isSingleMode = p2p.currentRole == DeviceRole.singlePhoneAllInOne;
    final phoneAStatus = p2p.phoneAStatus;
    final isLive = isSingleMode
        ? (streamer.streamingState == StreamingState.live ||
              streamer.streamingState == StreamingState.connecting ||
              streamer.streamingState == StreamingState.reconnecting)
        : (phoneAStatus != null
              ? (p2p.isRemoteStreamLive || p2p.isRemoteStreamConnecting)
              : (streamer.streamingState == StreamingState.live));
    final isRecActive = isSingleMode
        ? camera.isRecording
        : (phoneAStatus?.isRecording ??
              (streamer.programRecState == RecordingState.recording));
    final isRecStopping = isSingleMode
        ? camera.recordingState == RecordingState.stopping
        : streamer.programRecState == RecordingState.stopping;
    final recDuration = isSingleMode
        ? camera.masterRecDuration
        : (phoneAStatus != null
              ? Duration(seconds: phoneAStatus.recordingDurationSeconds)
              : streamer.programRecDuration);

    final String recLabel;
    if (isRecStopping) {
      recLabel = 'ZAPIS...';
    } else if (isRecActive) {
      recLabel = 'REC ${_formatDuration(recDuration)}';
    } else {
      recLabel = 'START REC';
    }

    return (
      isLive: isLive,
      isRecActive: isRecActive,
      isRecStopping: isRecStopping,
      recLabel: recLabel,
    );
  }

  void _handleBackNavigation(BuildContext context) {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(AppRouter.initialRoute);
    }
  }

  Future<void> _handleManualReconnect(
    BuildContext context,
    P2PConnectionProvider p2p,
  ) async {
    if (p2p.isHost ||
        p2p.hostAddress.trim().isEmpty ||
        p2p.hostAddress == '127.0.0.1') {
      _openCameraConnectionModal(context);
      return;
    }
    await p2p.joinSession(
      hostAddress: p2p.hostAddress,
      pairingCode: p2p.pairingCode.isNotEmpty ? p2p.pairingCode : 'VL-8492',
      role: DeviceRole.scorerPhoneB,
    );
  }

  void _onToggleMatchTimer(
    BuildContext context,
    MatchProvider match,
    P2PConnectionProvider p2p,
  ) {
    match.toggleMatchTimer();
    if (!p2p.isSinglePhoneMode) {
      unawaited(p2p.broadcastScore(match.toScorePayload));
    }
  }

  void _onResetMatchTimer(
    BuildContext context,
    MatchProvider match,
    P2PConnectionProvider p2p,
  ) {
    match.resetMatchTimer();
    if (!p2p.isSinglePhoneMode) {
      unawaited(p2p.broadcastScore(match.toScorePayload));
    }
  }

  Widget _buildUnifiedCameraQuickStrip({
    required BuildContext context,
    required MatchProvider match,
    required CameraProvider camera,
    required StreamerProvider streamer,
    required P2PConnectionProvider p2p,
    required bool isOutdoor,
    required bool compact,
  }) {
    final isStreamingLive = p2p.isSinglePhoneMode
        ? (streamer.streamingState == StreamingState.live ||
              streamer.streamingState == StreamingState.connecting ||
              streamer.streamingState == StreamingState.reconnecting)
        : (p2p.isRemoteStreamLive || p2p.isRemoteStreamConnecting);
    final isPortrait =
        MediaQuery.orientationOf(context) == Orientation.portrait;

    return ScorerCameraQuickStrip(
      isOverlayVisible: streamer.isOverlayVisible,
      isAudioMuted: streamer.isAudioMuted,
      canFlipCamera:
          !p2p.isSinglePhoneMode ||
          camera.availableCamerasList.length > 1 ||
          isStreamingLive,
      canToggleTorch: !p2p.isSinglePhoneMode || camera.isCameraInitialized,
      isTorchOn: camera.isTorchOn,
      showLocalCameraPreview: _showLocalCameraPreview,
      isControlsHidden:
          isPortrait ? _isControlsHidden : _isLandscapeFullScreenPreview,
      recordingType: camera.recordingType,
      currentZoom: camera.settings.zoom,
      ultraWideZoom: camera.settings.minZoomLevel < 1.0
          ? camera.settings.minZoomLevel
          : 0.5,
      showUltraWideZoom: !p2p.isSinglePhoneMode
          ? (p2p.phoneAStatus?.hasUltraWide ?? camera.settings.hasUltraWide)
          : (camera.settings.hasUltraWide || camera.settings.minZoomLevel < 1.0),
      showTeleZoom:
          !p2p.isSinglePhoneMode || camera.settings.maxZoomLevel >= 2.0,
      isOutdoor: isOutdoor,
      compact: compact,
      onToggleAudioMute: () => _onToggleAudioMute(streamer, p2p),
      onToggleOverlay: () {
        final nextVis = !streamer.isOverlayVisible;
        streamer.toggleOverlayVisibility(nextVis);
        if (!p2p.isSinglePhoneMode) {
          unawaited(
            p2p.sendUpdateOverlayConfig(
              streamer.buildOverlayBurnInState(match.session),
              useThreeLetterAcronyms: streamer.useThreeLetterAcronyms,
              showServeIndicator: streamer.showServeIndicator,
              showTimeoutCountdown: streamer.showTimeoutCountdown,
            ),
          );
        }
      },
      onFlipCamera: () async {
        if (!p2p.isSinglePhoneMode) {
          await p2p.sendUpdateCameraConfig(
            camera.settings,
            switchLensDirection: true,
          );
        } else if (isStreamingLive) {
          await NativeStreamBurnerBridge().switchCamera();
        } else {
          await camera.switchCamera();
        }
      },
      onToggleTorch: () async {
        await camera.toggleTorch();
        if (!p2p.isSinglePhoneMode) {
          await p2p.sendUpdateCameraConfig(
            camera.settings,
            torchOn: camera.isTorchOn,
          );
        }
      },
      onCycleRecordingType: () {
        final current = camera.recordingType;
        final next = current == RecordingType.programWithScoreboard
            ? RecordingType.rawCamera
            : (current == RecordingType.rawCamera
                  ? RecordingType.dual
                  : RecordingType.programWithScoreboard);
        camera.setRecordingType(next);
      },
      onSelectZoom: (targetZoom) async {
        await camera.setZoom(targetZoom);
        if (!p2p.isSinglePhoneMode) {
          await p2p.sendUpdateCameraConfig(camera.settings);
        }
      },
      onTogglePreviewSource: () async {
        if (_isCameraToggling) return;
        _isCameraToggling = true;
        try {
          final nextPreview = !_showLocalCameraPreview;
          setState(() => _showLocalCameraPreview = nextPreview);
          if (p2p.isSinglePhoneMode) {
            final isNativeActive =
                NativeStreamBurnerBridge().isStreaming ||
                NativeStreamBurnerBridge().isRecording ||
                isStreamingLive;
            if (nextPreview &&
                !camera.isCameraInitialized &&
                !isNativeActive &&
                !camera.isSimulationMode) {
              await camera.initializeCamera();
            }
          } else {
            unawaited(p2p.sendSyncState());
          }
        } finally {
          _isCameraToggling = false;
        }
      },
      onToggleFullscreen: () {
        setState(() {
          if (isPortrait) {
            _isControlsHidden = !_isControlsHidden;
            _selectedNavIndex = _isControlsHidden ? 1 : 0;
          } else {
            _isLandscapeFullScreenPreview = !_isLandscapeFullScreenPreview;
          }
        });
      },
    );
  }

  void _onToggleAudioMute(
    StreamerProvider streamer,
    P2PConnectionProvider p2p,
  ) {
    final nextMuted = !streamer.isAudioMuted;
    streamer.toggleAudioMuted(nextMuted);
    if (!p2p.isSinglePhoneMode) {
      unawaited(
        p2p.sendCameraCommand(
          CameraControlPayload(isAudioMuted: nextMuted),
        ),
      );
    }
  }

  Widget _buildUnifiedLandscapeSplitView({
    required BuildContext context,
    required MatchProvider match,
    required StreamerProvider streamer,
    required CameraProvider camera,
    required P2PConnectionProvider p2p,
    required bool isOutdoor,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final leftWidth = (constraints.maxWidth * 0.34).clamp(185.0, 320.0);
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // LEWA KOLUMNA: PiP 16:9 + DEDYKOWANY PASEK KAMERY I NAKŁADKI
              SizedBox(
                width: leftWidth,
                child: Column(
                  children: [
                    Expanded(
                      child: Container(
                        decoration: BoxDecoration(
                          color: Colors.black,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.white24, width: 1.2),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Center(
                              child: _buildBroadcastStreamView(
                                context: context,
                                match: match,
                                camera: camera,
                                streamer: streamer,
                                p2p: p2p,
                                isOutdoor: isOutdoor,
                                isPortrait: false,
                                isMiniPreview: true,
                              ),
                            ),
                            Positioned(
                              top: 6,
                              right: 6,
                              child: Tooltip(
                                message: 'Pełny podgląd wideo',
                                child: InkWell(
                                  onTap: () {
                                    HapticFeedback.selectionClick();
                                    setState(() {
                                      _isLandscapeFullScreenPreview = true;
                                    });
                                  },
                                  borderRadius: BorderRadius.circular(16),
                                  child: Container(
                                    padding: const EdgeInsets.all(5),
                                    decoration: BoxDecoration(
                                      color: Colors.black.withValues(alpha: 0.72),
                                      shape: BoxShape.circle,
                                      border: Border.all(color: Colors.white30),
                                    ),
                                    child: const Icon(
                                      Icons.fullscreen_rounded,
                                      size: 16,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: _buildUnifiedCameraQuickStrip(
                        context: context,
                        match: match,
                        camera: camera,
                        streamer: streamer,
                        p2p: p2p,
                        isOutdoor: isOutdoor,
                        compact: true,
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(width: 8),

              // PRAWA KOLUMNA: PEŁNY ZUNIFIKOWANY KOKPIT SĘDZIEGO (100% PARYTETU Z PORTRAIT)
              Expanded(
                child: _buildTactileScorePadWidget(
                  context,
                  match,
                  isOutdoor,
                  isCompactLandscape: true,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildUnifiedLandscapeFullscreenPreview({
    required BuildContext context,
    required MatchProvider match,
    required CameraProvider camera,
    required StreamerProvider streamer,
    required P2PConnectionProvider p2p,
    required bool isOutdoor,
  }) {
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          color: Colors.black87,
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: BoxConstraints(minWidth: constraints.maxWidth),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    InkWell(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() {
                          _isLandscapeFullScreenPreview = false;
                        });
                      },
                      borderRadius: BorderRadius.circular(18),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white12,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: Colors.white30),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.fullscreen_exit,
                              size: 15,
                              color: Colors.white,
                            ),
                            SizedBox(width: 5),
                            Text(
                              'ZAMKNIJ PEŁNY EKRAN',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 10.5,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    MatchTimerPill(
                      formattedDuration: match.formattedMatchDuration,
                      duration: match.matchDuration,
                      isRunning: match.isMatchTimerRunning,
                      onToggle: () => _onToggleMatchTimer(context, match, p2p),
                      onReset: () => _onResetMatchTimer(context, match, p2p),
                      compact: true,
                      isOutdoor: isOutdoor,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: Center(
            child: _buildBroadcastStreamView(
              context: context,
              match: match,
              camera: camera,
              streamer: streamer,
              p2p: p2p,
              isOutdoor: isOutdoor,
              isPortrait: false,
            ),
          ),
        ),
        _buildUnifiedCameraQuickStrip(
          context: context,
          match: match,
          camera: camera,
          streamer: streamer,
          p2p: p2p,
          isOutdoor: isOutdoor,
          compact: true,
        ),
      ],
    );
  }

  // ===========================================================================
  // WIDOK STRUMIENIA WIDEO (16:9 / 9:16) Z TABLICĄ WYNIKÓW OVERLAY I TELEMETRIĄ
  // ===========================================================================
  double _resolveActiveStreamAspectRatio(
    CameraProvider camera,
    P2PConnectionProvider p2p,
    bool isPortrait, {
    Uint8List? remoteFrame,
  }) {
    if (!p2p.isSinglePhoneMode) {
      final frame = remoteFrame ?? p2p.currentVideoFrame;
      if (frame != null) {
        final parsed = CameraFrameConverter.readJpegAspectRatio(frame);
        if (parsed != null && parsed > 0.2 && parsed < 5.0) {
          return parsed;
        }
      }
      return isPortrait ? (9.0 / 16.0) : (16.0 / 9.0);
    }
    if (_showLocalCameraPreview &&
        camera.isCameraInitialized &&
        camera.cameraController != null &&
        camera.cameraController!.value.isInitialized) {
      final previewSize = camera.cameraController!.value.previewSize;
      final double pWidth = previewSize?.width ?? 1920.0;
      final double pHeight = previewSize?.height ?? 1080.0;
      final double sensorLong = pWidth > pHeight ? pWidth : pHeight;
      final double sensorShort = pWidth > pHeight ? pHeight : pWidth;
      return isPortrait ? (sensorShort / sensorLong) : (sensorLong / sensorShort);
    }
    return isPortrait ? (9.0 / 16.0) : (16.0 / 9.0);
  }

  Widget _buildBroadcastStreamView({
    required BuildContext context,
    required MatchProvider match,
    required CameraProvider camera,
    required StreamerProvider streamer,
    required P2PConnectionProvider p2p,
    required bool isOutdoor,
    required bool isPortrait,
    bool isMiniPreview = false,
    double topOffset = 0.0,
  }) {
    final isStreamingLive = p2p.isSinglePhoneMode
        ? (streamer.streamingState == StreamingState.live ||
              streamer.streamingState == StreamingState.connecting ||
              streamer.streamingState == StreamingState.reconnecting)
        : (p2p.isRemoteStreamLive || p2p.isRemoteStreamConnecting);

    return GestureDetector(
      onTap: () {
        if (_isControlsHidden) {
          HapticFeedback.selectionClick();
          setState(() {
            _isControlsHidden = false;
            _selectedNavIndex = 0;
          });
        }
      },
      child: Container(
        key: _broadcastStreamSurfaceKey,
        color: Colors.black,
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Only this isolated program layer is captured; referee controls,
              // LIVE/REC buttons, status HUD and dialogs remain outside it.
              RepaintBoundary(
                key: _programCapture.boundaryKey,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _buildStreamMediaLayer(
                      match,
                      camera,
                      streamer,
                      p2p,
                      isOutdoor,
                      isPortrait,
                    ),
                    // Gdy natywny RootEncoder strumieniuje z własną teksturą OpenGL (Solo)
                    // lub gdy Phone A przesyła klatki z wpaloną sprzętowo tablicą (Dual LIVE),
                    // unikamy podwójnego nakładania tablicy wyników w tym samym kadrze.
                    Positioned.fill(
                      child: ValueListenableBuilder<Uint8List?>(
                        valueListenable: p2p.videoFrameNotifier,
                        builder: (context, remoteFrame, _) {
                          final activeStreamAspectRatio =
                              _resolveActiveStreamAspectRatio(
                                camera,
                                p2p,
                                isPortrait,
                                remoteFrame: remoteFrame,
                              );
                          final bool hasRemoteBurnedLiveFrame =
                              !p2p.isSinglePhoneMode &&
                              p2p.isRemoteStreamLive &&
                              remoteFrame != null &&
                              _showLocalCameraPreview;
                          final bool hasSoloNativeBurnedTexture =
                              isStreamingLive &&
                              p2p.isSinglePhoneMode &&
                              streamer.previewTextureId != null &&
                              _showLocalCameraPreview;
                          return Visibility(
                            visible:
                                streamer.isOverlayVisible &&
                                !hasSoloNativeBurnedTexture &&
                                !hasRemoteBurnedLiveFrame,
                            maintainState: true,
                            maintainAnimation: true,
                            maintainSize: false,
                            child: IgnorePointer(
                              child: ScoreboardOverlay(
                                session: match.session,
                                style: streamer.scoreboardStyle,
                                anchorPosition:
                                    streamer.scoreboardAnchorPosition,
                                targetAspectRatio: activeStreamAspectRatio,
                                isTimeoutActive: match.isTimeoutActive,
                                timeoutSeconds: match.timeoutSecondsRemaining,
                                timeoutTeam: match.timeoutCallingTeam,
                                showServeIndicator: streamer.showServeIndicator,
                                activeSpecialEvent: match.activeSpecialEvent,
                                matchDuration: match.matchDuration,
                                showMatchClock: match.shouldShowScoreboardClock,
                                useThreeLetterAcronyms:
                                    streamer.useThreeLetterAcronyms,
                                topOffset: topOffset,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),

              // Telemetry & mute alert are intentionally outside the encoded program frame.
              if (streamer.isAudioMuted)
                Positioned(
                  top: isMiniPreview ? 6 : 8,
                  left: isMiniPreview ? 6 : 10,
                  child: Semantics(
                    button: true,
                    label: 'Mikrofon wyciszony, dotknij aby przywrócić dźwięk',
                    child: InkWell(
                      onTap: () {
                        HapticFeedback.heavyImpact();
                        _onToggleAudioMute(streamer, p2p);
                      },
                      borderRadius: BorderRadius.circular(14),
                      child: Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: isMiniPreview ? 7 : 10,
                          vertical: isMiniPreview ? 3 : 5,
                        ),
                        decoration: BoxDecoration(
                          color: AppTheme.redLive.withValues(alpha: 0.9),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.75),
                            width: 1,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.55),
                              blurRadius: 6,
                            ),
                          ],
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.mic_off_rounded,
                              color: Colors.white,
                              size: isMiniPreview ? 12 : 14,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              isMiniPreview
                                  ? 'MIC OFF'
                                  : 'MIKROFON WYCISZONY • WŁĄCZ',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: isMiniPreview ? 9 : 10,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 0.3,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

              if (!isMiniPreview && _isControlsHidden)
                Positioned(
                  bottom: 6,
                  left: isPortrait ? 10 : 16,
                  right: isPortrait ? 10 : null,
                  child: _buildStreamStatusAndControlsRow(
                    context,
                    camera,
                    streamer,
                    p2p,
                    isPortrait: isPortrait,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStreamMediaLayer(
    MatchProvider match,
    CameraProvider camera,
    StreamerProvider streamer,
    P2PConnectionProvider p2p,
    bool isOutdoor,
    bool isPortrait,
  ) {
    final bool isStreamingLive =
        streamer.streamingState == StreamingState.live ||
        streamer.streamingState == StreamingState.connecting ||
        streamer.streamingState == StreamingState.reconnecting;
    final isNativeActive =
        isStreamingLive || NativeStreamBurnerBridge().isRecording;
    final int? nativePreviewTexId = streamer.previewTextureId;
    final bool hasLocalCamera =
        camera.isCameraInitialized &&
        camera.cameraController != null &&
        camera.cameraController!.value.isInitialized;

    return Stack(
      fit: StackFit.expand,
      children: [
        // 0. TŁO MAKIETY BOISKA (ZAWSZE ZAMONTOWANE POD SPODEM)
        _buildCourtFallbackStack(match, p2p, isOutdoor),

        // 1. WSPÓŁDZIELONA TEKSTURA OPENGL PODCZAS NADAWANIA RTMP LUB NAGRYWANIA MP4 W TRYBIE SOLO
        if (_showLocalCameraPreview &&
            p2p.isSinglePhoneMode &&
            isNativeActive &&
            nativePreviewTexId != null)
          Container(
            key: const ValueKey('solo_hardware_stream_preview_visibility'),
            color: Colors.black,
            alignment: Alignment.center,
            child: FittedBox(
              fit: BoxFit.contain,
              child: SizedBox(
                width: isPortrait ? 1080.0 : 1920.0,
                height: isPortrait ? 1920.0 : 1080.0,
                child: Texture(
                  key: ValueKey('solo_native_tex_$nativePreviewTexId'),
                  textureId: nativePreviewTexId,
                ),
              ),
            ),
          ),

        // 2. LOKALNA KAMERA W TRYBIE POJEDYNCZEGO TELEFONU PRZED STARTEM RTMP / REC
        if (_showLocalCameraPreview &&
            p2p.isSinglePhoneMode &&
            hasLocalCamera &&
            !isNativeActive)
          Container(
            key: const ValueKey('solo_local_camera_preview_visibility'),
            color: Colors.black,
            alignment: Alignment.center,
            child: SizedBox.expand(
              child: AdaptiveCameraPreview(
                controller: camera.cameraController!,
                isPortrait: isPortrait,
                fit: BoxFit.cover,
              ),
            ),
          ),

        // 3. BEZPRZEWODOWY OBRAZ Z KAMERY PHONE A (TRYB DUAL P2P)
        if (_showLocalCameraPreview && !p2p.isSinglePhoneMode)
          ValueListenableBuilder<Uint8List?>(
            key: const ValueKey('dual_p2p_stream_media_layer'),
            valueListenable: p2p.videoFrameNotifier,
            builder: (context, frame, _) {
              if (frame != null) {
                return Container(
                  color: Colors.black,
                  alignment: Alignment.center,
                  child: SizedBox.expand(
                    child: Image.memory(
                      frame,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                    ),
                  ),
                );
              }
              if (camera.programPreviewFrame != null &&
                  !camera.isCameraInitialized) {
                return FittedBox(
                  fit: BoxFit.cover,
                  child: Image.memory(
                    camera.programPreviewFrame!,
                    gaplessPlayback: true,
                  ),
                );
              }
              return const SizedBox.shrink();
            },
          ),

        // 4. AWARYJNY OBRAZ PROGRAM PREVIEW (GDY KAMERA JEST W TRAKCIE PRZEŁĄCZANIA)
        if (p2p.isSinglePhoneMode &&
            _showLocalCameraPreview &&
            !hasLocalCamera &&
            !(isNativeActive && nativePreviewTexId != null) &&
            camera.programPreviewFrame != null)
          FittedBox(
            fit: BoxFit.contain,
            child: Image.memory(
              camera.programPreviewFrame!,
              gaplessPlayback: true,
            ),
          ),
      ],
    );
  }

  Widget _buildCourtFallbackStack(
    MatchProvider match,
    P2PConnectionProvider p2p,
    bool isOutdoor,
  ) {
    return Stack(
      fit: StackFit.expand,
      children: [
        CustomPaint(
          painter: SportCourtPainter(
            sport: match.session.sport,
            isHighContrast: isOutdoor,
          ),
        ),
        if (p2p.hasStreamTimeout)
          Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 12),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xF0141A26),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppTheme.amberAccent, width: 1.5),
                  boxShadow: const [
                    BoxShadow(
                      color: Colors.black87,
                      blurRadius: 16,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.warning_amber_rounded,
                          color: AppTheme.amberAccent,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            'TIMEOUT STRUMIENIA (${p2p.remoteDeviceName.toUpperCase()})',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w900,
                              color: AppTheme.amberAccent,
                              letterSpacing: 0.5,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Kamera ${p2p.remoteDeviceName} jest połączona, lecz nie przesyła obrazu (>12s).\n'
                      'Sprawdź, czy na telefonie kamery jest włączony podgląd meczu.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 11,
                        color: Colors.white70,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ElevatedButton.icon(
                          onPressed: () {
                            HapticFeedback.selectionClick();
                            _streamTimeoutTimer?.cancel();
                            _streamTimeoutTimer = null;
                            p2p.clearStreamTimeout();
                            p2p.sendSyncState();
                          },
                          icon: const Icon(Icons.refresh, size: 14),
                          label: const Text('PONÓW'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppTheme.amberAccent,
                            foregroundColor: Colors.black,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 6,
                            ),
                            textStyle: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          onPressed: () => _openCameraConnectionModal(context),
                          icon: const Icon(
                            Icons.settings_remote,
                            size: 14,
                            color: AppTheme.cyanAccent,
                          ),
                          label: const Text(
                            'PAROWANIE',
                            style: TextStyle(
                              color: AppTheme.cyanAccent,
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          style: OutlinedButton.styleFrom(
                            side: const BorderSide(color: AppTheme.cyanAccent),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          )
        else
          Center(
            child: Container(
              width: 140,
              height: 90,
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white10, width: 1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Stack(
                children: [
                  Align(
                    alignment: Alignment.topLeft,
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: const BoxDecoration(
                        border: Border(
                          top: BorderSide(color: AppTheme.cyanAccent, width: 2),
                          left: BorderSide(
                            color: AppTheme.cyanAccent,
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment.topRight,
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: const BoxDecoration(
                        border: Border(
                          top: BorderSide(color: AppTheme.cyanAccent, width: 2),
                          right: BorderSide(
                            color: AppTheme.cyanAccent,
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment.bottomLeft,
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: const BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: AppTheme.cyanAccent,
                            width: 2,
                          ),
                          left: BorderSide(
                            color: AppTheme.cyanAccent,
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment.bottomRight,
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: const BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: AppTheme.cyanAccent,
                            width: 2,
                          ),
                          right: BorderSide(
                            color: AppTheme.cyanAccent,
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          match.session.sport.icon,
                          size: 24,
                          color: Colors.white.withValues(alpha: 0.15),
                        ),
                        if (p2p.connectionState ==
                                CameraConnectionState.connected &&
                            !p2p.isSinglePhoneMode) ...[
                          const SizedBox(height: 4),
                          const SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.5,
                              color: AppTheme.cyanAccent,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildStreamStatusAndControlsRow(
    BuildContext context,
    CameraProvider camera,
    StreamerProvider streamer,
    P2PConnectionProvider p2p, {
    bool isPortrait = true,
  }) {
    final bool isStreamingLive =
        streamer.streamingState == StreamingState.live ||
        streamer.streamingState == StreamingState.connecting ||
        streamer.streamingState == StreamingState.reconnecting;
    final String formatBadge = isPortrait
        ? '9:16 (1080×1920)'
        : '16:9 (1920×1080)';

    return Align(
      alignment: isPortrait ? Alignment.bottomCenter : Alignment.bottomLeft,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.75),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // PODPIS STATUSU STRUMIENIA WIDEO I PARAMETRÓW KODERA
              InkWell(
                onTap: () {
                  if (p2p.hasStreamTimeout) {
                    _openCameraConnectionModal(context);
                  } else {
                    _openVideoSettings(context);
                  }
                },
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: (camera.isRecording || isStreamingLive)
                              ? AppTheme.redLive
                              : (p2p.hasStreamTimeout
                                    ? AppTheme.amberAccent
                                    : (p2p.currentVideoFrame != null
                                          ? AppTheme.greenLive
                                          : (p2p.connectionState ==
                                                    CameraConnectionState
                                                        .connected
                                                ? AppTheme.cyanAccent
                                                : Colors.white30))),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        isStreamingLive
                            ? 'LIVE RTMP • $formatBadge • ${streamer.config.fps} FPS'
                            : (isPortrait
                                  ? (p2p.currentVideoFrame != null
                                        ? 'LIVE FEED • ${p2p.remoteDeviceName.toUpperCase()} (${p2p.healthMetrics.latencyMs}ms • P2P)'
                                        : (p2p.hasStreamTimeout
                                              ? 'TIMEOUT STRUMIENIA (${p2p.remoteDeviceName.toUpperCase()})'
                                              : (camera.isCameraInitialized
                                                    ? 'LOKALNA KAMERA ($formatBadge • ${camera.settings.fps.label})'
                                                    : (p2p.connectionState ==
                                                              CameraConnectionState
                                                                  .connected
                                                          ? 'OCZEKIWANIE NA STRUMIEŃ ${p2p.remoteDeviceName.toUpperCase()}...'
                                                          : 'OCZEKIWANIE NA KAMERĘ ${p2p.remoteDeviceName.toUpperCase()}...'))))
                                  : (p2p.currentVideoFrame != null
                                        ? 'P2P ${p2p.healthMetrics.latencyMs}ms'
                                        : (p2p.hasStreamTimeout
                                              ? 'TIMEOUT'
                                              : (camera.isCameraInitialized
                                                    ? 'KAMERA $formatBadge'
                                                    : 'BRAK ŹRÓDŁA')))),
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.5,
                          color: p2p.hasStreamTimeout
                              ? AppTheme.amberAccent
                              : Colors.white70,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        p2p.hasStreamTimeout
                            ? Icons.warning_amber_rounded
                            : Icons.settings,
                        size: 10,
                        color: p2p.hasStreamTimeout
                            ? AppTheme.amberAccent
                            : AppTheme.cyanAccent,
                      ),
                    ],
                  ),
                ),
              ),

              const SizedBox(width: 8),

              // PRZEŁĄCZNIK WIDOKU KAMERA LIVE / MAKIETA (DEBOUNCED & SAFE INIT)
              InkWell(
                onTap: () async {
                  if (_isCameraToggling) return;
                  _isCameraToggling = true;
                  try {
                    final nextPreview = !_showLocalCameraPreview;
                    setState(() {
                      _showLocalCameraPreview = nextPreview;
                    });
                    if (p2p.isSinglePhoneMode) {
                      final isNativeActive =
                          NativeStreamBurnerBridge().isStreaming ||
                          NativeStreamBurnerBridge().isRecording ||
                          isStreamingLive;
                      if (nextPreview &&
                          !camera.isCameraInitialized &&
                          !isNativeActive &&
                          !camera.isSimulationMode) {
                        await camera.initializeCamera();
                      }
                    } else {
                      unawaited(p2p.sendSyncState());
                    }
                  } finally {
                    _isCameraToggling = false;
                  }
                },
                borderRadius: BorderRadius.circular(6),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white10,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: AppTheme.cyanAccent.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _showLocalCameraPreview
                            ? Icons.sports_volleyball
                            : Icons.videocam,
                        size: 11,
                        color: AppTheme.cyanAccent,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        _showLocalCameraPreview ? 'MAKIETA' : 'KAMERA LIVE',
                        style: const TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Timer? _scoreBroadcastDebounce;

  void _debouncedBroadcastScore(BuildContext context, MatchProvider match) {
    _scoreBroadcastDebounce?.cancel();
    _scoreBroadcastDebounce = Timer(const Duration(milliseconds: 80), () {
      if (!mounted) return;
      context.read<P2PConnectionProvider>().broadcastScore(
        match.toScorePayload,
      );
    });
  }

  Widget _buildTactileScorePadWidget(
    BuildContext context,
    MatchProvider match,
    bool isOutdoor, {
    bool isCompactLandscape = false,
  }) {
    return TactileScorePad(
      session: match.session,
      onAddPointA: (pts) {
        match.addPointA(points: pts);
        _debouncedBroadcastScore(context, match);
      },
      onAddPointB: (pts) {
        match.addPointB(points: pts);
        _debouncedBroadcastScore(context, match);
      },
      onSubtractPointA: () {
        match.subtractPointA();
        _debouncedBroadcastScore(context, match);
      },
      onSubtractPointB: () {
        match.subtractPointB();
        _debouncedBroadcastScore(context, match);
      },
      onAddFoulA: () {
        match.addFoulA();
        context.read<P2PConnectionProvider>().broadcastScore(
          match.toScorePayload,
        );
      },
      onAddFoulB: () {
        match.addFoulB();
        context.read<P2PConnectionProvider>().broadcastScore(
          match.toScorePayload,
        );
      },
      onNextPeriod: () {
        match.nextPeriod();
        context.read<P2PConnectionProvider>().broadcastScore(
          match.toScorePayload,
        );
      },
      onIncrementPeriod: () {
        match.incrementSetNumber();
        context.read<P2PConnectionProvider>().broadcastScore(
          match.toScorePayload,
        );
      },
      onDecrementPeriod: () {
        match.decrementSetNumber();
        context.read<P2PConnectionProvider>().broadcastScore(
          match.toScorePayload,
        );
      },
      onUndo: () {
        match.undo();
        context.read<P2PConnectionProvider>().broadcastScore(
          match.toScorePayload,
        );
      },
      onToggleRotation: () {
        match.toggleRotation();
        context.read<P2PConnectionProvider>().broadcastScore(
          match.toScorePayload,
        );
      },
      onRequestTimeoutA: () {
        match.startTimeout(ServingTeam.teamA);
        context.read<P2PConnectionProvider>().broadcastScore(
          match.toScorePayload,
        );
      },
      onRequestTimeoutB: () {
        match.startTimeout(ServingTeam.teamB);
        context.read<P2PConnectionProvider>().broadcastScore(
          match.toScorePayload,
        );
      },
      onRequestSubA: () => match.requestSubstitutionA(),
      onRequestSubB: () => match.requestSubstitutionB(),
      onSpecialTag: (tag) => match.triggerSpecialEvent(tag),
      canUndo: match.canUndo,
      isTimeoutActive: match.isTimeoutActive,
      isOutdoorMode: isOutdoor,
      isCompactLandscape: isCompactLandscape,
      onToggleCollapse: isCompactLandscape
          ? null
          : () {
              HapticFeedback.selectionClick();
              setState(() {
                _isControlsHidden = true;
              });
            },
    );
  }

  Widget _buildFloatingRestoreControlsButton() {
    return Center(
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          setState(() {
            _isControlsHidden = false;
          });
        },
        borderRadius: BorderRadius.circular(25),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
          decoration: BoxDecoration(
            color: Colors.black87,
            borderRadius: BorderRadius.circular(25),
            border: Border.all(color: AppTheme.amberAccent, width: 1.5),
            boxShadow: [
              BoxShadow(
                color: AppTheme.amberAccent.withValues(alpha: 0.35),
                blurRadius: 12,
                spreadRadius: 1,
              ),
            ],
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.sports_volleyball,
                size: 16,
                color: AppTheme.amberAccent,
              ),
              SizedBox(width: 8),
              Text(
                'POKAŻ KOKPIT SĘDZIEGO',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                  color: Colors.white,
                  letterSpacing: 0.6,
                ),
              ),
              SizedBox(width: 4),
              Icon(
                Icons.keyboard_arrow_up_rounded,
                size: 18,
                color: AppTheme.amberAccent,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildVictoryOverlay(MatchProvider match) {
    return Positioned.fill(
      child: Container(
        color: Colors.black87,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.emoji_events,
                color: AppTheme.amberAccent,
                size: 64,
              ),
              const SizedBox(height: 12),
              const Text(
                'KONIEC MECZU!',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w900,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Zwycięzca: ${match.session.matchWinner}',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: AppTheme.cyanAccent,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Wynik końcowy: ${match.session.currentSetPointsA} - ${match.session.currentSetPointsB}',
                style: const TextStyle(fontSize: 14, color: Colors.white70),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildScreenLockOverlay(MatchProvider match) {
    return Positioned.fill(
      child: Container(
        color: Colors.black.withValues(alpha: 0.94),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.lock_rounded,
                color: AppTheme.amberAccent,
                size: 64,
              ),
              const SizedBox(height: 16),
              const Text(
                'TRYB SĘDZIEGO ZABLOKOWANY',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
                  color: Colors.white,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Ochrona przed przypadkowym dotknięciem na słupku / ławce',
                style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
              ),
              const SizedBox(height: 24),
              GestureDetector(
                onLongPressStart: (_) {
                  _unlockHoldController?.forward();
                },
                onLongPressEnd: (_) {
                  if (_unlockHoldController?.isCompleted ?? false) {
                    HapticFeedback.heavyImpact();
                    match.toggleScreenLock();
                  }
                  _unlockHoldController?.reverse();
                },
                child: AnimatedBuilder(
                  animation: _unlockHoldController!,
                  builder: (context, child) {
                    final progress = _unlockHoldController!.value;
                    return Container(
                      width: 220,
                      height: 50,
                      decoration: BoxDecoration(
                        color: AppTheme.surfaceCard,
                        borderRadius: BorderRadius.circular(25),
                        border: Border.all(
                          color: AppTheme.amberAccent,
                          width: 1.5,
                        ),
                      ),
                      child: Stack(
                        alignment: Alignment.centerLeft,
                        children: [
                          Container(
                            width: 220 * progress,
                            decoration: BoxDecoration(
                              color: AppTheme.amberAccent.withValues(
                                alpha: 0.4,
                              ),
                              borderRadius: BorderRadius.circular(25),
                            ),
                          ),
                          const Center(
                            child: Text(
                              'PRZYTRZYMAJ, BY ODBLOKOWAĆ',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openCameraConnectionModal(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      useRootNavigator: true,
      builder: (_) => const CameraConnectionModal(),
    );
  }

  Future<void> _openStreamSettings(BuildContext context) async {
    final shouldStart = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      useRootNavigator: true,
      builder: (_) => const StreamSettingsModal(),
    );
    if (shouldStart == true && context.mounted) {
      final p2p = context.read<P2PConnectionProvider>();
      if (p2p.isSinglePhoneMode) {
        await _onToggleLiveStream(
          context,
          context.read<StreamerProvider>(),
          context.read<MatchProvider>(),
        );
      } else {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            backgroundColor: Color(0xFF00B0FF),
            content: Text(
              'Wysłano konfigurację RTMP i komendę START LIVE do kamery Phone A.',
            ),
            duration: Duration(seconds: 2),
          ),
        );
      }
    }
  }

  void _openVideoSettings(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      useRootNavigator: true,
      builder: (_) => const VideoSettingsModal(),
    );
  }

  void _openScoreboardStudio(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      useRootNavigator: true,
      builder: (_) => const ScoreboardCustomizerModal(),
    );
  }

  Widget _buildBottomModernNavBar(
    BuildContext context,
    StreamerProvider streamer,
    P2PConnectionProvider p2p,
  ) {
    final items = [
      {'label': 'SCORER', 'icon': Icons.sports_score},
      {'label': 'KAMERA', 'icon': Icons.camera_alt_outlined},
      {'label': 'STATS', 'icon': Icons.analytics_outlined},
      {'label': 'WIDEO REC', 'icon': Icons.video_settings},
      {'label': 'STREAM', 'icon': Icons.stream},
      {'label': 'TABLICA', 'icon': Icons.palette_outlined},
    ];

    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: const BoxDecoration(
        color: Color(0xFF090D15),
        border: Border(top: BorderSide(color: Colors.white12)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: List.generate(items.length, (index) {
          final item = items[index];
          final isSelected = _selectedNavIndex == index;

          return Expanded(
            child: InkWell(
              onTap: () {
                HapticFeedback.selectionClick();
                setState(() {
                  _selectedNavIndex = index;
                });

                if (index == 0) {
                  // SCORER - KOKPIT SĘDZIEGO: przywróć pełny panel sterowania punktami
                  setState(() {
                    _selectedNavIndex = 0;
                    _isControlsHidden = false;
                    _isLandscapeFullScreenPreview = false;
                  });
                } else if (index == 1) {
                  // KAMERA / KADR: W obu trybach (Solo oraz Dual) przełącz na pełny podgląd kadru
                  // z minimalistycznymi kontrolkami thumb-zone, BEZ opuszczania ekranu i BEZ
                  // reinicjalizacji kontrolera kamery, co zapobiega zamrażaniu obrazu!
                  setState(() {
                    _selectedNavIndex = 1;
                    _isControlsHidden = true;
                    if (MediaQuery.of(context).orientation ==
                        Orientation.landscape) {
                      _isLandscapeFullScreenPreview = true;
                    }
                  });
                } else if (index == 2) {
                  // STATS
                  context.push(AppRouter.statisticianRoute);
                } else if (index == 3) {
                  // PARAMETRY WIDEO
                  _openVideoSettings(context);
                } else if (index == 4) {
                  // STREAM MODAL
                  _openStreamSettings(context);
                } else if (index == 5) {
                  // SCOREBOARD STUDIO
                  _openScoreboardStudio(context);
                }
              },
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    item['icon'] as IconData,
                    size: 16,
                    color: isSelected ? AppTheme.cyanAccent : Colors.white54,
                  ),
                  const SizedBox(height: 1),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        item['label'] as String,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.3,
                          color: isSelected ? Colors.white : AppTheme.textMuted,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        }),
      ),
    );
  }
}

class SportCourtPainter extends CustomPainter {
  final MatchSport sport;
  final bool isHighContrast;

  SportCourtPainter({
    this.sport = MatchSport.volleyball,
    this.isHighContrast = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final courtPaint = Paint()
      ..color = isHighContrast
          ? const Color(0xFF263A5C)
          : const Color(0xFF16253B)
      ..strokeWidth = isHighContrast ? 2.5 : 1.5
      ..style = PaintingStyle.stroke;

    final accentPaint = Paint()
      ..color = AppTheme.cyanAccent.withValues(
        alpha: isHighContrast ? 0.8 : 0.4,
      )
      ..strokeWidth = isHighContrast ? 3.0 : 2.0
      ..style = PaintingStyle.stroke;

    final linePaint = Paint()
      ..color = isHighContrast ? Colors.white30 : Colors.white12
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    final center = Offset(size.width / 2, size.height / 2);
    final rect = Rect.fromCenter(
      center: center,
      width: size.width * 0.9,
      height: size.height * 0.75,
    );

    // Główny obrys boiska
    canvas.drawRect(rect, courtPaint);

    switch (sport) {
      case MatchSport.volleyball:
      case MatchSport.beachVolleyball:
        // Siatka i linie ataku 3m
        canvas.drawLine(
          Offset(rect.left, center.dy),
          Offset(rect.right, center.dy),
          accentPaint,
        );
        canvas.drawLine(
          Offset(rect.left, center.dy - 40),
          Offset(rect.right, center.dy - 40),
          linePaint,
        );
        canvas.drawLine(
          Offset(rect.left, center.dy + 40),
          Offset(rect.right, center.dy + 40),
          linePaint,
        );
        break;

      case MatchSport.basketball:
        // Linia środkowa, koło środkowe, trumny podkoszowe
        canvas.drawLine(
          Offset(rect.left, center.dy),
          Offset(rect.right, center.dy),
          accentPaint,
        );
        canvas.drawCircle(center, 28, linePaint);
        // Trumny i kosze
        canvas.drawRect(
          Rect.fromCenter(
            center: Offset(center.dx, rect.top + 20),
            width: 60,
            height: 40,
          ),
          linePaint,
        );
        canvas.drawRect(
          Rect.fromCenter(
            center: Offset(center.dx, rect.bottom - 20),
            width: 60,
            height: 40,
          ),
          linePaint,
        );
        break;

      case MatchSport.football:
        // Linia środkowa, koło środkowe, pola karne
        canvas.drawLine(
          Offset(rect.left, center.dy),
          Offset(rect.right, center.dy),
          accentPaint,
        );
        canvas.drawCircle(center, 34, linePaint);
        canvas.drawRect(
          Rect.fromCenter(
            center: Offset(center.dx, rect.top + 25),
            width: 100,
            height: 50,
          ),
          linePaint,
        );
        canvas.drawRect(
          Rect.fromCenter(
            center: Offset(center.dx, rect.bottom - 25),
            width: 100,
            height: 50,
          ),
          linePaint,
        );
        break;

      case MatchSport.generic:
        canvas.drawLine(
          Offset(rect.left, center.dy),
          Offset(rect.right, center.dy),
          accentPaint,
        );
        break;
    }
  }

  @override
  bool shouldRepaint(covariant SportCourtPainter oldDelegate) =>
      oldDelegate.sport != sport ||
      oldDelegate.isHighContrast != isHighContrast;
}
