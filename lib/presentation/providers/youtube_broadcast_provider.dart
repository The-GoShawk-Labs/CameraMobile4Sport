import 'package:flutter/foundation.dart';
import 'package:volleylive/core/security/log_sanitizer.dart';
import 'package:volleylive/data/services/youtube_auth_service.dart';
import 'package:volleylive/data/services/youtube_live_api_service.dart';
import 'package:volleylive/domain/models/youtube_broadcast.dart';
import 'package:volleylive/presentation/providers/streamer_provider.dart';

/// Provider zarządzający 7-etapowym cyklem życia transmisji YouTube Live (styl SportCam):
/// 1-2. Wybór YouTube Live
/// 3. Logowanie webowe OAuth 2.0 + PKCE (Chrome Custom Tabs) + pobranie kanału (w tym Brand Account)
/// 4. Utworzenie transmisji (`stage = ready`, `enableAutoStart = true`, `enableAutoStop = false`)
/// 5. START strumienia w smartfonie (`stage = streaming`)
/// 6. STOP strumienia — wstrzymanie wysyłania bez zamykania na YouTube (`stage = paused`)
/// 7. ZAKOŃCZ transmisję — `transition(complete)` na YouTube + wyczyszczenie klucza z Keystore (`stage = completed`)
class YouTubeBroadcastProvider extends ChangeNotifier {
  final IYouTubeAuthService _authService;
  final YouTubeLiveApiService _apiService;

  bool _initialized = false;
  bool _isAuthorizing = false;
  bool _isCreatingBroadcast = false;
  bool _hasEverStreamedActiveBroadcast = false;
  YouTubeBroadcastStage _stage = YouTubeBroadcastStage.idle;
  YouTubeSignedInAccount? _signedInAccount;
  YouTubeBroadcastInfo? _activeBroadcast;
  YouTubeBroadcastInfo? _lastCompletedBroadcast;
  String? _errorMessage;

  YouTubeBroadcastProvider({
    IYouTubeAuthService? authService,
    YouTubeLiveApiService? apiService,
  })  : _authService = authService ?? AppAuthYouTubeAuthService(),
        _apiService = apiService ?? YouTubeLiveApiService();

  bool get isOAuthConfigured => _authService.isConfigured;
  bool get isSignedIn => _signedInAccount != null;
  bool get isAuthorizing => _isAuthorizing;
  bool get isCreatingBroadcast => _isCreatingBroadcast;
  bool get isFinalizingBroadcast => _stage == YouTubeBroadcastStage.finalizing;

  YouTubeBroadcastStage get stage => _stage;
  YouTubeSignedInAccount? get signedInAccount => _signedInAccount;

  /// Metadane bieżącej otwartej transmisji (`ready`, `streaming`, `paused`, `finalizing`).
  YouTubeBroadcastInfo? get activeBroadcast => _activeBroadcast;

  /// Zachowane dla kompatybilności wstecznej — zwraca aktywną lub ostatnio zakończoną transmisję.
  YouTubeBroadcastInfo? get lastCreatedBroadcast =>
      _activeBroadcast ?? _lastCompletedBroadcast;

  /// Metadane ostatnio sfinalizowanej transmisji (link VOD na ekranie podsumowania Kroku 7).
  YouTubeBroadcastInfo? get lastCompletedBroadcast => _lastCompletedBroadcast;

  bool get hasOpenBroadcast =>
      _activeBroadcast != null &&
      (_stage == YouTubeBroadcastStage.ready ||
          _stage == YouTubeBroadcastStage.streaming ||
          _stage == YouTubeBroadcastStage.paused ||
          _stage == YouTubeBroadcastStage.finalizing);

  bool get isStreamPaused => _stage == YouTubeBroadcastStage.paused;
  bool get isReadyToStart => _stage == YouTubeBroadcastStage.ready;
  String? get errorMessage => _errorMessage;

  /// Jednorazowa inicjalizacja i ciche przywrócenie sesji OAuth z Keystore (bez otwierania przeglądarki).
  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    if (!isOAuthConfigured) return;

    try {
      await _authService.initialize();
      final restored = await _authService.restoreSessionSilently();
      if (restored != null) {
        _signedInAccount = restored;
        await _enrichAccountWithChannelInfo();
        notifyListeners();
      }
    } catch (e) {
      debugPrint(
        '[YouTubeBroadcastProvider] Silent init failed: ${LogSanitizer.sanitize(e.toString())}',
      );
    }
  }

  /// Krok 3: Webowe logowanie OAuth 2.0 + PKCE przez Chrome Custom Tabs
  /// oraz pobranie nazwy aktywnego kanału YouTube (w tym Brand Account).
  Future<bool> signIn() async {
    _errorMessage = null;
    _isAuthorizing = true;
    notifyListeners();

    try {
      final account = await _authService.signInAndAuthorize();
      _signedInAccount = account;
      await _enrichAccountWithChannelInfo();
      return true;
    } on YouTubeAuthException catch (e) {
      if (!e.isCanceled) {
        _errorMessage = e.toString();
      }
      return false;
    } catch (e) {
      _errorMessage = LogSanitizer.sanitize(
        'Nie udało się połączyć konta Google: $e',
      );
      return false;
    } finally {
      _isAuthorizing = false;
      notifyListeners();
    }
  }

  Future<void> _enrichAccountWithChannelInfo() async {
    try {
      final token = await _authService.getValidAccessToken(
        interactiveIfNeeded: false,
      );
      final channel = await _apiService.fetchMyChannel(accessToken: token);
      if (channel != null && _signedInAccount != null) {
        _signedInAccount = _signedInAccount!.copyWithChannel(channel);
      }
    } catch (_) {
      // Brak nazwy kanału nie blokuje autoryzacji — UI wyświetli e-mail.
    }
  }

  /// Wylogowanie z bieżącej sesji w aplikacji i wyczyszczenie tokenów z Keystore.
  Future<void> signOut() async {
    _errorMessage = null;
    await _authService.signOut();
    _signedInAccount = null;
    _activeBroadcast = null;
    _lastCompletedBroadcast = null;
    _hasEverStreamedActiveBroadcast = false;
    _stage = YouTubeBroadcastStage.idle;
    notifyListeners();
  }

  /// Całkowite cofnięcie uprawnień aplikacji (`oauth2.googleapis.com/revoke`) i czyszczenie Keystore.
  Future<void> disconnect() async {
    _errorMessage = null;
    await _authService.disconnect();
    _signedInAccount = null;
    _activeBroadcast = null;
    _lastCompletedBroadcast = null;
    _hasEverStreamedActiveBroadcast = false;
    _stage = YouTubeBroadcastStage.idle;
    notifyListeners();
  }

  void clearError() {
    if (_errorMessage != null) {
      _errorMessage = null;
      notifyListeners();
    }
  }

  /// Krok 4: Tworzy nową transmisję (`enableAutoStart: true`, `enableAutoStop: false`)
  /// i jednorazowy strumień, zapisuje adres RTMPS + klucz wyłącznie w Android Keystore,
  /// i ustawia stan `ready` (smartfon jeszcze NIE nadaje strumienia).
  Future<YouTubeBroadcastInfo?> createBroadcast({
    required YouTubeBroadcastCreateRequest request,
    required StreamerProvider streamerProvider,
  }) async {
    _errorMessage = null;
    final validationError = request.validate();
    if (validationError != null) {
      _errorMessage = validationError;
      notifyListeners();
      return null;
    }

    _isCreatingBroadcast = true;
    notifyListeners();

    try {
      final bundle = await _runWithTokenRefresh<YouTubeCreatedBroadcastBundle>(
        (token) => _apiService.createAndBindBroadcast(
          accessToken: token,
          request: request,
        ),
      );

      // Natychmiastowy bezpieczny zapis w Android Keystore (zero zapisu jawnego)
      await streamerProvider.applyYouTubeBroadcastTarget(
        serverUrl: bundle.info.ingestionAddress,
        streamKey: bundle.transientStreamKey,
      );

      _activeBroadcast = bundle.info;
      _lastCompletedBroadcast = null;
      _hasEverStreamedActiveBroadcast = false;
      _stage = YouTubeBroadcastStage.ready;
      return bundle.info;
    } on YouTubeAuthException catch (e) {
      if (!e.isCanceled) {
        _errorMessage = e.toString();
      }
      return null;
    } on YouTubeApiException catch (e) {
      _errorMessage = e.toString();
      return null;
    } catch (e) {
      _errorMessage = LogSanitizer.sanitize(
        'Błąd tworzenia transmisji YouTube: $e',
      );
      return null;
    } finally {
      _isCreatingBroadcast = false;
      notifyListeners();
    }
  }

  /// Krok 5: Oznacza, że smartfon rozpoczął (lub wznowił) wysyłanie strumienia RTMPS.
  void markStreamStarted() {
    if (_activeBroadcast == null) return;
    _hasEverStreamedActiveBroadcast = true;
    if (_stage != YouTubeBroadcastStage.streaming) {
      _stage = YouTubeBroadcastStage.streaming;
      notifyListeners();
    }
  }

  /// Krok 6: Oznacza, że smartfon zatrzymał wysyłanie strumienia (ZERO danych w sieci),
  /// ale transmisja pozostaje otwarta na YouTube (do wznowienia lub finalizacji w Kroku 7).
  void markStreamPaused() {
    if (_activeBroadcast == null) return;
    if (_stage == YouTubeBroadcastStage.streaming) {
      _stage = YouTubeBroadcastStage.paused;
      notifyListeners();
    }
  }

  /// Krok 7: Definitywnie finalizuje transmisję na YouTube (`broadcastStatus=complete`),
  /// zatrzymując najpierw aktywny strumień (jeśli trwa), a następnie natychmiast
  /// czyszcząc jednorazowy klucz strumienia z Android Keystore i pamięci RAM.
  ///
  /// Jeśli transmisja nigdy nie była uruchomiona (`stage == ready`), usuwa pusty
  /// zasób `liveBroadcast` z YouTube, aby nie zaśmiecać kanału.
  Future<bool> finalizeBroadcast({
    required StreamerProvider streamerProvider,
    Future<void> Function()? stopActiveStream,
  }) async {
    final broadcast = _activeBroadcast;
    if (broadcast == null) return false;

    _errorMessage = null;
    final previousStage = _stage;
    _stage = YouTubeBroadcastStage.finalizing;
    notifyListeners();

    try {
      if (stopActiveStream != null) {
        await stopActiveStream();
      }

      if (!_hasEverStreamedActiveBroadcast &&
          previousStage == YouTubeBroadcastStage.ready) {
        // Transmisja nigdy nie wyszła w eter — usuń pusty szkic z YouTube.
        await _runWithTokenRefresh<void>(
          (token) => _apiService.deleteBroadcast(
            accessToken: token,
            broadcastId: broadcast.broadcastId,
          ),
        );
      } else {
        try {
          await _runWithTokenRefresh<void>(
            (token) => _apiService.completeBroadcast(
              accessToken: token,
              broadcastId: broadcast.broadcastId,
            ),
          );
        } on YouTubeApiException catch (e) {
          // Jeśli YouTube nie zdążył przejść do stanu `live` przed zamknięciem,
          // usuń pustą transmisję zamiast blokować użytkownika błędem `invalidTransition`.
          if (e.isInvalidTransition) {
            await _runWithTokenRefresh<void>(
              (token) => _apiService.deleteBroadcast(
                accessToken: token,
                broadcastId: broadcast.broadcastId,
              ),
            );
          } else {
            rethrow;
          }
        }
      }

      // SEC-5: Natychmiastowe wyczyszczenie jednorazowego klucza z Keystore po zakończeniu
      await streamerProvider.clearStreamKey();

      _lastCompletedBroadcast = broadcast;
      _activeBroadcast = null;
      _hasEverStreamedActiveBroadcast = false;
      _stage = YouTubeBroadcastStage.completed;
      notifyListeners();
      return true;
    } on YouTubeAuthException catch (e) {
      _stage = previousStage == YouTubeBroadcastStage.streaming
          ? YouTubeBroadcastStage.paused
          : previousStage;
      if (!e.isCanceled) {
        _errorMessage = e.toString();
      }
      notifyListeners();
      return false;
    } on YouTubeApiException catch (e) {
      _stage = previousStage == YouTubeBroadcastStage.streaming
          ? YouTubeBroadcastStage.paused
          : previousStage;
      _errorMessage = e.toString();
      notifyListeners();
      return false;
    } catch (e) {
      _stage = previousStage == YouTubeBroadcastStage.streaming
          ? YouTubeBroadcastStage.paused
          : previousStage;
      _errorMessage = LogSanitizer.sanitize(
        'Błąd finalizacji transmisji na YouTube: $e',
      );
      notifyListeners();
      return false;
    }
  }

  /// Powrót do stanu początkowego po obejrzeniu podsumowania zakończonej transmisji.
  void resetCompletedBroadcast() {
    _lastCompletedBroadcast = null;
    if (_activeBroadcast == null) {
      _stage = YouTubeBroadcastStage.idle;
    }
    _errorMessage = null;
    notifyListeners();
  }

  Future<T> _runWithTokenRefresh<T>(
    Future<T> Function(String accessToken) action,
  ) async {
    var token = await _authService.getValidAccessToken(
      interactiveIfNeeded: true,
    );
    _signedInAccount ??= _authService.currentAccount;

    try {
      return await action(token);
    } on YouTubeApiException catch (e) {
      if (e.isUnauthorized) {
        token = await _authService.getValidAccessToken(
          interactiveIfNeeded: true,
        );
        return await action(token);
      }
      rethrow;
    }
  }

  @override
  void dispose() {
    _apiService.dispose();
    super.dispose();
  }
}
