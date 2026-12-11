import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:volleylive/core/security/log_sanitizer.dart';
import 'package:volleylive/domain/models/youtube_broadcast.dart';

/// Wyjątek zwracany przy błędach YouTube Live Streaming API.
/// Gwarantuje brak tokenu OAuth i klucza strumienia w treści błędu.
class YouTubeApiException implements Exception {
  final String message;
  final int? statusCode;
  final String? reason;

  const YouTubeApiException(
    this.message, {
    this.statusCode,
    this.reason,
  });

  bool get isUnauthorized => statusCode == 401;
  bool get isInvalidTransition => reason == 'invalidTransition';
  bool get isRedundantTransition => reason == 'redundantTransition';

  @override
  String toString() => LogSanitizer.sanitize(message);
}

/// Bezpieczny klient REST dla YouTube Live Streaming API (YouTube Data API v3).
///
/// Wymusza komunikację wyłącznie po HTTPS z hostem `www.googleapis.com`,
/// obsługuje cały 7-etapowy cykl życia transmisji:
/// - `fetchMyChannel` (pobranie aktywnego kanału / Brand Account po logowaniu webowym),
/// - `createAndBindBroadcast` (`liveBroadcasts.insert` z `enableAutoStart: true, enableAutoStop: false`
///   -> `liveStreams.insert` z `isReusable: false` -> `liveBroadcasts.bind`),
/// - `completeBroadcast` (Krok 7: `liveBroadcasts.transition(broadcastStatus=complete)`),
/// - `deleteBroadcast` (czyszczenie nieuruchomionej transmisji).
class YouTubeLiveApiService {
  static const String _allowedHost = 'www.googleapis.com';
  static const String _basePath = '/youtube/v3';
  static const Duration _defaultTimeout = Duration(seconds: 15);

  final http.Client _httpClient;
  final Duration _timeout;

  YouTubeLiveApiService({
    http.Client? httpClient,
    Duration timeout = _defaultTimeout,
  })  : _httpClient = httpClient ?? http.Client(),
        _timeout = timeout;

  /// Pobiera nazwę i ID kanału YouTube wybranego podczas logowania webowego
  /// (w tym kanału marki — Brand Account).
  Future<YouTubeChannelInfo?> fetchMyChannel({
    required String accessToken,
  }) async {
    if (accessToken.trim().isEmpty) return null;
    final uri = _buildSecureUri(
      '/channels',
      {'part': 'snippet', 'mine': 'true'},
    );
    final json = await _sendJson(
      method: 'GET',
      uri: uri,
      accessToken: accessToken,
    );
    final items = json['items'];
    if (items is List && items.isNotEmpty && items.first is Map) {
      final first = Map<String, dynamic>.from(items.first as Map);
      final id = (first['id'] as String?)?.trim() ?? '';
      final snippet = first['snippet'] is Map
          ? Map<String, dynamic>.from(first['snippet'] as Map)
          : <String, dynamic>{};
      final title = (snippet['title'] as String?)?.trim() ?? '';
      if (id.isNotEmpty && title.isNotEmpty) {
        return YouTubeChannelInfo(
          channelId: id,
          title: title,
          customUrl: (snippet['customUrl'] as String?)?.trim(),
        );
      }
    }
    return null;
  }

  /// Krok 4: Tworzy transmisję i jednorazowy strumień oraz wiąże oba zasoby (150 jedn. kwoty).
  Future<YouTubeCreatedBroadcastBundle> createAndBindBroadcast({
    required String accessToken,
    required YouTubeBroadcastCreateRequest request,
  }) async {
    final validationError = request.validate();
    if (validationError != null) {
      throw YouTubeApiException(validationError);
    }
    if (accessToken.trim().isEmpty) {
      throw const YouTubeApiException(
        'Brak tokenu autoryzacji Google. Zaloguj się ponownie.',
        statusCode: 401,
      );
    }

    final broadcastJson = await _createBroadcast(
      accessToken: accessToken,
      request: request,
    );
    final broadcastId = (broadcastJson['id'] as String?)?.trim() ?? '';
    if (broadcastId.isEmpty) {
      throw const YouTubeApiException(
        'YouTube API nie zwróciło identyfikatora utworzonej transmisji (broadcastId).',
      );
    }

    final streamJson = await _createLiveStream(
      accessToken: accessToken,
      request: request,
    );
    final streamId = (streamJson['id'] as String?)?.trim() ?? '';
    final cdn = streamJson['cdn'] as Map<String, dynamic>?;
    final ingestionInfo = cdn?['ingestionInfo'] as Map<String, dynamic>?;
    final rtmpsAddress =
        (ingestionInfo?['rtmpsIngestionAddress'] as String?)?.trim() ?? '';
    final rtmpAddress =
        (ingestionInfo?['ingestionAddress'] as String?)?.trim() ?? '';
    final streamName =
        (ingestionInfo?['streamName'] as String?)?.trim() ?? '';

    final usesEncryptedRtmps = rtmpsAddress.toLowerCase().startsWith('rtmps://');
    final effectiveIngestionAddress =
        usesEncryptedRtmps ? rtmpsAddress : rtmpAddress;

    if (streamId.isEmpty ||
        effectiveIngestionAddress.isEmpty ||
        streamName.isEmpty) {
      throw const YouTubeApiException(
        'YouTube API nie zwróciło kompletnych danych punktu RTMPS/klucza strumienia.',
      );
    }

    await _bindBroadcastToStream(
      accessToken: accessToken,
      broadcastId: broadcastId,
      streamId: streamId,
    );

    final snippet = broadcastJson['snippet'] as Map<String, dynamic>?;
    final status = broadcastJson['status'] as Map<String, dynamic>?;
    final contentDetails =
        broadcastJson['contentDetails'] as Map<String, dynamic>?;

    final info = YouTubeBroadcastInfo(
      broadcastId: broadcastId,
      streamId: streamId,
      title: (snippet?['title'] as String?)?.trim().isNotEmpty == true
          ? (snippet!['title'] as String).trim()
          : request.title.trim(),
      privacyStatus: YouTubePrivacyStatus.fromApiValue(
        status?['privacyStatus'] as String?,
      ),
      latencyPreference: YouTubeLatencyPreference.fromApiValue(
        contentDetails?['latencyPreference'] as String?,
      ),
      ingestionAddress: effectiveIngestionAddress,
      usesEncryptedRtmps: usesEncryptedRtmps,
      createdAtUtc: DateTime.now().toUtc(),
    );

    return YouTubeCreatedBroadcastBundle(
      info: info,
      transientStreamKey: streamName,
    );
  }

  /// Krok 7: Definitywnie kończy transmisję na YouTube (`broadcastStatus=complete`)
  /// i uruchamia jej archiwizację jako VOD na kanale.
  Future<void> completeBroadcast({
    required String accessToken,
    required String broadcastId,
  }) async {
    final cleanId = broadcastId.trim();
    if (cleanId.isEmpty) {
      throw const YouTubeApiException('Brak identyfikatora transmisji do zakończenia.');
    }
    if (accessToken.trim().isEmpty) {
      throw const YouTubeApiException(
        'Brak tokenu autoryzacji Google. Zaloguj się ponownie.',
        statusCode: 401,
      );
    }

    final uri = _buildSecureUri(
      '/liveBroadcasts/transition',
      {
        'broadcastStatus': 'complete',
        'id': cleanId,
        'part': 'id,status',
      },
    );

    try {
      await _sendJson(method: 'POST', uri: uri, accessToken: accessToken);
    } on YouTubeApiException catch (e) {
      // Jeśli transmisja została już wcześniej zamknięta po stronie YouTube, uznajemy za sukces.
      if (e.isRedundantTransition) {
        return;
      }
      rethrow;
    }
  }

  /// Usuwa nieuruchomioną transmisję (stan `ready`), gdy użytkownik kończy bez wysłania strumienia.
  Future<void> deleteBroadcast({
    required String accessToken,
    required String broadcastId,
  }) async {
    final cleanId = broadcastId.trim();
    if (cleanId.isEmpty) return;
    if (accessToken.trim().isEmpty) {
      throw const YouTubeApiException(
        'Brak tokenu autoryzacji Google. Zaloguj się ponownie.',
        statusCode: 401,
      );
    }

    final uri = _buildSecureUri(
      '/liveBroadcasts',
      {'id': cleanId},
    );

    await _sendJson(method: 'DELETE', uri: uri, accessToken: accessToken);
  }

  Future<Map<String, dynamic>> _createBroadcast({
    required String accessToken,
    required YouTubeBroadcastCreateRequest request,
  }) async {
    final uri = _buildSecureUri(
      '/liveBroadcasts',
      {'part': 'snippet,contentDetails,status'},
    );

    final payload = <String, dynamic>{
      'snippet': <String, dynamic>{
        'title': request.title.trim(),
        'description': request.description.trim(),
        'scheduledStartTime': request.scheduledStartTimeUtc.toIso8601String(),
      },
      'status': <String, dynamic>{
        'privacyStatus': request.privacyStatus.apiValue,
        'selfDeclaredMadeForKids': false,
      },
      'contentDetails': <String, dynamic>{
        'enableAutoStart': request.enableAutoStart,
        'enableAutoStop': request.enableAutoStop,
        'latencyPreference': request.latencyPreference.apiValue,
        'enableDvr': true,
      },
    };

    return _sendJson(
      method: 'POST',
      uri: uri,
      accessToken: accessToken,
      body: payload,
    );
  }

  Future<Map<String, dynamic>> _createLiveStream({
    required String accessToken,
    required YouTubeBroadcastCreateRequest request,
  }) async {
    final uri = _buildSecureUri(
      '/liveStreams',
      {'part': 'snippet,cdn,contentDetails'},
    );

    final streamTitle = 'VolleyLive Stream - ${request.title.trim()}';
    final safeStreamTitle =
        streamTitle.length > 100 ? streamTitle.substring(0, 100) : streamTitle;

    final payload = <String, dynamic>{
      'snippet': <String, dynamic>{
        'title': safeStreamTitle,
      },
      'cdn': <String, dynamic>{
        'ingestionType': 'rtmp',
        'resolution': request.resolution,
        'frameRate': request.frameRate,
      },
      'contentDetails': <String, dynamic>{
        // Jednorazowy klucz strumienia per transmisja dla maksymalnego bezpieczeństwa
        'isReusable': false,
      },
    };

    return _sendJson(
      method: 'POST',
      uri: uri,
      accessToken: accessToken,
      body: payload,
    );
  }

  Future<Map<String, dynamic>> _bindBroadcastToStream({
    required String accessToken,
    required String broadcastId,
    required String streamId,
  }) async {
    final uri = _buildSecureUri(
      '/liveBroadcasts/bind',
      {
        'id': broadcastId,
        'streamId': streamId,
        'part': 'id,contentDetails',
      },
    );

    return _sendJson(method: 'POST', uri: uri, accessToken: accessToken);
  }

  Uri _buildSecureUri(String endpointPath, Map<String, String> queryParams) {
    final uri = Uri.https(_allowedHost, '$_basePath$endpointPath', queryParams);
    if (uri.scheme != 'https' || uri.host != _allowedHost) {
      throw const YouTubeApiException(
        'Odrzucono niezabezpieczony punkt docelowy API.',
      );
    }
    return uri;
  }

  Future<Map<String, dynamic>> _sendJson({
    required String method,
    required Uri uri,
    required String accessToken,
    Map<String, dynamic>? body,
  }) async {
    try {
      final headers = <String, String>{
        'Authorization': 'Bearer ${accessToken.trim()}',
        'Accept': 'application/json',
        if (body != null) 'Content-Type': 'application/json; charset=utf-8',
      };

      late final http.Response response;
      switch (method) {
        case 'GET':
          response = await _httpClient.get(uri, headers: headers).timeout(_timeout);
          break;
        case 'DELETE':
          response =
              await _httpClient.delete(uri, headers: headers).timeout(_timeout);
          break;
        case 'POST':
        default:
          response = await _httpClient
              .post(
                uri,
                headers: headers,
                body: body != null ? jsonEncode(body) : null,
              )
              .timeout(_timeout);
          break;
      }

      if (response.statusCode >= 200 && response.statusCode < 300) {
        final rawBody = utf8.decode(response.bodyBytes, allowMalformed: true);
        if (rawBody.trim().isEmpty) return <String, dynamic>{};
        final decoded = jsonDecode(rawBody);
        if (decoded is Map<String, dynamic>) {
          return decoded;
        }
        throw const YouTubeApiException(
          'Nieoczekiwany format odpowiedzi z YouTube API.',
        );
      }

      throw _mapHttpError(
        response: response,
        knownSecrets: [accessToken],
      );
    } on YouTubeApiException {
      rethrow;
    } on TimeoutException {
      throw const YouTubeApiException(
        'Przekroczono czas oczekiwania na odpowiedź YouTube API. Sprawdź połączenie z Internetem.',
      );
    } catch (e) {
      throw YouTubeApiException(
        'Błąd połączenia z YouTube API: ${LogSanitizer.sanitize(e.toString(), knownSecrets: [accessToken])}',
      );
    }
  }

  YouTubeApiException _mapHttpError({
    required http.Response response,
    required List<String> knownSecrets,
  }) {
    String? reason;
    String? apiMessage;

    try {
      final rawBody = utf8.decode(response.bodyBytes, allowMalformed: true);
      final decoded = jsonDecode(rawBody);
      if (decoded is Map<String, dynamic> && decoded['error'] is Map) {
        final err = decoded['error'] as Map<String, dynamic>;
        apiMessage = err['message'] as String?;
        final errors = err['errors'];
        if (errors is List && errors.isNotEmpty && errors.first is Map) {
          reason = (errors.first as Map)['reason'] as String?;
        }
      }
    } catch (_) {}

    if (response.statusCode == 401) {
      return YouTubeApiException(
        'Sesja autoryzacji Google wygasła (401). Zaloguj się ponownie, aby kontynuować.',
        statusCode: 401,
        reason: reason,
      );
    }

    if (reason == 'liveStreamingNotEnabled') {
      return YouTubeApiException(
        'Transmisje na żywo nie są włączone na tym kanale YouTube. Aktywuj je w YouTube Studio (pierwsza aktywacja trwa do 24h).',
        statusCode: response.statusCode,
        reason: reason,
      );
    }

    if (reason == 'quotaExceeded' || reason == 'dailyLimitExceeded') {
      return YouTubeApiException(
        'Przekroczono dzienny limit zapytań YouTube API dla projektu Google Cloud.',
        statusCode: response.statusCode,
        reason: reason,
      );
    }

    if (reason == 'insufficientPermissions' || reason == 'forbidden') {
      return YouTubeApiException(
        'Brak wymaganych uprawnień YouTube (scope youtube.force-ssl). Odłącz konto i zaloguj się ponownie.',
        statusCode: response.statusCode,
        reason: reason,
      );
    }

    if (reason == 'invalidTransition') {
      return YouTubeApiException(
        'Transmisja nie przeszła jeszcze w stan LIVE na YouTube (nie można użyć transition=complete).',
        statusCode: response.statusCode,
        reason: reason,
      );
    }

    final cleanDetail = LogSanitizer.sanitize(
      apiMessage ?? 'Kod HTTP ${response.statusCode}',
      knownSecrets: knownSecrets,
    );
    return YouTubeApiException(
      'YouTube API odrzuciło żądanie ($cleanDetail).',
      statusCode: response.statusCode,
      reason: reason,
    );
  }

  void dispose() {
    _httpClient.close();
  }
}
