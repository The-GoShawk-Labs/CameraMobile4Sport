/// Centralny sanitizer chroniący logi, telemetrię i komunikaty wyjątków
/// przed przypadkowym wyciekiem tokenów OAuth 2.0 oraz kluczy strumienia RTMP/RTMPS.
class LogSanitizer {
  static const String redacted = '[REDACTED]';

  static final RegExp _bearerRegex = RegExp(
    r'Bearer\s+[A-Za-z0-9\-._~+/]+=*',
    caseSensitive: false,
  );

  static final RegExp _googleAccessTokenRegex = RegExp(
    r'ya29\.[A-Za-z0-9\-._~+/]+',
  );

  static final RegExp _googleClientSecretRegex = RegExp(
    r'GOCSPX-[A-Za-z0-9\-_]+',
  );

  static final RegExp _googleApiKeyRegex = RegExp(
    r'AIza[0-9A-Za-z\-_]{20,}',
  );

  static final RegExp _youtubeStreamKeyRegex = RegExp(
    r'\b[a-z0-9]{4}(?:-[a-z0-9]{4}){3,4}\b',
    caseSensitive: false,
  );

  static final RegExp _rtmpEndpointWithKeyRegex = RegExp(
    r'(rtmps?://[^\s/]+/(?:live2|rtmp|live)/)([^\s/?#"]+)',
    caseSensitive: false,
  );

  /// Usuwa wrażliwe tokeny, sekrety i klucze strumienia z dowolnego tekstu.
  static String sanitize(String input, {Iterable<String> knownSecrets = const []}) {
    if (input.isEmpty) return input;
    var result = input;

    for (final secret in knownSecrets) {
      final trimmed = secret.trim();
      if (trimmed.length >= 4) {
        result = result.replaceAll(trimmed, redacted);
      }
    }

    result = result.replaceAll(_bearerRegex, 'Bearer $redacted');
    result = result.replaceAll(_googleAccessTokenRegex, redacted);
    result = result.replaceAll(_googleClientSecretRegex, redacted);
    result = result.replaceAll(_googleApiKeyRegex, redacted);
    result = result.replaceAllMapped(
      _rtmpEndpointWithKeyRegex,
      (m) => '${m.group(1)}$redacted',
    );
    result = result.replaceAll(_youtubeStreamKeyRegex, redacted);

    return result;
  }

  /// Maskuje klucz transmisji w pełnym adresie RTMP/RTMPS (np. `rtmps://a.rtmps.youtube.com/live2/[REDACTED]`).
  static String maskEndpoint(String endpoint) {
    final trimmed = endpoint.trim();
    if (trimmed.isEmpty) return '';
    return sanitize(trimmed);
  }
}
