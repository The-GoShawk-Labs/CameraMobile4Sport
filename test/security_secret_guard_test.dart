import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:volleylive/core/security/log_sanitizer.dart';
import 'package:volleylive/core/security/oauth_config.dart';
import 'package:volleylive/core/security/secure_storage_service.dart';
import 'package:volleylive/data/models/p2p_message.dart';
import 'package:volleylive/data/services/local_signaling_service.dart';
import 'package:volleylive/domain/models/streaming_config.dart';
import 'package:volleylive/domain/services/native_stream_burner_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SecureStorageService.setStorageForTesting(null);
  });

  group('Repository Secret-Leak Guard (Zero Secrets in Git)', () {
    final secretPatterns = <String, RegExp>{
      'Google OAuth Client Secret (GOCSPX)': RegExp(r'GOCSPX-[A-Za-z0-9\-_]{10,}'),
      'Google API Key (AIza)': RegExp(r'AIza[0-9A-Za-z\-_]{20,}'),
      'Google OAuth Access Token (ya29)': RegExp(r'ya29\.[A-Za-z0-9\-._~+/]{12,}'),
      'Hardcoded YouTube Stream Key': RegExp(
        r'\b[a-z0-9]{4}(?:-[a-z0-9]{4}){4}\b',
        caseSensitive: false,
      ),
      'Populated client_secret field': RegExp(
        r'"client_secret"\s*:\s*"[^"\s]{6,}"',
        caseSensitive: false,
      ),
    };

    test('No tracked source files contain hardcoded secrets or stream keys', () {
      final scanDirs = [
        Directory('lib'),
        Directory('android/app/src'),
        Directory('config'),
      ];

      final findings = <String>[];

      for (final dir in scanDirs) {
        if (!dir.existsSync()) continue;
        for (final entity in dir.listSync(recursive: true)) {
          if (entity is! File) continue;
          final normalizedPath = entity.path.replaceAll('\\', '/');
          if (normalizedPath.endsWith('.local.json')) continue;
          if (!normalizedPath.endsWith('.dart') &&
              !normalizedPath.endsWith('.kt') &&
              !normalizedPath.endsWith('.xml') &&
              !normalizedPath.endsWith('.json')) {
            continue;
          }

          final content = entity.readAsStringSync();
          for (final entry in secretPatterns.entries) {
            for (final match in entry.value.allMatches(content)) {
              final matchedText = match.group(0) ?? '';
              if (matchedText.toLowerCase() == 'xxxx-xxxx-xxxx-xxxx-xxxx') {
                continue;
              }
              findings.add('${entry.key} in $normalizedPath');
              break;
            }
          }
        }
      }

      expect(
        findings,
        isEmpty,
        reason: 'Wykryto potencjalny wyciek sekretu w kodzie źródłowym: $findings',
      );
    });

    test('.gitignore blocks local OAuth, keystore, and credential files', () {
      final gitignore = File('.gitignore').readAsStringSync();
      expect(gitignore, contains('config/*.local.json'));
      expect(gitignore, contains('**/client_secret*.json'));
      expect(gitignore, contains('.env'));
      expect(gitignore, contains('*.jks'));
      expect(gitignore, contains('*.keystore'));
      expect(gitignore, contains('**/google-services.json'));
    });

    test('config/oauth.example.json contains no real client ID or secret', () {
      final exampleContent = File('config/oauth.example.json').readAsStringSync();
      expect(exampleContent, contains('GOOGLE_ANDROID_CLIENT_ID'));
      expect(exampleContent, isNot(contains('.apps.googleusercontent.com')));
      expect(exampleContent, isNot(contains('client_secret')));
      expect(exampleContent, isNot(contains('GOCSPX-')));
    });

    test('SEC-3: RootEncoderLiveStreamService.kt does not silently downgrade RTMPS to RTMP', () {
      final ktSource = File(
        'android/app/src/main/kotlin/com/goshawk/volleylive/stream/RootEncoderLiveStreamService.kt',
      ).readAsStringSync();
      expect(ktSource, isNot(contains('a.rtmp.youtube.com')));
      expect(ktSource, isNot(contains('b.rtmp.youtube.com')));
      expect(ktSource, isNot(contains('replaceFirst("rtmps://", "rtmp://"')));
    });
  });

  group('Cybersecurity Audit Remediations (SEC-1 & SEC-2)', () {
    test('SEC-1: PhoneAStatusSyncPayload.toMap NEVER serializes raw streamKey', () {
      const payload = PhoneAStatusSyncPayload(
        isRecording: false,
        isStreaming: true,
        hasStreamKey: true,
        maskedStreamKey: '•••• •••• •••• ab12',
        streamKey: 'never-serialize-this-secret-key',
      );

      final map = payload.toMap();
      expect(map.containsKey('streamKey'), isFalse);
      expect(map['hasStreamKey'], isTrue);
      expect(map['maskedStreamKey'], equals('•••• •••• •••• ab12'));
    });

    test('SEC-1: LocalSignalingService blocks hub broadcast of sensitive stream control messages', () {
      final cfgMsg = P2PMessage.updateStreamConfig(
        senderRole: 'phone_b_controller',
        config: const StreamConfig(streamKey: 'secret-key-123'),
      );
      final cmdMsg = P2PMessage.commandStream(
        senderRole: 'phone_b_controller',
        action: 'start',
        config: const StreamConfig(streamKey: 'secret-key-123'),
      );
      final hbMsg = P2PMessage.heartbeat(senderRole: 'phone_b_controller');

      expect(
        LocalSignalingService.isSensitiveStreamControlPayload(cfgMsg.toJson()),
        isTrue,
      );
      expect(
        LocalSignalingService.isSensitiveStreamControlPayload(cmdMsg.toJson()),
        isTrue,
      );
      expect(
        LocalSignalingService.isSensitiveStreamControlPayload(hbMsg.toJson()),
        isFalse,
      );
    });

    test('SEC-2: NativeStreamBurnerBridge.stopStream wipes cached credentials from RAM', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('com.goshawk.volleylive/live_stream_bridge'),
            (call) async => true,
          );

      final bridge = NativeStreamBurnerBridge();
      await bridge.startStream(
        'rtmps://a.rtmps.youtube.com/live2/temp-key',
        1920,
        1080,
        6800000,
        30,
        streamKey: 'temp-key',
      );
      expect(bridge.hasCachedCredentials, isTrue);

      await bridge.stopStream();
      expect(bridge.hasCachedCredentials, isFalse);
    });
  });

  group('StreamConfig Key Storage & Migration Security', () {
    test('Default StreamConfig has empty streamKey and uses encrypted RTMPS', () {
      const config = StreamConfig();
      expect(config.streamKey, isEmpty);
      expect(config.serverUrl, startsWith('rtmps://'));
      expect(config.isRtmps, isTrue);
    });

    test('StreamConfig.toMap omits raw streamKey by default', () {
      const config = StreamConfig(
        serverUrl: 'rtmps://a.rtmps.youtube.com/live2',
        streamKey: 'super-secret-key-value',
      );

      final defaultMap = config.toMap();
      expect(defaultMap.containsKey('streamKey'), isFalse);
      expect(config.toSafeMap().containsKey('streamKey'), isFalse);
      expect(config.toString(), isNot(contains('super-secret-key-value')));

      final explicitP2pMap = config.toMap(includeStreamKey: true);
      expect(explicitP2pMap['streamKey'], equals('super-secret-key-value'));
    });

    test('saveToPreferences NEVER persists plaintext streamKey and wipes legacy key', () async {
      SharedPreferences.setMockInitialValues({
        StreamConfig.prefKeyDirectStreamKey: 'legacy-plaintext-key',
      });

      const config = StreamConfig(
        serverUrl: 'rtmps://a.rtmps.youtube.com/live2',
        streamKey: 'raw-in-memory-secret',
        credentialReference: 'cred_ref_safe_1',
      );
      await config.saveToPreferences();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(StreamConfig.prefKeyDirectStreamKey), isNull);
      expect(prefs.getString(StreamConfig.prefKeyCredRef), equals('cred_ref_safe_1'));
      for (final key in prefs.getKeys()) {
        final val = prefs.get(key)?.toString() ?? '';
        expect(val, isNot(contains('raw-in-memory-secret')));
        expect(val, isNot(contains('legacy-plaintext-key')));
      }
    });

    test('loadFromPreferences migrates legacy plaintext streamKey into Keystore and deletes it', () async {
      SharedPreferences.setMockInitialValues({
        StreamConfig.prefKeyServerUrl: 'rtmps://a.rtmps.youtube.com/live2',
        StreamConfig.prefKeyDirectStreamKey: 'migrated-key-value-99',
      });

      final loaded = await StreamConfig.loadFromPreferences();
      final prefs = await SharedPreferences.getInstance();

      expect(prefs.getString(StreamConfig.prefKeyDirectStreamKey), isNull);
      expect(loaded.streamKey, isEmpty);
      expect(loaded.credentialReference, isNotEmpty);
      expect(loaded.serverUrl, equals('rtmps://a.rtmps.youtube.com/live2'));

      final resolved = await loaded.resolveEffectiveStreamKey();
      expect(resolved, equals('migrated-key-value-99'));
    });
  });

  group('LogSanitizer & OAuthConfig Validation', () {
    test('LogSanitizer redacts Bearer tokens, Google tokens, secrets, and RTMPS keys', () {
      const rawLog =
          'Header Authorization: Bearer ya29.a0AfH6SM_secret_token_value '
          'url=rtmps://a.rtmps.youtube.com/live2/abcd-1234-efgh-5678-ijkl '
          'secret=GOCSPX-fakeSecretValue12345';

      final cleaned = LogSanitizer.sanitize(rawLog);
      expect(cleaned, isNot(contains('ya29.')));
      expect(cleaned, isNot(contains('abcd-1234-efgh-5678-ijkl')));
      expect(cleaned, isNot(contains('GOCSPX-')));
      expect(cleaned, contains('Bearer [REDACTED]'));
      expect(cleaned, contains('rtmps://a.rtmps.youtube.com/live2/[REDACTED]'));
    });

    test('OAuthConfig validates Android Client IDs, rejects secrets, and defines PKCE redirect URI', () {
      expect(
        OAuthConfig.redirectUri,
        equals('com.goshawk.volleylive.volleylive:/oauth2redirect'),
      );
      expect(OAuthConfig.isValidClientId(''), isFalse);
      expect(OAuthConfig.isValidClientId('GOCSPX-never-valid-secret'), isFalse);
      expect(
        OAuthConfig.isValidClientId('YOUR-CLIENT-ID.apps.googleusercontent.com'),
        isFalse,
      );
      expect(
        OAuthConfig.isValidClientId(
          '123456789012-abc123def456.apps.googleusercontent.com',
        ),
        isTrue,
      );
    });
  });
}
