import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:http/http.dart' as http;
import 'package:volleylive/core/security/log_sanitizer.dart';
import 'package:volleylive/core/security/oauth_config.dart';
import 'package:volleylive/core/security/secure_storage_service.dart';
import 'package:volleylive/domain/models/youtube_broadcast.dart';

/// Wyjątek autoryzacji Google / YouTube OAuth 2.0 (zawsze z zanonimizowanym komunikatem).
class YouTubeAuthException implements Exception {
  final String message;
  final bool isCanceled;

  const YouTubeAuthException(this.message, {this.isCanceled = false});

  @override
  String toString() => LogSanitizer.sanitize(message);
}

/// Kontrakt serwisu autoryzacji OAuth 2.0 dla YouTube Live Streaming API.
abstract class IYouTubeAuthService {
  bool get isConfigured;
  YouTubeSignedInAccount? get currentAccount;

  Future<void> initialize();
  Future<YouTubeSignedInAccount?> restoreSessionSilently();
  Future<YouTubeSignedInAccount> signInAndAuthorize();
  Future<String> getValidAccessToken({bool interactiveIfNeeded = false});
  Future<void> signOut();
  Future<void> disconnect();
}

/// Bezpieczna implementacja OAuth 2.0 Authorization Code + PKCE (S256)
/// przez przeglądarkę systemową Chrome Custom Tabs (`flutter_appauth`, RFC 8252).
///
/// Gwarancje bezpieczeństwa:
/// - ZERO `client_secret` w aplikacji, APK i repozytorium Git.
/// - ZERO osadzonego WebView (używa wyłącznie systemowych Chrome Custom Tabs).
/// - Obsługuje wybór kanałów marki (**YouTube Brand Accounts**).
/// - `refresh_token` szyfrowany wyłącznie w sprzętowym **Android Keystore** (`SecureStorageService`).
/// - Krótkotrwały `access_token` istnieje wyłącznie w pamięci RAM (nigdy nie trafia na dysk ani do logów).
/// - Pełne unieważnienie dostępu (`POST https://oauth2.googleapis.com/revoke`) w [disconnect].
class AppAuthYouTubeAuthService implements IYouTubeAuthService {
  static const String _authEndpoint =
      'https://accounts.google.com/o/oauth2/v2/auth';
  static const String _tokenEndpoint = 'https://oauth2.googleapis.com/token';
  static const String _revokeEndpoint = 'https://oauth2.googleapis.com/revoke';

  static const String _refreshTokenKeyRef = 'yt_oauth_refresh_token_v1';
  static const String _accountHintKeyRef = 'yt_oauth_account_hint_v1';

  static const List<String> youtubeLiveScopes = <String>[
    'openid',
    'email',
    'profile',
    'https://www.googleapis.com/auth/youtube.force-ssl',
  ];

  static const AuthorizationServiceConfiguration _serviceConfig =
      AuthorizationServiceConfiguration(
        authorizationEndpoint: _authEndpoint,
        tokenEndpoint: _tokenEndpoint,
      );

  final FlutterAppAuth _appAuth;
  final http.Client _httpClient;
  final String? _overrideClientId;

  String? _accessToken;
  DateTime? _accessTokenExpiresAtUtc;
  YouTubeSignedInAccount? _currentAccount;

  AppAuthYouTubeAuthService({
    FlutterAppAuth? appAuth,
    http.Client? httpClient,
    String? clientId,
  })  : _appAuth = appAuth ?? const FlutterAppAuth(),
        _httpClient = httpClient ?? http.Client(),
        _overrideClientId = clientId;

  String get _effectiveClientId =>
      (_overrideClientId ?? OAuthConfig.androidClientId).trim();

  @override
  bool get isConfigured => OAuthConfig.isValidClientId(_effectiveClientId);

  @override
  YouTubeSignedInAccount? get currentAccount => _currentAccount;

  bool get _hasFreshAccessToken {
    final token = _accessToken;
    final exp = _accessTokenExpiresAtUtc;
    if (token == null || token.isEmpty || exp == null) return false;
    return DateTime.now().toUtc().isBefore(
      exp.subtract(const Duration(seconds: 60)),
    );
  }

  @override
  Future<void> initialize() async {
    // Brak ciężkiej inicjalizacji natywnej; konfiguracja weryfikowana leniwie.
  }

  @override
  Future<YouTubeSignedInAccount?> restoreSessionSilently() async {
    if (!isConfigured) return null;
    try {
      final refreshToken = await SecureStorageService.getCredential(
        _refreshTokenKeyRef,
      );
      if (refreshToken == null || refreshToken.trim().isEmpty) {
        return null;
      }

      // Odśwież token po cichu, weryfikując ważność sesji OAuth
      final refreshed = await _refreshAccessToken(refreshToken.trim());
      if (refreshed == null) {
        return null;
      }

      final hintRaw = await SecureStorageService.getCredential(
        _accountHintKeyRef,
      );
      _currentAccount = _decodeAccountHint(hintRaw) ??
          const YouTubeSignedInAccount(email: '');
      return _currentAccount;
    } catch (e) {
      debugPrint(
        '[AppAuthYouTubeAuthService] Silent restore skipped: ${LogSanitizer.sanitize(e.toString())}',
      );
      return null;
    }
  }

  @override
  Future<YouTubeSignedInAccount> signInAndAuthorize() async {
    if (!isConfigured) {
      throw YouTubeAuthException(OAuthConfig.missingConfigurationMessage);
    }

    try {
      final response = await _appAuth.authorizeAndExchangeCode(
        AuthorizationTokenRequest(
          _effectiveClientId,
          OAuthConfig.redirectUri,
          serviceConfiguration: _serviceConfig,
          scopes: youtubeLiveScopes,
          allowInsecureConnections: false,
          promptValues: const ['select_account'],
        ),
      );

      final accessToken = response.accessToken?.trim() ?? '';
      if (accessToken.isEmpty) {
        throw const YouTubeAuthException(
          'Google nie zwróciło tokenu dostępu dla YouTube API.',
        );
      }

      _accessToken = accessToken;
      _accessTokenExpiresAtUtc =
          response.accessTokenExpirationDateTime?.toUtc() ??
          DateTime.now().toUtc().add(const Duration(minutes: 50));

      final refreshToken = response.refreshToken?.trim() ?? '';
      if (refreshToken.isNotEmpty) {
        await SecureStorageService.storeCredential(
          credentialValue: refreshToken,
          preferredRef: _refreshTokenKeyRef,
        );
      }

      final account = _parseAccountFromIdToken(response.idToken) ??
          const YouTubeSignedInAccount(email: '');
      _currentAccount = account;
      await _persistAccountHint(account);
      return account;
    } on PlatformException catch (e) {
      final lowerMsg = (e.message ?? '').toLowerCase();
      final lowerCode = e.code.toLowerCase();
      final isCanceled = lowerCode.contains('cancel') ||
          lowerMsg.contains('user cancelled') ||
          lowerMsg.contains('user canceled') ||
          lowerMsg.contains('flow cancelled');
      final detail = LogSanitizer.sanitize(e.message ?? e.code);
      throw YouTubeAuthException(
        isCanceled
            ? 'Logowanie Google w przeglądarce zostało anulowane.'
            : 'Błąd webowej autoryzacji Google ($detail). Sprawdź SHA-1 oraz opcję "Enable custom URI scheme" w Google Cloud Console.',
        isCanceled: isCanceled,
      );
    } on YouTubeAuthException {
      rethrow;
    } catch (e) {
      throw YouTubeAuthException(
        'Nieoczekiwany błąd logowania Google: ${LogSanitizer.sanitize(e.toString())}',
      );
    }
  }

  @override
  Future<String> getValidAccessToken({bool interactiveIfNeeded = false}) async {
    if (!isConfigured) {
      throw YouTubeAuthException(OAuthConfig.missingConfigurationMessage);
    }

    if (_hasFreshAccessToken) {
      return _accessToken!;
    }

    final refreshToken = await SecureStorageService.getCredential(
      _refreshTokenKeyRef,
    );
    if (refreshToken != null && refreshToken.trim().isNotEmpty) {
      final refreshed = await _refreshAccessToken(refreshToken.trim());
      if (refreshed != null && refreshed.isNotEmpty) {
        return refreshed;
      }
    }

    if (interactiveIfNeeded) {
      await signInAndAuthorize();
      if (_accessToken != null && _accessToken!.isNotEmpty) {
        return _accessToken!;
      }
    }

    throw const YouTubeAuthException(
      'Sesja Google wygasła. Zaloguj się ponownie przez przeglądarkę.',
    );
  }

  Future<String?> _refreshAccessToken(String refreshToken) async {
    try {
      final response = await _appAuth.token(
        TokenRequest(
          _effectiveClientId,
          OAuthConfig.redirectUri,
          refreshToken: refreshToken,
          serviceConfiguration: _serviceConfig,
          scopes: youtubeLiveScopes,
          allowInsecureConnections: false,
        ),
      );

      final newAccess = response.accessToken?.trim() ?? '';
      if (newAccess.isEmpty) return null;

      _accessToken = newAccess;
      _accessTokenExpiresAtUtc =
          response.accessTokenExpirationDateTime?.toUtc() ??
          DateTime.now().toUtc().add(const Duration(minutes: 50));

      final rotatedRefresh = response.refreshToken?.trim() ?? '';
      if (rotatedRefresh.isNotEmpty) {
        await SecureStorageService.storeCredential(
          credentialValue: rotatedRefresh,
          preferredRef: _refreshTokenKeyRef,
        );
      }

      return newAccess;
    } catch (e) {
      debugPrint(
        '[AppAuthYouTubeAuthService] Token refresh failed: ${LogSanitizer.sanitize(e.toString(), knownSecrets: [refreshToken])}',
      );
      return null;
    }
  }

  @override
  Future<void> signOut() async {
    _accessToken = null;
    _accessTokenExpiresAtUtc = null;
    _currentAccount = null;
    await SecureStorageService.deleteCredential(_refreshTokenKeyRef);
    await SecureStorageService.deleteCredential(_accountHintKeyRef);
  }

  @override
  Future<void> disconnect() async {
    final tokenToRevoke =
        (await SecureStorageService.getCredential(_refreshTokenKeyRef))?.trim() ??
        _accessToken?.trim() ??
        '';

    if (tokenToRevoke.isNotEmpty) {
      try {
        await _httpClient
            .post(
              Uri.parse(_revokeEndpoint),
              headers: const {
                'Content-Type': 'application/x-www-form-urlencoded',
              },
              body: {'token': tokenToRevoke},
            )
            .timeout(const Duration(seconds: 10));
      } catch (e) {
        debugPrint(
          '[AppAuthYouTubeAuthService] Token revoke warning: ${LogSanitizer.sanitize(e.toString(), knownSecrets: [tokenToRevoke])}',
        );
      }
    }

    await signOut();
  }

  Future<void> _persistAccountHint(YouTubeSignedInAccount account) async {
    try {
      final encoded = jsonEncode({
        'email': account.email,
        if (account.displayName != null) 'displayName': account.displayName,
      });
      await SecureStorageService.storeCredential(
        credentialValue: encoded,
        preferredRef: _accountHintKeyRef,
      );
    } catch (_) {}
  }

  YouTubeSignedInAccount? _decodeAccountHint(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return YouTubeSignedInAccount(
          email: (decoded['email'] as String?) ?? '',
          displayName: decoded['displayName'] as String?,
        );
      }
    } catch (_) {}
    return null;
  }

  YouTubeSignedInAccount? _parseAccountFromIdToken(String? idToken) {
    if (idToken == null || idToken.trim().isEmpty) return null;
    try {
      final parts = idToken.split('.');
      if (parts.length < 2) return null;
      final normalized = base64Url.normalize(parts[1]);
      final payloadJson = utf8.decode(base64Url.decode(normalized));
      final payload = jsonDecode(payloadJson);
      if (payload is Map<String, dynamic>) {
        return YouTubeSignedInAccount(
          email: (payload['email'] as String?)?.trim() ?? '',
          displayName: (payload['name'] as String?)?.trim(),
          photoUrl: (payload['picture'] as String?)?.trim(),
        );
      }
    } catch (_) {}
    return null;
  }
}
