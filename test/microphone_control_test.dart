import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:volleylive/data/models/p2p_message.dart';
import 'package:volleylive/domain/models/recording_result.dart';
import 'package:volleylive/presentation/providers/streamer_provider.dart';
import 'package:volleylive/presentation/widgets/scorer_unified_controls.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Microphone Control P2P & Provider Tests', () {
    test('CameraControlPayload serializes and deserializes isAudioMuted', () {
      const mutePayload = CameraControlPayload(isAudioMuted: true);
      final map = mutePayload.toMap();
      expect(map['isAudioMuted'], isTrue);

      final parsed = CameraControlPayload.fromMap(map);
      expect(parsed.isAudioMuted, isTrue);

      const unmutePayload = CameraControlPayload(isAudioMuted: false);
      expect(CameraControlPayload.fromMap(unmutePayload.toMap()).isAudioMuted, isFalse);

      const emptyPayload = CameraControlPayload();
      expect(emptyPayload.toMap().containsKey('isAudioMuted'), isFalse);
      expect(CameraControlPayload.fromMap(emptyPayload.toMap()).isAudioMuted, isNull);
    });

    test('PhoneAStatusSyncPayload preserves isAudioMuted state', () {
      const status = PhoneAStatusSyncPayload(
        isRecording: false,
        isStreaming: true,
        isAudioMuted: true,
      );
      final parsed = PhoneAStatusSyncPayload.fromMap(status.toMap());
      expect(parsed.isAudioMuted, isTrue);
    });

    test('StreamerProvider.syncFromPhoneAStatus synchronizes isAudioMuted', () {
      final streamer = StreamerProvider();
      expect(streamer.isAudioMuted, isFalse);

      streamer.syncFromPhoneAStatus(
        const PhoneAStatusSyncPayload(
          isRecording: false,
          isStreaming: true,
          isAudioMuted: true,
        ),
      );
      expect(streamer.isAudioMuted, isTrue);

      streamer.syncFromPhoneAStatus(
        const PhoneAStatusSyncPayload(
          isRecording: false,
          isStreaming: true,
          isAudioMuted: false,
        ),
      );
      expect(streamer.isAudioMuted, isFalse);

      streamer.dispose();
    });

    test('PhoneAStatusSyncPayload preserves zoom and zoom range fields', () {
      const status = PhoneAStatusSyncPayload(
        isRecording: true,
        isStreaming: false,
        zoom: 0.6,
        minZoomLevel: 0.6,
        maxZoomLevel: 10.0,
      );
      final parsed = PhoneAStatusSyncPayload.fromMap(status.toMap());
      expect(parsed.zoom, 0.6);
      expect(parsed.minZoomLevel, 0.6);
      expect(parsed.maxZoomLevel, 10.0);
    });
  });

  group('ScorerCameraQuickStrip Mic Control Widget Tests', () {
    testWidgets('shows MIC when active and MUTE when muted, triggers callback on tap', (tester) async {
      bool tapped = false;

      Widget buildStrip({required bool isMuted}) {
        return MaterialApp(
          home: Scaffold(
            body: ScorerCameraQuickStrip(
              isOverlayVisible: true,
              isAudioMuted: isMuted,
              canFlipCamera: true,
              canToggleTorch: false,
              isTorchOn: false,
              showLocalCameraPreview: true,
              isControlsHidden: false,
              recordingType: RecordingType.programWithScoreboard,
              currentZoom: 1.0,
              showUltraWideZoom: false,
              showTeleZoom: false,
              onToggleOverlay: () {},
              onToggleAudioMute: () => tapped = true,
              onFlipCamera: () {},
              onToggleTorch: () {},
              onCycleRecordingType: () {},
              onSelectZoom: (_) {},
              onTogglePreviewSource: () {},
              onToggleFullscreen: () {},
            ),
          ),
        );
      }

      await tester.pumpWidget(buildStrip(isMuted: false));
      expect(find.byKey(const ValueKey('scorer_mic_mute_pill')), findsOneWidget);
      expect(find.text('MIC'), findsOneWidget);
      expect(find.text('MUTE'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('scorer_mic_mute_pill')));
      await tester.pump();
      expect(tapped, isTrue);

      await tester.pumpWidget(buildStrip(isMuted: true));
      expect(find.text('MUTE'), findsOneWidget);
      expect(find.text('MIC'), findsNothing);
    });
  });
}
