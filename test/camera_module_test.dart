import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:volleylive/core/services/video_storage_service.dart';
import 'package:volleylive/domain/models/camera_config.dart';
import 'package:volleylive/domain/models/connection_state.dart';
import 'package:volleylive/domain/models/match_recording_metadata.dart';
import 'package:volleylive/domain/models/match_session.dart';
import 'package:volleylive/domain/models/recording_result.dart';
import 'package:volleylive/domain/services/recording_service.dart';
import 'package:volleylive/domain/services/video_overlay_burner_service.dart';
import 'package:volleylive/domain/services/video_transport_service.dart';
import 'package:volleylive/presentation/providers/camera_provider.dart';
import 'package:volleylive/presentation/providers/match_provider.dart';
import 'package:volleylive/presentation/providers/p2p_connection_provider.dart';
import 'package:volleylive/presentation/providers/streamer_provider.dart';
import 'package:volleylive/presentation/screens/phone_a_camera/phone_a_camera_screen.dart';
import 'package:volleylive/presentation/screens/settings/video_settings_modal.dart';
import 'package:volleylive/presentation/widgets/camera_controls_overlay.dart';

class FakeLowStorageService extends VideoStorageService {
  @override
  Future<bool> hasSufficientStorageSpace({
    int requiredMegabytes = 100,
    String? subDirectory,
  }) async {
    return false;
  }
}

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
  });

  group('CameraProvider Unit Tests', () {
    late CameraProvider cameraProvider;

    setUp(() {
      cameraProvider = CameraProvider(enableAudioSim: false);
    });

    tearDown(() {
      cameraProvider.dispose();
    });

    test('Initializes with standard broadcast defaults', () {
      expect(cameraProvider.settings.resolution, VideoResolution.res1080p);
      expect(cameraProvider.settings.fps, VideoFps.fps60);
      expect(cameraProvider.settings.bitrateMbps, 8.0);
      expect(cameraProvider.settings.zoom, 1.0);
      expect(cameraProvider.settings.exposureOffset, 0.0);
      expect(cameraProvider.settings.isHudVisible, true);
      expect(cameraProvider.settings.isExposureLocked, false);
      expect(cameraProvider.settings.isFocusLocked, false);
      expect(cameraProvider.settings.storageFolder, 'Movies/CameraMobile4Sport/mecze');
    });

    test('Sets and clamps zoom levels properly', () async {
      await cameraProvider.setZoom(2.5);
      expect(cameraProvider.settings.zoom, 2.5);

      // Clamped to max
      await cameraProvider.setZoom(10.0);
      expect(cameraProvider.settings.zoom, cameraProvider.settings.maxZoomLevel);

      // Clamped to min
      await cameraProvider.setZoom(0.2);
      expect(cameraProvider.settings.zoom, cameraProvider.settings.minZoomLevel);
    });

    test('Syncs remote zoom capabilities and supports ultra-wide zoom (< 1.0)', () async {
      cameraProvider.syncRemoteZoomCapabilities(
        minZoom: 0.6,
        maxZoom: 8.0,
        currentZoom: 1.0,
      );
      expect(cameraProvider.settings.minZoomLevel, 0.6);
      expect(cameraProvider.settings.maxZoomLevel, 8.0);

      await cameraProvider.setLens(CameraLens.ultraWide);
      expect(cameraProvider.settings.zoom, 0.6);
      expect(cameraProvider.settings.lens, CameraLens.ultraWide);

      await cameraProvider.setZoom(2.0);
      expect(cameraProvider.settings.zoom, 2.0);
      expect(cameraProvider.settings.lens, CameraLens.telephoto);

      await cameraProvider.setZoom(0.5);
      expect(cameraProvider.settings.zoom, 0.6);
      expect(cameraProvider.settings.lens, CameraLens.ultraWide);
    });

    test('Sets and clamps exposure offset EV values', () async {
      await cameraProvider.setExposureOffset(1.2);
      expect(cameraProvider.settings.exposureOffset, 1.2);

      await cameraProvider.setExposureOffset(-1.5);
      expect(cameraProvider.settings.exposureOffset, -1.5);

      // Clamping
      await cameraProvider.setExposureOffset(4.0);
      expect(cameraProvider.settings.exposureOffset, cameraProvider.settings.maxExposureOffset);
    });

    test('Handles focus and exposure locking and reset', () async {
      await cameraProvider.toggleExposureLock();
      expect(cameraProvider.settings.isExposureLocked, true);

      await cameraProvider.toggleFocusLock();
      expect(cameraProvider.settings.isFocusLocked, true);

      await cameraProvider.setFocusAndExposurePoint(const Offset(0.5, 0.5));
      expect(cameraProvider.settings.isManualFocusMode, true);
      expect(cameraProvider.settings.focusPoint, const Offset(0.5, 0.5));

      await cameraProvider.resetFocusAndExposure();
      expect(cameraProvider.settings.exposureOffset, 0.0);
      expect(cameraProvider.settings.isExposureLocked, false);
      expect(cameraProvider.settings.isFocusLocked, false);
      expect(cameraProvider.settings.isManualFocusMode, false);
      expect(cameraProvider.settings.focusPoint, isNull);
    });

    test('Toggles HUD visibility for clean viewfinder', () {
      expect(cameraProvider.settings.isHudVisible, true);
      cameraProvider.toggleHudVisibility();
      expect(cameraProvider.settings.isHudVisible, false);
      cameraProvider.toggleHudVisibility();
      expect(cameraProvider.settings.isHudVisible, true);
    });

    test('Updates video resolution, fps and bitrate', () {
      cameraProvider.setResolution(VideoResolution.res4k);
      expect(cameraProvider.settings.resolution, VideoResolution.res4k);

      cameraProvider.setFps(VideoFps.fps30);
      expect(cameraProvider.settings.fps, VideoFps.fps30);

      cameraProvider.setBitrate(12.0);
      expect(cameraProvider.settings.bitrateMbps, 12.0);
    });
  });

  group('Master REC & RecordingService Unit Tests', () {
    test('RecordingService starts, tracks duration, and creates MasterRecordingResult on stop', () async {
      final recordingService = RecordingService();
      expect(recordingService.currentState, RecordingState.idle);

      await recordingService.startMasterRecording(isSimulation: true);
      expect(recordingService.currentState, RecordingState.recording);

      // Symulacja upływu czasu nagrania
      await Future.delayed(const Duration(milliseconds: 1050));
      expect(recordingService.recordedDuration.inSeconds >= 1, isTrue);

      final result = await recordingService.stopRecording();
      expect(recordingService.currentState, RecordingState.saved);
      expect(result, isNotNull);
      expect(result!.filePath, isNotEmpty);
      expect(result.fileSizeBytes, greaterThan(0));
      expect(result.formattedSize, isNotEmpty);
      expect(result.formattedDuration, isNotEmpty);
      expect(result.fileName.contains('RAW_REC_') || result.fileName.contains('MASTER_REC_'), isTrue);
      expect(result.isSimulated, isTrue);
      expect(result.aspectRatioString, equals('16:9'));
      expect(result.isStreamingOptimized, isTrue);

      recordingService.dispose();
    });

    test('RecordingService records 16:9 for landscape and 9:16 for portrait orientation', () async {
      final recordingService = RecordingService();

      // 1. Zapis poziomy (Landscape 16:9) - zoptymalizowany pod streaming
      await recordingService.startMasterRecording(
        isSimulation: true,
        deviceOrientation: DeviceOrientation.landscapeLeft,
      );
      final landscapeResult = await recordingService.stopRecording();
      expect(landscapeResult, isNotNull);
      expect(landscapeResult!.recordedOrientation, equals(RecordedVideoOrientation.landscape));
      expect(landscapeResult.aspectRatioString, equals('16:9'));
      expect(landscapeResult.isStreamingOptimized, isTrue);
      expect(landscapeResult.formattedResolution(1920, 1080), equals('1920x1080 (16:9)'));

      // 2. Zapis pionowy (Portrait 9:16) - zoptymalizowany pod wideo pionowe
      await recordingService.startMasterRecording(
        isSimulation: true,
        deviceOrientation: DeviceOrientation.portraitUp,
      );
      final portraitResult = await recordingService.stopRecording();
      expect(portraitResult, isNotNull);
      expect(portraitResult!.recordedOrientation, equals(RecordedVideoOrientation.portrait));
      expect(portraitResult.aspectRatioString, equals('9:16'));
      expect(portraitResult.isStreamingOptimized, isFalse);
      expect(portraitResult.formattedResolution(1920, 1080), equals('1080x1920 (9:16)'));

      recordingService.dispose();
    });

    test('VideoStorageService ensureInitialDirectoriesCreated creates default application folders', () async {
      final storageService = VideoStorageService();
      await storageService.ensureInitialDirectoriesCreated();

      for (final preset in VideoStorageService.defaultPresets) {
        final dir = await storageService.getMasterRecordingDirectory(preset.relativeSubPath);
        expect(dir.existsSync(), isTrue, reason: 'Katalog ${preset.relativeSubPath} powinien istnieć');
      }
    });

    test('Żelazna zasada WSAD.md: Master REC trwa nieprzerwanie mimo utraty i restartu połączenia P2P', () async {
      final transportService = VideoTransportService();
      final recordingService = RecordingService();
      final cameraProvider = CameraProvider(
        enableAudioSim: false,
        recordingService: recordingService,
        transportService: transportService,
      );

      // Połącz z Phone B
      await cameraProvider.connectToScorer('HOST-888');
      expect(cameraProvider.connectionState, CameraConnectionState.connected);

      // Rozpocznij Master REC
      await cameraProvider.toggleMasterRecording();
      expect(cameraProvider.isRecording, isTrue);
      expect(cameraProvider.recordingState, RecordingState.recording);

      // Zerwij połączenie WebRTC/P2P
      transportService.simulateConnectionDrop();
      expect(cameraProvider.connectionState, CameraConnectionState.reconnecting);

      // Żelazna zasada: Master REC nadal trwa!
      expect(cameraProvider.isRecording, isTrue);
      expect(cameraProvider.recordingState, RecordingState.recording);

      // Całkowite rozłączenie sieci
      await transportService.disconnect();
      expect(cameraProvider.connectionState, CameraConnectionState.disconnected);

      // Master REC nadal trwa!
      expect(cameraProvider.isRecording, isTrue);
      expect(cameraProvider.recordingState, RecordingState.recording);

      // Zakończenie nagrania
      await cameraProvider.toggleMasterRecording();
      expect(cameraProvider.recordingState, RecordingState.saved);
      expect(cameraProvider.lastRecordingResult, isNotNull);

      cameraProvider.dispose();
    });

    test('Zabezpieczenie braku miejsca na dysku: zgłasza błąd i stan failed', () async {
      final recordingService = RecordingService(storageService: FakeLowStorageService());
      final cameraProvider = CameraProvider(
        enableAudioSim: false,
        recordingService: recordingService,
      );

      await cameraProvider.toggleMasterRecording();
      expect(cameraProvider.recordingState, RecordingState.failed);
      expect(cameraProvider.recordingErrorMessage, contains('przestrzeni dyskowej'));

      cameraProvider.dispose();
    });

    test('Pozwala na wielokrotne kolejne nagrywanie wideo w tej samej sesji aplikacji', () async {
      final recordingService = RecordingService();
      final cameraProvider = CameraProvider(
        enableAudioSim: false,
        recordingService: recordingService,
      );

      // --- SESJA 1: Pierwsze nagranie ---
      expect(cameraProvider.recordingState, RecordingState.idle);
      await cameraProvider.toggleMasterRecording();
      expect(cameraProvider.recordingState, RecordingState.recording);
      expect(cameraProvider.isRecording, isTrue);

      await Future.delayed(const Duration(milliseconds: 100));
      await cameraProvider.toggleMasterRecording();
      expect(cameraProvider.recordingState, RecordingState.saved);
      final result1 = cameraProvider.lastRecordingResult;
      expect(result1, isNotNull);
      expect(result1!.filePath, isNotEmpty);

      // Reset stanu po zakończeniu/zamknięciu dialogu (lub automatycznie przed startem kolejnego nagrania)
      cameraProvider.resetRecordingState();
      expect(cameraProvider.recordingState, RecordingState.idle);
      expect(cameraProvider.isRecording, isFalse);

      // --- SESJA 2: Kolejne nagranie w tej samej sesji aplikacji ---
      await cameraProvider.toggleMasterRecording();
      expect(cameraProvider.recordingState, RecordingState.recording);
      expect(cameraProvider.isRecording, isTrue);

      await Future.delayed(const Duration(milliseconds: 100));
      await cameraProvider.toggleMasterRecording();
      expect(cameraProvider.recordingState, RecordingState.saved);
      final result2 = cameraProvider.lastRecordingResult;
      expect(result2, isNotNull);
      expect(result2!.filePath, isNotEmpty);

      // Upewnij się, że oba nagrania utworzyły niezależne pliki
      expect(result1.filePath != result2.filePath, isTrue, reason: 'Pliki kolejnych nagrań powinny mieć unikalne ścieżki i nazwy');

      // --- SESJA 3: Trzecie nagranie bez jawnego wywołania resetRecordingState() (automatyczny reset w toggleMasterRecording) ---
      expect(cameraProvider.recordingState, RecordingState.saved);
      await cameraProvider.toggleMasterRecording();
      expect(cameraProvider.recordingState, RecordingState.recording);
      expect(cameraProvider.isRecording, isTrue);

      await cameraProvider.toggleMasterRecording();
      expect(cameraProvider.recordingState, RecordingState.saved);
      final result3 = cameraProvider.lastRecordingResult;
      expect(result3, isNotNull);
      expect(result3!.filePath != result2.filePath, isTrue);

      cameraProvider.dispose();
    });

    test('VideoOverlayBurnerService builds dynamic timeline filtergraph and burns overlay into MP4', () async {
      final session = MatchSession(
        id: 'test-session',
        createdAt: DateTime.now(),
        pairingCode: 'TEST-01',
        teamA: 'PRO-A',
        teamB: 'PRO-B',
        currentSetNumber: 1,
        currentSetPointsA: 24,
        currentSetPointsB: 23,
        setsA: 1,
        setsB: 0,
        currentServer: ServingTeam.teamA,
      );

      final timeline = [
        const ScoreTimelineEntry(
          offsetMs: 0,
          eventType: 'start',
          setNumber: 1,
          scoreA: 23,
          scoreB: 23,
          setsA: 1,
          setsB: 0,
          servingTeam: 'A',
          eventTag: 'POCZĄTEK',
        ),
        const ScoreTimelineEntry(
          offsetMs: 3000,
          eventType: 'pointAddedA',
          setNumber: 1,
          scoreA: 24,
          scoreB: 23,
          setsA: 1,
          setsB: 0,
          servingTeam: 'A',
          eventTag: 'SET POINT!',
        ),
      ];

      final filtergraph = VideoOverlayBurnerService.buildBurnInFiltergraph(
        timeline: timeline,
        fallbackSession: session,
        totalDuration: const Duration(seconds: 10),
      );

      expect(filtergraph, contains('drawbox'));
      expect(filtergraph, contains('drawtext'));
      expect(filtergraph, contains('PRO-A'));
      expect(filtergraph, contains('PRO-B'));
      expect(filtergraph, contains("enable='between(t\\,0.0\\,3.0)'"));
      expect(filtergraph, contains("enable='between(t\\,3.0\\,10.0)'"));
      expect(filtergraph, contains('SET POINT!'));

      // Test RecordingService in programWithScoreboard mode
      final recordingService = RecordingService();
      await recordingService.startMasterRecording(
        isSimulation: true,
        recordingType: RecordingType.programWithScoreboard,
        initialSession: session,
      );

      recordingService.recordTimelineEvent(
        eventType: 'pointAddedA',
        session: session.copyWith(currentSetPointsA: 25),
        eventTag: 'POINT!',
      );

      final result = await recordingService.stopRecording(finalSession: session);
      expect(result, isNotNull);
      expect(result!.recordingType, equals(RecordingType.programWithScoreboard));
      expect(result.filePath.endsWith('.mp4'), isTrue);

      // Sprawdź brak jakichkolwiek zbędnych plików tymczasowych/duplikatów
      final burnDuplicate = File('${result.filePath}.burned.mp4');
      final tempDuplicate = File('${result.filePath}.temp_burn.mp4');
      expect(burnDuplicate.existsSync(), isFalse, reason: 'Nie może istnieć plik ze słowem burned/burn w nazwie');
      expect(tempDuplicate.existsSync(), isFalse, reason: 'Plik tymczasowy musi zostać usunięty');

      recordingService.dispose();
    });
  });

  group('PhoneACameraScreen Widget Tests', () {
    Widget buildTestApp({CameraProvider? customCamera}) {
      return MultiProvider(
        providers: [
          ChangeNotifierProvider<CameraProvider>(
            create: (_) => customCamera ?? CameraProvider(enableAudioSim: false),
          ),
          ChangeNotifierProvider<MatchProvider>(
            create: (_) => MatchProvider(),
          ),
          ChangeNotifierProvider<StreamerProvider>(
            create: (_) => StreamerProvider(),
          ),
          ChangeNotifierProvider<P2PConnectionProvider>(
            create: (_) => P2PConnectionProvider(),
          ),
        ],
        child: const MaterialApp(
          home: PhoneACameraScreen(),
        ),
      );
    }

    testWidgets('Renders full camera UI with telemetry, controls, and Start button', (tester) async {
      await tester.pumpWidget(buildTestApp());
      await tester.pump(const Duration(milliseconds: 100));

      // Podgląd i HUD
      expect(find.byType(PhoneACameraScreen), findsOneWidget);
      expect(find.textContaining('REC: GOTOWY'), findsOneWidget);
      expect(find.text('START TRANSMISJI'), findsOneWidget);
      expect(find.text('REC'), findsOneWidget);
      expect(find.text('CZYSTY KADR'), findsOneWidget);
      expect(find.text('STATYW'), findsOneWidget);
      expect(find.byType(CameraControlsOverlay), findsOneWidget);
    });

    testWidgets('Toggles HUD clean view mode when clicking CZYSTY KADR and POKAŻ HUD', (tester) async {
      await tester.pumpWidget(buildTestApp());
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('CZYSTY KADR'), findsOneWidget);
      expect(find.text('START TRANSMISJI'), findsOneWidget);

      // Kliknij "CZYSTY KADR"
      await tester.tap(find.text('CZYSTY KADR'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Dolny i górny pasek powinny być ukryte
      expect(find.text('START TRANSMISJI'), findsNothing);
      expect(find.text('POKAŻ HUD'), findsOneWidget);

      // Przywróć HUD
      await tester.tap(find.text('POKAŻ HUD'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('START TRANSMISJI'), findsOneWidget);
      expect(find.text('CZYSTY KADR'), findsOneWidget);
    });

    testWidgets('Opens VideoSettingsModal and adjusts resolution & bitrate', (tester) async {
      await tester.pumpWidget(buildTestApp());
      await tester.pump(const Duration(milliseconds: 100));

      // Kliknij ikonkę parametrów wideo (tune)
      final tuneButton = find.byIcon(Icons.tune);
      expect(tuneButton, findsOneWidget);
      await tester.tap(tuneButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(VideoSettingsModal), findsOneWidget);
      expect(find.text('Konfiguracja Wideo i Transmisji'), findsOneWidget);
      expect(find.text('4K Ultra HD'), findsOneWidget);
      expect(find.text('720p HD'), findsOneWidget);

      // Wybierz 720p
      await tester.tap(find.text('720p HD'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Zastosuj ustawienia
      await tester.ensureVisible(find.text('ZASTOSUJ USTAWIENIA'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('ZASTOSUJ USTAWIENIA'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(VideoSettingsModal), findsNothing);
    });

    testWidgets('Opens VideoSettingsModal and selects custom storage folder preset', (tester) async {
      final camera = CameraProvider(enableAudioSim: false);
      await tester.pumpWidget(buildTestApp(customCamera: camera));
      await tester.pump(const Duration(milliseconds: 100));

      // Kliknij ikonkę parametrów wideo (tune)
      final tuneButton = find.byIcon(Icons.tune);
      expect(tuneButton, findsOneWidget);
      await tester.tap(tuneButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(VideoSettingsModal), findsOneWidget);
      expect(find.text('FOLDER ZAPISU MASTER REC'), findsOneWidget);

      // Kliknij przycisk ZMIEŃ
      await tester.ensureVisible(find.widgetWithText(OutlinedButton, 'ZMIEŃ'));
      await tester.tap(find.widgetWithText(OutlinedButton, 'ZMIEŃ'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Wybór Folderu Zapisu Wideo'), findsOneWidget);
      expect(find.text('Mecze (Domyślny)'), findsOneWidget);
      expect(find.text('Movies/CameraMobile4Sport/mecze'), findsOneWidget);

      // Wybierz preset 'Mecze'
      await tester.tap(find.text('Mecze (Domyślny)'));
      await tester.pump();

      // Kliknij ZASTOSUJ FOLDER
      await tester.ensureVisible(find.text('ZASTOSUJ FOLDER'));
      await tester.tap(find.text('ZASTOSUJ FOLDER'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(camera.settings.storageFolder, equals('Movies/CameraMobile4Sport/mecze'));
    });

    testWidgets('Starts and stops Master REC, displaying completion dialog with file path, size, and duration', (tester) async {
      final camera = CameraProvider(enableAudioSim: false);
      await tester.pumpWidget(buildTestApp(customCamera: camera));
      await tester.pump(const Duration(milliseconds: 100));

      // 1. Stan początkowy
      expect(find.text('REC'), findsOneWidget);

      // 2. Start nagrywania
      await tester.tap(find.text('REC'));
      await tester.pump();
      for (int i = 0; i < 10 && !camera.isRecording; i++) {
        await tester.runAsync(() async {
          await Future.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
      }

      expect(camera.isRecording, isTrue);
      expect(find.text('REC STOP'), findsOneWidget);

      // 3. Zatrzymanie nagrywania
      await tester.tap(find.text('REC STOP'));
      await tester.pump();
      for (int i = 0; i < 20 && camera.recordingState != RecordingState.saved; i++) {
        await tester.runAsync(() async {
          await Future.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
      }
      await tester.pumpAndSettle();

      // 4. Wyświetlenie okna dialogowego z podsumowaniem zapisanego pliku
      expect(find.text('Master REC Zapisany'), findsOneWidget);
      expect(find.text('Plik'), findsOneWidget);
      expect(find.text('Czas nagrania'), findsOneWidget);
      expect(find.text('Rozmiar'), findsOneWidget);
      expect(find.text('Ścieżka zapisu'), findsOneWidget);
      expect(find.text('Format i Proporcje'), findsOneWidget);
      expect(find.textContaining('Format 16:9'), findsOneWidget);

      // 5. Zamknięcie dialogu
      await tester.tap(find.text('ZAMKNIJ'));
      await tester.pumpAndSettle();
      expect(find.text('Master REC Zapisany'), findsNothing);

      // 6. Odznaka w telemetrii pokazuje stan zapisania
      expect(find.textContaining('REC: ZAPISANO'), findsOneWidget);

      // 7. Ponowne kliknięcie w odznakę otwiera podsumowanie
      await tester.tap(find.textContaining('REC: ZAPISANO'));
      await tester.pumpAndSettle();
      expect(find.text('Master REC Zapisany'), findsOneWidget);
    });

    testWidgets('Allows selecting and moving storage folder directly from recording summary dialog', (tester) async {
      // Rozmiar w układzie poziomym (landscape - typowy dla Phone A kamery)
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final camera = CameraProvider(enableAudioSim: false);
      await tester.pumpWidget(buildTestApp(customCamera: camera));
      await tester.pump(const Duration(milliseconds: 100));

      // 1. Rozpocznij i zakończ nagranie
      await tester.tap(find.text('REC'));
      await tester.pump();
      for (int i = 0; i < 10 && !camera.isRecording; i++) {
        await tester.runAsync(() async {
          await Future.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
      }

      expect(find.text('REC STOP'), findsOneWidget);
      await tester.tap(find.text('REC STOP'));
      await tester.pump();
      for (int i = 0; i < 20 && camera.recordingState != RecordingState.saved; i++) {
        await tester.runAsync(() async {
          await Future.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(find.text('Master REC Zapisany'), findsOneWidget);
      expect(find.text('ZMIEŃ FOLDER'), findsOneWidget);

      // 2. Kliknij ZMIEŃ FOLDER
      await tester.tap(find.text('ZMIEŃ FOLDER'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // 3. Sprawdź modal wyboru folderu
      expect(find.text('Wybór Folderu Zapisu Wideo'), findsOneWidget);
      expect(find.text('Treningi'), findsOneWidget);

      // 4. Wybierz preset 'Treningi' (master_rec/treningi)
      await tester.tap(find.text('Treningi'));
      await tester.pump();

      // 5. Zastosuj folder
      await tester.ensureVisible(find.text('ZASTOSUJ FOLDER'));
      await tester.tap(find.text('ZASTOSUJ FOLDER'));
      await tester.pump();
      await tester.pumpAndSettle();

      // 6. Zweryfikuj, że ścieżka w dialogu oraz w cameraProvider została zaktualizowana
      expect(camera.settings.storageFolder, equals('Movies/CameraMobile4Sport/treningi'));
      expect(camera.lastRecordingResult?.displayPath, contains('Movies/CameraMobile4Sport/treningi'));
      expect(find.textContaining('Movies/CameraMobile4Sport/treningi'), findsWidgets);

      // 7. Zamknij dialog
      await tester.tap(find.text('ZAMKNIJ'));
      await tester.pumpAndSettle();
      expect(find.text('Master REC Zapisany'), findsNothing);
    });
  });
}
