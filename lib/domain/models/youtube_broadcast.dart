import 'package:volleylive/domain/models/streaming_config.dart';

/// Etap cyklu życia transmisji YouTube Live w 7-krokowym przepływie (styl SportCam).
enum YouTubeBroadcastStage {
  /// Brak przygotowanej transmisji YouTube.
  idle,

  /// Krok 4: Transmisja utworzona na YouTube (`enableAutoStart=true`, `enableAutoStop=false`).
  /// Klucz zapisany w Keystore, smartfon jeszcze NIE wysyła strumienia.
  ready,

  /// Krok 5: Smartfon aktywnie wysyła strumień RTMPS -> YouTube LIVE.
  streaming,

  /// Krok 6: Wysyłanie strumienia zatrzymane na smartfonie (ZERO ruchu wideo),
  /// ale transmisja pozostaje otwarta na YouTube (można wznowić lub zakończyć).
  paused,

  /// Krok 7 (w trakcie): Wykonywanie finalizacji `transition(complete)` na YouTube.
  finalizing,

  /// Krok 7 (zakończony): Transmisja definitywnie zamknięta na YouTube (zapisana jako VOD),
  /// jednorazowy klucz wyczyszczony z Keystore i pamięci RAM.
  completed,
}

/// Status prywatności transmisji na żywo w YouTube.
enum YouTubePrivacyStatus {
  unlisted('unlisted', 'Niepubliczna', 'Tylko osoby z linkiem'),
  public('public', 'Publiczna', 'Widoczna dla wszystkich'),
  private('private', 'Prywatna', 'Tylko dla Ciebie');

  final String apiValue;
  final String shortLabel;
  final String description;
  const YouTubePrivacyStatus(this.apiValue, this.shortLabel, this.description);

  String get label => '$shortLabel ($description)';

  static YouTubePrivacyStatus fromApiValue(String? value) {
    return YouTubePrivacyStatus.values.firstWhere(
      (e) => e.apiValue == value,
      orElse: () => YouTubePrivacyStatus.unlisted,
    );
  }
}

/// Preferowane opóźnienie transmisji YouTube Live.
enum YouTubeLatencyPreference {
  low('low', 'Niskie (zalecane)'),
  normal('normal', 'Normalne (stabilne)'),
  ultraLow('ultraLow', 'Bardzo niskie');

  final String apiValue;
  final String label;
  const YouTubeLatencyPreference(this.apiValue, this.label);

  static YouTubeLatencyPreference fromApiValue(String? value) {
    return YouTubeLatencyPreference.values.firstWhere(
      (e) => e.apiValue == value,
      orElse: () => YouTubeLatencyPreference.low,
    );
  }
}

/// Informacje o wybranym kanale YouTube (w tym Brand Account).
class YouTubeChannelInfo {
  final String channelId;
  final String title;
  final String? customUrl;

  const YouTubeChannelInfo({
    required this.channelId,
    required this.title,
    this.customUrl,
  });
}

/// Bezpieczna reprezentacja zalogowanego konta Google / kanału YouTube (bez żadnych tokenów).
class YouTubeSignedInAccount {
  final String email;
  final String? displayName;
  final String? photoUrl;
  final String? channelId;
  final String? channelTitle;

  const YouTubeSignedInAccount({
    required this.email,
    this.displayName,
    this.photoUrl,
    this.channelId,
    this.channelTitle,
  });

  YouTubeSignedInAccount copyWithChannel(YouTubeChannelInfo channel) {
    return YouTubeSignedInAccount(
      email: email,
      displayName: displayName,
      photoUrl: photoUrl,
      channelId: channel.channelId,
      channelTitle: channel.title,
    );
  }

  /// Preferowana etykieta w UI: nazwa kanału YouTube (szczególnie ważne dla Brand Accounts).
  String get displayLabel {
    if (channelTitle != null && channelTitle!.trim().isNotEmpty) {
      return email.trim().isNotEmpty
          ? '${channelTitle!.trim()} ($email)'
          : channelTitle!.trim();
    }
    if (displayName != null && displayName!.trim().isNotEmpty) {
      return email.trim().isNotEmpty
          ? '${displayName!.trim()} ($email)'
          : displayName!.trim();
    }
    return email.trim().isNotEmpty ? email : 'Konto YouTube';
  }
}

/// Parametry żądania utworzenia nowej transmisji w YouTube Live Streaming API.
///
/// Domyślnie `enableAutoStart: true` oraz `enableAutoStop: false` — pozwala to:
/// - uruchomić transmisję automatycznie po naciśnięciu START (Krok 5),
/// - zatrzymać strumień przyciskiem STOP bez zamykania transmisji na YouTube (Krok 6),
/// - jawnie sfinalizować transmisję na YouTube przyciskiem ZAKOŃCZ (Krok 7).
class YouTubeBroadcastCreateRequest {
  final String title;
  final String description;
  final DateTime scheduledStartTimeUtc;
  final YouTubePrivacyStatus privacyStatus;
  final YouTubeLatencyPreference latencyPreference;
  final bool enableAutoStart;
  final bool enableAutoStop;
  final String resolution; // '1080p' | '720p'
  final String frameRate; // '30fps' | '60fps'

  YouTubeBroadcastCreateRequest({
    required this.title,
    this.description = '',
    DateTime? scheduledStartTimeUtc,
    this.privacyStatus = YouTubePrivacyStatus.unlisted,
    this.latencyPreference = YouTubeLatencyPreference.low,
    this.enableAutoStart = true,
    this.enableAutoStop = false,
    this.resolution = '1080p',
    this.frameRate = '30fps',
  }) : scheduledStartTimeUtc = (scheduledStartTimeUtc ?? DateTime.now()).toUtc();

  /// Tworzy żądanie dopasowane rozdzielczością i klatkażem do bieżącego [StreamConfig].
  factory YouTubeBroadcastCreateRequest.fromStreamConfig({
    required String title,
    String description = '',
    required StreamConfig config,
    YouTubePrivacyStatus privacyStatus = YouTubePrivacyStatus.unlisted,
    YouTubeLatencyPreference latencyPreference = YouTubeLatencyPreference.low,
    bool enableAutoStart = true,
    bool enableAutoStop = false,
    DateTime? scheduledStartTimeUtc,
  }) {
    final res = config.height >= 1080 ? '1080p' : '720p';
    final fps = config.fps >= 60 ? '60fps' : '30fps';
    return YouTubeBroadcastCreateRequest(
      title: title,
      description: description,
      scheduledStartTimeUtc: scheduledStartTimeUtc,
      privacyStatus: privacyStatus,
      latencyPreference: latencyPreference,
      enableAutoStart: enableAutoStart,
      enableAutoStop: enableAutoStop,
      resolution: res,
      frameRate: fps,
    );
  }

  /// Waliduje dane wejściowe przed wysłaniem do YouTube API.
  String? validate() {
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) {
      return 'Tytuł transmisji nie może być pusty.';
    }
    if (cleanTitle.length > 100) {
      return 'Tytuł transmisji może mieć maksymalnie 100 znaków.';
    }
    if (description.length > 5000) {
      return 'Opis transmisji może mieć maksymalnie 5000 znaków.';
    }
    if (resolution != '1080p' && resolution != '720p') {
      return 'Nieobsługiwana rozdzielczość strumienia YouTube: $resolution.';
    }
    if (frameRate != '30fps' && frameRate != '60fps') {
      return 'Nieobsługiwany klatkaż strumienia YouTube: $frameRate.';
    }
    return null;
  }
}

/// Bezpieczne metadane utworzonej transmisji do prezentacji w UI.
///
/// CELOWO nie przechowuje klucza strumienia (`streamName`) — ten trafia
/// bezpośrednio do sprzętowego Android Keystore (`SecureStorageService`).
class YouTubeBroadcastInfo {
  final String broadcastId;
  final String streamId;
  final String title;
  final YouTubePrivacyStatus privacyStatus;
  final YouTubeLatencyPreference latencyPreference;
  final String ingestionAddress;
  final bool usesEncryptedRtmps;
  final DateTime createdAtUtc;

  const YouTubeBroadcastInfo({
    required this.broadcastId,
    required this.streamId,
    required this.title,
    required this.privacyStatus,
    required this.latencyPreference,
    required this.ingestionAddress,
    required this.usesEncryptedRtmps,
    required this.createdAtUtc,
  });

  String get watchUrl => 'https://youtu.be/$broadcastId';
  String get studioUrl =>
      'https://studio.youtube.com/video/$broadcastId/livestreaming';
}

/// Tymczasowy wynik utworzenia i powiązania transmisji zwracany przez API.
/// Pole [transientStreamKey] należy natychmiast zapisać w `SecureStorageService`
/// i nigdy nie utrwalać w `SharedPreferences`, modelach UI ani logach.
class YouTubeCreatedBroadcastBundle {
  final YouTubeBroadcastInfo info;
  final String transientStreamKey;

  const YouTubeCreatedBroadcastBundle({
    required this.info,
    required this.transientStreamKey,
  });

  @override
  String toString() =>
      'YouTubeCreatedBroadcastBundle(broadcastId: ${info.broadcastId}, streamId: ${info.streamId}, encrypted: ${info.usesEncryptedRtmps})';
}
