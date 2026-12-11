import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:volleylive/core/router/app_router.dart';
import 'package:volleylive/core/services/power_guard_service.dart';
import 'package:volleylive/core/services/wakelock_service.dart';
import 'package:volleylive/core/theme/app_theme.dart';
import 'package:volleylive/data/models/p2p_message.dart';
import 'package:volleylive/domain/models/camera_config.dart';
import 'package:volleylive/domain/models/connection_state.dart';
import 'package:volleylive/domain/models/match_session.dart';
import 'package:volleylive/domain/models/recording_result.dart';
import 'package:volleylive/domain/models/scoreboard_burn_in_state.dart';
import 'package:volleylive/domain/models/streaming_config.dart';
import 'package:volleylive/domain/services/native_stream_burner_bridge.dart';
import 'package:volleylive/presentation/providers/camera_provider.dart';
import 'package:volleylive/presentation/providers/match_provider.dart';
import 'package:volleylive/presentation/providers/p2p_connection_provider.dart';
import 'package:volleylive/presentation/providers/streamer_provider.dart';
import 'package:volleylive/presentation/providers/youtube_broadcast_provider.dart';
import 'package:volleylive/presentation/screens/settings/scoreboard_customizer_modal.dart';
import 'package:volleylive/presentation/screens/settings/stream_settings_modal.dart';
import 'package:volleylive/presentation/screens/settings/video_settings_modal.dart';
import 'package:volleylive/presentation/services/scoreboard_widget_burner.dart';
import 'package:volleylive/presentation/widgets/adaptive_camera_preview.dart';
import 'package:volleylive/presentation/widgets/camera_controls_overlay.dart';
import 'package:volleylive/presentation/widgets/recovery_banner.dart';
import 'package:volleylive/presentation/widgets/recording_summary_dialog.dart';
import 'package:volleylive/presentation/widgets/scoreboard_overlay.dart';
import 'package:volleylive/presentation/widgets/sports_ui_components.dart';
import 'package:volleylive/presentation/widgets/youtube_live_session_banner.dart';

class PhoneACameraScreen extends StatefulWidget {
  const PhoneACameraScreen({super.key});

  @override
  State<PhoneACameraScreen> createState() => _PhoneACameraScreenState();
}

class _PhoneACameraScreenState extends State<PhoneACameraScreen>
    with WidgetsBindingObserver {
  final GlobalKey _scoreboardBurnerKey = GlobalKey();
  late final ScoreboardWidgetBurner _scoreboardBurner;
  double _baseZoom = 1.0;
  Offset? _focusTapPosition;
  bool _isFocusIndicatorVisible = false;
  Timer? _focusIndicatorTimer;

  VoidCallback? _p2pListener;
  VoidCallback? _statusSyncListener;
  StreamSubscription<P2PMessage>? _remoteCommandSub;
  Future<void> _remoteCommandQueue = Future<void>.value();
  Timer? _nativeP2pPreviewTimer;
  bool _isCapturingNativeFrame = false;
  bool _isRestoringCamera = false;
  bool _isTransitioningNativeStream = false;
  StreamingState _lastPhoneAStreamingState = StreamingState.idle;
  String? _lastBurnedSignature;
  String? _lastStatusSyncSignature;
  ScoreUpdatePayload? _lastAppliedScorePayload;
  bool _isBatteryOptIgnored = true;
  bool _dismissedBatteryBanner = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scoreboardBurner = ScoreboardWidgetBurner(boundaryKey: _scoreboardBurnerKey);
    // Phone A (tryb statywu "ustaw i zostaw"): zapobieganie wygaszaniu ekranu i uśpieniu procesu
    WakelockService.enable();
    unawaited(
      PowerGuardService.startBroadcastGuard(
        withCameraMic: true,
        title: 'VolleyLive — Kamera statywowa',
        subtitle: 'Ochrona ciągłości wideo i sterowania P2P podczas meczu',
      ),
    );
    unawaited(_refreshBatteryOptimizationStatus());

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final camera = context.read<CameraProvider>();
      final match = context.read<MatchProvider>();
      final streamer = context.read<StreamerProvider>();
      final p2p = context.read<P2PConnectionProvider>();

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
      final isNativeActive = NativeStreamBurnerBridge().isStreaming ||
          NativeStreamBurnerBridge().isRecording ||
          streamer.streamingState == StreamingState.live ||
          streamer.streamingState == StreamingState.connecting ||
          streamer.streamingState == StreamingState.reconnecting;
      if (!isNativeActive && !camera.isCameraInitialized && !camera.isSimulationMode && !p2p.isSinglePhoneMode) {
        await camera.initializeCamera();
      }
      ScoreboardWidgetBurner.ensureOverlayImageOnDisk(
        session: match.session,
        style: streamer.scoreboardStyle,
      );

      // Automatyczny start transmisji live po sparowaniu urządzenia Phone A
      if (!isNativeActive && (p2p.currentRole == DeviceRole.cameraPhoneA || !p2p.isSinglePhoneMode)) {
        if (!camera.isLiveTransmitting) {
          debugPrint('[PhoneACameraScreen] Auto-starting live transmission for paired scorer...');
          await camera.startLiveTransmission(p2pProvider: p2p);
        }
      }

      // Nasłuch zdalnych komend sterujących z Phone B (Hub Wykonawczy)
      _remoteCommandSub?.cancel();
      _remoteCommandSub = p2p.remoteCommandsStream.listen((msg) {
        if (!mounted) return;
        _remoteCommandQueue = _remoteCommandQueue
            .then(
              (_) => mounted ? _handleRemoteCommand(msg) : Future<void>.value(),
            )
            .catchError((Object e) {
              debugPrint('[PhoneACameraScreen] Queued command error: $e');
            });
      });

      // Zwrotna synchronizacja telemetrii i statusu Phone A -> Phone B
      _lastPhoneAStreamingState = streamer.streamingState;
      _statusSyncListener = () {
        if (!mounted) return;
        final currentStreamState = streamer.streamingState;
        if (_lastPhoneAStreamingState != currentStreamState) {
          _lastPhoneAStreamingState = currentStreamState;
          if (!_isTransitioningNativeStream &&
              (currentStreamState == StreamingState.failed ||
                  currentStreamState == StreamingState.stopped ||
                  currentStreamState == StreamingState.idle) &&
              !NativeStreamBurnerBridge().isStreaming &&
              !NativeStreamBurnerBridge().isRecording &&
              !p2p.isSinglePhoneMode) {
            unawaited(_restoreCameraAfterStreamStop());
          }
        }
        _emitPhoneAStatusSync();
      };
      camera.addListener(_statusSyncListener!);
      streamer.addListener(_statusSyncListener!);

      // Reaktywny nasłuch na wypadek późniejszego nawiązania połączenia przez P2P
      _p2pListener = () {
        if (!mounted) return;
        if (_isTransitioningNativeStream) return;
        final currentP2p = context.read<P2PConnectionProvider>();
        final currentCamera = context.read<CameraProvider>();
        final currentStreamer = context.read<StreamerProvider>();
        final nativeBusy = NativeStreamBurnerBridge().isStreaming ||
            NativeStreamBurnerBridge().isRecording ||
            currentStreamer.streamingState == StreamingState.live ||
            currentStreamer.streamingState == StreamingState.connecting ||
            currentStreamer.streamingState == StreamingState.reconnecting;
        if (!nativeBusy &&
            currentP2p.connectionState == CameraConnectionState.connected &&
            (currentP2p.currentRole == DeviceRole.cameraPhoneA || !currentP2p.isSinglePhoneMode) &&
            !currentCamera.isLiveTransmitting) {
          debugPrint('[PhoneACameraScreen] Dynamic P2P connection detected. Auto-starting live transmission...');
          currentCamera.startLiveTransmission(p2pProvider: currentP2p);
          _emitPhoneAStatusSync(force: true);
        }
      };
      p2p.addListener(_p2pListener!);
      _emitPhoneAStatusSync(force: true);

      // Pętla podglądu P2P podczas aktywnego natywnego streamingu/nagrywania RootEncoder
      // (co 500 ms i w małej rozdzielczości 480px, aby glReadPixels nie dławił wątku OpenGL enkodera)
      _nativeP2pPreviewTimer?.cancel();
      _nativeP2pPreviewTimer = Timer.periodic(const Duration(milliseconds: 500), (_) async {
        if (!mounted || _isCapturingNativeFrame) return;
        final bridge = NativeStreamBurnerBridge();
        if (!bridge.isStreaming && !bridge.isRecording) return;
        final currentStreamer = context.read<StreamerProvider>();
        if (currentStreamer.streamingState == StreamingState.connecting) {
          return;
        }
        final currentP2p = context.read<P2PConnectionProvider>();
        if (currentP2p.isSinglePhoneMode ||
            currentP2p.connectionState != CameraConnectionState.connected) {
          return;
        }
        _isCapturingNativeFrame = true;
        try {
          final jpeg = await bridge.capturePreviewJpeg(quality: 40, maxWidth: 480);
          if (jpeg != null && jpeg.isNotEmpty && mounted) {
            currentP2p.broadcastVideoFrame(jpeg);
          }
        } catch (_) {
        } finally {
          _isCapturingNativeFrame = false;
        }
      });
    });
  }

  Future<void> _refreshBatteryOptimizationStatus() async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    final ignored = await PowerGuardService.isIgnoringBatteryOptimizations();
    if (mounted && ignored != _isBatteryOptIgnored) {
      setState(() {
        _isBatteryOptIgnored = ignored;
      });
    }
    if (mounted) {
      unawaited(context.read<CameraProvider>().refreshDeviceHealth());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state == AppLifecycleState.resumed) {
      WakelockService.enable();
      unawaited(_refreshBatteryOptimizationStatus());
      final camera = context.read<CameraProvider>();
      if (camera.isTripodLocked) {
        unawaited(PowerGuardService.setScreenDimmed(true));
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      final bridge = NativeStreamBurnerBridge();
      final p2p = context.read<P2PConnectionProvider>();
      if (bridge.isStreaming ||
          bridge.isRecording ||
          p2p.connectionState == CameraConnectionState.connected) {
        unawaited(
          PowerGuardService.startBroadcastGuard(
            withCameraMic: true,
            title: 'VolleyLive — Transmisja aktywna w tle',
            subtitle: 'Utrzymywanie kamery, mikrofonu i łączności P2P',
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    WakelockService.disable();
    unawaited(PowerGuardService.setScreenDimmed(false));
    if (!NativeStreamBurnerBridge().isStreaming &&
        !NativeStreamBurnerBridge().isRecording) {
      unawaited(PowerGuardService.stopBroadcastGuard());
    }
    _focusIndicatorTimer?.cancel();
    _nativeP2pPreviewTimer?.cancel();
    _remoteCommandSub?.cancel();
    if (_statusSyncListener != null) {
      try {
        context.read<CameraProvider>().removeListener(_statusSyncListener!);
      } catch (_) {}
      try {
        context.read<StreamerProvider>().removeListener(_statusSyncListener!);
      } catch (_) {}
    }
    if (_p2pListener != null) {
      try {
        context.read<P2PConnectionProvider>().removeListener(_p2pListener!);
      } catch (_) {}
    }
    super.dispose();
  }

  Future<void> _restoreCameraAfterStreamStop() async {
    if (!mounted || _isRestoringCamera || _isTransitioningNativeStream) return;
    _isRestoringCamera = true;
    try {
      final camera = context.read<CameraProvider>();
      final p2p = context.read<P2PConnectionProvider>();
      final streamer = context.read<StreamerProvider>();
      if (p2p.isSinglePhoneMode) return;
      if (NativeStreamBurnerBridge().isStreaming ||
          NativeStreamBurnerBridge().isRecording ||
          streamer.streamingState == StreamingState.live ||
          streamer.streamingState == StreamingState.connecting ||
          streamer.streamingState == StreamingState.reconnecting) {
        return;
      }
      if (!camera.isCameraInitialized && !camera.isSimulationMode) {
        await camera.initializeCamera();
      }
      if (!mounted) return;
      if (!camera.isLiveTransmitting) {
        await camera.startLiveTransmission(p2pProvider: p2p);
      }
      _emitPhoneAStatusSync(force: true);
    } catch (e) {
      debugPrint('[PhoneACameraScreen] _restoreCameraAfterStreamStop error: $e');
    } finally {
      _isRestoringCamera = false;
    }
  }

  void _emitPhoneAStatusSync({bool force = false, String? overrideError}) {
    if (!mounted) return;
    final p2p = context.read<P2PConnectionProvider>();
    if (p2p.isSinglePhoneMode || p2p.connectionState != CameraConnectionState.connected) {
      _lastStatusSyncSignature = null;
      return;
    }
    final camera = context.read<CameraProvider>();
    final streamer = context.read<StreamerProvider>();
    final isRecording = camera.recordingState == RecordingState.recording;
    final isStreaming =
        streamer.streamingState == StreamingState.live ||
        streamer.streamingState == StreamingState.connecting ||
        streamer.streamingState == StreamingState.reconnecting ||
        NativeStreamBurnerBridge().isStreaming;
    final recSec = camera.masterRecDuration.inSeconds;
    final bitrateKbps = streamer.currentBitrateKbps;
    final fps = streamer.currentFps > 0 ? streamer.currentFps : streamer.config.fps;
    final errorMsg = overrideError ??
        (streamer.streamingState == StreamingState.failed
            ? streamer.streamingErrorMessage
            : (camera.recordingState == RecordingState.failed
                ? camera.recordingErrorMessage
                : null));
    final hasStreamKey =
        streamer.config.streamKey.trim().isNotEmpty ||
        streamer.config.credentialReference.isNotEmpty;

    final sig =
        '$isRecording:$isStreaming:${streamer.streamingState.name}:$recSec:$bitrateKbps:$fps:'
        '${streamer.isOverlayVisible}:${streamer.config.serverUrl}:${streamer.config.preset.id}:'
        '${streamer.config.width}x${streamer.config.height}:${streamer.config.isAudioMuted}:'
        '${streamer.config.isLocalProgramRecordingEnabled}:$hasStreamKey:${streamer.maskedStreamKey}:'
        '${camera.settings.zoom.toStringAsFixed(2)}:${camera.settings.minZoomLevel.toStringAsFixed(2)}:'
        '${camera.settings.maxZoomLevel.toStringAsFixed(2)}:${camera.settings.hasUltraWide}:${errorMsg ?? ""}';
    if (!force && _lastStatusSyncSignature == sig) return;
    _lastStatusSyncSignature = sig;

    unawaited(
      p2p.sendPhoneAStatusSync(
        PhoneAStatusSyncPayload(
          isRecording: isRecording,
          isStreaming: isStreaming,
          recordingDurationSeconds: recSec,
          streamBitrateKbps: bitrateKbps,
          streamFps: fps,
          isOverlayVisible: streamer.isOverlayVisible,
          errorMessage: errorMsg,
          batteryLevel: camera.batteryLevel,
          streamingState: streamer.streamingState.name,
          serverUrl: streamer.config.serverUrl,
          presetId: streamer.config.preset.id,
          streamWidth: streamer.config.width,
          streamHeight: streamer.config.height,
          isAudioMuted: streamer.config.isAudioMuted,
          isLocalProgramRecordingEnabled:
              streamer.config.isLocalProgramRecordingEnabled,
          hasStreamKey: hasStreamKey,
          maskedStreamKey: streamer.maskedStreamKey,
          zoom: camera.settings.zoom,
          minZoomLevel: camera.settings.minZoomLevel,
          maxZoomLevel: camera.settings.maxZoomLevel,
          hasUltraWide: camera.settings.hasUltraWide,
        ),
      ),
    );
  }

  Future<void> _handleRemoteCommand(P2PMessage message) async {
    if (!mounted) return;
    final camera = context.read<CameraProvider>();
    final streamer = context.read<StreamerProvider>();
    final match = context.read<MatchProvider>();
    final p2p = context.read<P2PConnectionProvider>();

    try {
      switch (message.type) {
        case P2PMessageType.updateCameraConfig:
          final remoteConfig = CameraSettings.fromMap(message.payload);
          final switchLensDir = message.payload['switchLensDirection'] == true;
          final torchOn = message.payload['torchOn'] as bool?;
          await camera.applyRemoteCameraConfig(
            remoteConfig,
            switchLensDirection: switchLensDir,
            torchOn: torchOn,
            p2pProvider: p2p,
          );
          _emitPhoneAStatusSync(force: true);
          break;

        case P2PMessageType.cameraControl:
          if (message.payload['switchCamera'] == true) {
            await camera.switchCamera();
          }
          if (message.payload['toggleTorch'] == true) {
            await camera.toggleTorch();
          }
          final zoom = (message.payload['zoom'] as num?)?.toDouble();
          if (zoom != null) {
            await camera.setZoom(zoom);
          }
          final exposure = (message.payload['exposureOffset'] as num?)?.toDouble();
          if (exposure != null) {
            await camera.setExposureOffset(exposure);
          }
          final lensStr = message.payload['lens'] as String?;
          if (lensStr != null) {
            final lens = CameraLens.values.firstWhere(
              (l) => l.name == lensStr,
              orElse: () => camera.settings.lens,
            );
            await camera.setLens(lens);
          }
          final isAudioMuted = message.payload['isAudioMuted'] as bool?;
          if (isAudioMuted != null) {
            streamer.toggleAudioMuted(isAudioMuted);
          }
          _emitPhoneAStatusSync(force: true);
          break;

        case P2PMessageType.commandRecording:
        case P2PMessageType.recorderControl:
          final action = (message.payload['action'] as String? ?? 'toggle').toLowerCase();
          if (message.payload['cameraConfig'] is Map) {
            final cfg = CameraSettings.fromMap(
              Map<String, dynamic>.from(message.payload['cameraConfig'] as Map),
            );
            await camera.applyRemoteCameraConfig(cfg, p2pProvider: p2p);
          }
          final folder = message.payload['storageFolder'] as String?;
          if (folder != null && folder.trim().isNotEmpty) {
            await camera.setStorageFolder(folder);
          }
          final recTypeName = message.payload['recordingType'] as String?;
          final resolvedType = recTypeName != null
              ? RecordingType.values.firstWhere(
                  (t) => t.name == recTypeName,
                  orElse: () => RecordingType.programWithScoreboard,
                )
              : camera.recordingType;
          camera.setRecordingType(resolvedType);

          final isCurrentlyRecording = camera.recordingState == RecordingState.recording;
          if ((action == 'start' && !isCurrentlyRecording) ||
              (action == 'stop' && isCurrentlyRecording) ||
              action == 'toggle') {
            if (!mounted) return;
            final currentOrientation =
                MediaQuery.of(context).orientation == Orientation.landscape
                ? DeviceOrientation.landscapeLeft
                : DeviceOrientation.portraitUp;
            await camera.toggleMasterRecording(
              p2pProvider: p2p,
              deviceOrientation: currentOrientation,
              matchSession: match.session,
              recordingType: resolvedType,
              scoreboardStyle: streamer.scoreboardStyle,
            );
          }
          _emitPhoneAStatusSync(force: true);
          break;

        case P2PMessageType.updateStreamConfig:
          var remoteStreamCfg = StreamConfig.fromMap(message.payload);
          if (remoteStreamCfg.streamKey.trim().isEmpty) {
            final existingKey =
                await streamer.config.resolveEffectiveStreamKey();
            if (existingKey.isNotEmpty ||
                streamer.config.credentialReference.isNotEmpty) {
              remoteStreamCfg = remoteStreamCfg.copyWith(
                streamKey: existingKey,
                credentialReference: streamer.config.credentialReference,
              );
            }
          }
          streamer.updateStreamConfig(remoteStreamCfg);
          if (remoteStreamCfg.streamKey.trim().isNotEmpty) {
            await streamer.saveStreamKey(remoteStreamCfg.streamKey.trim());
          }
          _emitPhoneAStatusSync(force: true);
          break;

        case P2PMessageType.commandStream:
          final action = (message.payload['action'] as String? ?? 'toggle').toLowerCase();
          if (message.payload['config'] is Map) {
            var cfg = StreamConfig.fromMap(
              Map<String, dynamic>.from(message.payload['config'] as Map),
            );
            if (cfg.streamKey.trim().isEmpty) {
              final existingKey =
                  await streamer.config.resolveEffectiveStreamKey();
              if (existingKey.isNotEmpty ||
                  streamer.config.credentialReference.isNotEmpty) {
                cfg = cfg.copyWith(
                  streamKey: existingKey,
                  credentialReference: streamer.config.credentialReference,
                );
              }
            }
            streamer.updateStreamConfig(cfg);
            if (cfg.streamKey.trim().isNotEmpty) {
              await streamer.saveStreamKey(cfg.streamKey.trim());
            }
          }

          final isLive =
              streamer.streamingState == StreamingState.live ||
              streamer.streamingState == StreamingState.connecting ||
              streamer.streamingState == StreamingState.reconnecting ||
              NativeStreamBurnerBridge().isStreaming;

          if (!mounted) return;
          final isCameraPortrait =
              MediaQuery.orientationOf(context) == Orientation.portrait;

          if ((action == 'start' && !isLive) || (action == 'toggle' && !isLive)) {
            _isTransitioningNativeStream = true;
            try {
              await streamer.ensurePreviewTextureId();
              await streamer.updateStreamOrientation(isPortrait: isCameraPortrait);
              if (camera.isCameraInitialized) {
                await camera.releaseCameraForExternalStreamer();
              }
              final started = await streamer.toggleLiveStream(
                matchSession: match.session,
                isPortrait: isCameraPortrait,
              );
              if (!started) {
                if (!camera.isCameraInitialized && !camera.isSimulationMode) {
                  await camera.initializeCamera();
                }
                if (!camera.isLiveTransmitting) {
                  await camera.startLiveTransmission(p2pProvider: p2p);
                }
              }
            } finally {
              _isTransitioningNativeStream = false;
            }
          } else if ((action == 'stop' && isLive) || (action == 'toggle' && isLive)) {
            _isTransitioningNativeStream = true;
            try {
              await streamer.toggleLiveStream(
                matchSession: match.session,
                isPortrait: isCameraPortrait,
              );
              if (!camera.isCameraInitialized && !camera.isSimulationMode) {
                await camera.initializeCamera();
              }
              if (!camera.isLiveTransmitting) {
                await camera.startLiveTransmission(p2pProvider: p2p);
              }
            } finally {
              _isTransitioningNativeStream = false;
            }
          }
          _emitPhoneAStatusSync(force: true);
          break;

        case P2PMessageType.updateOverlayConfig:
          final overlayState = ScoreboardBurnInState.fromMap(message.payload);
          final useAcronyms = message.payload['useThreeLetterAcronyms'] as bool?;
          final showServe = message.payload['showServeIndicator'] as bool?;
          final showTimeout = message.payload['showTimeoutCountdown'] as bool?;

          match.updateTeamsInfo(
            teamA: overlayState.teamA,
            teamB: overlayState.teamB,
            teamAShort: overlayState.teamAShort,
            teamBShort: overlayState.teamBShort,
          );
          if (overlayState.colorA != null || overlayState.colorB != null) {
            match.updateTeamColors(
              colorA: overlayState.colorA != null
                  ? Color(overlayState.colorA!)
                  : match.session.teamAColor,
              colorB: overlayState.colorB != null
                  ? Color(overlayState.colorB!)
                  : match.session.teamBColor,
            );
          }
          streamer.applyRemoteOverlayConfig(
            overlayState,
            useThreeLetterAcronyms: useAcronyms,
            showServeIndicator: showServe,
            showTimeoutCountdown: showTimeout,
          );
          unawaited(
            ScoreboardWidgetBurner.ensureOverlayImageOnDisk(
              session: match.session,
              style: streamer.scoreboardStyle,
            ),
          );
          if (!NativeStreamBurnerBridge().isStreaming &&
              !NativeStreamBurnerBridge().isRecording) {
            unawaited(_scoreboardBurner.captureAndPush(force: true));
          }
          _emitPhoneAStatusSync(force: true);
          break;

        default:
          break;
      }
    } catch (e) {
      debugPrint('[PhoneACameraScreen] Error executing remote P2P command ${message.type}: $e');
      _emitPhoneAStatusSync(force: true, overrideError: 'Błąd wykonania komendy zdalnej: $e');
    }
  }

  void _handleTapToFocus(TapUpDetails details, Size screenSize, CameraProvider camera) {
    final localPos = details.localPosition;
    final relativeX = (localPos.dx / screenSize.width).clamp(0.0, 1.0);
    final relativeY = (localPos.dy / screenSize.height).clamp(0.0, 1.0);

    setState(() {
      _focusTapPosition = localPos;
      _isFocusIndicatorVisible = true;
    });

    camera.setFocusAndExposurePoint(Offset(relativeX, relativeY));

    _focusIndicatorTimer?.cancel();
    _focusIndicatorTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) {
        setState(() {
          _isFocusIndicatorVisible = false;
        });
      }
    });
  }

  String _formatDuration(Duration d) {
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    final hours = twoDigits(d.inHours);
    final minutes = twoDigits(d.inMinutes.remainder(60));
    final seconds = twoDigits(d.inSeconds.remainder(60));
    return '$hours:$minutes:$seconds';
  }

  YouTubeBroadcastProvider? _maybeReadYouTube(BuildContext context) {
    try {
      return Provider.of<YouTubeBroadcastProvider>(context, listen: false);
    } on ProviderNotFoundException {
      return null;
    }
  }

  Future<void> _onToggleLiveTransmission(BuildContext context, CameraProvider camera) async {
    final p2p = context.read<P2PConnectionProvider>();
    final streamer = context.read<StreamerProvider>();
    final match = context.read<MatchProvider>();
    final yt = _maybeReadYouTube(context);
    const isPortrait = false; // Wymuszenie orientacji poziomej (16:9 Landscape) dla strumienia RTMP
    final isLive =
        streamer.streamingState == StreamingState.live ||
        streamer.streamingState == StreamingState.connecting ||
        streamer.streamingState == StreamingState.reconnecting;

    if (p2p.isSinglePhoneMode || isLive) {
      _isTransitioningNativeStream = true;
      try {
        if (isLive) {
          await streamer.toggleLiveStream(
            matchSession: match.session,
            isPortrait: isPortrait,
          );
          yt?.markStreamPaused();
          if (!camera.isCameraInitialized && !camera.isSimulationMode) {
            await camera.initializeCamera();
          }
          if (!p2p.isSinglePhoneMode && !camera.isLiveTransmitting) {
            await camera.startLiveTransmission(p2pProvider: p2p);
          }
          return;
        }
        final streamKey = await streamer.config.resolveEffectiveStreamKey();
        if (streamer.config.serverUrl.trim().isEmpty ||
            (streamer.config.requiresStreamKey && streamKey.isEmpty)) {
          if (!context.mounted) return;
          final shouldStart = await showModalBottomSheet<bool>(
            context: context,
            backgroundColor: Colors.transparent,
            isScrollControlled: true,
            useRootNavigator: true,
            builder: (_) => const StreamSettingsModal(),
          );
          if (shouldStart == true && context.mounted) {
            await _onToggleLiveTransmission(context, camera);
          }
          return;
        }
        await streamer.ensurePreviewTextureId();
        await streamer.updateStreamOrientation(isPortrait: isPortrait);
        if (camera.isCameraInitialized) {
          await camera.releaseCameraForExternalStreamer();
        }
        final started = await streamer.toggleLiveStream(
          matchSession: match.session,
          isPortrait: isPortrait,
        );
        if (started) {
          yt?.markStreamStarted();
        } else if (!camera.isCameraInitialized && !camera.isSimulationMode) {
          await camera.initializeCamera();
        }
      } finally {
        _isTransitioningNativeStream = false;
      }
      return;
    }
    await camera.toggleLiveTransmission(p2pProvider: p2p);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: camera.isLiveTransmitting ? const Color(0xFF00B0FF) : Colors.black87,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
        content: Row(
          children: [
            Icon(
              camera.isLiveTransmitting ? Icons.wifi_tethering : Icons.portable_wifi_off,
              color: Colors.white,
              size: 20,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                camera.isLiveTransmitting
                    ? 'TRANSMISJA LIVE AKTYWNA (Telefon Sędziego widzi obraz kamery)'
                    : 'TRANSMISJA LIVE ZATRZYMANA',
                style: const TextStyle(fontSize: 12, color: Colors.white, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _onToggleRecording(BuildContext context, CameraProvider camera) async {
    final wasRecording = camera.recordingState == RecordingState.recording;
    final p2p = context.read<P2PConnectionProvider>();
    final match = context.read<MatchProvider>();
    final streamer = context.read<StreamerProvider>();
    // Pobierz aktualną orientację urządzenia, aby plik MP4 zachował spójność z widokiem kamery
    final currentOrientation = MediaQuery.of(context).orientation == Orientation.landscape
        ? DeviceOrientation.landscapeLeft
        : DeviceOrientation.portraitUp;
    final recordingType = p2p.currentRole == DeviceRole.singlePhoneAllInOne
        ? camera.recordingType
        : RecordingType.rawCamera;
    await camera.toggleMasterRecording(
      p2pProvider: p2p,
      deviceOrientation: currentOrientation,
      matchSession: match.session,
      recordingType: recordingType,
      scoreboardStyle: streamer.scoreboardStyle,
    );
    if (!context.mounted) return;

    if (wasRecording) {
      if (camera.recordingState == RecordingState.saved && camera.lastRecordingResult != null) {
        _showRecordingSummaryDialog(context, camera.lastRecordingResult!);
      } else if (camera.recordingState == RecordingState.failed) {
        _showRecordingErrorNotice(context, camera.recordingErrorMessage ?? 'Nie udało się zapisać pliku wideo Master REC.');
      }
    } else {
      if (camera.recordingState == RecordingState.failed) {
        _showRecordingErrorNotice(context, camera.recordingErrorMessage ?? 'Nie udało się rozpocząć nagrywania.');
      }
    }
  }

  void _showRecordingErrorNotice(BuildContext context, String error) {
    if (error.toLowerCase().contains('przestrzeni') ||
        error.toLowerCase().contains('folderu') ||
        error.toLowerCase().contains('uprawnień')) {
      _showStorageIssueDialog(context, error);
      return;
    }

    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: const Color(0xFFE53935),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
        content: Row(
          children: [
            const Icon(Icons.error_outline, color: Colors.white, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                error,
                style: const TextStyle(fontSize: 12, color: Colors.white, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showStorageIssueDialog(BuildContext context, String errorMessage) {
    final camera = context.read<CameraProvider>();
    final currentFolder = camera.settings.storageFolder;
    final bitrate = camera.settings.bitrateMbps;
    final gbPerHour = (bitrate * 3600) / (8 * 1024);

    showDialog(
      context: context,
      builder: (dialogCtx) {
        return AlertDialog(
          backgroundColor: const Color(0xFF141923),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: const BorderSide(color: Colors.amberAccent, width: 1.5)),
          title: const Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: Colors.amberAccent, size: 26),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Problem z przestrzenią lub folderem',
                  style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  errorMessage,
                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                ),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'AKTUALNE PARAMETRY NAGRANIA',
                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppTheme.cyanAccent),
                      ),
                      const SizedBox(height: 6),
                      Text('• Aktywny folder: $currentFolder', style: const TextStyle(color: Colors.white, fontSize: 11)),
                      Text('• Jakość wideo: ${camera.settings.resolution.label} @ ${camera.settings.fps.label}', style: const TextStyle(color: Colors.white, fontSize: 11)),
                      Text('• Przepustowość: ${bitrate.toStringAsFixed(1)} Mbps (~${gbPerHour.toStringAsFixed(2)} GB / godzinę)', style: const TextStyle(color: Colors.white, fontSize: 11)),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Dlaczego ten komunikat? Na nowszych wersjach systemu Android foldery współdzielone (Movies) mogą wymagać specjalnych uprawnień lub być zablokowane. Pamięć aplikacji (Sandbox) działa zawsze bez ograniczeń.',
                  style: TextStyle(color: AppTheme.textSecondary, fontSize: 11, fontStyle: FontStyle.italic),
                ),
              ],
            ),
          ),
          actionsAlignment: MainAxisAlignment.spaceBetween,
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(),
              child: const Text('ANULUJ', style: TextStyle(color: Colors.white60, fontSize: 12)),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.tune, size: 14, color: AppTheme.cyanAccent),
                  label: const Text('PARAMETRY WIDEO', style: TextStyle(color: AppTheme.cyanAccent, fontSize: 11)),
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: AppTheme.cyanAccent),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  onPressed: () {
                    Navigator.of(dialogCtx).pop();
                    showModalBottomSheet(
                      context: context,
                      backgroundColor: Colors.transparent,
                      isScrollControlled: true,
                      builder: (_) => const VideoSettingsModal(),
                    );
                  },
                ),
                const SizedBox(width: 8),
                ElevatedButton.icon(
                  icon: const Icon(Icons.shield_outlined, size: 14, color: Colors.black),
                  label: const Text('UŻYJ SANDBOX', style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 11)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.amberAccent,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  onPressed: () async {
                    Navigator.of(dialogCtx).pop();
                    await camera.setStorageFolder('master_rec');
                    if (context.mounted) {
                      final p2p = context.read<P2PConnectionProvider>();
                      final orientation = MediaQuery.of(context).orientation == Orientation.landscape
                          ? DeviceOrientation.landscapeLeft
                          : DeviceOrientation.portraitUp;
                      await camera.toggleMasterRecording(p2pProvider: p2p, deviceOrientation: orientation);
                    }
                  },
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  void _showRecordingSummaryDialog(BuildContext context, MasterRecordingResult initialResult) {
    showDialog(
      context: context,
      builder: (ctx) => RecordingSummaryDialog(
        initialResult: initialResult,
        onMoveFolder: (newFolder) async {
          final camera = context.read<CameraProvider>();
          return await camera.moveLastRecording(newFolder);
        },
        onRecordNext: () {
          _onToggleRecording(context, context.read<CameraProvider>());
        },
      ),
    );
  }

  void _showBackgroundRecNotice(BuildContext context, CameraProvider camera) {
    if (camera.recordingState == RecordingState.recording) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: const Color(0xFF10192A),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
          content: Row(
            children: [
              const Icon(Icons.fiber_manual_record, color: AppTheme.redLive, size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Kamera nagrywa Master REC w tle (${_formatDuration(camera.masterRecDuration)}). Możesz swobodnie sędziować lub analizować mecz.',
                  style: const TextStyle(fontSize: 12, color: Colors.white, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        ),
      );
    }
  }

  void _handleSafeExit(BuildContext context, CameraProvider camera) {
    if (camera.recordingState == RecordingState.recording) {
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF161F30),
          title: const Row(
            children: [
              Icon(Icons.fiber_manual_record, color: AppTheme.redLive, size: 18),
              SizedBox(width: 8),
              Text('Nagrywanie w toku', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          content: const Text(
            'Kamera aktualnie nagrywa Master REC. Czy chcesz kontynuować nagrywanie w tle i wyjść, czy zatrzymać nagrywanie?',
            style: TextStyle(color: AppTheme.textSecondary, fontSize: 13),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                await camera.toggleMasterRecording();
                if (ctx.mounted) Navigator.pop(ctx);
                if (context.mounted) {
                  if (context.canPop()) {
                    context.pop();
                  } else {
                    context.go(AppRouter.initialRoute);
                  }
                }
              },
              child: const Text('Zatrzymaj i wyjdź', style: TextStyle(color: AppTheme.redLive)),
            ),
            ElevatedButton(
              onPressed: () {
                Navigator.pop(ctx);
                _showBackgroundRecNotice(context, camera);
                if (context.canPop()) {
                  context.pop();
                } else {
                  context.go(AppRouter.initialRoute);
                }
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.cyanAccent,
                foregroundColor: Colors.black,
              ),
              child: const Text('Kontynuuj w tle'),
            ),
          ],
        ),
      );
    } else {
      if (context.canPop()) {
        context.pop();
      } else {
        context.go(AppRouter.initialRoute);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final camera = context.watch<CameraProvider>();
    final match = context.watch<MatchProvider>();
    final streamer = context.watch<StreamerProvider>();
    final p2p = context.watch<P2PConnectionProvider>();

    // Synchronizuj wynik i stan zegara odebrany po P2P z Phone B jeśli dostępny
    if (p2p.lastReceivedScore != null) {
      final s = p2p.lastReceivedScore!;
      if (!identical(s, _lastAppliedScorePayload)) {
        _lastAppliedScorePayload = s;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          match.syncFromScorePayload(s);
          streamer.updateMatchSession(
            match.session,
            matchClock: match.formattedMatchDuration,
            showMatchClock: match.shouldShowScoreboardClock,
          );
          if (!NativeStreamBurnerBridge().isStreaming &&
              !NativeStreamBurnerBridge().isRecording) {
            _scoreboardBurner.captureAndPush(force: true);
          }
        });
      }
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _handleSafeExit(context, camera);
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isLandscape = constraints.maxWidth > constraints.maxHeight;
          final burnSignature =
              '${match.session.teamA}:${match.session.teamB}:'
              '${match.session.currentSetPointsA}:${match.session.currentSetPointsB}:'
              '${match.session.setsA}:${match.session.setsB}:'
              '${match.session.currentSetNumber}:${match.session.currentServer.name}:'
              '${match.formattedMatchDuration}:${match.shouldShowScoreboardClock}:'
              '${streamer.scoreboardStyle.name}:${streamer.config.anchorPosition.name}:$isLandscape';
          if (_lastBurnedSignature != burnSignature) {
            _lastBurnedSignature = burnSignature;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted &&
                  !NativeStreamBurnerBridge().isStreaming &&
                  !NativeStreamBurnerBridge().isRecording) {
                _scoreboardBurner.captureAndPush();
              }
            });
          }

          return Scaffold(
            backgroundColor: Colors.black,
            body: Stack(
            children: [
              // 1. PEŁNOEKRANOWY PODGLĄD KAMERY (LIVE LUB FALLBACK SIMULATION)
              Positioned.fill(
                child: GestureDetector(
                  onTapUp: (details) => _handleTapToFocus(
                    details,
                    Size(constraints.maxWidth, constraints.maxHeight),
                    camera,
                  ),
                  onScaleStart: (details) {
                    _baseZoom = camera.settings.zoom;
                  },
                  onScaleUpdate: (details) {
                    camera.setZoom(_baseZoom * details.scale);
                  },
                  child: _buildCameraPreviewContent(
                    camera,
                    streamer,
                    isLandscape,
                  ),
                ),
              ),

              // 2. WSKAŹNIK DOTKNIĘCIA DO USTAWIANIA OSTROŚCI (TAP-TO-FOCUS)
              if (_isFocusIndicatorVisible && _focusTapPosition != null)
                FocusTargetIndicator(
                  position: _focusTapPosition!,
                  isLocked: camera.settings.isFocusLocked,
                ),

              // PASEK AKTYWNEJ SESJI YOUTUBE LIVE (KROKI 4 -> 5 -> 6 -> 7)
              Positioned(
                top: MediaQuery.paddingOf(context).top + 58,
                left: 8,
                right: 8,
                child: YouTubeLiveSessionBanner(
                  isStreamLive:
                      streamer.streamingState == StreamingState.live ||
                      streamer.streamingState == StreamingState.connecting ||
                      streamer.streamingState == StreamingState.reconnecting,
                  compact: true,
                  onStartOrResumeStream: () =>
                      _onToggleLiveTransmission(context, camera),
                  onStopStreamOnly: () =>
                      _onToggleLiveTransmission(context, camera),
                ),
              ),

              // DEDYKOWANY WIDGET WYPALANIA DO STRUMIENIA WIDEO (NATIVE STREAM BURNER)
              // Karta tablicy wynikowej o proporcjach ~2.8:1 renderowana do tekstury OpenGL
              Positioned(
                left: 0,
                top: 0,
                child: Opacity(
                  opacity: 0.001,
                  child: IgnorePointer(
                    child: RepaintBoundary(
                      key: _scoreboardBurnerKey,
                      child: ScoreboardOverlay(
                        session: match.session,
                        style: streamer.scoreboardStyle,
                        isStandaloneCard: true,
                        isTimeoutActive: match.isTimeoutActive,
                        timeoutSeconds: match.timeoutSecondsRemaining,
                        timeoutTeam: match.timeoutCallingTeam,
                        showServeIndicator: streamer.showServeIndicator,
                        activeSpecialEvent: match.activeSpecialEvent,
                        matchDuration: match.matchDuration,
                        showMatchClock: match.shouldShowScoreboardClock,
                        useThreeLetterAcronyms: streamer.useThreeLetterAcronyms,
                        animate: false,
                      ),
                    ),
                  ),
                ),
              ),

              // =============================================================
              // WARSTWA 1: TABLICA WYNIKOWA OVERLAY NA ŻYWO (Z DYNAMICZNYM TOP OFFSETEM)
              // =============================================================
              // Gdy aktywna jest natywna tekstura RootEncoder, tablica jest już wypalona
              // w obrazie OpenGL — nie nakładamy drugiego widżetu Fluttera na podgląd.
              if (camera.settings.isHudVisible &&
                  streamer.isOverlayVisible &&
                  !((streamer.streamingState == StreamingState.live ||
                          streamer.streamingState == StreamingState.connecting ||
                          streamer.streamingState == StreamingState.reconnecting ||
                          NativeStreamBurnerBridge().isRecording) &&
                      streamer.previewTextureId != null))
                Positioned.fill(
                  child: IgnorePointer(
                    child: ScoreboardOverlay(
                      session: match.session,
                      style: streamer.scoreboardStyle,
                      anchorPosition: streamer.scoreboardAnchorPosition,
                      targetAspectRatio: _resolveCameraAspectRatio(
                        camera,
                        isLandscape,
                      ),
                      isTimeoutActive: match.isTimeoutActive,
                      timeoutSeconds: match.timeoutSecondsRemaining,
                      timeoutTeam: match.timeoutCallingTeam,
                      showServeIndicator: streamer.showServeIndicator,
                      activeSpecialEvent: match.activeSpecialEvent,
                      matchDuration: match.matchDuration,
                      showMatchClock: match.shouldShowScoreboardClock,
                      useThreeLetterAcronyms: streamer.useThreeLetterAcronyms,
                      topOffset: MediaQuery.paddingOf(context).top +
                          (isLandscape ? 44.0 : 56.0),
                    ),
                  ),
                ),

              // =============================================================
              // WARSTWA 2: ELEMENTY ŚRODKOWEJ STREFY (WATERMARK + KONTROLKI KCIUKA SOLO)
              // =============================================================
              // Dyskretny watermark marki (CameraMobile4Sport • GoGoShawk)
              Positioned(
                bottom: isLandscape ? 58 : 120,
                left: 16,
                child: SafeArea(
                  top: false,
                  bottom: false,
                  child: IgnorePointer(
                    child: Opacity(
                      opacity: 0.82,
                      child: SvgPicture.asset(
                        'assets/icons/camera_overlay_badge.svg',
                        width: isLandscape ? 170 : 150,
                      ),
                    ),
                  ),
                ),
              ),

              // Tryb Solo: Minimalistyczna nakładka HUD punktacji w strefach kciuka
              if (camera.settings.isHudVisible &&
                  (p2p.currentRole == DeviceRole.singlePhoneAllInOne ||
                      camera.connectionState != CameraConnectionState.connected))
                _buildSoloScoreHudOverlay(context, match, isLandscape),

              // =============================================================
              // WARSTWA 3: GŁÓWNY SZKIELET HUD (TOP BAR + BOCZNE KONTROLKI + DOLNE MENU)
              // =============================================================
              // 3A. GÓRNY PAS HUD TELEMETRII (SYSTEM MENU, TRYBY, STATUSY, BITRATE, FPS, BATERIA)
              if (camera.settings.isHudVisible)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    bottom: false,
                    left: true,
                    right: true,
                    child: _buildTopTelemetryBar(camera, isLandscape),
                  ),
                ),

              // 3B. BOCZNY PANEL STEROWANIA KAMERĄ (ZOOM, EV, FOCUS, CZYSTY KADR)
              // Odseparowany bezpiecznymi marginesami pionowymi od Top Bara i Bottom Bara.
              CameraControlsOverlay(
                camera: camera,
                isLandscape: isLandscape,
                topOffset: isLandscape ? 54.0 : 88.0,
                bottomOffset: isLandscape ? 58.0 : 120.0,
              ),

              // 3C. DOLNY PASEK STEROWANIA I PRZYCISKI TRANSMISJI / REC
              if (camera.settings.isHudVisible)
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    top: false,
                    left: true,
                    right: true,
                    child: _buildBottomControlBar(context, camera, streamer, isLandscape),
                  ),
                ),

              // =============================================================
              // WARSTWA 4: BANERY ALARMOWE I INFORMACYJNE (NAJWYŻSZY PRIORYTET WIDOCZNOŚCI)
              // =============================================================
              if (streamer.isAudioMuted)
                Positioned(
                  top: isLandscape ? 48 : 88,
                  left: 16,
                  child: SafeArea(
                    bottom: false,
                    child: InkWell(
                      onTap: () {
                        HapticFeedback.heavyImpact();
                        streamer.toggleAudioMuted(false);
                        _emitPhoneAStatusSync(force: true);
                      },
                      borderRadius: BorderRadius.circular(16),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: AppTheme.redLive.withValues(alpha: 0.9),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.75),
                          ),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.mic_off_rounded,
                              color: Colors.white,
                              size: 14,
                            ),
                            SizedBox(width: 5),
                            Text(
                              'MIKROFON WYCISZONY',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 10,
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

              if (camera.connectionState == CameraConnectionState.reconnecting)
                Positioned(
                  top: isLandscape ? 52 : 88,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    bottom: false,
                    left: true,
                    right: true,
                    child: RecoveryBanner(
                      connectionState: camera.connectionState,
                      isMasterRecordingActive: camera.recordingState == RecordingState.recording,
                      onManualReconnect: () => camera.connectToScorer(camera.pairedHostCode),
                    ),
                  ),
                ),

              if (p2p.isSinglePhoneMode)
                Positioned(
                  top: isLandscape ? 52 : 88,
                  left: 16,
                  right: 16,
                  child: SafeArea(
                    bottom: false,
                    left: true,
                    right: true,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: const Color(0xFF161F2E),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: AppTheme.cyanAccent, width: 1.5),
                        boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 8)],
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.info_outline, color: AppTheme.cyanAccent, size: 20),
                          const SizedBox(width: 10),
                          const Expanded(
                            child: Text(
                              'Aktywny tryb Solo (1 Telefon). Ekran Phone A służy jako nadajnik w trybie Dual.',
                              style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                            ),
                          ),
                          const SizedBox(width: 8),
                          ElevatedButton(
                            onPressed: () => context.go(AppRouter.scorerRoute),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppTheme.cyanAccent,
                              foregroundColor: Colors.black,
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              minimumSize: const Size(0, 32),
                            ),
                            child: const Text('DO SĘDZIEGO', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w900)),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

              if (!_isBatteryOptIgnored && !_dismissedBatteryBanner && !p2p.isSinglePhoneMode)
                Positioned(
                  top: isLandscape ? 52 : 88,
                  left: 16,
                  right: 16,
                  child: SafeArea(
                    bottom: false,
                    left: true,
                    right: true,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1F160A),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: AppTheme.amberAccent, width: 1.3),
                        boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 8)],
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.battery_alert, color: AppTheme.amberAccent, size: 18),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              'Optymalizacja baterii może przerwać 2,5h transmisję. Ustaw „Bez ograniczeń”.',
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
                              minimumSize: const Size(0, 30),
                            ),
                            child: const Text('USTAWIENIA', style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w900)),
                          ),
                          const SizedBox(width: 4),
                          InkWell(
                            onTap: () => setState(() => _dismissedBatteryBanner = true),
                            child: const Padding(
                              padding: EdgeInsets.all(4),
                              child: Icon(Icons.close, color: Colors.white54, size: 16),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

              if (camera.isThermalWarning || camera.isLowBatteryWarning)
                Positioned(
                  bottom: isLandscape ? 68 : 138,
                  left: 16,
                  right: 84,
                  child: SafeArea(
                    top: false,
                    bottom: false,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: AppTheme.redLive.withValues(alpha: 0.9),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            camera.isThermalWarning ? Icons.thermostat : Icons.battery_1_bar,
                            color: Colors.white,
                            size: 16,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              camera.isThermalWarning
                                  ? 'Wysoka temperatura urządzenia (${camera.thermalState}). Włącz tryb STATYW lub zdejmij etui.'
                                  : 'Niski poziom baterii (${camera.batteryLevel}%). Podłącz powerbank do 2,5h transmisji.',
                              style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

              // 8. TRYB STATYWU (OCHRONA PRZED DOTKNIĘCIEM + WYGASZENIE EKRANU OLED)
              if (camera.isTripodLocked)
                Positioned.fill(
                  child: GestureDetector(
                    onLongPress: () => camera.toggleTripodLock(),
                    child: Container(
                      color: Colors.black,
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.lock_outline,
                              color: AppTheme.cyanAccent.withValues(alpha: 0.65),
                              size: 52,
                            ),
                            const SizedBox(height: 14),
                            Text(
                              'TRYB STATYWU AKTYWNY (OLED DIM)\n„USTAW I ZOSTAW”',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: Colors.white.withValues(alpha: 0.72),
                              ),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              streamer.streamingState == StreamingState.live
                                  ? 'LIVE aktywne • P2P: ${camera.connectionState == CameraConnectionState.connected ? "ONLINE" : "OFFLINE"}'
                                  : (camera.recordingState == RecordingState.recording
                                      ? 'Master REC trwa: ${_formatDuration(camera.masterRecDuration)}'
                                      : 'Kamera gotowa do meczu'),
                              style: TextStyle(
                                fontSize: 12.5,
                                color: AppTheme.greenLive.withValues(alpha: 0.8),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Bateria: ${camera.batteryLevel}%${camera.isCharging ? " (ładuje)" : ""} • Temp: ${camera.thermalState}',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: (camera.isThermalWarning || camera.isLowBatteryWarning)
                                    ? AppTheme.amberAccent
                                    : Colors.white38,
                              ),
                            ),
                            const SizedBox(height: 22),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                              decoration: BoxDecoration(
                                color: const Color(0xFF10141C),
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(color: Colors.white12),
                              ),
                              child: const Text(
                                'Przytrzymaj dłużej ekran, aby odblokować i rozjaśnić',
                                style: TextStyle(fontSize: 11, color: Colors.white54),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    ),
  );
}

  double _resolveCameraAspectRatio(CameraProvider camera, bool isLandscape) {
    if (camera.isCameraInitialized &&
        camera.cameraController != null &&
        camera.cameraController!.value.isInitialized) {
      final previewSize = camera.cameraController!.value.previewSize;
      final double pWidth = previewSize?.width ?? 1920.0;
      final double pHeight = previewSize?.height ?? 1080.0;
      final double sensorLong = pWidth > pHeight ? pWidth : pHeight;
      final double sensorShort = pWidth > pHeight ? pHeight : pWidth;
      return isLandscape
          ? (sensorLong / sensorShort)
          : (sensorShort / sensorLong);
    }
    return isLandscape ? (16.0 / 9.0) : (9.0 / 16.0);
  }

  Widget _buildCameraPreviewContent(
    CameraProvider camera,
    StreamerProvider streamer,
    bool isLandscape,
  ) {
    final bool isStreamingLive =
        streamer.streamingState == StreamingState.live ||
        streamer.streamingState == StreamingState.connecting ||
        streamer.streamingState == StreamingState.reconnecting;
    final bool isNativeActive = isStreamingLive || NativeStreamBurnerBridge().isRecording;
    final int? nativePreviewTexId = streamer.previewTextureId;

    if (isNativeActive && nativePreviewTexId != null) {
      final bool streamIsPortrait = streamer.isPortraitStream;
      final double targetWidth = streamIsPortrait ? 1080.0 : 1920.0;
      final double targetHeight = streamIsPortrait ? 1920.0 : 1080.0;
      return Container(
        color: Colors.black,
        alignment: Alignment.center,
        child: AspectRatio(
          aspectRatio: targetWidth / targetHeight,
          child: FittedBox(
            fit: BoxFit.contain,
            child: SizedBox(
              width: targetWidth,
              height: targetHeight,
              child: Texture(
                key: ValueKey('phone_a_native_tex_$nativePreviewTexId'),
                textureId: nativePreviewTexId,
              ),
            ),
          ),
        ),
      );
    }

    if (camera.isCameraInitialized &&
        camera.cameraController != null &&
        camera.cameraController!.value.isInitialized) {
      final controller = camera.cameraController!;
      final previewSize = controller.value.previewSize;

      final double pWidth = previewSize?.width ?? 1920.0;
      final double pHeight = previewSize?.height ?? 1080.0;
      final double sensorLong = pWidth > pHeight ? pWidth : pHeight;
      final double sensorShort = pWidth > pHeight ? pHeight : pWidth;

      final double targetWidth = isLandscape ? sensorLong : sensorShort;
      final double targetHeight = isLandscape ? sensorShort : sensorLong;
      final double targetAspectRatio = targetWidth / targetHeight;

      return Container(
        color: Colors.black,
        alignment: Alignment.center,
        child: AspectRatio(
          aspectRatio: targetAspectRatio,
          child: AdaptiveCameraPreview(
            controller: controller,
            isPortrait: !isLandscape,
            fit: BoxFit.contain,
          ),
        ),
      );
    }

    // Podgląd symulacyjny (dla emulatora, platform desktopowych i testów)
    return Container(
      color: const Color(0xFF161C2A),
      alignment: Alignment.center,
      child: AspectRatio(
        aspectRatio: isLandscape ? (16 / 9) : (9 / 16),
        child: Stack(
          fit: StackFit.expand,
          children: [
            CustomPaint(
              painter: CourtPainter(zoomRatio: camera.settings.zoom),
            ),
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.videocam_outlined,
                    size: 56,
                    color: Colors.white.withValues(alpha: 0.2),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'PODGLĄD TRANSMISJI ${camera.settings.resolution.label.toUpperCase()} ${camera.settings.fps.label}\n${camera.settings.bitrateMbps.toStringAsFixed(1)} Mbps | ZOOM ${camera.settings.zoom.toStringAsFixed(1)}x',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Colors.white.withValues(alpha: 0.35),
                      letterSpacing: 0.5,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopTelemetryBar(CameraProvider camera, bool isLandscape) {
    final isRecording = camera.recordingState == RecordingState.recording;

    if (!isLandscape) {
      // UKŁAD PIONOWY (PORTRAIT) - DWIE ERGONOMICZNE LINIE Z DUŻYMI ELEMENTAMI DOTYKOWYMI
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.black87, Colors.transparent],
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // RZĄD 1: NAWIGACJA, TRYBY I UKRYWANIE KADRU
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                children: [
                  // PRZYCISK MENU GŁÓWNEGO
                  InkWell(
                    onTap: () => _handleSafeExit(context, camera),
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.arrow_back_ios_new, color: Colors.white, size: 12),
                          SizedBox(width: 4),
                          Text(
                            'MENU',
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),

                  // WSKAŹNIK TRYBU DUAL DLA PHONE A
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0C2433),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AppTheme.cyanAccent.withValues(alpha: 0.8), width: 1.2),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const PulseDot(color: AppTheme.cyanAccent, size: 7),
                        const SizedBox(width: 5),
                        const Text(
                          'DUAL: PHONE A (KAMERA STATYW)',
                          style: TextStyle(fontSize: 10, fontWeight: FontWeight.w900, color: AppTheme.cyanAccent),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),

                  // PRZEŁĄCZNIK: SĘDZIA
                  InkWell(
                    onTap: () async {
                      if (!camera.isRecording) {
                        await camera.releaseCameraForExternalStreamer();
                      }
                      if (!mounted) return;
                      _showBackgroundRecNotice(context, camera);
                      context.go(AppRouter.scorerRoute);
                    },
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: AppTheme.amberAccent.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: AppTheme.amberAccent.withValues(alpha: 0.6)),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.sports_volleyball, size: 13, color: AppTheme.amberAccent),
                          SizedBox(width: 4),
                          Text(
                            'SĘDZIA',
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: AppTheme.amberAccent),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),

                  // PRZEŁĄCZNIK: STATYSTYKI
                  InkWell(
                    onTap: () {
                      _showBackgroundRecNotice(context, camera);
                      context.push(AppRouter.statisticianRoute);
                    },
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: const Color(0xFF00E676).withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: const Color(0xFF00E676).withValues(alpha: 0.6)),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.analytics_outlined, size: 13, color: Color(0xFF00E676)),
                          SizedBox(width: 4),
                          Text(
                            'STATYSTYKI',
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: Color(0xFF00E676)),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),

                  // PRZYCISK CZYSTY KADR (UKRYWANIE HUD)
                  InkWell(
                    onTap: () => camera.toggleHudVisibility(),
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.fullscreen, color: Colors.white70, size: 14),
                          SizedBox(width: 4),
                          Text(
                            'KADR',
                            style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white70),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),

            // RZĄD 2: TELEMETRIA, MASTER REC I STATUS
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                children: [
                  // LIVE TRANSMISSION STATUS BADGE
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: camera.isLiveTransmitting
                          ? AppTheme.greenLive.withValues(alpha: 0.25)
                          : Colors.black54,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: camera.isLiveTransmitting ? AppTheme.greenLive : Colors.white24,
                        width: 1,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          camera.isLiveTransmitting ? Icons.wifi_tethering : Icons.portable_wifi_off,
                          color: camera.isLiveTransmitting ? AppTheme.greenLive : Colors.white60,
                          size: 11,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          camera.isLiveTransmitting ? 'LIVE ON' : 'LIVE OFF',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            color: camera.isLiveTransmitting ? AppTheme.greenLive : Colors.white70,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),

                  // MASTER REC STATUS
                  InkWell(
                    onTap: () {
                      if (camera.recordingState == RecordingState.saved && camera.lastRecordingResult != null) {
                        _showRecordingSummaryDialog(context, camera.lastRecordingResult!);
                      } else if (camera.recordingState == RecordingState.failed && camera.recordingErrorMessage != null) {
                        _showRecordingErrorNotice(context, camera.recordingErrorMessage!);
                      }
                    },
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: isRecording
                            ? AppTheme.redLive.withValues(alpha: 0.9)
                            : camera.recordingState == RecordingState.failed
                                ? Colors.red.shade900.withValues(alpha: 0.9)
                                : Colors.black54,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: isRecording
                              ? Colors.white70
                              : camera.recordingState == RecordingState.saved
                                  ? AppTheme.greenLive
                                  : Colors.white24,
                          width: 1,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            camera.recordingState == RecordingState.saved
                                ? Icons.check_circle
                                : camera.recordingState == RecordingState.failed
                                    ? Icons.error_outline
                                    : Icons.fiber_manual_record,
                            color: isRecording
                                ? Colors.white
                                : camera.recordingState == RecordingState.saved
                                    ? AppTheme.greenLive
                                    : camera.recordingState == RecordingState.failed
                                        ? Colors.white
                                        : AppTheme.greenLive,
                            size: 10,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            isRecording
                                ? 'REC: ${_formatDuration(camera.masterRecDuration)}'
                                : camera.recordingState == RecordingState.saved && camera.lastRecordingResult != null
                                    ? 'REC: ZAPISANO (${camera.lastRecordingResult!.formattedSize})'
                                    : camera.recordingState == RecordingState.failed
                                        ? 'REC: BŁĄD'
                                        : 'REC: GOTOWY',
                            style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: Colors.white),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),

                  // PARAMETRY TRANSMISJI I PROPORCJE KADRU
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.black45,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${camera.settings.resolution.label.split(' ').first} | ${camera.settings.fps.label} | ${camera.settings.bitrateMbps.toStringAsFixed(0)}M',
                          style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppTheme.cyanAccent),
                        ),
                        const SizedBox(width: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                          decoration: BoxDecoration(
                            color: Colors.deepPurpleAccent.withValues(alpha: 0.3),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Text(
                            '9:16',
                            style: TextStyle(fontSize: 9, fontWeight: FontWeight.w900, color: Colors.purpleAccent),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),

                  // STATUS POŁĄCZENIA
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    decoration: BoxDecoration(
                      color: camera.connectionState == CameraConnectionState.connected
                          ? AppTheme.cyanAccent.withValues(alpha: 0.2)
                          : AppTheme.amberAccent.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.wifi_tethering,
                          size: 11,
                          color: camera.connectionState == CameraConnectionState.connected
                              ? AppTheme.cyanAccent
                              : AppTheme.amberAccent,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          camera.connectionState == CameraConnectionState.connected
                              ? 'ONLINE'
                              : 'OFFLINE',
                          style: TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                            color: camera.connectionState == CameraConnectionState.connected
                                ? AppTheme.cyanAccent
                                : AppTheme.amberAccent,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),

                  // BATERIA
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        camera.isCharging
                            ? Icons.battery_charging_full
                            : (camera.isLowBatteryWarning ? Icons.battery_alert : Icons.battery_std),
                        color: camera.isLowBatteryWarning ? AppTheme.redLive : AppTheme.greenLive,
                        size: 15,
                      ),
                      const SizedBox(width: 2),
                      Text(
                        '${camera.batteryLevel}%',
                        style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: Colors.white),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    // UKŁAD POZIOMY (LANDSCAPE)
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.black87, Colors.transparent],
        ),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            // PRZYCISK WYJŚCIA DO MENU GŁÓWNEGO
            InkWell(
              onTap: () => _handleSafeExit(context, camera),
              borderRadius: BorderRadius.circular(16),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.white24),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.arrow_back_ios_new, color: Colors.white, size: 12),
                    SizedBox(width: 4),
                    Text(
                      'MENU',
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),

            // SZYBKIE PRZEŁĄCZNIKI TRYBÓW (SĘDZIA / STATYSTYK) + KADR
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0C2433),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AppTheme.cyanAccent.withValues(alpha: 0.8), width: 1.2),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const PulseDot(color: AppTheme.cyanAccent, size: 7),
                      const SizedBox(width: 5),
                      const Text(
                        'DUAL: PHONE A',
                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w900, color: AppTheme.cyanAccent),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                InkWell(
                  onTap: () async {
                    if (!camera.isRecording) {
                      await camera.releaseCameraForExternalStreamer();
                    }
                    if (!mounted) return;
                    _showBackgroundRecNotice(context, camera);
                    context.go(AppRouter.scorerRoute);
                  },
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: AppTheme.amberAccent.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AppTheme.amberAccent.withValues(alpha: 0.6)),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.sports_volleyball, size: 13, color: AppTheme.amberAccent),
                        SizedBox(width: 4),
                        Text(
                          'SĘDZIA',
                          style: TextStyle(fontSize: 10, fontWeight: FontWeight.w900, color: AppTheme.amberAccent),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                InkWell(
                  onTap: () {
                    _showBackgroundRecNotice(context, camera);
                    context.push(AppRouter.statisticianRoute);
                  },
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0xFF00E676).withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: const Color(0xFF00E676).withValues(alpha: 0.6)),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.analytics_outlined, size: 13, color: Color(0xFF00E676)),
                        SizedBox(width: 4),
                        Text(
                          'STATYSTYKI',
                          style: TextStyle(fontSize: 10, fontWeight: FontWeight.w900, color: Color(0xFF00E676)),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                InkWell(
                  onTap: () => camera.toggleHudVisibility(),
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Colors.white24),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.fullscreen, color: Colors.white70, size: 14),
                        SizedBox(width: 4),
                        Text(
                          'CZYSTY KADR',
                          style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white70),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(width: 8),

            // MASTER REC WSKAŹNIK STANU
            InkWell(
              onTap: () {
                if (camera.recordingState == RecordingState.saved && camera.lastRecordingResult != null) {
                  _showRecordingSummaryDialog(context, camera.lastRecordingResult!);
                } else if (camera.recordingState == RecordingState.failed && camera.recordingErrorMessage != null) {
                  _showRecordingErrorNotice(context, camera.recordingErrorMessage!);
                }
              },
              borderRadius: BorderRadius.circular(20),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: isRecording
                      ? AppTheme.redLive.withValues(alpha: 0.9)
                      : camera.recordingState == RecordingState.failed
                          ? Colors.red.shade900.withValues(alpha: 0.9)
                          : Colors.black54,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: isRecording
                        ? Colors.white70
                        : camera.recordingState == RecordingState.saved
                            ? AppTheme.greenLive
                            : Colors.white24,
                    width: 1,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      camera.recordingState == RecordingState.saved
                          ? Icons.check_circle
                          : camera.recordingState == RecordingState.failed
                              ? Icons.error_outline
                              : Icons.fiber_manual_record,
                      color: isRecording
                          ? Colors.white
                          : camera.recordingState == RecordingState.saved
                              ? AppTheme.greenLive
                              : camera.recordingState == RecordingState.failed
                                  ? Colors.white
                                  : AppTheme.greenLive,
                      size: 11,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      isRecording
                          ? 'REC: ${_formatDuration(camera.masterRecDuration)}'
                          : camera.recordingState == RecordingState.saved && camera.lastRecordingResult != null
                              ? 'REC: ZAPISANO (${camera.lastRecordingResult!.formattedSize})'
                              : camera.recordingState == RecordingState.failed
                                  ? 'REC: BŁĄD'
                                  : 'MASTER REC: GOTOWY',
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),

            // PARAMETRY TRANSMISJI I KODOWANIA ORAZ PROPORCJE KADRU
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: Colors.black45,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.white12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${camera.settings.resolution.label.split(' ').first} | ${camera.settings.fps.label} | ${camera.settings.bitrateMbps.toStringAsFixed(0)}M',
                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.cyanAccent),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                    decoration: BoxDecoration(
                      color: AppTheme.cyanAccent.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: AppTheme.cyanAccent.withValues(alpha: 0.4)),
                    ),
                    child: const Text(
                      '16:9 STREAM',
                      style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w900, color: AppTheme.cyanAccent),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),

            // STATUS POŁĄCZENIA Z PHONE B & BATERIA
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                  decoration: BoxDecoration(
                    color: camera.connectionState == CameraConnectionState.connected
                        ? AppTheme.cyanAccent.withValues(alpha: 0.2)
                        : AppTheme.amberAccent.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.wifi_tethering,
                        size: 12,
                        color: camera.connectionState == CameraConnectionState.connected
                            ? AppTheme.cyanAccent
                            : AppTheme.amberAccent,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        camera.connectionState == CameraConnectionState.connected
                            ? 'ONLINE'
                            : 'OFFLINE',
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.bold,
                          color: camera.connectionState == CameraConnectionState.connected
                              ? AppTheme.cyanAccent
                              : AppTheme.amberAccent,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Row(
                  children: [
                    Icon(
                      camera.isCharging
                          ? Icons.battery_charging_full
                          : (camera.isLowBatteryWarning ? Icons.battery_alert : Icons.battery_std),
                      color: camera.isLowBatteryWarning ? AppTheme.redLive : AppTheme.greenLive,
                      size: 16,
                    ),
                    const SizedBox(width: 2),
                    Text(
                      '${camera.batteryLevel}%',
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomControlBar(
    BuildContext context,
    CameraProvider camera,
    StreamerProvider streamer,
    bool isLandscape,
  ) {
    final isRecording = camera.recordingState == RecordingState.recording;
    final isLiveActive = camera.isLiveTransmitting ||
        streamer.streamingState == StreamingState.live ||
        streamer.streamingState == StreamingState.connecting ||
        streamer.streamingState == StreamingState.reconnecting;

    if (!isLandscape) {
      // UKŁAD PIONOWY (PORTRAIT) - DWA RZĘDY: GŁÓWNY PRZYCISK REC (HERO) + KONTROLKI KAMERY
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: const BoxDecoration(
          color: Color(0xEE141923),
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // RZĄD 1: HERO ACTION - GŁÓWNY PRZYCISK NAGRYWANIA + VU METER + MIC MUTE + STATYW
            Row(
              children: [
                _buildVuMeter(camera.audioLevel, isMuted: streamer.isAudioMuted),
                const SizedBox(width: 6),
                _buildMicMuteButton(streamer, height: 48),
                const SizedBox(width: 8),

                // GŁÓWNY PRZYCISK 1: "TRANSMISJA LIVE" (BEZ NAGRYWANIA)
                Expanded(
                  child: InkWell(
                    onTap: () => _onToggleLiveTransmission(context, camera),
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      height: 48,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: isLiveActive
                              ? [const Color(0xFF00E676), const Color(0xFF00B0FF)]
                              : [const Color(0xFF00E5FF), const Color(0xFF0091EA)],
                        ),
                        borderRadius: BorderRadius.circular(16),
                        boxShadow: [
                          BoxShadow(
                            color: (isLiveActive ? AppTheme.greenLive : AppTheme.cyanAccent).withValues(alpha: 0.4),
                            blurRadius: 10,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            isLiveActive ? Icons.wifi_tethering : Icons.cell_tower,
                            color: Colors.black,
                            size: 18,
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              isLiveActive ? 'TRANSMISJA ON' : 'TRANSMISJA',
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w900,
                                color: Colors.black,
                                letterSpacing: 0.2,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),

                // GŁÓWNY PRZYCISK 2: MASTER REC (SPRZĘTOWY ZAPIS MP4)
                InkWell(
                  onTap: () => _onToggleRecording(context, camera),
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    height: 48,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: isRecording ? AppTheme.redLive : const Color(0xFF1E293B),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: isRecording ? Colors.white : AppTheme.redLive,
                        width: 1.5,
                      ),
                      boxShadow: [
                        if (isRecording)
                          BoxShadow(
                            color: AppTheme.redLive.withValues(alpha: 0.5),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isRecording ? Icons.stop_circle : Icons.fiber_manual_record,
                          color: isRecording ? Colors.white : AppTheme.redLive,
                          size: 16,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          isRecording ? 'STOP' : 'REC',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w900,
                            color: isRecording ? Colors.white : AppTheme.redLive,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),

                // PRZYCISK STATYWU (BLOKADA DOTYKU + PRZYCIEMNIENIE EKRANU)
                Tooltip(
                  message: 'Tryb statywu: blokuje dotyk i przyciemnia ekran podczas 2,5h transmisji',
                  child: InkWell(
                    onTap: () => camera.toggleTripodLock(),
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      height: 48,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: camera.isTripodLocked ? AppTheme.cyanAccent.withValues(alpha: 0.2) : AppTheme.surfaceCard,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: AppTheme.cyanAccent.withValues(alpha: camera.isTripodLocked ? 0.9 : 0.4),
                        ),
                      ),
                      child: const Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.brightness_2, size: 16, color: AppTheme.cyanAccent),
                          SizedBox(height: 2),
                          Text(
                            'STATYW',
                            style: TextStyle(fontSize: 8, fontWeight: FontWeight.bold, color: AppTheme.cyanAccent),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),

            // RZĄD 2: SZYBKI WYBÓR OBIEKTYWU + USTAWIENIA MODALNE
            Row(
              children: [
                // Szybki wybór obiektywu
                _buildLensSwitcher(context, camera),
                const Spacer(),

                // USTAWIENIA WIDEO (ROZDZIELCZOŚĆ, BITRATE, FPS)
                _buildQuickIconButton(
                  icon: Icons.tune,
                  color: AppTheme.cyanAccent,
                  tooltip: 'Parametry Wideo i Kodowania',
                  onTap: () => showModalBottomSheet(
                    context: context,
                    backgroundColor: Colors.transparent,
                    isScrollControlled: true,
                    builder: (_) => const VideoSettingsModal(),
                  ),
                ),
                const SizedBox(width: 8),

                // SCOREBOARD STUDIO
                _buildQuickIconButton(
                  icon: Icons.palette_outlined,
                  color: AppTheme.cyanAccent,
                  tooltip: 'Scoreboard Studio',
                  onTap: () => showModalBottomSheet(
                    context: context,
                    backgroundColor: Colors.transparent,
                    isScrollControlled: true,
                    useRootNavigator: true,
                    builder: (_) => const ScoreboardCustomizerModal(),
                  ),
                ),
                const SizedBox(width: 8),

                // KLUCZE RTMP I PLATFORMY
                _buildQuickIconButton(
                  icon: Icons.stream,
                  color: AppTheme.amberAccent,
                  tooltip: 'Klucze RTMP i Platformy',
                  onTap: () => showModalBottomSheet(
                    context: context,
                    backgroundColor: Colors.transparent,
                    isScrollControlled: true,
                    useRootNavigator: true,
                    builder: (_) => const StreamSettingsModal(),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    // UKŁAD POZIOMY (LANDSCAPE)
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      decoration: const BoxDecoration(
        color: Color(0xEE141923),
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Row(
        children: [
          _buildVuMeter(camera.audioLevel, isMuted: streamer.isAudioMuted, height: 44),
          const SizedBox(width: 6),
          _buildMicMuteButton(streamer, height: 44),
          const SizedBox(width: 10),
          _buildLensSwitcher(context, camera),
          const SizedBox(width: 12),

          // GŁÓWNY PRZYCISK 1: "START TRANSMISJI" (BEZ NAGRYWANIA)
          Expanded(
            flex: 3,
            child: InkWell(
              onTap: () => _onToggleLiveTransmission(context, camera),
              borderRadius: BorderRadius.circular(14),
              child: Container(
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: isLiveActive
                        ? [const Color(0xFF00E676), const Color(0xFF00B0FF)]
                        : [const Color(0xFF00E5FF), const Color(0xFF0091EA)],
                  ),
                  borderRadius: BorderRadius.circular(14),
                  boxShadow: [
                    BoxShadow(
                      color: (isLiveActive ? AppTheme.greenLive : AppTheme.cyanAccent).withValues(alpha: 0.35),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        isLiveActive ? Icons.wifi_tethering : Icons.cell_tower,
                        color: Colors.black,
                        size: 18,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        isLiveActive ? 'TRANSMISJA ON' : 'START TRANSMISJI',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.bold,
                          color: Colors.black,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),

          // GŁÓWNY PRZYCISK 2: MASTER REC
          InkWell(
            onTap: () => _onToggleRecording(context, camera),
            borderRadius: BorderRadius.circular(14),
            child: Container(
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: isRecording ? AppTheme.redLive : const Color(0xFF1E293B),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: isRecording ? Colors.white : AppTheme.redLive,
                  width: 1.5,
                ),
                boxShadow: [
                  if (isRecording)
                    BoxShadow(
                      color: AppTheme.redLive.withValues(alpha: 0.5),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isRecording ? Icons.stop_circle : Icons.fiber_manual_record,
                    color: isRecording ? Colors.white : AppTheme.redLive,
                    size: 16,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    isRecording ? 'REC STOP' : 'REC',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w900,
                      color: isRecording ? Colors.white : AppTheme.redLive,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),

          _buildQuickIconButton(
            icon: Icons.tune,
            color: AppTheme.cyanAccent,
            tooltip: 'Parametry Wideo i Kodowania',
            onTap: () => showModalBottomSheet(
              context: context,
              backgroundColor: Colors.transparent,
              isScrollControlled: true,
              useRootNavigator: true,
              builder: (_) => const VideoSettingsModal(),
            ),
          ),
          const SizedBox(width: 6),

          _buildQuickIconButton(
            icon: Icons.palette_outlined,
            color: AppTheme.cyanAccent,
            tooltip: 'Scoreboard Studio',
            onTap: () => showModalBottomSheet(
              context: context,
              backgroundColor: Colors.transparent,
              isScrollControlled: true,
              useRootNavigator: true,
              builder: (_) => const ScoreboardCustomizerModal(),
            ),
          ),
          const SizedBox(width: 6),

          _buildQuickIconButton(
            icon: Icons.stream,
            color: AppTheme.amberAccent,
            tooltip: 'Klucze RTMP i Platformy',
            onTap: () => showModalBottomSheet(
              context: context,
              backgroundColor: Colors.transparent,
              isScrollControlled: true,
              useRootNavigator: true,
              builder: (_) => const StreamSettingsModal(),
            ),
          ),
          const SizedBox(width: 8),

          // PRZYCISK TRYBU STATYWU (BLOKADA DOTYKU + PRZYCIEMNIENIE EKRANU)
          Tooltip(
            message: 'Tryb statywu: blokuje dotyk i przyciemnia ekran podczas 2,5h transmisji',
            child: ElevatedButton.icon(
              onPressed: () => camera.toggleTripodLock(),
              icon: const Icon(Icons.brightness_2, size: 14),
              label: const Text('STATYW', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold)),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.surfaceCard,
                foregroundColor: AppTheme.cyanAccent,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                minimumSize: const Size(60, 36),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Minimalistyczna nakładka HUD dla Trybu Solo (strefy kciuka na krawędziach kadru)
  Widget _buildSoloScoreHudOverlay(
    BuildContext context,
    MatchProvider match,
    bool isLandscape,
  ) {
    final session = match.session;
    return Positioned(
      bottom: isLandscape ? 78 : 148,
      left: 14,
      right: isLandscape ? 82 : 76, // Zostawia miejsce na boczny pasek CameraControlsOverlay po prawej
      child: SafeArea(
        top: false,
        bottom: false,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            // Lewa strefa kciuka: Team A
            _buildSoloThumbZoneCard(
              label: session.teamAShortCode,
              points: session.currentSetPointsA,
              color: session.teamAColor,
              isServing: session.currentServer == ServingTeam.teamA,
              onAddPoint: () {
                HapticFeedback.lightImpact();
                match.addPointA(points: 1);
                _scoreboardBurner.captureAndPush(force: true);
              },
              onSubtractPoint: () {
                HapticFeedback.mediumImpact();
                match.subtractPointA();
                _scoreboardBurner.captureAndPush(force: true);
              },
              onToggleServe: () {
                HapticFeedback.selectionClick();
                match.toggleRotation();
                _scoreboardBurner.captureAndPush(force: true);
              },
            ),

            // Prawa strefa kciuka: Team B
            _buildSoloThumbZoneCard(
              label: session.teamBShortCode,
              points: session.currentSetPointsB,
              color: session.teamBColor,
              isServing: session.currentServer == ServingTeam.teamB,
              onAddPoint: () {
                HapticFeedback.lightImpact();
                match.addPointB(points: 1);
                _scoreboardBurner.captureAndPush(force: true);
              },
              onSubtractPoint: () {
                HapticFeedback.mediumImpact();
                match.subtractPointB();
                _scoreboardBurner.captureAndPush(force: true);
              },
              onToggleServe: () {
                HapticFeedback.selectionClick();
                match.toggleRotation();
                _scoreboardBurner.captureAndPush(force: true);
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSoloThumbZoneCard({
    required String label,
    required int points,
    required Color color,
    required bool isServing,
    required VoidCallback onAddPoint,
    required VoidCallback onSubtractPoint,
    required VoidCallback onToggleServe,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onAddPoint,
      onLongPress: onToggleServe,
      onVerticalDragEnd: (details) {
        final velocity = details.primaryVelocity ?? 0;
        if (velocity < -150) {
          onAddPoint(); // Swipe UP = +1 pkt
        } else if (velocity > 150) {
          onSubtractPoint(); // Swipe DOWN = -1 pkt
        }
      },
      child: Container(
        constraints: const BoxConstraints(minWidth: 74, minHeight: 68),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.52),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isServing ? color : color.withValues(alpha: 0.45),
            width: isServing ? 2.0 : 1.2,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isServing) ...[
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 4),
                ],
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    color: color,
                    letterSpacing: 0.6,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              '$points',
              style: const TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w900,
                color: Colors.white,
                height: 1.05,
              ),
            ),
            const SizedBox(height: 2),
            const Text(
              '▲+1  ▼-1',
              style: TextStyle(
                fontSize: 8,
                fontWeight: FontWeight.bold,
                color: Colors.white54,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQuickIconButton({
    required IconData icon,
    required Color color,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          width: 42,
          height: 38,
          decoration: BoxDecoration(
            color: AppTheme.surfaceCard,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.white12),
          ),
          child: Icon(icon, color: color, size: 20),
        ),
      ),
    );
  }

  Widget _buildMicMuteButton(
    StreamerProvider streamer, {
    double height = 48,
  }) {
    final isMuted = streamer.isAudioMuted;
    return Semantics(
      button: true,
      toggled: isMuted,
      label: isMuted
          ? 'Mikrofon wyciszony, dotknij aby włączyć'
          : 'Mikrofon aktywny, dotknij aby wyciszyć',
      child: Tooltip(
        message: isMuted
            ? 'Mikrofon wyciszony — dotknij, aby przywrócić dźwięk'
            : 'Wycisz mikrofon (np. muzyka na hali)',
        child: InkWell(
          onTap: () {
            HapticFeedback.heavyImpact();
            streamer.toggleAudioMuted(!isMuted);
            _emitPhoneAStatusSync(force: true);
          },
          borderRadius: BorderRadius.circular(14),
          child: Container(
            height: height,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: isMuted
                  ? AppTheme.redLive.withValues(alpha: 0.25)
                  : AppTheme.surfaceCard,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isMuted
                    ? AppTheme.redLive
                    : AppTheme.greenLive.withValues(alpha: 0.55),
                width: isMuted ? 1.5 : 1.0,
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  isMuted ? Icons.mic_off_rounded : Icons.mic_rounded,
                  size: 16,
                  color: isMuted ? AppTheme.redLive : AppTheme.greenLive,
                ),
                const SizedBox(height: 2),
                Text(
                  isMuted ? 'MUTE' : 'MIC',
                  style: TextStyle(
                    fontSize: 8.5,
                    fontWeight: FontWeight.w900,
                    color: isMuted ? AppTheme.redLive : AppTheme.greenLive,
                    letterSpacing: 0.3,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildVuMeter(
    double level, {
    bool isMuted = false,
    double height = 48,
  }) {
    return Container(
      width: 12,
      height: height,
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: isMuted ? AppTheme.redLive.withValues(alpha: 0.7) : Colors.white12,
        ),
      ),
      alignment: Alignment.bottomCenter,
      child: FractionallySizedBox(
        heightFactor: isMuted ? 0.08 : level.clamp(0.1, 1.0),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(4),
            color: isMuted ? AppTheme.redLive.withValues(alpha: 0.75) : null,
            gradient: isMuted
                ? null
                : const LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [
                      AppTheme.greenLive,
                      AppTheme.amberAccent,
                      AppTheme.redLive,
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildLensSwitcher(BuildContext context, CameraProvider camera) {
    final minZoom = camera.settings.minZoomLevel;
    final maxZoom = camera.settings.maxZoomLevel;
    final hasUltraWide = camera.settings.hasUltraWide || minZoom < 1.0;
    final ultraWideValue = minZoom < 1.0 ? minZoom : 0.5;
    final availableLenses = CameraLens.values.where((lens) {
      if (lens == CameraLens.ultraWide) return hasUltraWide;
      if (lens == CameraLens.telephoto) return maxZoom >= 2.0;
      return true;
    }).toList();
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.surfaceCard,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: availableLenses.map((lens) {
          final targetZoom = lens == CameraLens.ultraWide
              ? ultraWideValue
              : lens.zoomRatio;
          final isSelected = camera.settings.lens == lens &&
              (camera.settings.zoom - targetZoom).abs() < 0.2;
          final label = lens == CameraLens.ultraWide
              ? '${ultraWideValue.toStringAsFixed(1)}x'
              : lens == CameraLens.wide
                  ? '1x'
                  : '2x';
          return GestureDetector(
            onTap: () => camera.setLens(lens),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: isSelected ? AppTheme.cyanAccent : Colors.transparent,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: isSelected ? Colors.black : Colors.white70,
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

class CourtPainter extends CustomPainter {
  final double zoomRatio;
  CourtPainter({required this.zoomRatio});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.15)
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;

    final center = Offset(size.width / 2, size.height / 2);
    final width = (size.width * 0.7) * (zoomRatio / 1.0);
    final height = (size.height * 0.5) * (zoomRatio / 1.0);

    final rect = Rect.fromCenter(center: center, width: width, height: height);
    canvas.drawRect(rect, paint);
    // Linia siatki
    canvas.drawLine(Offset(rect.left, center.dy), Offset(rect.right, center.dy), paint..strokeWidth = 3);
  }

  @override
  bool shouldRepaint(covariant CourtPainter oldDelegate) => oldDelegate.zoomRatio != zoomRatio;
}
