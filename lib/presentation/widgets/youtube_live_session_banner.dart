import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:volleylive/core/theme/app_theme.dart';
import 'package:volleylive/domain/models/youtube_broadcast.dart';
import 'package:volleylive/presentation/providers/streamer_provider.dart';
import 'package:volleylive/presentation/providers/youtube_broadcast_provider.dart';
import 'package:volleylive/presentation/widgets/youtube_broadcast_creator_card.dart';

/// Kompaktowy pasek stanu aktywnej transmisji YouTube Live wyświetlany na ekranie
/// kamery / sędziego (Kroki 4 → 5 → 6 → 7 w stylu SportCam).
///
/// Pozwala jednym dotknięciem:
/// - uruchomić / wznowić wysyłanie strumienia (START / WZNÓW),
/// - zatrzymać strumień bez zamykania na YouTube (STOP),
/// - definitywnie zakończyć transmisję na YouTube (ZAKOŃCZ — z potwierdzeniem).
class YouTubeLiveSessionBanner extends StatelessWidget {
  final bool isStreamLive;
  final Future<void> Function() onStartOrResumeStream;
  final Future<void> Function() onStopStreamOnly;
  final bool compact;

  const YouTubeLiveSessionBanner({
    super.key,
    required this.isStreamLive,
    required this.onStartOrResumeStream,
    required this.onStopStreamOnly,
    this.compact = false,
  });

  YouTubeBroadcastProvider? _maybeWatchYouTube(BuildContext context) {
    try {
      return Provider.of<YouTubeBroadcastProvider>(context, listen: true);
    } on ProviderNotFoundException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final yt = _maybeWatchYouTube(context);
    if (yt == null || !yt.hasOpenBroadcast || yt.activeBroadcast == null) {
      return const SizedBox.shrink();
    }

    final info = yt.activeBroadcast!;
    final streamer = context.read<StreamerProvider>();
    final isStreaming =
        isStreamLive || yt.stage == YouTubeBroadcastStage.streaming;
    final isPaused = !isStreaming && yt.stage == YouTubeBroadcastStage.paused;
    final isFinalizing = yt.isFinalizingBroadcast;

    final accent = isStreaming
        ? AppTheme.redLive
        : (isPaused ? AppTheme.amberAccent : AppTheme.greenLive);
    final badgeText = isStreaming
        ? 'YT LIVE'
        : (isPaused ? 'STRUMIEŃ STOP (YT OTWARTY)' : 'YT GOTOWY');

    return Container(
      margin: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 10,
        vertical: compact ? 3 : 5,
      ),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: compact ? 5 : 7,
      ),
      decoration: BoxDecoration(
        color: const Color(0xEE141821),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withValues(alpha: 0.7)),
      ),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  badgeText,
                  style: TextStyle(
                    color: accent,
                    fontSize: compact ? 9.5 : 10.5,
                    fontWeight: FontWeight.w900,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  info.title,
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: compact ? 9.5 : 10.5,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            padding: EdgeInsets.zero,
            tooltip: 'Kopiuj link youtu.be',
            icon: const Icon(Icons.link, color: AppTheme.cyanAccent, size: 16),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: info.watchUrl));
              if (context.mounted) {
                ScaffoldMessenger.of(context).hideCurrentSnackBar();
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Skopiowano link youtu.be!'),
                    duration: Duration(seconds: 2),
                  ),
                );
              }
            },
          ),
          const SizedBox(width: 4),
          if (!isStreaming)
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.greenLive,
                foregroundColor: Colors.black,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                minimumSize: const Size(0, 30),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              onPressed: isFinalizing ? null : onStartOrResumeStream,
              child: Text(
                isPaused ? 'WZNÓW' : 'START',
                style: const TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w900,
                ),
              ),
            )
          else
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.amberAccent,
                foregroundColor: Colors.black,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                minimumSize: const Size(0, 30),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              onPressed: isFinalizing ? null : onStopStreamOnly,
              child: const Text(
                'STOP',
                style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w900),
              ),
            ),
          const SizedBox(width: 5),
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              foregroundColor: const Color(0xFFFF7A7A),
              side: const BorderSide(color: AppTheme.redLive),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              minimumSize: const Size(0, 30),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            onPressed: isFinalizing
                ? null
                : () async {
                    final confirmed = await showFinalizeYouTubeBroadcastDialog(
                      context,
                      broadcastTitle: info.title,
                      wasStreamStarted: yt.stage != YouTubeBroadcastStage.ready,
                    );
                    if (!confirmed || !context.mounted) return;
                    final ok = await yt.finalizeBroadcast(
                      streamerProvider: streamer,
                      stopActiveStream: isStreaming ? onStopStreamOnly : null,
                    );
                    if (ok && context.mounted) {
                      ScaffoldMessenger.of(context).hideCurrentSnackBar();
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          backgroundColor: AppTheme.greenLive,
                          content: Text(
                            'Transmisja zakończona na YouTube!',
                            style: TextStyle(
                              color: Colors.black,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      );
                    }
                  },
            child: Text(
              isFinalizing ? '...' : 'ZAKOŃCZ',
              style: const TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
