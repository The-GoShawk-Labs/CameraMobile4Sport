import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:volleylive/data/models/p2p_message.dart';
import 'package:volleylive/domain/models/connection_state.dart';
import 'package:volleylive/domain/models/match_session.dart';
import 'package:volleylive/domain/models/scoreboard_burn_in_state.dart';
import 'package:volleylive/domain/models/streaming_config.dart';
import 'package:volleylive/presentation/providers/camera_provider.dart';
import 'package:volleylive/presentation/providers/match_provider.dart';
import 'package:volleylive/presentation/providers/p2p_connection_provider.dart';
import 'package:volleylive/presentation/providers/streamer_provider.dart';
import 'package:volleylive/presentation/screens/phone_a_camera/phone_a_camera_screen.dart';
import 'package:volleylive/presentation/screens/phone_b_scorer/phone_b_scorer_screen.dart';
import 'package:volleylive/presentation/widgets/camera_controls_overlay.dart';
import 'package:volleylive/presentation/widgets/scoreboard_overlay.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bridgeChannel = MethodChannel(
    'com.goshawk.volleylive/live_stream_bridge',
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Match Timer & Streaming Synchronization Tests', () {
    test('MatchProvider starts stopped and only runs when toggled manually, syncing to StreamerProvider and native bridge', () async {
      final receivedBridgeMaps = <Map<String, dynamic>>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(bridgeChannel, (call) async {
            if (call.method == 'updateScoreboardData') {
              receivedBridgeMaps.add(
                Map<String, dynamic>.from(call.arguments as Map),
              );
            }
            return true;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(bridgeChannel, null);
      });

      final match = MatchProvider();
      final streamer = StreamerProvider();
      addTearDown(() {
        match.dispose();
        streamer.dispose();
      });

      streamer.attachMatchProvider(
        match.scoreEventsStream,
        currentSession: match.session,
        sessionStream: match.sessionStream,
        matchClockStream: match.matchClockStream,
        initialMatchClock: match.formattedMatchDuration,
      );

      // Must NOT auto-start
      expect(match.isMatchTimerRunning, isFalse);
      expect(match.formattedMatchDuration, '00:00');
      expect(streamer.lastMatchClock, '00:00');

      // User starts match timer manually
      match.toggleMatchTimer();
      expect(match.isMatchTimerRunning, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 1150));

      expect(match.matchDuration.inSeconds, greaterThanOrEqualTo(1));
      expect(match.formattedMatchDuration, isNot('00:00'));
      expect(streamer.lastMatchClock, equals(match.formattedMatchDuration));
      expect(receivedBridgeMaps, isNotEmpty);
      expect(
        receivedBridgeMaps.last['matchClock'],
        equals(match.formattedMatchDuration),
      );

      // User pauses and resets match timer
      match.toggleMatchTimer();
      expect(match.isMatchTimerRunning, isFalse);

      match.resetMatchTimer();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(match.formattedMatchDuration, '00:00');
      expect(streamer.lastMatchClock, '00:00');
      expect(receivedBridgeMaps.last['matchClock'], '00:00');
    });

    test('Dual mode P2P ScoreUpdatePayload serializes and syncs match clock from Phone B to Phone A', () async {
      final phoneB = MatchProvider();
      final phoneA = MatchProvider();
      addTearDown(() {
        phoneB.dispose();
        phoneA.dispose();
      });

      phoneB.toggleMatchTimer();
      await Future<void>.delayed(const Duration(milliseconds: 1150));

      final payload = phoneB.toScorePayload;
      expect(payload.isMatchTimerRunning, isTrue);
      expect(payload.matchElapsedSeconds, greaterThanOrEqualTo(1));
      expect(payload.matchClock, equals(phoneB.formattedMatchDuration));

      // Roundtrip through P2P map serialization
      final restored = ScoreUpdatePayload.fromMap(payload.toMap());
      expect(restored.isMatchTimerRunning, isTrue);
      expect(restored.matchElapsedSeconds, equals(payload.matchElapsedSeconds));
      expect(restored.matchClock, equals(payload.matchClock));

      // Phone A receives P2P score update and starts ticking locally
      phoneA.syncFromScorePayload(restored);
      expect(phoneA.isMatchTimerRunning, isTrue);
      expect(phoneA.matchDuration.inSeconds, greaterThanOrEqualTo(1));

      // Phone B pauses and resets -> Phone A pauses and resets to 00:00
      phoneB.toggleMatchTimer();
      phoneB.resetMatchTimer();
      final resetPayload = ScoreUpdatePayload.fromMap(
        phoneB.toScorePayload.toMap(),
      );
      phoneA.syncFromScorePayload(resetPayload);
      expect(phoneA.isMatchTimerRunning, isFalse);
      expect(phoneA.formattedMatchDuration, '00:00');
    });
  });

  group('PhoneBScorerScreen Unified Parity & Multi-Resolution Layout Tests', () {
    Widget buildHarness({
      required MatchProvider match,
      required P2PConnectionProvider p2p,
      TextScaler textScaler = TextScaler.noScaling,
    }) {
      return MultiProvider(
        providers: [
          ChangeNotifierProvider<MatchProvider>.value(value: match),
          ChangeNotifierProvider(create: (_) => StreamerProvider()),
          ChangeNotifierProvider(create: (_) => CameraProvider()),
          ChangeNotifierProvider<P2PConnectionProvider>.value(value: p2p),
        ],
        child: MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(textScaler: textScaler),
            child: const PhoneBScorerScreen(),
          ),
        ),
      );
    }

    final deviceProfiles = <({String name, Size logicalSize, double dpr})>[
      // Small smartphone
      (name: 'Small Portrait (360x640)', logicalSize: const Size(360, 640), dpr: 2.0),
      (name: 'Small Landscape (640x360)', logicalSize: const Size(640, 360), dpr: 2.0),
      // Standard smartphone
      (name: 'Standard Portrait (390x844)', logicalSize: const Size(390, 844), dpr: 3.0),
      (name: 'Standard Landscape (844x390)', logicalSize: const Size(844, 390), dpr: 3.0),
      // Samsung Galaxy A55 5G (1080x2340 px, DPR 2.625 -> 412x892 dp)
      (name: 'Samsung Galaxy A55 Portrait (1080x2340 @ 2.625x)', logicalSize: const Size(412, 892), dpr: 2.625),
      (name: 'Samsung Galaxy A55 Landscape (2340x1080 @ 2.625x)', logicalSize: const Size(892, 412), dpr: 2.625),
      // realme 12 Pro+ 5G (1080x2412 px, DPR 3.0 -> 360x804 dp & DPR 2.625 -> 412x919 dp)
      (name: 'realme 12 Pro+ 5G Portrait (1080x2412 @ 3.0x)', logicalSize: const Size(360, 804), dpr: 3.0),
      (name: 'realme 12 Pro+ 5G Landscape (2412x1080 @ 3.0x)', logicalSize: const Size(804, 360), dpr: 3.0),
      (name: 'realme 12 Pro+ 5G Portrait (1080x2412 @ 2.625x)', logicalSize: const Size(412, 919), dpr: 2.625),
      (name: 'realme 12 Pro+ 5G Landscape (2412x1080 @ 2.625x)', logicalSize: const Size(919, 412), dpr: 2.625),
    ];

    for (final profile in deviceProfiles) {
      testWidgets('Zero overflow & full control parity on ${profile.name}', (
        tester,
      ) async {
        tester.view.devicePixelRatio = profile.dpr;
        tester.view.physicalSize = Size(
          profile.logicalSize.width * profile.dpr,
          profile.logicalSize.height * profile.dpr,
        );
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final match = MatchProvider();
        final p2p = P2PConnectionProvider()
          ..selectRole(DeviceRole.singlePhoneAllInOne);
        addTearDown(() {
          match.dispose();
          p2p.dispose();
        });

        await tester.pumpWidget(buildHarness(match: match, p2p: p2p));
        await tester.pump(const Duration(milliseconds: 200));

        // Zero RenderFlex overflow or layout exceptions
        expect(tester.takeException(), isNull);

        // Core broadcast + timer + scoring parity controls present in BOTH Portrait & Landscape
        expect(find.text('MENU'), findsOneWidget);
        expect(find.text('START LIVE'), findsOneWidget);
        expect(find.text('START REC'), findsOneWidget);
        expect(find.byKey(const Key('match_timer_pill')), findsOneWidget);
        expect(find.byKey(const Key('match_timer_toggle_btn')), findsOneWidget);
        expect(find.text('00:00'), findsWidgets);
        expect(find.text('SET 1'), findsWidgets);
        expect(find.text('ROTACJA'), findsOneWidget);
        expect(find.text('UNDO'), findsOneWidget);
        expect(find.text('TO:'), findsNWidgets(2));
        expect(find.text('SUB: 0/6'), findsNWidgets(2));
        expect(find.textContaining('HIGHLIGHT'), findsOneWidget);
        expect(find.text('OVERLAY'), findsOneWidget);

        // Manual timer toggle works from UI button
        expect(match.isMatchTimerRunning, isFalse);
        await tester.tap(find.byKey(const Key('match_timer_toggle_btn')));
        await tester.pump();
        expect(match.isMatchTimerRunning, isTrue);
        await tester.tap(find.byKey(const Key('match_timer_toggle_btn')));
        await tester.pump();
        expect(match.isMatchTimerRunning, isFalse);
      });
    }

    testWidgets('Basketball multi-point controls & fouls appear in BOTH Portrait and Landscape without overflow', (
      tester,
    ) async {
      for (final size in [const Size(412, 892), const Size(892, 412)]) {
        tester.view.devicePixelRatio = 2.625;
        tester.view.physicalSize = Size(size.width * 2.625, size.height * 2.625);

        final match = MatchProvider();
        match.startNewMatch(
          teamA: 'LAKERS',
          teamB: 'BULLS',
          sport: MatchSport.basketball,
        );
        final p2p = P2PConnectionProvider()
          ..selectRole(DeviceRole.singlePhoneAllInOne);

        await tester.pumpWidget(buildHarness(match: match, p2p: p2p));
        await tester.pump(const Duration(milliseconds: 200));

        expect(tester.takeException(), isNull);
        expect(find.text('+1'), findsNWidgets(2));
        expect(find.text('+2'), findsNWidgets(2));
        expect(find.text('+3'), findsNWidgets(2));
        expect(find.text('FAULE: 0'), findsNWidgets(2));
        expect(find.text('PIŁKA'), findsOneWidget);
        expect(find.text('KWARTA 1'), findsWidgets);

        match.dispose();
        p2p.dispose();
      }
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    testWidgets('No overflow on narrow screen with 1.25x accessibility font scaling (Portrait & Landscape)', (
      tester,
    ) async {
      for (final size in [const Size(360, 640), const Size(640, 360)]) {
        tester.view.devicePixelRatio = 2.0;
        tester.view.physicalSize = Size(size.width * 2.0, size.height * 2.0);

        final match = MatchProvider();
        final p2p = P2PConnectionProvider()
          ..selectRole(DeviceRole.singlePhoneAllInOne);

        await tester.pumpWidget(
          buildHarness(
            match: match,
            p2p: p2p,
            textScaler: const TextScaler.linear(1.25),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        expect(tester.takeException(), isNull);

        match.dispose();
        p2p.dispose();
      }
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  });

  group('Camera Portrait Scoreboard Position & Landscape AF/AE Overflow Tests', () {
    testWidgets('CameraControlsOverlay AF/AE buttons have zero bottom overflow in Landscape across devices and font scales', (
      tester,
    ) async {
      final landscapeSizes = [
        (size: const Size(640, 360), dpr: 2.0, scale: 1.0),
        (size: const Size(892, 412), dpr: 2.625, scale: 1.25), // Samsung A55
        (size: const Size(804, 360), dpr: 3.0, scale: 1.5), // realme 12 Pro+ 5G + large font
      ];

      for (final cfg in landscapeSizes) {
        tester.view.devicePixelRatio = cfg.dpr;
        tester.view.physicalSize = Size(
          cfg.size.width * cfg.dpr,
          cfg.size.height * cfg.dpr,
        );

        final camera = CameraProvider();
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(cfg.scale)),
              child: Scaffold(
                body: ListenableBuilder(
                  listenable: camera,
                  builder: (context, _) => Stack(
                    fit: StackFit.expand,
                    children: [
                      CameraControlsOverlay(
                        camera: camera,
                        isLandscape: true,
                        topOffset: 54.0,
                        bottomOffset: 58.0,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('AF'), findsOneWidget);
        expect(find.text('AE'), findsOneWidget);

        // Toggle AF/AE locks and verify still zero overflow
        await camera.toggleFocusLock();
        await camera.toggleExposureLock();
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('LOCK'), findsNWidgets(2));

        camera.dispose();
      }
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    testWidgets('PhoneACameraScreen portrait places ScoreboardOverlay near the top (Samsung A55 & realme 12 Pro+)', (
      tester,
    ) async {
      final portraitDevices = [
        (size: const Size(412, 892), dpr: 2.625), // Samsung Galaxy A55
        (size: const Size(360, 804), dpr: 3.0), // realme 12 Pro+ 5G
      ];

      for (final dev in portraitDevices) {
        tester.view.devicePixelRatio = dev.dpr;
        tester.view.physicalSize = Size(
          dev.size.width * dev.dpr,
          dev.size.height * dev.dpr,
        );

        final match = MatchProvider();
        final streamer = StreamerProvider();
        final camera = CameraProvider();
        final p2p = P2PConnectionProvider()
          ..selectRole(DeviceRole.cameraPhoneA);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<MatchProvider>.value(value: match),
              ChangeNotifierProvider<StreamerProvider>.value(value: streamer),
              ChangeNotifierProvider<CameraProvider>.value(value: camera),
              ChangeNotifierProvider<P2PConnectionProvider>.value(value: p2p),
            ],
            child: const MaterialApp(home: PhoneACameraScreen()),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        expect(tester.takeException(), isNull);

        // Find the visible ScoreboardOverlay (the second one; first is hidden standalone burner)
        final overlays = find.byType(ScoreboardOverlay);
        expect(overlays, findsNWidgets(2));
        final positioned = find.descendant(
          of: overlays.last,
          matching: find.byType(Positioned),
        );
        expect(positioned, findsOneWidget);
        final topY = tester.getTopLeft(positioned).dy;
        // Must sit near the top of the portrait camera view (right under top bar), NOT drifted to 190-285dp
        expect(topY, lessThan(100.0));

        match.dispose();
        streamer.dispose();
        camera.dispose();
        p2p.dispose();
      }
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    testWidgets('ScoreboardOverlay stays strictly inside 9:16 portrait video bounds when rendered inside 16:9 scorer preview box', (
      tester,
    ) async {
      final session = MatchProvider().session;
      // Simulate PhoneBScorerScreen 16:9 preview container (412 x 231.75) displaying a 9:16 portrait stream
      const boxW = 412.0;
      const boxH = 412.0 * 9.0 / 16.0;
      const expectedVideoW = boxH * (9.0 / 16.0);
      const expectedOffsetX = (boxW - expectedVideoW) / 2.0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: boxW,
                height: boxH,
                child: ScoreboardOverlay(
                  session: session,
                  targetAspectRatio: 9.0 / 16.0,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final boxTopLeft = tester.getTopLeft(find.byType(ScoreboardOverlay));
      final positioned = find.descendant(
        of: find.byType(ScoreboardOverlay),
        matching: find.byType(Positioned),
      );
      final cardTopLeft = tester.getTopLeft(positioned);
      final cardTopRight = tester.getTopRight(positioned);

      // Scoreboard MUST NOT sit on the left or right black pillarbox bars
      expect(cardTopLeft.dx - boxTopLeft.dx, greaterThanOrEqualTo(expectedOffsetX - 0.5));
      expect(cardTopRight.dx - boxTopLeft.dx, lessThanOrEqualTo(expectedOffsetX + expectedVideoW + 0.5));
    });

    test('MatchProvider sends showMatchClock=true immediately on start and false after reset', () async {
      final receivedBridgeMaps = <Map<String, dynamic>>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(bridgeChannel, (call) async {
            if (call.method == 'updateScoreboardData') {
              receivedBridgeMaps.add(
                Map<String, dynamic>.from(call.arguments as Map),
              );
            }
            return true;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(bridgeChannel, null);
      });

      final match = MatchProvider();
      addTearDown(match.dispose);

      expect(match.shouldShowScoreboardClock, isFalse);

      // Start timer -> showMatchClock must become true immediately even at 00:00
      match.toggleMatchTimer();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(match.shouldShowScoreboardClock, isTrue);
      expect(receivedBridgeMaps, isNotEmpty);
      expect(receivedBridgeMaps.last['showMatchClock'], isTrue);

      // Wait > 1s, pause -> clock stays visible
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      match.toggleMatchTimer();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(match.shouldShowScoreboardClock, isTrue);
      expect(receivedBridgeMaps.last['showMatchClock'], isTrue);

      // Reset -> clock hides again
      match.resetMatchTimer();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(match.shouldShowScoreboardClock, isFalse);
      expect(receivedBridgeMaps.last['showMatchClock'], isFalse);

      // Verify VolleyballScoreboardState serialization preserves showMatchClock
      final roundtrip = VolleyballScoreboardState.fromMap(receivedBridgeMaps.last);
      expect(roundtrip.showMatchClock, isFalse);
    });

    testWidgets('ScoreboardOverlay hides 00:00 before start and shows 00:00 immediately when showMatchClock=true across all styles', (
      tester,
    ) async {
      final session = MatchProvider().session;

      for (final style in ScoreboardThemeStyle.values) {
        // Hidden before start
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ScoreboardOverlay(
                session: session,
                style: style,
                isStandaloneCard: true,
                matchDuration: Duration.zero,
                showMatchClock: false,
                animate: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.textContaining('00:00'), findsNothing, reason: 'Style $style should hide 00:00 before start');

        // Visible immediately on start
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ScoreboardOverlay(
                session: session,
                style: style,
                isStandaloneCard: true,
                matchDuration: Duration.zero,
                showMatchClock: true,
                animate: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.textContaining('00:00'), findsOneWidget, reason: 'Style $style should show 00:00 immediately when started');
      }
    });
  });
}
