import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:volleylive/core/theme/app_theme.dart';
import 'package:volleylive/domain/models/youtube_broadcast.dart';
import 'package:volleylive/presentation/providers/match_provider.dart';
import 'package:volleylive/presentation/providers/streamer_provider.dart';
import 'package:volleylive/presentation/providers/youtube_broadcast_provider.dart';

/// Wspólny dialog potwierdzenia dla Kroku 7 (finalizacja transmisji na YouTube).
Future<bool> showFinalizeYouTubeBroadcastDialog(
  BuildContext context, {
  required String broadcastTitle,
  required bool wasStreamStarted,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: AppTheme.surfaceCard,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: const Row(
        children: [
          Icon(Icons.stop_circle_outlined, color: AppTheme.redLive, size: 22),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'Zakończyć transmisję na YouTube?',
              style: TextStyle(color: Colors.white, fontSize: 16),
            ),
          ),
        ],
      ),
      content: Text(
        wasStreamStarted
            ? 'Transmisja „$broadcastTitle” zostanie trwale zamknięta na YouTube i zapisana jako nagranie na kanale. Nie będzie można jej już wznowić.'
            : 'Transmisja „$broadcastTitle” nie była jeszcze nadawana. Zostanie anulowana i usunięta z YouTube, a jednorazowy klucz zostanie wyczyszczony z telefonu.',
        style: const TextStyle(color: Colors.white70, fontSize: 13),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Anuluj', style: TextStyle(color: Colors.white70)),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppTheme.redLive,
            foregroundColor: Colors.white,
          ),
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(
            wasStreamStarted ? 'Zakończ na YouTube' : 'Anuluj transmisję',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
      ],
    ),
  );
  return confirmed == true;
}

/// Kreator i panel sterowania transmisją YouTube Live (Kroki 2–7 w stylu SportCam).
///
/// Ukrywa szczegóły techniczne RTMP i klucz strumienia — prowadzi użytkownika przez:
/// - Krok 3: Webowe logowanie Google (Chrome Custom Tabs + PKCE, bez `client_secret`)
/// - Krok 4: Utworzenie transmisji (`enableAutoStart=true`, `enableAutoStop=false`)
/// - Krok 5: START transmisji (wysyłanie strumienia RTMPS)
/// - Krok 6: STOP strumienia (wstrzymanie bez zamykania na YouTube)
/// - Krok 7: ZAKOŃCZ transmisję (finalizacja `complete` na YouTube + czyszczenie Keystore)
class YouTubeBroadcastCreatorCard extends StatefulWidget {
  final ValueChanged<YouTubeBroadcastInfo>? onBroadcastCreated;
  final Future<void> Function()? onStartStreamRequested;
  final Future<void> Function()? onStopStreamRequested;
  final Future<void> Function()? onStopActiveStreamForFinalize;
  final bool isStreamCurrentlyLive;

  const YouTubeBroadcastCreatorCard({
    super.key,
    this.onBroadcastCreated,
    this.onStartStreamRequested,
    this.onStopStreamRequested,
    this.onStopActiveStreamForFinalize,
    this.isStreamCurrentlyLive = false,
  });

  @override
  State<YouTubeBroadcastCreatorCard> createState() =>
      _YouTubeBroadcastCreatorCardState();
}

class _YouTubeBroadcastCreatorCardState
    extends State<YouTubeBroadcastCreatorCard> {
  final _titleController = TextEditingController();
  final _descriptionController = TextEditingController(
    text: 'Transmisja sportowa na żywo realizowana przez VolleyLive.',
  );
  YouTubePrivacyStatus _privacyStatus = YouTubePrivacyStatus.unlisted;
  YouTubeLatencyPreference _latencyPreference = YouTubeLatencyPreference.low;
  bool _showAdvancedOptions = false;

  YouTubeBroadcastProvider? _maybeWatchYouTube(BuildContext context) {
    try {
      return Provider.of<YouTubeBroadcastProvider>(context, listen: true);
    } on ProviderNotFoundException {
      return null;
    }
  }

  YouTubeBroadcastProvider? _maybeReadYouTube(BuildContext context) {
    try {
      return Provider.of<YouTubeBroadcastProvider>(context, listen: false);
    } on ProviderNotFoundException {
      return null;
    }
  }

  MatchProvider? _maybeReadMatch(BuildContext context) {
    try {
      return Provider.of<MatchProvider>(context, listen: false);
    } on ProviderNotFoundException {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    _prefillTitleFromMatch();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final yt = _maybeReadYouTube(context);
      if (yt != null) {
        unawaited(yt.initialize());
      }
    });
  }

  void _prefillTitleFromMatch() {
    final match = _maybeReadMatch(context);
    final dateStr = DateFormat('dd.MM.yyyy').format(DateTime.now());
    if (match != null) {
      final teamA = match.session.teamA.trim();
      final teamB = match.session.teamB.trim();
      if (teamA.isNotEmpty && teamB.isNotEmpty) {
        _titleController.text = '$teamA vs $teamB — LIVE ($dateStr)';
        return;
      }
    }
    _titleController.text = 'Mecz na żywo — VolleyLive ($dateStr)';
  }

  @override
  void dispose() {
    _titleController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  Future<void> _handleCreateBroadcast(
    YouTubeBroadcastProvider yt,
    StreamerProvider streamer,
  ) async {
    final request = YouTubeBroadcastCreateRequest.fromStreamConfig(
      title: _titleController.text,
      description: _descriptionController.text,
      config: streamer.config,
      privacyStatus: _privacyStatus,
      latencyPreference: _latencyPreference,
      enableAutoStart: true,
      enableAutoStop: false,
    );

    final created = await yt.createBroadcast(
      request: request,
      streamerProvider: streamer,
    );

    if (created != null && mounted) {
      widget.onBroadcastCreated?.call(created);
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          backgroundColor: AppTheme.greenLive,
          content: Text(
            'Utworzono transmisję na YouTube! Naciśnij START, aby rozpocząć nadawanie.',
            style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
          ),
          duration: Duration(seconds: 3),
        ),
      );
    }
  }

  Future<void> _handleFinalize(
    YouTubeBroadcastProvider yt,
    StreamerProvider streamer,
  ) async {
    final info = yt.activeBroadcast;
    if (info == null) return;
    final confirmed = await showFinalizeYouTubeBroadcastDialog(
      context,
      broadcastTitle: info.title,
      wasStreamStarted: yt.stage != YouTubeBroadcastStage.ready,
    );
    if (!confirmed || !mounted) return;

    final ok = await yt.finalizeBroadcast(
      streamerProvider: streamer,
      stopActiveStream: widget.onStopActiveStreamForFinalize,
    );
    if (ok && mounted) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          backgroundColor: AppTheme.greenLive,
          content: Text(
            'Transmisja została zakończona na YouTube i klucz został wyczyszczony.',
            style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
          ),
        ),
      );
    }
  }

  Future<void> _copyWatchUrl(String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (mounted) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Skopiowano link do transmisji YouTube!'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final yt = _maybeWatchYouTube(context);
    if (yt == null) {
      return const SizedBox.shrink();
    }
    final streamer = context.watch<StreamerProvider>();

    final activeStep = !yt.isSignedIn
        ? 1
        : (yt.hasOpenBroadcast || yt.stage == YouTubeBroadcastStage.completed
              ? 3
              : 2);

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF171318),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: AppTheme.redLive.withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header + 3-step visual progress bar
          Row(
            children: [
              const Icon(
                Icons.play_circle_fill,
                color: AppTheme.redLive,
                size: 22,
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'YouTube Live',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              _buildStepPill('1. Konto', activeStep >= 1, activeStep == 1),
              const SizedBox(width: 4),
              _buildStepPill('2. Utwórz', activeStep >= 2, activeStep == 2),
              const SizedBox(width: 4),
              _buildStepPill('3. LIVE', activeStep >= 3, activeStep == 3),
            ],
          ),
          const SizedBox(height: 12),

          if (!yt.isOAuthConfigured)
            _buildMissingConfigBanner()
          else if (!yt.isSignedIn)
            _buildWebSignInCard(yt)
          else if (yt.stage == YouTubeBroadcastStage.completed &&
              yt.lastCompletedBroadcast != null)
            _buildCompletedSummaryCard(yt, yt.lastCompletedBroadcast!)
          else if (yt.hasOpenBroadcast && yt.activeBroadcast != null)
            _buildActiveBroadcastControlPanel(yt, streamer, yt.activeBroadcast!)
          else
            _buildCreateBroadcastForm(yt, streamer),

          if (yt.errorMessage != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFE53935).withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: const Color(0xFFE53935).withValues(alpha: 0.55),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.error_outline,
                    color: Color(0xFFFF6E6E),
                    size: 16,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      yt.errorMessage!,
                      style: const TextStyle(
                        color: Color(0xFFFFB4B4),
                        fontSize: 11,
                      ),
                    ),
                  ),
                  InkWell(
                    onTap: yt.clearError,
                    child: const Icon(
                      Icons.close,
                      size: 15,
                      color: Colors.white54,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStepPill(String label, bool completed, bool current) {
    final bg = current
        ? AppTheme.redLive
        : (completed
              ? AppTheme.greenLive.withValues(alpha: 0.22)
              : Colors.white10);
    final fg = current
        ? Colors.white
        : (completed ? AppTheme.greenLive : Colors.white54);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: fg,
          fontSize: 9.5,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  Widget _buildMissingConfigBanner() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.amberAccent.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.amberAccent.withValues(alpha: 0.45)),
      ),
      child: const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.lock_outline, color: AppTheme.amberAccent, size: 17),
              SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Wymagana lokalna konfiguracja OAuth (poza Git)',
                  style: TextStyle(
                    color: AppTheme.amberAccent,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 6),
          Text(
            'Utwórz lokalny plik config/oauth.local.json z kluczem GOOGLE_ANDROID_CLIENT_ID '
            '(instrukcja w docs/YOUTUBE_OAUTH_SETUP.md) i uruchom aplikację z flagą '
            '--dart-define-from-file=config/oauth.local.json.',
            style: TextStyle(color: Colors.white70, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildWebSignInCard(YouTubeBroadcastProvider yt) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Zaloguj się na swoje konto YouTube przez bezpieczną przeglądarkę Google (Chrome Custom Tabs). Możesz wybrać kanał prywatny lub kanał marki klubu (Brand Account).',
          style: TextStyle(color: Colors.white70, fontSize: 12),
        ),
        const SizedBox(height: 8),
        const Row(
          children: [
            Icon(Icons.verified_user_outlined, color: AppTheme.greenLive, size: 14),
            SizedBox(width: 6),
            Expanded(
              child: Text(
                'OAuth 2.0 + PKCE • Zero haseł w aplikacji • Szyfrowany RTMPS',
                style: TextStyle(color: AppTheme.greenLive, fontSize: 10.5),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        ElevatedButton.icon(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppTheme.redLive,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 13),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          onPressed: yt.isAuthorizing ? null : () => yt.signIn(),
          icon: yt.isAuthorizing
              ? const SizedBox(
                  width: 17,
                  height: 17,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.open_in_browser, size: 20),
          label: Text(
            yt.isAuthorizing
                ? 'OTWIERANIE LOGOWANIA GOOGLE...'
                : 'ZALOGUJ NA YOUTUBE (PRZEGLĄDARKA)',
            style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12.5),
          ),
        ),
      ],
    );
  }

  Widget _buildAccountBar(YouTubeBroadcastProvider yt) {
    final account = yt.signedInAccount!;
    final isBusy = yt.isCreatingBroadcast || yt.isFinalizingBroadcast;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: AppTheme.surfaceCard,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white12),
      ),
      child: Row(
        children: [
          const Icon(Icons.account_circle, color: AppTheme.greenLive, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  account.channelTitle?.isNotEmpty == true
                      ? 'Kanał: ${account.channelTitle}'
                      : account.displayLabel,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11.5,
                    fontWeight: FontWeight.bold,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                if (account.email.isNotEmpty &&
                    account.channelTitle?.isNotEmpty == true)
                  Text(
                    account.email,
                    style: const TextStyle(color: Colors.white54, fontSize: 10),
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              minimumSize: const Size(0, 28),
              foregroundColor: Colors.white70,
            ),
            onPressed: isBusy ? null : () => yt.signOut(),
            child: const Text('Wyloguj', style: TextStyle(fontSize: 11)),
          ),
          TextButton(
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              minimumSize: const Size(0, 28),
              foregroundColor: const Color(0xFFFF8A80),
            ),
            onPressed: isBusy ? null : () => yt.disconnect(),
            child: const Text('Odłącz', style: TextStyle(fontSize: 11)),
          ),
        ],
      ),
    );
  }

  Widget _buildCreateBroadcastForm(
    YouTubeBroadcastProvider yt,
    StreamerProvider streamer,
  ) {
    final resLabel = streamer.config.height >= 1080 ? '1080p' : '720p';
    final fpsLabel = streamer.config.fps >= 60 ? '60fps' : '30fps';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildAccountBar(yt),
        const SizedBox(height: 12),

        TextField(
          controller: _titleController,
          maxLength: 100,
          style: const TextStyle(color: Colors.white, fontSize: 13),
          decoration: InputDecoration(
            labelText: 'Tytuł transmisji',
            labelStyle:
                const TextStyle(color: AppTheme.cyanAccent, fontSize: 11.5),
            counterStyle: const TextStyle(color: Colors.white38, fontSize: 9.5),
            filled: true,
            fillColor: AppTheme.surfaceCard,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
        const SizedBox(height: 6),

        const Text(
          'Widoczność transmisji:',
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: YouTubePrivacyStatus.values.map((status) {
            final selected = _privacyStatus == status;
            return Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => setState(() => _privacyStatus = status),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    decoration: BoxDecoration(
                      color: selected
                          ? AppTheme.cyanAccent.withValues(alpha: 0.2)
                          : AppTheme.surfaceCard,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: selected ? AppTheme.cyanAccent : Colors.white12,
                        width: selected ? 1.5 : 1,
                      ),
                    ),
                    child: Column(
                      children: [
                        Icon(
                          status == YouTubePrivacyStatus.public
                              ? Icons.public
                              : (status == YouTubePrivacyStatus.unlisted
                                    ? Icons.link
                                    : Icons.lock_outline),
                          size: 16,
                          color: selected ? AppTheme.cyanAccent : Colors.white60,
                        ),
                        const SizedBox(height: 3),
                        Text(
                          status.shortLabel,
                          style: TextStyle(
                            color: selected ? Colors.white : Colors.white70,
                            fontSize: 10.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 8),

        // Collapsible advanced options to keep default UI clean
        InkWell(
          onTap: () =>
              setState(() => _showAdvancedOptions = !_showAdvancedOptions),
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Icon(
                  _showAdvancedOptions ? Icons.expand_less : Icons.expand_more,
                  color: Colors.white54,
                  size: 18,
                ),
                const SizedBox(width: 4),
                Text(
                  'Opcje zaawansowane ($resLabel • $fpsLabel • ${_latencyPreference.label})',
                  style: const TextStyle(color: Colors.white54, fontSize: 10.5),
                ),
              ],
            ),
          ),
        ),
        if (_showAdvancedOptions) ...[
          const SizedBox(height: 6),
          TextField(
            controller: _descriptionController,
            maxLines: 2,
            style: const TextStyle(color: Colors.white, fontSize: 12),
            decoration: InputDecoration(
              labelText: 'Opis transmisji (opcjonalny)',
              labelStyle: const TextStyle(color: Colors.white60, fontSize: 11),
              filled: true,
              fillColor: AppTheme.surfaceCard,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<YouTubeLatencyPreference>(
            initialValue: _latencyPreference,
            isExpanded: true,
            dropdownColor: AppTheme.surfaceCard,
            style: const TextStyle(color: Colors.white, fontSize: 12),
            decoration: InputDecoration(
              labelText: 'Opóźnienie (Latency)',
              labelStyle:
                  const TextStyle(color: AppTheme.cyanAccent, fontSize: 11),
              filled: true,
              fillColor: AppTheme.surfaceCard,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
            ),
            items: YouTubeLatencyPreference.values
                .map(
                  (lat) => DropdownMenuItem(
                    value: lat,
                    child: Text(lat.label, overflow: TextOverflow.ellipsis),
                  ),
                )
                .toList(),
            onChanged: (val) {
              if (val != null) {
                setState(() => _latencyPreference = val);
              }
            },
          ),
        ],

        const SizedBox(height: 12),
        ElevatedButton.icon(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppTheme.redLive,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 13),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          onPressed: yt.isCreatingBroadcast
              ? null
              : () => _handleCreateBroadcast(yt, streamer),
          icon: yt.isCreatingBroadcast
              ? const SizedBox(
                  width: 17,
                  height: 17,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.add_circle_outline, size: 20),
          label: Text(
            yt.isCreatingBroadcast
                ? 'TWORZENIE TRANSMISJI...'
                : 'UTWÓRZ TRANSMISJĘ NA YOUTUBE',
            style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12.5),
          ),
        ),
      ],
    );
  }

  Widget _buildActiveBroadcastControlPanel(
    YouTubeBroadcastProvider yt,
    StreamerProvider streamer,
    YouTubeBroadcastInfo info,
  ) {
    final isStreaming =
        widget.isStreamCurrentlyLive ||
        yt.stage == YouTubeBroadcastStage.streaming;
    final isPaused = !isStreaming && yt.stage == YouTubeBroadcastStage.paused;
    final isFinalizing = yt.isFinalizingBroadcast;

    final statusColor = isStreaming
        ? AppTheme.redLive
        : (isPaused ? AppTheme.amberAccent : AppTheme.greenLive);
    final statusTitle = isStreaming
        ? '● NA ŻYWO — WYSYŁANIE STRUMIENIA'
        : (isPaused
              ? 'STRUMIEŃ ZATRZYMANY • YOUTUBE OTWARTY'
              : 'UTWORZONO TRANSMISJĘ — GOTOWA DO STARTU');
    final statusSubtitle = isStreaming
        ? 'Naciśnij STOP, aby wstrzymać wysyłanie obrazu bez zamykania transmisji na YouTube.'
        : (isPaused
              ? 'Strumień wideo nie jest wysyłany. Możesz wznowić nadawanie lub zakończyć transmisję na YouTube.'
              : 'Strumień jeszcze nie jest wysyłany. Naciśnij START, aby rozpocząć nadawanie.');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildAccountBar(yt),
        const SizedBox(height: 10),

        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: statusColor.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: statusColor.withValues(alpha: 0.6)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                statusTitle,
                style: TextStyle(
                  color: statusColor,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                info.title,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13.5,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                statusSubtitle,
                style: const TextStyle(color: Colors.white70, fontSize: 11),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      info.watchUrl,
                      style: const TextStyle(
                        color: AppTheme.cyanAccent,
                        fontSize: 11.5,
                        fontFamily: 'monospace',
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: AppTheme.cyanAccent,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 30),
                    ),
                    icon: const Icon(Icons.copy, size: 14),
                    label: const Text('Kopiuj link', style: TextStyle(fontSize: 11)),
                    onPressed: () => _copyWatchUrl(info.watchUrl),
                  ),
                ],
              ),
              const Text(
                'Szyfrowany RTMPS (TLS) • Klucz bezpiecznie w Android Keystore',
                style: TextStyle(color: Colors.white54, fontSize: 10),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Krok 5 (START / WZNÓW) lub Krok 6 (STOP STRUMIENIA)
        if (!isStreaming)
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.greenLive,
              foregroundColor: Colors.black,
              padding: const EdgeInsets.symmetric(vertical: 13),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            onPressed: isFinalizing
                ? null
                : () async {
                    if (widget.onStartStreamRequested != null) {
                      await widget.onStartStreamRequested!();
                    }
                  },
            icon: const Icon(Icons.play_arrow_rounded, size: 22),
            label: Text(
              isPaused ? 'WZNÓW STRUMIEŃ (START)' : 'START TRANSMISJI',
              style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
            ),
          )
        else
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.amberAccent,
              foregroundColor: Colors.black,
              padding: const EdgeInsets.symmetric(vertical: 13),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            onPressed: isFinalizing
                ? null
                : () async {
                    if (widget.onStopStreamRequested != null) {
                      await widget.onStopStreamRequested!();
                    }
                  },
            icon: const Icon(Icons.pause_circle_filled, size: 20),
            label: const Text(
              'STOP STRUMIENIA (WSTRZYMAJ)',
              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12.5),
            ),
          ),

        const SizedBox(height: 8),

        // Krok 7: ZAKOŃCZ TRANSMISJĘ NA YOUTUBE
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: const Color(0xFFFF6E6E),
            side: const BorderSide(color: AppTheme.redLive, width: 1.4),
            padding: const EdgeInsets.symmetric(vertical: 11),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          onPressed: isFinalizing ? null : () => _handleFinalize(yt, streamer),
          icon: isFinalizing
              ? const SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppTheme.redLive,
                  ),
                )
              : const Icon(Icons.stop_circle_outlined, size: 18),
          label: Text(
            isFinalizing
                ? 'FINALIZACJA NA YOUTUBE...'
                : 'ZAKOŃCZ TRANSMISJĘ NA YOUTUBE',
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
          ),
        ),
      ],
    );
  }

  Widget _buildCompletedSummaryCard(
    YouTubeBroadcastProvider yt,
    YouTubeBroadcastInfo info,
  ) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.greenLive.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.greenLive.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(
            children: [
              Icon(Icons.check_circle, color: AppTheme.greenLive, size: 20),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Transmisja zakończona na YouTube',
                  style: TextStyle(
                    color: AppTheme.greenLive,
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Nagranie „${info.title}” zostało sfinalizowane na kanale, a jednorazowy klucz usunięto z telefonu.',
            style: const TextStyle(color: Colors.white70, fontSize: 11),
          ),
          const SizedBox(height: 8),
          Text(
            info.watchUrl,
            style: const TextStyle(
              color: AppTheme.cyanAccent,
              fontSize: 11.5,
              fontFamily: 'monospace',
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.cyanAccent,
                    side: const BorderSide(color: AppTheme.cyanAccent),
                  ),
                  icon: const Icon(Icons.copy, size: 15),
                  label: const Text('Kopiuj link', style: TextStyle(fontSize: 11.5)),
                  onPressed: () => _copyWatchUrl(info.watchUrl),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.redLive,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: yt.resetCompletedBroadcast,
                  child: const Text(
                    'Nowa transmisja',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
