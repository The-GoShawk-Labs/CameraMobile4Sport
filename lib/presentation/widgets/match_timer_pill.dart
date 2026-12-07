import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:volleylive/core/theme/app_theme.dart';
import 'package:volleylive/presentation/widgets/sports_ui_components.dart';

/// Uniwersalny, responsywny stoper meczowy (Play/Pause + Reset z potwierdzeniem)
/// używany identycznie w widoku pionowym (Portrait), poziomym (Landscape) i pełnoekranowym.
/// Uruchamianie i zatrzymywanie odbywa się wyłącznie na żądanie użytkownika.
class MatchTimerPill extends StatelessWidget {
  final String formattedDuration;
  final Duration duration;
  final bool isRunning;
  final VoidCallback onToggle;
  final VoidCallback onReset;
  final bool compact;
  final bool isOutdoor;

  const MatchTimerPill({
    super.key,
    required this.formattedDuration,
    required this.duration,
    required this.isRunning,
    required this.onToggle,
    required this.onReset,
    this.compact = false,
    this.isOutdoor = false,
  });

  Future<void> _confirmReset(BuildContext context) async {
    if (duration == Duration.zero) return;
    HapticFeedback.mediumImpact();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF161F2E),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: AppTheme.amberAccent, width: 1.2),
        ),
        title: const Row(
          children: [
            Icon(Icons.restart_alt_rounded, color: AppTheme.amberAccent, size: 22),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Wyzerować czas meczu?',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        content: Text(
          'Aktualny czas ($formattedDuration) zostanie wyzerowany do 00:00 również na tablicy wyników w transmisji.',
          style: const TextStyle(color: Colors.white70, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('ANULUJ', style: TextStyle(color: Colors.white60)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.amberAccent,
              foregroundColor: Colors.black,
              textStyle: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12),
            ),
            child: const Text('WYZERUJ'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      onReset();
    }
  }

  @override
  Widget build(BuildContext context) {
    final borderColor = isRunning
        ? AppTheme.greenLive.withValues(alpha: 0.8)
        : (isOutdoor ? Colors.white54 : AppTheme.cyanAccent.withValues(alpha: 0.35));
    final bgColor = isOutdoor ? Colors.black : const Color(0xFF0A101B);
    final btnSize = compact ? 28.0 : 32.0;

    return Container(
      key: const Key('match_timer_pill'),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 7 : 9,
        vertical: compact ? 3 : 4,
      ),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(compact ? 16 : 12),
        border: Border.all(color: borderColor, width: isRunning ? 1.4 : 1.0),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isRunning)
            const Padding(
              padding: EdgeInsets.only(right: 5),
              child: PulseDot(color: AppTheme.greenLive, size: 7),
            )
          else
            Padding(
              padding: const EdgeInsets.only(right: 5),
              child: Icon(
                Icons.timer_outlined,
                size: compact ? 13 : 15,
                color: AppTheme.textSecondary,
              ),
            ),
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!compact)
                const Text(
                  'CZAS MECZU',
                  style: TextStyle(
                    fontSize: 7.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.7,
                    color: AppTheme.textSecondary,
                    height: 1.0,
                  ),
                ),
              Text(
                formattedDuration,
                key: const Key('match_timer_value'),
                style: TextStyle(
                  fontSize: compact ? 13.5 : 16.5,
                  fontWeight: FontWeight.w900,
                  color: isRunning ? Colors.white : Colors.white.withValues(alpha: 0.9),
                  height: 1.1,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          SizedBox(width: compact ? 6 : 8),
          Tooltip(
            message: isRunning ? 'Wstrzymaj czas meczu' : 'Uruchom czas meczu',
            child: InkWell(
              key: const Key('match_timer_toggle_btn'),
              onTap: () {
                HapticFeedback.selectionClick();
                onToggle();
              },
              borderRadius: BorderRadius.circular(btnSize / 2),
              child: Container(
                width: btnSize,
                height: btnSize,
                decoration: BoxDecoration(
                  color: isRunning ? const Color(0xFFDC2626) : const Color(0xFF10B981),
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: (isRunning ? Colors.red : Colors.green).withValues(alpha: 0.35),
                      blurRadius: 6,
                    ),
                  ],
                ),
                child: Icon(
                  isRunning ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  size: compact ? 17 : 19,
                  color: Colors.white,
                ),
              ),
            ),
          ),
          if (duration > Duration.zero && !isRunning) ...[
            const SizedBox(width: 4),
            Tooltip(
              message: 'Wyzeruj czas meczu',
              child: InkWell(
                key: const Key('match_timer_reset_btn'),
                onTap: () => _confirmReset(context),
                borderRadius: BorderRadius.circular(btnSize / 2),
                child: Container(
                  width: compact ? 24 : 28,
                  height: compact ? 24 : 28,
                  decoration: BoxDecoration(
                    color: Colors.white10,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white24),
                  ),
                  child: Icon(
                    Icons.restart_alt_rounded,
                    size: compact ? 14 : 16,
                    color: Colors.white70,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
