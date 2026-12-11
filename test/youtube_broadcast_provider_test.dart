import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:volleylive/core/security/secure_storage_service.dart';
import 'package:volleylive/data/services/youtube_auth_service.dart';
import 'package:volleylive/data/services/youtube_live_api_service.dart';
import 'package:volleylive/domain/models/streaming_config.dart';
import 'package:volleylive/domain/models/youtube_broadcast.dart';
import 'package:volleylive/presentation/providers/streamer_provider.dart';
import 'package:volleylive/presentation/providers/youtube_broadcast_provider.dart';

class _FakeYouTubeAuthService implements IYouTubeAuthService {
  @override
  bool isConfigured = true;

  @override
  YouTubeSignedInAccount? currentAccount;

  final List<String> tokensQueue;
  int tokenRequests = 0;

  _FakeYouTubeAuthService({List<String>? tokens})
      : tokensQueue = tokens ?? ['ya29.fake_valid_token_1'];

  @override
  Future<void> initialize() async {}

  @override
  Future<YouTubeSignedInAccount?> restoreSessionSilently() async =>
      currentAccount;

  @override
  Future<YouTubeSignedInAccount> signInAndAuthorize() async {
    currentAccount = const YouTubeSignedInAccount(
      email: 'coach@example.com',
      displayName: 'Coach Volley',
    );
    return currentAccount!;
  }

  @override
  Future<String> getValidAccessToken({bool interactiveIfNeeded = false}) async {
    tokenRequests++;
    if (tokensQueue.length > 1) {
      return tokensQueue.removeAt(0);
    }
    return tokensQueue.first;
  }

  @override
  Future<void> signOut() async {
    currentAccount = null;
  }

  @override
  Future<void> disconnect() async {
    currentAccount = null;
  }
}

MockClient _buildFullLifecycleMockClient({
  required List<String> recordedCalls,
  bool failFirstCreateWith401 = false,
}) {
  const jsonHeaders = {'content-type': 'application/json; charset=utf-8'};
  var failedOnce = false;
  return MockClient((request) async {
    recordedCalls.add('${request.method} ${request.url.path}');

    if (request.method == 'GET' && request.url.path == '/youtube/v3/channels') {
      return http.Response(
        jsonEncode({
          'items': [
            {
              'id': 'UC_KLUB_42',
              'snippet': {'title': 'KS Volley TV'},
            },
          ],
        }),
        200,
        headers: jsonHeaders,
      );
    }

    if (failFirstCreateWith401 &&
        !failedOnce &&
        request.url.path == '/youtube/v3/liveBroadcasts') {
      failedOnce = true;
      return http.Response(
        jsonEncode({
          'error': {'code': 401, 'message': 'Expired token'},
        }),
        401,
        headers: jsonHeaders,
      );
    }

    if (request.method == 'POST' &&
        request.url.path == '/youtube/v3/liveBroadcasts') {
      return http.Response(
        jsonEncode({
          'id': 'bc_match_42',
          'snippet': {'title': 'KS Volley vs Orzeł'},
          'status': {'privacyStatus': 'unlisted'},
          'contentDetails': {'latencyPreference': 'low'},
        }),
        200,
        headers: jsonHeaders,
      );
    }
    if (request.method == 'POST' &&
        request.url.path == '/youtube/v3/liveStreams') {
      return http.Response(
        jsonEncode({
          'id': 'st_match_42',
          'cdn': {
            'ingestionInfo': {
              'streamName': 'yt-live-key-from-api-42',
              'rtmpsIngestionAddress': 'rtmps://a.rtmps.youtube.com/live2',
            },
          },
        }),
        200,
        headers: jsonHeaders,
      );
    }
    if (request.method == 'POST' &&
        request.url.path == '/youtube/v3/liveBroadcasts/bind') {
      return http.Response(
        jsonEncode({'id': 'bc_match_42'}),
        200,
        headers: jsonHeaders,
      );
    }
    if (request.method == 'POST' &&
        request.url.path == '/youtube/v3/liveBroadcasts/transition') {
      expect(request.url.queryParameters['broadcastStatus'], equals('complete'));
      return http.Response(
        jsonEncode({'id': 'bc_match_42', 'status': {'lifeCycleStatus': 'complete'}}),
        200,
        headers: jsonHeaders,
      );
    }
    if (request.method == 'DELETE' &&
        request.url.path == '/youtube/v3/liveBroadcasts') {
      return http.Response('', 204);
    }
    return http.Response('Not Found', 404);
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SecureStorageService.setStorageForTesting(null);
  });

  group('YouTubeBroadcastProvider — 7-Step SportCam Lifecycle', () {
    test('Full flow: signIn (Brand Account) -> create (ready) -> START -> STOP (paused) -> RESUME -> FINALIZE (complete + Keystore wiped)', () async {
      final calls = <String>[];
      final auth = _FakeYouTubeAuthService();
      final api = YouTubeLiveApiService(
        httpClient: _buildFullLifecycleMockClient(recordedCalls: calls),
      );
      final yt = YouTubeBroadcastProvider(authService: auth, apiService: api);
      final streamer = StreamerProvider();

      // Krok 3: Webowe logowanie + pobranie kanału YouTube
      expect(await yt.signIn(), isTrue);
      expect(yt.signedInAccount?.channelTitle, equals('KS Volley TV'));
      expect(yt.stage, equals(YouTubeBroadcastStage.idle));

      // Krok 4: Utworzenie transmisji -> stage == ready (smartfon jeszcze nie nadaje)
      final created = await yt.createBroadcast(
        request: YouTubeBroadcastCreateRequest(
          title: 'KS Volley vs Orzeł',
          privacyStatus: YouTubePrivacyStatus.unlisted,
        ),
        streamerProvider: streamer,
      );
      expect(created, isNotNull);
      expect(yt.stage, equals(YouTubeBroadcastStage.ready));
      expect(yt.hasOpenBroadcast, isTrue);
      expect(streamer.config.serverUrl, equals('rtmps://a.rtmps.youtube.com/live2'));
      expect(
        await streamer.config.resolveEffectiveStreamKey(),
        equals('yt-live-key-from-api-42'),
      );

      // SharedPreferences NIE może zawierać jawnego klucza ani tokenu
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(StreamConfig.prefKeyDirectStreamKey), isNull);

      // Krok 5: Naciśnięcie START -> stage == streaming
      yt.markStreamStarted();
      expect(yt.stage, equals(YouTubeBroadcastStage.streaming));

      // Krok 6: Naciśnięcie STOP -> stage == paused (NIE wywołuje transition=complete!)
      yt.markStreamPaused();
      expect(yt.stage, equals(YouTubeBroadcastStage.paused));
      expect(yt.hasOpenBroadcast, isTrue);
      expect(calls, isNot(contains('POST /youtube/v3/liveBroadcasts/transition')));
      // Klucz nadal dostępny w Keystore do wznowienia strumienia
      expect(
        await streamer.config.resolveEffectiveStreamKey(),
        equals('yt-live-key-from-api-42'),
      );

      // Wznowienie strumienia (ponowny START)
      yt.markStreamStarted();
      expect(yt.stage, equals(YouTubeBroadcastStage.streaming));

      // Krok 7: ZAKOŃCZ NA YOUTUBE -> zatrzymuje strumień, wywołuje transition=complete i czyści Keystore!
      var encoderStopped = false;
      final finalized = await yt.finalizeBroadcast(
        streamerProvider: streamer,
        stopActiveStream: () async {
          encoderStopped = true;
        },
      );

      expect(finalized, isTrue);
      expect(encoderStopped, isTrue);
      expect(yt.stage, equals(YouTubeBroadcastStage.completed));
      expect(yt.hasOpenBroadcast, isFalse);
      expect(yt.lastCompletedBroadcast?.watchUrl, equals('https://youtu.be/bc_match_42'));
      expect(calls, contains('POST /youtube/v3/liveBroadcasts/transition'));

      // SEC-5: Jednorazowy klucz został całkowicie wyczyszczony z Keystore!
      expect(await streamer.config.resolveEffectiveStreamKey(), isEmpty);
      expect(streamer.config.credentialReference, isEmpty);

      streamer.dispose();
      yt.dispose();
    });

    test('Finalizing an unstarted broadcast (stage == ready) deletes draft and wipes Keystore', () async {
      final calls = <String>[];
      final auth = _FakeYouTubeAuthService();
      final api = YouTubeLiveApiService(
        httpClient: _buildFullLifecycleMockClient(recordedCalls: calls),
      );
      final yt = YouTubeBroadcastProvider(authService: auth, apiService: api);
      final streamer = StreamerProvider();

      await yt.signIn();
      await yt.createBroadcast(
        request: YouTubeBroadcastCreateRequest(title: 'Draft Test'),
        streamerProvider: streamer,
      );
      expect(yt.stage, equals(YouTubeBroadcastStage.ready));

      final ok = await yt.finalizeBroadcast(streamerProvider: streamer);
      expect(ok, isTrue);
      expect(calls, contains('DELETE /youtube/v3/liveBroadcasts'));
      expect(calls, isNot(contains('POST /youtube/v3/liveBroadcasts/transition')));
      expect(await streamer.config.resolveEffectiveStreamKey(), isEmpty);

      streamer.dispose();
      yt.dispose();
    });

    test('Retries once automatically when createBroadcast gets 401 Unauthorized', () async {
      final calls = <String>[];
      final auth = _FakeYouTubeAuthService(
        tokens: ['ya29.channel_token', 'ya29.expired_token', 'ya29.refreshed_token'],
      );
      final api = YouTubeLiveApiService(
        httpClient: _buildFullLifecycleMockClient(
          recordedCalls: calls,
          failFirstCreateWith401: true,
        ),
      );
      final yt = YouTubeBroadcastProvider(authService: auth, apiService: api);
      final streamer = StreamerProvider();

      await yt.signIn();
      final info = await yt.createBroadcast(
        request: YouTubeBroadcastCreateRequest(title: 'Retry 401 Match'),
        streamerProvider: streamer,
      );
      expect(info, isNotNull);
      expect(auth.tokenRequests, greaterThanOrEqualTo(3));

      streamer.dispose();
      yt.dispose();
    });
  });
}
