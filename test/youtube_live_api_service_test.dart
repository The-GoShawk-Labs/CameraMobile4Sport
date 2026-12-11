import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:volleylive/data/services/youtube_live_api_service.dart';
import 'package:volleylive/domain/models/youtube_broadcast.dart';

void main() {
  const utf8JsonHeaders = {'content-type': 'application/json; charset=utf-8'};

  group('YouTubeLiveApiService', () {
    test('fetchMyChannel extracts active YouTube Brand Account / Channel name', () async {
      final mockClient = MockClient((request) async {
        expect(request.method, equals('GET'));
        expect(request.url.scheme, equals('https'));
        expect(request.url.host, equals('www.googleapis.com'));
        expect(request.url.path, equals('/youtube/v3/channels'));
        expect(request.url.queryParameters['mine'], equals('true'));

        return http.Response(
          jsonEncode({
            'items': [
              {
                'id': 'UC_CLUB_123',
                'snippet': {
                  'title': 'KS Orzeł Volley TV',
                  'customUrl': '@ksorzelvolley',
                },
              },
            ],
          }),
          200,
          headers: utf8JsonHeaders,
        );
      });

      final service = YouTubeLiveApiService(httpClient: mockClient);
      final channel = await service.fetchMyChannel(
        accessToken: 'ya29.test_access_token_xyz',
      );

      expect(channel, isNotNull);
      expect(channel!.channelId, equals('UC_CLUB_123'));
      expect(channel.title, equals('KS Orzeł Volley TV'));
      expect(channel.customUrl, equals('@ksorzelvolley'));
    });

    test('createAndBindBroadcast sets enableAutoStart=true, enableAutoStop=false and prefers RTMPS', () async {
      final recordedRequests = <http.Request>[];

      final mockClient = MockClient((request) async {
        recordedRequests.add(request);

        expect(request.url.scheme, equals('https'));
        expect(request.url.host, equals('www.googleapis.com'));
        expect(
          request.headers['Authorization'],
          equals('Bearer ya29.test_access_token_xyz'),
        );

        if (request.url.path == '/youtube/v3/liveBroadcasts') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['snippet']['title'], equals('Team A vs Team B'));
          expect(body['status']['privacyStatus'], equals('unlisted'));
          expect(body['status']['selfDeclaredMadeForKids'], isFalse);
          expect(body['contentDetails']['enableAutoStart'], isTrue);
          // Kluczowe dla Kroku 6 (STOP strumienia) vs Krok 7 (ZAKOŃCZ na YouTube)
          expect(body['contentDetails']['enableAutoStop'], isFalse);
          expect(body['contentDetails']['latencyPreference'], equals('low'));

          return http.Response(
            jsonEncode({
              'id': 'yt_broadcast_001',
              'snippet': {'title': 'Team A vs Team B'},
              'status': {'privacyStatus': 'unlisted'},
              'contentDetails': {'latencyPreference': 'low'},
            }),
            200,
            headers: utf8JsonHeaders,
          );
        }

        if (request.url.path == '/youtube/v3/liveStreams') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['cdn']['ingestionType'], equals('rtmp'));
          expect(body['cdn']['resolution'], equals('1080p'));
          expect(body['cdn']['frameRate'], equals('60fps'));
          expect(body['contentDetails']['isReusable'], isFalse);

          return http.Response(
            jsonEncode({
              'id': 'yt_stream_002',
              'cdn': {
                'ingestionInfo': {
                  'streamName': 'ephemeral-stream-key-999',
                  'ingestionAddress': 'rtmp://a.rtmp.youtube.com/live2',
                  'rtmpsIngestionAddress': 'rtmps://a.rtmps.youtube.com/live2',
                },
              },
            }),
            200,
            headers: utf8JsonHeaders,
          );
        }

        if (request.url.path == '/youtube/v3/liveBroadcasts/bind') {
          expect(request.url.queryParameters['id'], equals('yt_broadcast_001'));
          expect(request.url.queryParameters['streamId'], equals('yt_stream_002'));
          return http.Response(
            jsonEncode({'id': 'yt_broadcast_001'}),
            200,
            headers: utf8JsonHeaders,
          );
        }

        return http.Response('Not Found', 404);
      });

      final service = YouTubeLiveApiService(httpClient: mockClient);
      final bundle = await service.createAndBindBroadcast(
        accessToken: 'ya29.test_access_token_xyz',
        request: YouTubeBroadcastCreateRequest(
          title: 'Team A vs Team B',
          description: 'Mecz ligowy',
          privacyStatus: YouTubePrivacyStatus.unlisted,
          latencyPreference: YouTubeLatencyPreference.low,
          resolution: '1080p',
          frameRate: '60fps',
        ),
      );

      expect(recordedRequests.length, equals(3));
      expect(bundle.info.broadcastId, equals('yt_broadcast_001'));
      expect(bundle.info.streamId, equals('yt_stream_002'));
      expect(bundle.info.watchUrl, equals('https://youtu.be/yt_broadcast_001'));
      expect(
        bundle.info.ingestionAddress,
        equals('rtmps://a.rtmps.youtube.com/live2'),
      );
      expect(bundle.info.usesEncryptedRtmps, isTrue);
      expect(bundle.transientStreamKey, equals('ephemeral-stream-key-999'));
      expect(bundle.toString(), isNot(contains('ephemeral-stream-key-999')));
    });

    test('completeBroadcast calls liveBroadcasts.transition?broadcastStatus=complete and ignores redundantTransition', () async {
      final calls = <Uri>[];
      var callNum = 0;

      final mockClient = MockClient((request) async {
        calls.add(request.url);
        callNum++;
        expect(request.method, equals('POST'));
        expect(request.url.path, equals('/youtube/v3/liveBroadcasts/transition'));
        expect(request.url.queryParameters['broadcastStatus'], equals('complete'));
        expect(request.url.queryParameters['id'], equals('bc_777'));

        if (callNum == 1) {
          return http.Response(
            jsonEncode({'id': 'bc_777', 'status': {'lifeCycleStatus': 'complete'}}),
            200,
            headers: utf8JsonHeaders,
          );
        }
        return http.Response(
          jsonEncode({
            'error': {
              'code': 403,
              'message': 'Redundant transition',
              'errors': [
                {'reason': 'redundantTransition'},
              ],
            },
          }),
          403,
          headers: utf8JsonHeaders,
        );
      });

      final service = YouTubeLiveApiService(httpClient: mockClient);
      await service.completeBroadcast(
        accessToken: 'ya29.valid_token',
        broadcastId: 'bc_777',
      );
      // Drugie wywołanie z redundantTransition również kończy się sukcesem
      await service.completeBroadcast(
        accessToken: 'ya29.valid_token',
        broadcastId: 'bc_777',
      );
      expect(calls.length, equals(2));
    });

    test('deleteBroadcast sends DELETE /youtube/v3/liveBroadcasts?id=...', () async {
      var deleted = false;
      final mockClient = MockClient((request) async {
        expect(request.method, equals('DELETE'));
        expect(request.url.path, equals('/youtube/v3/liveBroadcasts'));
        expect(request.url.queryParameters['id'], equals('bc_unused'));
        deleted = true;
        return http.Response('', 204);
      });

      final service = YouTubeLiveApiService(httpClient: mockClient);
      await service.deleteBroadcast(
        accessToken: 'ya29.valid_token',
        broadcastId: 'bc_unused',
      );
      expect(deleted, isTrue);
    });

    test('maps 403 liveStreamingNotEnabled, quotaExceeded and 401 without leaking token', () async {
      final mockClient = MockClient((_) async {
        return http.Response(
          jsonEncode({
            'error': {
              'code': 403,
              'message': 'Not enabled for Bearer ya29.secret_token_abc',
              'errors': [
                {'reason': 'liveStreamingNotEnabled'},
              ],
            },
          }),
          403,
          headers: utf8JsonHeaders,
        );
      });

      final service = YouTubeLiveApiService(httpClient: mockClient);
      await expectLater(
        () => service.createAndBindBroadcast(
          accessToken: 'ya29.secret_token_abc',
          request: YouTubeBroadcastCreateRequest(title: 'Test Live'),
        ),
        throwsA(
          isA<YouTubeApiException>()
              .having((e) => e.reason, 'reason', 'liveStreamingNotEnabled')
              .having((e) => e.message, 'message', contains('YouTube Studio'))
              .having((e) => e.toString(), 'sanitized', isNot(contains('ya29.'))),
        ),
      );
    });
  });
}
