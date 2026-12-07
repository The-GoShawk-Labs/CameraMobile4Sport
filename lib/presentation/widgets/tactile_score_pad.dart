import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:volleylive/core/theme/app_theme.dart';
import 'package:volleylive/domain/models/match_session.dart';

/// Zunifikowany, responsywny kokpit punktowy sędziego/reżysera.
/// Zapewnia 100% identycznej funkcjonalności w widoku pionowym (Portrait)
/// i poziomym (Landscape), skalując się bezpiecznie od 360x640 do ekranów
/// Samsung Galaxy A55 (1080x2340) i realme 12 Pro+ 5G (1080x2412).
class TactileScorePad extends StatelessWidget {
  final MatchSession session;
  final Function(int points) onAddPointA;
  final Function(int points) onAddPointB;
  final VoidCallback onSubtractPointA;
  final VoidCallback onSubtractPointB;
  final VoidCallback onUndo;
  final VoidCallback onToggleRotation;
  final VoidCallback onRequestTimeoutA;
  final VoidCallback onRequestTimeoutB;
  final VoidCallback onRequestSubA;
  final VoidCallback onRequestSubB;
  final VoidCallback onAddFoulA;
  final VoidCallback onAddFoulB;
  final VoidCallback onNextPeriod;
  final VoidCallback? onIncrementPeriod;
  final VoidCallback? onDecrementPeriod;
  final Function(String) onSpecialTag;
  final bool canUndo;
  final bool isTimeoutActive;
  final bool isOutdoorMode;
  final bool isCompactLandscape;
  final VoidCallback? onToggleCollapse;

  const TactileScorePad({
    super.key,
    required this.session,
    required this.onAddPointA,
    required this.onAddPointB,
    required this.onSubtractPointA,
    required this.onSubtractPointB,
    required this.onUndo,
    required this.onToggleRotation,
    required this.onRequestTimeoutA,
    required this.onRequestTimeoutB,
    required this.onRequestSubA,
    required this.onRequestSubB,
    required this.onAddFoulA,
    required this.onAddFoulB,
    required this.onNextPeriod,
    this.onIncrementPeriod,
    this.onDecrementPeriod,
    required this.onSpecialTag,
    required this.canUndo,
    required this.isTimeoutActive,
    this.isOutdoorMode = false,
    this.isCompactLandscape = false,
    this.onToggleCollapse,
  });

  @override
  Widget build(BuildContext context) {
    final isServingA = session.currentServer == ServingTeam.teamA;
    final isServingB = session.currentServer == ServingTeam.teamB;

    final bgColor = isOutdoorMode
        ? Colors.black.withValues(alpha: 0.96)
        : const Color(0xF20D121F);
    final cardBorderWidth = isOutdoorMode ? 2.5 : 1.6;

    return LayoutBuilder(
      builder: (context, constraints) {
        final hasBoundedHeight = constraints.maxHeight.isFinite && constraints.maxHeight > 0;
        final isTightHeight = hasBoundedHeight && constraints.maxHeight < 240;
        final deckHeight = isCompactLandscape
            ? (isTightHeight ? 62.0 : 78.0)
            : (isTightHeight ? 66.0 : 82.0);
        final vPad = isCompactLandscape ? (isTightHeight ? 5.0 : 8.0) : 8.0;
        final gap = isTightHeight ? 4.0 : 7.0;

        final content = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Uchwyt zwijania panelu (tylko w Portrait gdy podano callback)
            if (!isCompactLandscape && onToggleCollapse != null)
              GestureDetector(
                onTap: onToggleCollapse,
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: EdgeInsets.only(bottom: gap),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 14,
                          color: isOutdoorMode ? Colors.white70 : AppTheme.cyanAccent,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'UKRYJ KOKPIT SĘDZIEGO',
                          style: TextStyle(
                            fontSize: 8.5,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.6,
                            color: isOutdoorMode
                                ? Colors.white70
                                : AppTheme.cyanAccent.withValues(alpha: 0.9),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 14,
                          color: isOutdoorMode ? Colors.white70 : AppTheme.cyanAccent,
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            // GŁÓWNY MODUŁ PUNKTOWY: DRUŻYNA A | ŚRODEK (SET / ROTACJA / UNDO) | DRUŻYNA B
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // LEWA KARTA: TEAM A
                Expanded(
                  flex: 12,
                  child: _buildTeamColumn(
                    isTeamA: true,
                    teamName: session.teamA,
                    score: session.currentSetPointsA,
                    setsWon: session.setsA,
                    teamColor: session.teamAColor,
                    isServing: isServingA,
                    timeoutsUsed: session.timeoutsA,
                    foulsUsed: session.foulsA,
                    substitutionsUsed: session.substitutionsA,
                    borderWidth: cardBorderWidth,
                    deckHeight: deckHeight,
                    gap: gap,
                  ),
                ),

                const SizedBox(width: 6),

                // KOLUMNA CENTRALNA: SET (-/+) | ROTACJA / PIŁKA | UNDO
                Expanded(
                  flex: 7,
                  child: _buildCenterControlsColumn(
                    isTightHeight: isTightHeight,
                    gap: gap,
                  ),
                ),

                const SizedBox(width: 6),

                // PRAWA KARTA: TEAM B
                Expanded(
                  flex: 12,
                  child: _buildTeamColumn(
                    isTeamA: false,
                    teamName: session.teamB,
                    score: session.currentSetPointsB,
                    setsWon: session.setsB,
                    teamColor: session.teamBColor,
                    isServing: isServingB,
                    timeoutsUsed: session.timeoutsB,
                    foulsUsed: session.foulsB,
                    substitutionsUsed: session.substitutionsB,
                    borderWidth: cardBorderWidth,
                    deckHeight: deckHeight,
                    gap: gap,
                  ),
                ),
              ],
            ),

            SizedBox(height: gap),

            // DOLNY PASEK SZYBKICH TAGÓW DYSCYPLINY + HIGHLIGHT (ZAWSZE W OBU ORIENTACJACH)
            _buildSportQuickTags(),
          ],
        );

        return Container(
          padding: EdgeInsets.symmetric(
            horizontal: isCompactLandscape ? 8 : 10,
            vertical: vPad,
          ),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: isCompactLandscape
                ? BorderRadius.circular(16)
                : const BorderRadius.vertical(top: Radius.circular(20)),
            border: Border.all(
              color: isOutdoorMode ? Colors.white54 : Colors.white12,
              width: isOutdoorMode ? 1.5 : 1.0,
            ),
            boxShadow: const [
              BoxShadow(
                color: Colors.black54,
                blurRadius: 12,
                offset: Offset(0, -2),
              ),
            ],
          ),
          child: SafeArea(
            top: false,
            left: false,
            right: false,
            bottom: !isCompactLandscape,
            child: hasBoundedHeight
                ? SingleChildScrollView(
                    physics: const ClampingScrollPhysics(),
                    child: content,
                  )
                : content,
          ),
        );
      },
    );
  }

  Widget _buildTeamColumn({
    required bool isTeamA,
    required String teamName,
    required int score,
    required int setsWon,
    required Color teamColor,
    required bool isServing,
    required int timeoutsUsed,
    required int foulsUsed,
    required int substitutionsUsed,
    required double borderWidth,
    required double deckHeight,
    required double gap,
  }) {
    final showSets =
        session.sport == MatchSport.volleyball ||
        session.sport == MatchSport.beachVolleyball;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // NAGŁÓWEK DRUŻYNY
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (isTeamA && isServing) ...[
              _buildServeIndicator(teamColor, session.sport.icon),
              const SizedBox(width: 4),
            ],
            Flexible(
              child: Text(
                teamName.toUpperCase(),
                style: TextStyle(
                  fontSize: isOutdoorMode ? 13 : 11.5,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.5,
                  color: isServing ? teamColor : Colors.white,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (showSets) ...[
              const SizedBox(width: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                decoration: BoxDecoration(
                  color: const Color(0xFF1A2233),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: AppTheme.amberAccent.withValues(alpha: 0.6)),
                ),
                child: Text(
                  'S:$setsWon',
                  style: const TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w900,
                    color: AppTheme.amberAccent,
                  ),
                ),
              ),
            ],
            if (!isTeamA && isServing) ...[
              const SizedBox(width: 4),
              _buildServeIndicator(teamColor, session.sport.icon),
            ],
          ],
        ),

        SizedBox(height: gap * 0.7),

        // KARTA WYNIKU Z PRZYCISKAMI -1 / +1 (LUB +1/+2/+3/-1 DLA KOSZYKÓWKI)
        _buildTeamScoreDeck(
          isTeamA: isTeamA,
          score: score,
          teamColor: teamColor,
          isServing: isServing,
          borderWidth: borderWidth,
          deckHeight: deckHeight,
        ),

        SizedBox(height: gap * 0.7),

        // WSKAŹNIKI STATUSU DRUŻYNY: TIMEOUTY + SUB/FAULE
        _buildTeamStatusRow(
          isTeamA: isTeamA,
          timeoutsUsed: timeoutsUsed,
          foulsUsed: foulsUsed,
          substitutionsUsed: substitutionsUsed,
          teamColor: teamColor,
        ),
      ],
    );
  }

  Widget _buildCenterControlsColumn({
    required bool isTightHeight,
    required double gap,
  }) {
    final btnHeight = isTightHeight ? 30.0 : 34.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // SELEKTOR OKRESU / SETA (- SET 1 +)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
          decoration: BoxDecoration(
            color: isOutdoorMode ? Colors.white : const Color(0xFF192233),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isOutdoorMode ? Colors.black : Colors.white24,
              width: 1,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  if (onDecrementPeriod != null)
                    InkWell(
                      key: const Key('period_decrement_btn'),
                      onTap: () {
                        HapticFeedback.selectionClick();
                        onDecrementPeriod!();
                      },
                      borderRadius: BorderRadius.circular(6),
                      child: Padding(
                        padding: const EdgeInsets.all(3),
                        child: Icon(
                          Icons.remove_rounded,
                          size: 13,
                          color: isOutdoorMode ? Colors.black : Colors.white70,
                        ),
                      ),
                    ),
                  Expanded(
                    child: InkWell(
                      key: const Key('period_next_btn'),
                      onTap: () {
                        HapticFeedback.selectionClick();
                        onNextPeriod();
                      },
                      borderRadius: BorderRadius.circular(6),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          session.periodDisplay,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.3,
                            color: isOutdoorMode ? Colors.black : Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (onIncrementPeriod != null)
                    InkWell(
                      key: const Key('period_increment_btn'),
                      onTap: () {
                        HapticFeedback.selectionClick();
                        onIncrementPeriod!();
                      },
                      borderRadius: BorderRadius.circular(6),
                      child: Padding(
                        padding: const EdgeInsets.all(3),
                        child: Icon(
                          Icons.add_rounded,
                          size: 13,
                          color: isOutdoorMode ? Colors.black : Colors.white70,
                        ),
                      ),
                    ),
                ],
              ),
              if (session.sport == MatchSport.volleyball ||
                  session.sport == MatchSport.beachVolleyball)
                Text(
                  '(${session.setsA}:${session.setsB})',
                  style: const TextStyle(
                    fontSize: 8.5,
                    fontWeight: FontWeight.w800,
                    color: AppTheme.amberAccent,
                    height: 1.0,
                  ),
                ),
            ],
          ),
        ),

        SizedBox(height: gap),

        // PRZYCISK ZMIANY SERWU / POSIADANIA (ROTACJA / PIŁKA)
        InkWell(
          key: const Key('rotation_toggle_btn'),
          onTap: () {
            HapticFeedback.selectionClick();
            onToggleRotation();
          },
          borderRadius: BorderRadius.circular(10),
          child: Container(
            height: btnHeight,
            padding: const EdgeInsets.symmetric(horizontal: 4),
            decoration: BoxDecoration(
              color: const Color(0xFF1E170A),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.amberAccent, width: 1.2),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(
                    Icons.sync_alt_rounded,
                    color: AppTheme.amberAccent,
                    size: 14,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    session.sport == MatchSport.volleyball ||
                            session.sport == MatchSport.beachVolleyball
                        ? 'ROTACJA'
                        : 'PIŁKA',
                    style: const TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w900,
                      color: AppTheme.amberAccent,
                      letterSpacing: 0.4,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),

        SizedBox(height: gap),

        // PRZYCISK COFNIJ (UNDO)
        InkWell(
          key: const Key('undo_action_btn'),
          onTap: canUndo
              ? () {
                  HapticFeedback.mediumImpact();
                  onUndo();
                }
              : null,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            height: btnHeight,
            padding: const EdgeInsets.symmetric(horizontal: 4),
            decoration: BoxDecoration(
              color: canUndo ? const Color(0xFF261217) : Colors.white10,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: canUndo ? AppTheme.redLive : Colors.white12,
                width: 1.2,
              ),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.undo_rounded,
                    color: canUndo ? AppTheme.redLive : Colors.white24,
                    size: 14,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    'UNDO',
                    style: TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w900,
                      color: canUndo ? AppTheme.redLive : Colors.white24,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTeamScoreDeck({
    required bool isTeamA,
    required int score,
    required Color teamColor,
    required bool isServing,
    required double borderWidth,
    required double deckHeight,
  }) {
    if (session.sport == MatchSport.basketball) {
      final scoreBoxHeight = (deckHeight - 28).clamp(38.0, 56.0);
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            height: scoreBoxHeight,
            decoration: BoxDecoration(
              color: isOutdoorMode ? Colors.black : const Color(0xFF101726),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isServing ? teamColor : teamColor.withValues(alpha: 0.5),
                width: isServing ? (borderWidth + 0.8) : borderWidth,
              ),
              boxShadow: [
                if (isServing)
                  BoxShadow(
                    color: teamColor.withValues(alpha: 0.3),
                    blurRadius: 8,
                  ),
              ],
            ),
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '$score',
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w900,
                    color: isOutdoorMode ? Colors.white : teamColor,
                    height: 1.0,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              _buildMiniPointButton(
                '+1',
                () => isTeamA ? onAddPointA(1) : onAddPointB(1),
                teamColor,
              ),
              const SizedBox(width: 3),
              _buildMiniPointButton(
                '+2',
                () => isTeamA ? onAddPointA(2) : onAddPointB(2),
                teamColor,
              ),
              const SizedBox(width: 3),
              _buildMiniPointButton(
                '+3',
                () => isTeamA ? onAddPointA(3) : onAddPointB(3),
                teamColor,
              ),
              const SizedBox(width: 3),
              _buildMiniPointButton(
                '-1',
                () => isTeamA ? onSubtractPointA() : onSubtractPointB(),
                Colors.white54,
              ),
            ],
          ),
        ],
      );
    }

    // Standardowy (Siatkówka, Plażówka, Piłka, Ogólny):
    // Wyraźne przyciski (-) i (+) + tap w cyfrę (+1) + swipe down (-1)
    return GestureDetector(
      onVerticalDragEnd: (details) {
        if (details.primaryVelocity != null && details.primaryVelocity! > 150) {
          HapticFeedback.mediumImpact();
          isTeamA ? onSubtractPointA() : onSubtractPointB();
        }
      },
      child: Container(
        height: deckHeight,
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
        decoration: BoxDecoration(
          color: isOutdoorMode ? Colors.black : const Color(0xFF101726),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isServing ? teamColor : teamColor.withValues(alpha: 0.45),
            width: isServing ? (borderWidth + 0.8) : borderWidth,
          ),
          boxShadow: [
            if (isServing)
              BoxShadow(
                color: teamColor.withValues(alpha: 0.28),
                blurRadius: 10,
              ),
          ],
        ),
        child: LayoutBuilder(
          builder: (context, cardConstraints) {
            final btnSide = (cardConstraints.maxHeight * 0.56).clamp(30.0, 44.0);
            return Row(
              children: [
                // Przycisk -1
                InkWell(
                  key: Key(isTeamA ? 'score_minus_a' : 'score_minus_b'),
                  onTap: () {
                    HapticFeedback.mediumImpact();
                    isTeamA ? onSubtractPointA() : onSubtractPointB();
                  },
                  borderRadius: BorderRadius.circular(btnSide / 2),
                  child: Container(
                    width: btnSide,
                    height: btnSide,
                    decoration: BoxDecoration(
                      color: const Color(0xFF1B2333),
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white24, width: 1.2),
                    ),
                    child: Icon(
                      Icons.remove_rounded,
                      size: btnSide * 0.55,
                      color: Colors.white,
                    ),
                  ),
                ),

                // Wielka klikalna cyfra wyniku (+1)
                Expanded(
                  child: InkWell(
                    key: Key(isTeamA ? 'score_tap_a' : 'score_tap_b'),
                    onTap: () {
                      HapticFeedback.lightImpact();
                      isTeamA ? onAddPointA(1) : onAddPointB(1);
                    },
                    borderRadius: BorderRadius.circular(10),
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            '$score',
                            style: TextStyle(
                              fontSize: 38,
                              fontWeight: FontWeight.w900,
                              color: isOutdoorMode ? Colors.white : teamColor,
                              height: 1.0,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

                // Przycisk +1
                InkWell(
                  key: Key(isTeamA ? 'score_plus_a' : 'score_plus_b'),
                  onTap: () {
                    HapticFeedback.heavyImpact();
                    isTeamA ? onAddPointA(1) : onAddPointB(1);
                  },
                  borderRadius: BorderRadius.circular(btnSide / 2),
                  child: Container(
                    width: btnSide,
                    height: btnSide,
                    decoration: BoxDecoration(
                      color: teamColor,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: teamColor.withValues(alpha: 0.35),
                          blurRadius: 6,
                        ),
                      ],
                    ),
                    child: Icon(
                      Icons.add_rounded,
                      size: btnSide * 0.6,
                      color: const Color(0xFF0B1120),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildMiniPointButton(String label, VoidCallback onTap, Color color) {
    return Expanded(
      child: InkWell(
        onTap: () {
          HapticFeedback.lightImpact();
          onTap();
        },
        borderRadius: BorderRadius.circular(6),
        child: Container(
          height: 24,
          padding: const EdgeInsets.symmetric(horizontal: 2),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.18),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: color.withValues(alpha: 0.55), width: 1),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w900,
                color: color == Colors.white54 ? Colors.white70 : color,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTeamStatusRow({
    required bool isTeamA,
    required int timeoutsUsed,
    required int foulsUsed,
    required int substitutionsUsed,
    required Color teamColor,
  }) {
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // PIGUŁKA TIMEOUTÓW
          InkWell(
            onTap: () {
              if (timeoutsUsed < 5 && !isTimeoutActive) {
                HapticFeedback.selectionClick();
                isTeamA ? onRequestTimeoutA() : onRequestTimeoutB();
              }
            },
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: BoxDecoration(
                color: const Color(0xFF161E2E),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.white12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'TO:',
                    style: TextStyle(
                      fontSize: 8.5,
                      fontWeight: FontWeight.bold,
                      color: Colors.white60,
                    ),
                  ),
                  const SizedBox(width: 3),
                  ...List.generate(2, (idx) {
                    final isUsed = idx < timeoutsUsed;
                    return Container(
                      width: 6,
                      height: 6,
                      margin: const EdgeInsets.symmetric(horizontal: 1.5),
                      decoration: BoxDecoration(
                        color: isUsed ? teamColor : Colors.white24,
                        shape: BoxShape.circle,
                      ),
                    );
                  }),
                ],
              ),
            ),
          ),
          const SizedBox(width: 5),

          // FAULE (KOSZYKÓWKA / PIŁKA) LUB ZMIANY (SIATKÓWKA / INNE)
          if (session.sport == MatchSport.basketball ||
              session.sport == MatchSport.football)
            InkWell(
              onTap: () {
                HapticFeedback.selectionClick();
                isTeamA ? onAddFoulA() : onAddFoulB();
              },
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(
                  color: const Color(0xFF161E2E),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.white12),
                ),
                child: Text(
                  'FAULE: $foulsUsed',
                  style: TextStyle(
                    fontSize: 8.5,
                    fontWeight: FontWeight.bold,
                    color: foulsUsed >= 4
                        ? AppTheme.redLive
                        : AppTheme.textSecondary,
                  ),
                ),
              ),
            )
          else
            InkWell(
              onTap: () {
                if (substitutionsUsed < 6) {
                  HapticFeedback.selectionClick();
                  isTeamA ? onRequestSubA() : onRequestSubB();
                }
              },
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(
                  color: const Color(0xFF161E2E),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.white12),
                ),
                child: Text(
                  'SUB: $substitutionsUsed/6',
                  style: TextStyle(
                    fontSize: 8.5,
                    fontWeight: FontWeight.bold,
                    color: substitutionsUsed >= 5
                        ? AppTheme.redLive
                        : AppTheme.textSecondary,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildServeIndicator(Color color, IconData icon) {
    return Container(
      width: 14,
      height: 14,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(color: color.withValues(alpha: 0.7), blurRadius: 6),
        ],
      ),
      child: Center(
        child: Icon(icon, size: 9, color: Colors.black),
      ),
    );
  }

  Widget _buildSportQuickTags() {
    final List<({String label, Color color, String event})> tags =
        switch (session.sport) {
      MatchSport.volleyball || MatchSport.beachVolleyball => [
          (label: '🔥 AS!', color: const Color(0xFFFF5252), event: 'AS SERWISOWY!'),
          (label: '🛡️ BLOK', color: const Color(0xFF00E5FF), event: 'PUNKTOWY BLOK!'),
          (label: '⚡ ATAK', color: const Color(0xFFFFAB00), event: 'SKUTECZNY ATAK!'),
          (label: '📹 CHALLENGE', color: const Color(0xFFB388FF), event: 'WERYFIKACJA WIDEO'),
          (label: '⭐ HIGHLIGHT', color: AppTheme.amberAccent, event: 'HIGHLIGHT'),
        ],
      MatchSport.basketball => [
          (label: '🏀 ZA 3 PKT', color: const Color(0xFFFF9100), event: 'TRAFIENIE ZA 3 PKT!'),
          (label: '💥 WSAD', color: const Color(0xFFFF5252), event: 'POTĘŻNY WSAD!'),
          (label: '🛡️ PRZECHWYT', color: const Color(0xFF00E5FF), event: 'PRZECHWYT PIŁKI!'),
          (label: '⏱️ TO 60s', color: const Color(0xFFB388FF), event: 'PRZERWA TAKTYCZNA 60s'),
          (label: '⭐ HIGHLIGHT', color: AppTheme.amberAccent, event: 'HIGHLIGHT'),
        ],
      MatchSport.football => [
          (label: '⚽ GOL!', color: const Color(0xFF00E676), event: 'GOOOOL!'),
          (label: '🟨 KARTKA', color: const Color(0xFFFFD54F), event: 'ŻÓŁTA KARTKA'),
          (label: '🚩 ROŻNY', color: const Color(0xFF00E5FF), event: 'RZUT ROŻNY'),
          (label: '📹 VAR', color: const Color(0xFFB388FF), event: 'ANALIZA VAR'),
          (label: '⭐ HIGHLIGHT', color: AppTheme.amberAccent, event: 'HIGHLIGHT'),
        ],
      MatchSport.generic => [
          (label: '⚡ PUNKT', color: const Color(0xFF00E5FF), event: 'PUNKT!'),
          (label: '🛡️ OBRONA', color: const Color(0xFFFFAB00), event: 'ŚWIETNA OBRONA!'),
          (label: '⚠️ KARA', color: const Color(0xFFFF5252), event: 'OSTRZEŻENIE SĘDZIEGO'),
          (label: '⏱️ PRZERWA', color: const Color(0xFFB388FF), event: 'PRZERWA W GRZE'),
          (label: '⭐ HIGHLIGHT', color: AppTheme.amberAccent, event: 'HIGHLIGHT'),
        ],
    };

    return Row(
      children: [
        for (int i = 0; i < tags.length; i++) ...[
          if (i > 0) const SizedBox(width: 4),
          _buildQuickTagPill(
            tags[i].label,
            tags[i].color,
            () {
              HapticFeedback.mediumImpact();
              onSpecialTag(tags[i].event);
            },
          ),
        ],
      ],
    );
  }

  Widget _buildQuickTagPill(String label, Color color, VoidCallback onTap) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 3),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: color.withValues(alpha: 0.5), width: 1),
          ),
          alignment: Alignment.center,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.w900,
                color: isOutdoorMode ? Colors.white : color,
                letterSpacing: 0.2,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
