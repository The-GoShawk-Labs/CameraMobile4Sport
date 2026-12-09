import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:volleylive/core/theme/app_theme.dart';
import 'package:volleylive/domain/models/recording_result.dart';
import 'package:volleylive/presentation/widgets/match_timer_pill.dart';
import 'package:volleylive/presentation/widgets/sports_ui_components.dart';

/// Wspólny górny pasek narzędzi i statusu dla widoku pionowego i poziomego.
/// W trybie Landscape może dodatkowo osadzać przyciski LIVE/REC i stoper,
/// zachowując pełną odporność na przepełnienie (SingleChildScrollView + ConstrainedBox).
class ScorerTopUtilityBar extends StatelessWidget {
  final bool isLandscape;
  final bool isOutdoor;
  final bool isSingleMode;
  final bool isConnected;
  final int latencyMs;
  final String cameraResolutionLabel;
  final VoidCallback onBack;
  final VoidCallback onOpenModeDetails;
  final VoidCallback onEmergencySwitchToSolo;
  final VoidCallback onOpenScoreboardStudio;
  final VoidCallback onOpenStreamSettings;
  final VoidCallback onOpenVideoSettings;
  final VoidCallback onOpenStatistician;
  final VoidCallback onToggleOutdoor;
  final VoidCallback onToggleScreenLock;

  // Opcjonalna sekcja transportu (używana w 1-rzędowym górnym pasku w Landscape)
  final Widget? inlineTransportSection;

  const ScorerTopUtilityBar({
    super.key,
    required this.isLandscape,
    required this.isOutdoor,
    required this.isSingleMode,
    required this.isConnected,
    required this.latencyMs,
    required this.cameraResolutionLabel,
    required this.onBack,
    required this.onOpenModeDetails,
    required this.onEmergencySwitchToSolo,
    required this.onOpenScoreboardStudio,
    required this.onOpenStreamSettings,
    required this.onOpenVideoSettings,
    required this.onOpenStatistician,
    required this.onToggleOutdoor,
    required this.onToggleScreenLock,
    this.inlineTransportSection,
  });

  @override
  Widget build(BuildContext context) {
    final modeColor = isSingleMode
        ? AppTheme.cyanAccent
        : (isConnected ? AppTheme.greenLive : Colors.redAccent);
    final modeLabel = isSingleMode
        ? 'SOLO • $cameraResolutionLabel'
        : (isConnected ? 'DUAL • ${latencyMs}ms' : 'DUAL • ROZŁĄCZONO');

    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: isLandscape ? 8 : 10,
        vertical: isLandscape ? 4 : 6,
      ),
      decoration: BoxDecoration(
        color: isOutdoor ? Colors.black : const Color(0xF50A0E17),
        border: const Border(bottom: BorderSide(color: Colors.white12)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: constraints.maxWidth),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                // LEWA SEKCJA: MENU + STATUS TRYBU (SOLO/DUAL) + AWARYJNE SOLO
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _UtilityChipButton(
                      icon: Icons.arrow_back_ios_new_rounded,
                      label: 'MENU',
                      onTap: onBack,
                    ),
                    const SizedBox(width: 6),
                    InkWell(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        onOpenModeDetails();
                      },
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                        decoration: BoxDecoration(
                          color: modeColor.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: modeColor.withValues(alpha: 0.7),
                            width: 1.1,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            PulseDot(color: modeColor, size: 7),
                            const SizedBox(width: 5),
                            Text(
                              modeLabel,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w900,
                                color: modeColor,
                                letterSpacing: 0.3,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (!isSingleMode && !isConnected) ...[
                      const SizedBox(width: 5),
                      InkWell(
                        onTap: () {
                          HapticFeedback.mediumImpact();
                          onEmergencySwitchToSolo();
                        },
                        borderRadius: BorderRadius.circular(8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                          decoration: BoxDecoration(
                            color: AppTheme.amberAccent,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Text(
                            'SOLO',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                              color: Colors.black,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),

                // ŚRODKOWA SEKCJA (LANDSCAPE): START LIVE + START REC + STOPER
                if (inlineTransportSection != null) ...[
                  const SizedBox(width: 8),
                  inlineTransportSection!,
                ],

                const SizedBox(width: 8),

                // PRAWA SEKCJA: JEDNOLITE NARZĘDZIA (TABLICA, STREAM, WIDEO, STATS, OUTDOOR, LOCK)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _ToolIconButton(
                      icon: Icons.palette_outlined,
                      color: AppTheme.cyanAccent,
                      tooltip: 'Tablica wyników (Scoreboard Studio)',
                      onTap: onOpenScoreboardStudio,
                    ),
                    _ToolIconButton(
                      icon: Icons.stream_rounded,
                      color: AppTheme.amberAccent,
                      tooltip: 'Ustawienia Transmisji RTMP / YouTube Live',
                      onTap: onOpenStreamSettings,
                    ),
                    _ToolIconButton(
                      icon: Icons.tune_rounded,
                      color: AppTheme.cyanAccent,
                      tooltip: 'Parametry Zapisu Wideo i Kodera',
                      onTap: onOpenVideoSettings,
                    ),
                    _ToolIconButton(
                      icon: Icons.analytics_outlined,
                      color: Colors.white70,
                      tooltip: 'Statystyki meczu',
                      onTap: onOpenStatistician,
                    ),
                    _ToolIconButton(
                      icon: isOutdoor ? Icons.wb_sunny : Icons.wb_sunny_outlined,
                      color: isOutdoor ? AppTheme.amberAccent : Colors.white54,
                      tooltip: 'Tryb Pełne Słońce (High Contrast)',
                      onTap: onToggleOutdoor,
                    ),
                    _ToolIconButton(
                      icon: Icons.lock_outline_rounded,
                      color: Colors.white70,
                      tooltip: 'Zablokuj Ekran Sędziego',
                      onTap: onToggleScreenLock,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Wspólny blok transportu transmisji: START LIVE + START REC + Stoper meczu.
class ScorerBroadcastTransportBar extends StatelessWidget {
  final bool isLive;
  final bool isRecActive;
  final bool isRecStopping;
  final String recLabel;
  final String formattedMatchDuration;
  final Duration matchDuration;
  final bool isMatchTimerRunning;
  final bool compact;
  final bool isOutdoor;
  final VoidCallback onToggleLive;
  final VoidCallback onLongPressLive;
  final VoidCallback? onToggleRec;
  final VoidCallback onToggleMatchTimer;
  final VoidCallback onResetMatchTimer;

  const ScorerBroadcastTransportBar({
    super.key,
    required this.isLive,
    required this.isRecActive,
    required this.isRecStopping,
    required this.recLabel,
    required this.formattedMatchDuration,
    required this.matchDuration,
    required this.isMatchTimerRunning,
    required this.onToggleLive,
    required this.onLongPressLive,
    required this.onToggleRec,
    required this.onToggleMatchTimer,
    required this.onResetMatchTimer,
    this.compact = false,
    this.isOutdoor = false,
  });

  @override
  Widget build(BuildContext context) {
    final liveBtn = InkWell(
      onTap: () {
        HapticFeedback.heavyImpact();
        onToggleLive();
      },
      onLongPress: () {
        HapticFeedback.mediumImpact();
        onLongPressLive();
      },
      borderRadius: BorderRadius.circular(compact ? 16 : 10),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 9 : 11,
          vertical: compact ? 6 : 8,
        ),
        decoration: BoxDecoration(
          color: isLive
              ? AppTheme.redLive.withValues(alpha: 0.25)
              : const Color(0xFF182030),
          borderRadius: BorderRadius.circular(compact ? 16 : 10),
          border: Border.all(
            color: isLive ? AppTheme.redLive : Colors.white24,
            width: isLive ? 1.5 : 1.0,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: isLive ? AppTheme.redLive : const Color(0xFF8A94A6),
                shape: BoxShape.circle,
                boxShadow: [
                  if (isLive)
                    const BoxShadow(color: AppTheme.redLive, blurRadius: 6),
                ],
              ),
            ),
            const SizedBox(width: 5),
            Text(
              isLive ? 'LIVE' : 'START LIVE',
              style: TextStyle(
                fontSize: compact ? 10.5 : 11.5,
                fontWeight: FontWeight.w900,
                color: isLive ? AppTheme.redLive : Colors.white,
                letterSpacing: 0.3,
              ),
            ),
          ],
        ),
      ),
    );

    final recBtn = InkWell(
      onTap: isRecStopping
          ? null
          : () {
              HapticFeedback.mediumImpact();
              onToggleRec?.call();
            },
      borderRadius: BorderRadius.circular(compact ? 16 : 10),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 9 : 11,
          vertical: compact ? 6 : 8,
        ),
        decoration: BoxDecoration(
          color: isRecActive
              ? AppTheme.redLive.withValues(alpha: 0.25)
              : (isRecStopping
                    ? Colors.amber.withValues(alpha: 0.2)
                    : const Color(0xFF182030)),
          borderRadius: BorderRadius.circular(compact ? 16 : 10),
          border: Border.all(
            color: isRecActive
                ? AppTheme.redLive
                : (isRecStopping ? AppTheme.amberAccent : Colors.white24),
            width: isRecActive ? 1.5 : 1.0,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: isRecActive
                    ? AppTheme.redLive
                    : (isRecStopping ? AppTheme.amberAccent : Colors.redAccent),
                shape: BoxShape.circle,
                boxShadow: [
                  if (isRecActive)
                    const BoxShadow(color: AppTheme.redLive, blurRadius: 4),
                ],
              ),
            ),
            const SizedBox(width: 5),
            Text(
              recLabel,
              style: TextStyle(
                fontSize: compact ? 10.5 : 11.5,
                fontWeight: FontWeight.w900,
                color: isRecActive
                    ? AppTheme.redLive
                    : (isRecStopping ? AppTheme.amberAccent : Colors.white),
                letterSpacing: 0.3,
              ),
            ),
          ],
        ),
      ),
    );

    final timerPill = MatchTimerPill(
      formattedDuration: formattedMatchDuration,
      duration: matchDuration,
      isRunning: isMatchTimerRunning,
      onToggle: onToggleMatchTimer,
      onReset: onResetMatchTimer,
      compact: compact,
      isOutdoor: isOutdoor,
    );

    if (compact) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          liveBtn,
          const SizedBox(width: 6),
          recBtn,
          const SizedBox(width: 8),
          timerPill,
        ],
      );
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: isOutdoor ? Colors.black : const Color(0xFF0C121E),
        border: const Border(bottom: BorderSide(color: Colors.white12)),
      ),
      child: Row(
        children: [
          Flexible(
            flex: 10,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  liveBtn,
                  const SizedBox(width: 6),
                  recBtn,
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            flex: 8,
            child: Align(
              alignment: Alignment.centerRight,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: timerPill,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Dedykowany, nienachodzący na ScoreboardOverlay pasek szybkiego sterowania kamerą i nakładką.
/// Dostępny zarówno w Portrait, jak i w Landscape (pod podglądem PiP).
class ScorerCameraQuickStrip extends StatelessWidget {
  final bool isOverlayVisible;
  final bool isAudioMuted;
  final bool canFlipCamera;
  final bool canToggleTorch;
  final bool isTorchOn;
  final bool showLocalCameraPreview;
  final bool isControlsHidden;
  final RecordingType recordingType;
  final double currentZoom;
  final double ultraWideZoom;
  final bool showUltraWideZoom;
  final bool showTeleZoom;
  final bool isOutdoor;
  final bool compact;
  final VoidCallback onToggleOverlay;
  final VoidCallback? onToggleAudioMute;
  final VoidCallback onFlipCamera;
  final VoidCallback onToggleTorch;
  final VoidCallback onCycleRecordingType;
  final ValueChanged<double> onSelectZoom;
  final VoidCallback onTogglePreviewSource;
  final VoidCallback onToggleFullscreen;

  const ScorerCameraQuickStrip({
    super.key,
    required this.isOverlayVisible,
    this.isAudioMuted = false,
    required this.canFlipCamera,
    required this.canToggleTorch,
    required this.isTorchOn,
    required this.showLocalCameraPreview,
    required this.isControlsHidden,
    required this.recordingType,
    required this.currentZoom,
    this.ultraWideZoom = 0.5,
    required this.showUltraWideZoom,
    required this.showTeleZoom,
    required this.onToggleOverlay,
    this.onToggleAudioMute,
    required this.onFlipCamera,
    required this.onToggleTorch,
    required this.onCycleRecordingType,
    required this.onSelectZoom,
    required this.onTogglePreviewSource,
    required this.onToggleFullscreen,
    this.isOutdoor = false,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 10,
        vertical: compact ? 4 : 5,
      ),
      decoration: BoxDecoration(
        color: isOutdoor ? Colors.black : const Color(0xFF0A0F1A),
        border: const Border(
          top: BorderSide(color: Colors.white10),
          bottom: BorderSide(color: Colors.white10),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: constraints.maxWidth),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                // Lewa grupa: Mikrofon (1-Tap Mute), Overlay, Flip, Latarka, Tryb REC
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (onToggleAudioMute != null) ...[
                      Semantics(
                        button: true,
                        toggled: isAudioMuted,
                        label: isAudioMuted
                            ? 'Mikrofon wyciszony, dotknij aby włączyć'
                            : 'Mikrofon aktywny, dotknij aby wyciszyć',
                        child: _QuickPill(
                          key: const ValueKey('scorer_mic_mute_pill'),
                          icon: isAudioMuted
                              ? Icons.mic_off_rounded
                              : Icons.mic_rounded,
                          label: isAudioMuted ? 'MUTE' : 'MIC',
                          active: true,
                          activeColor: isAudioMuted
                              ? AppTheme.redLive
                              : AppTheme.greenLive,
                          hapticHeavy: true,
                          tooltip: isAudioMuted
                              ? 'Mikrofon wyciszony — dotknij, aby przywrócić dźwięk'
                              : 'Wycisz mikrofon kamery (np. muzyka na hali)',
                          onTap: onToggleAudioMute!,
                        ),
                      ),
                      const SizedBox(width: 5),
                    ],
                    _QuickPill(
                      icon: isOverlayVisible ? Icons.layers : Icons.layers_clear,
                      label: isOverlayVisible ? 'OVERLAY' : 'UKRYTY',
                      active: isOverlayVisible,
                      activeColor: AppTheme.cyanAccent,
                      tooltip: 'Pokaż / ukryj tablicę wyników na obrazie',
                      onTap: onToggleOverlay,
                    ),
                    if (canFlipCamera) ...[
                      const SizedBox(width: 5),
                      _QuickIconPill(
                        icon: Icons.flip_camera_android_rounded,
                        tooltip: 'Przełącz kamerę (przód / tył)',
                        onTap: onFlipCamera,
                      ),
                    ],
                    if (canToggleTorch) ...[
                      const SizedBox(width: 5),
                      _QuickIconPill(
                        icon: isTorchOn ? Icons.flash_on_rounded : Icons.flash_off_rounded,
                        active: isTorchOn,
                        activeColor: AppTheme.amberAccent,
                        tooltip: 'Latarka / doświetlenie',
                        onTap: onToggleTorch,
                      ),
                    ],
                    const SizedBox(width: 5),
                    _QuickPill(
                      label: recordingType.shortLabel,
                      active: true,
                      activeColor: AppTheme.amberAccent,
                      tooltip: 'Tryb zapisu wideo (PROG / RAW / DUAL)',
                      onTap: onCycleRecordingType,
                    ),
                  ],
                ),

                const SizedBox(width: 8),

                // Prawa grupa: Zoom + Makieta/Kamera + Pełny ekran
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (showUltraWideZoom) ...[
                      _ZoomChip(
                        label: '${ultraWideZoom.toStringAsFixed(1)}x',
                        selected: (currentZoom - ultraWideZoom).abs() < 0.2,
                        onTap: () => onSelectZoom(ultraWideZoom),
                      ),
                      const SizedBox(width: 3),
                    ],
                    _ZoomChip(
                      label: '1x',
                      selected: (currentZoom - 1.0).abs() < 0.2,
                      onTap: () => onSelectZoom(1.0),
                    ),
                    if (showTeleZoom) ...[
                      const SizedBox(width: 3),
                      _ZoomChip(
                        label: '2x',
                        selected: (currentZoom - 2.0).abs() < 0.2,
                        onTap: () => onSelectZoom(2.0),
                      ),
                    ],
                    const SizedBox(width: 5),
                    _QuickIconPill(
                      icon: showLocalCameraPreview
                          ? Icons.sports_volleyball_outlined
                          : Icons.videocam_outlined,
                      tooltip: showLocalCameraPreview
                          ? 'Przełącz na makietę boiska'
                          : 'Przełącz na podgląd kamery',
                      onTap: onTogglePreviewSource,
                    ),
                    const SizedBox(width: 5),
                    _QuickIconPill(
                      icon: isControlsHidden
                          ? Icons.fullscreen_exit_rounded
                          : Icons.fullscreen_rounded,
                      active: isControlsHidden,
                      activeColor: AppTheme.amberAccent,
                      tooltip: isControlsHidden
                          ? 'Pokaż kokpit sędziego'
                          : 'Pełny podgląd wideo',
                      onTap: onToggleFullscreen,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _UtilityChipButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _UtilityChipButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: Colors.white12,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.white24),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: Colors.white, size: 12),
            const SizedBox(width: 4),
            Text(
              label,
              style: const TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w900,
                color: Colors.white,
                letterSpacing: 0.4,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ToolIconButton extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String tooltip;
  final VoidCallback onTap;

  const _ToolIconButton({
    required this.icon,
    required this.color,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      padding: const EdgeInsets.all(4),
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
      icon: Icon(icon, size: 17, color: color),
      tooltip: tooltip,
      onPressed: () {
        HapticFeedback.selectionClick();
        onTap();
      },
    );
  }
}

class _QuickPill extends StatelessWidget {
  final IconData? icon;
  final String label;
  final bool active;
  final Color activeColor;
  final bool hapticHeavy;
  final String tooltip;
  final VoidCallback onTap;

  const _QuickPill({
    super.key,
    this.icon,
    required this.label,
    required this.active,
    required this.activeColor,
    this.hapticHeavy = false,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: () {
          if (hapticHeavy) {
            HapticFeedback.heavyImpact();
          } else {
            HapticFeedback.selectionClick();
          }
          onTap();
        },
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
          decoration: BoxDecoration(
            color: active
                ? activeColor.withValues(alpha: 0.16)
                : Colors.white10,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: active ? activeColor.withValues(alpha: 0.8) : Colors.white24,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 13, color: active ? activeColor : Colors.white60),
                const SizedBox(width: 4),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w900,
                  color: active ? activeColor : Colors.white70,
                  letterSpacing: 0.3,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QuickIconPill extends StatelessWidget {
  final IconData icon;
  final bool active;
  final Color activeColor;
  final String tooltip;
  final VoidCallback onTap;

  const _QuickIconPill({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
    this.activeColor = AppTheme.cyanAccent,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(5),
          decoration: BoxDecoration(
            color: active ? activeColor : Colors.white10,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: active ? activeColor : Colors.white24,
            ),
          ),
          child: Icon(
            icon,
            size: 14,
            color: active ? Colors.black : Colors.white,
          ),
        ),
      ),
    );
  }
}

class _ZoomChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _ZoomChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        decoration: BoxDecoration(
          color: selected ? AppTheme.amberAccent : Colors.white10,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? AppTheme.amberAccent : Colors.white24,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 9.5,
            fontWeight: FontWeight.w900,
            color: selected ? Colors.black : Colors.white,
          ),
        ),
      ),
    );
  }
}
