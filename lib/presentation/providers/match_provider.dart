import 'dart:async';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import 'package:volleylive/data/models/p2p_message.dart';
import 'package:volleylive/domain/models/match_session.dart';
import 'package:volleylive/domain/models/score_event.dart';
import 'package:volleylive/domain/models/scoreboard_burn_in_state.dart';
import 'package:volleylive/domain/models/streaming_config.dart';
import 'package:volleylive/domain/services/match_engine.dart';
import 'package:volleylive/domain/services/native_stream_burner_bridge.dart';

class MatchProvider extends ChangeNotifier {
  final MatchEngine _engine = MatchEngine();
  static const _uuid = Uuid();

  final _scoreEventsController = StreamController<ScoreEvent>.broadcast();
  Stream<ScoreEvent> get scoreEventsStream => _scoreEventsController.stream;

  final _sessionStreamController = StreamController<MatchSession>.broadcast();
  Stream<MatchSession> get sessionStream => _sessionStreamController.stream;

  final _matchClockController = StreamController<String>.broadcast();
  Stream<String> get matchClockStream => _matchClockController.stream;

  late MatchSession _currentSession;
  Timer? _timeoutTimer;
  Timer? _specialEventTimer;
  int _timeoutSecondsRemaining = 0;
  bool _isTimeoutActive = false;
  ServingTeam _timeoutCallingTeam = ServingTeam.none;
  String? _activeSpecialEvent;
  bool _isOutdoorModeEnabled = false;
  bool _isScreenLocked = false;
  final Stopwatch _stopwatch = Stopwatch();
  Duration _accumulatedDuration = Duration.zero;
  bool _isMatchTimerRunning = false;
  Timer? _tickerTimer;
  int _lastEmittedSecond = 0;

  MatchProvider() {
    _initDefaultSession();
  }

  MatchSession get session => _currentSession;
  bool get canUndo => _engine.history.isNotEmpty;
  int get historyCount => _engine.history.length;
  List<ScoreEvent> get history => _engine.history;
  bool get isTimeoutActive => _isTimeoutActive;
  int get timeoutSecondsRemaining => _timeoutSecondsRemaining;
  ServingTeam get timeoutCallingTeam => _timeoutCallingTeam;
  String? get activeSpecialEvent => _activeSpecialEvent;
  bool get isOutdoorModeEnabled => _isOutdoorModeEnabled;
  bool get isScreenLocked => _isScreenLocked;
  Duration get matchDuration =>
      _accumulatedDuration + (_stopwatch.isRunning ? _stopwatch.elapsed : Duration.zero);
  bool get isMatchTimerRunning => _isMatchTimerRunning;
  bool get shouldShowScoreboardClock =>
      _isMatchTimerRunning || matchDuration > Duration.zero;

  String get formattedMatchDuration {
    final dur = matchDuration;
    final minutes = dur.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = dur.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (dur.inHours > 0) {
      final hours = dur.inHours.toString().padLeft(2, '0');
      return '$hours:$minutes:$seconds';
    }
    return '$minutes:$seconds';
  }

  void _startAlignedTicker() {
    _tickerTimer?.cancel();
    _lastEmittedSecond = matchDuration.inSeconds;
    _tickerTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!_isMatchTimerRunning) return;
      final currentSec = matchDuration.inSeconds;
      if (currentSec != _lastEmittedSecond) {
        _lastEmittedSecond = currentSec;
        _notifyScoreboardBridge();
        notifyListeners();
      }
    });
  }

  void toggleMatchTimer() {
    if (_isMatchTimerRunning) {
      _tickerTimer?.cancel();
      _accumulatedDuration += _stopwatch.elapsed;
      _stopwatch.reset();
      _stopwatch.stop();
      _isMatchTimerRunning = false;
      _lastEmittedSecond = matchDuration.inSeconds;
      _notifyScoreboardBridge();
    } else {
      _isMatchTimerRunning = true;
      _stopwatch.start();
      _notifyScoreboardBridge();
      _startAlignedTicker();
    }
    notifyListeners();
  }

  void resetMatchTimer() {
    _tickerTimer?.cancel();
    _stopwatch.reset();
    _stopwatch.stop();
    _isMatchTimerRunning = false;
    _accumulatedDuration = Duration.zero;
    _lastEmittedSecond = 0;
    NativeStreamBurnerBridge().resetMatchClock();
    _notifyScoreboardBridge(forceClockReset: true);
    notifyListeners();
  }

  ScoreUpdatePayload get toScorePayload {
    return ScoreUpdatePayload(
      pointsA: _currentSession.currentSetPointsA,
      pointsB: _currentSession.currentSetPointsB,
      setsA: _currentSession.setsA,
      setsB: _currentSession.setsB,
      teamA: _currentSession.teamA,
      teamB: _currentSession.teamB,
      teamAShort: _currentSession.teamAShort,
      teamBShort: _currentSession.teamBShort,
      servingTeam: _currentSession.currentServer == ServingTeam.teamA ? 'A' : (_currentSession.currentServer == ServingTeam.teamB ? 'B' : 'NONE'),
      setNumber: _currentSession.currentSetNumber,
      timeoutsA: _currentSession.timeoutsA,
      timeoutsB: _currentSession.timeoutsB,
      isMatchFinished: _currentSession.isMatchOver,
      matchElapsedSeconds: matchDuration.inSeconds,
      isMatchTimerRunning: _isMatchTimerRunning,
      matchClock: formattedMatchDuration,
    );
  }

  void _notifyScoreboardBridge({
    String? toastOverride,
    bool forceClockReset = false,
  }) {
    final toast = toastOverride ?? _activeSpecialEvent ?? '';
    final clockText = formattedMatchDuration;
    final bridge = NativeStreamBurnerBridge();
    _matchClockController.add(clockText);
    _sessionStreamController.add(_currentSession);
    bridge.updateScoreboard(
      VolleyballScoreboardState.fromMatchSession(
        _currentSession,
        eventTag: toast,
        toastMessage: toast,
        anchorPosition: ScoreboardAnchorPosition.fromName(
          bridge.lastAnchorPosition,
        ),
        matchClock: clockText,
        showMatchClock: shouldShowScoreboardClock,
        style: ScoreboardThemeStyle.values.firstWhere(
          (s) => s.name == bridge.lastStyle,
          orElse: () => ScoreboardThemeStyle.tvProBroadcast,
        ),
        isOverlayVisible: bridge.isOverlayVisible,
        scale: bridge.overlayScale,
      ),
      force: forceClockReset,
    );
  }

  void syncFromScorePayload(ScoreUpdatePayload payload) {
    _currentSession = _currentSession.copyWith(
      teamA: payload.teamA,
      teamB: payload.teamB,
      teamAShort: payload.teamAShort ?? _currentSession.teamAShort,
      teamBShort: payload.teamBShort ?? _currentSession.teamBShort,
      currentSetPointsA: payload.pointsA,
      currentSetPointsB: payload.pointsB,
      setsA: payload.setsA,
      setsB: payload.setsB,
      currentSetNumber: payload.setNumber,
      timeoutsA: payload.timeoutsA,
      timeoutsB: payload.timeoutsB,
      currentServer: payload.servingTeam == 'A'
          ? ServingTeam.teamA
          : (payload.servingTeam == 'B' ? ServingTeam.teamB : ServingTeam.none),
      isMatchOver: payload.isMatchFinished,
    );
    bool didResetClock = false;
    if (payload.matchElapsedSeconds != null || payload.isMatchTimerRunning != null) {
      final targetSeconds = (payload.matchElapsedSeconds ?? matchDuration.inSeconds).clamp(0, 86400);
      final targetRunning = payload.isMatchTimerRunning ?? _isMatchTimerRunning;
      final prevDuration = matchDuration.inSeconds;
      _accumulatedDuration = Duration(seconds: targetSeconds);
      _stopwatch.reset();
      if (targetRunning) {
        _isMatchTimerRunning = true;
        _stopwatch.start();
        _startAlignedTicker();
      } else {
        _tickerTimer?.cancel();
        _stopwatch.stop();
        _isMatchTimerRunning = false;
        _lastEmittedSecond = targetSeconds;
        if (targetSeconds == 0 && prevDuration > 0) {
          NativeStreamBurnerBridge().resetMatchClock();
          didResetClock = true;
        }
      }
    }
    _notifyScoreboardBridge(forceClockReset: didResetClock);
    notifyListeners();
  }

  void _initDefaultSession() {
    _currentSession = MatchSession(
      id: _uuid.v4(),
      createdAt: DateTime.now(),
      teamA: 'AZS KRAKÓW',
      teamB: 'LEGIA WARSZAWA',
      teamAShort: 'AZS',
      teamBShort: 'LEG',
      teamAColor: const Color(0xFF00E5FF),
      teamBColor: const Color(0xFFFFAB00),
      pairingCode: 'VL-8492',
    );
  }

  void toggleOutdoorMode() {
    _isOutdoorModeEnabled = !_isOutdoorModeEnabled;
    notifyListeners();
  }

  void toggleScreenLock() {
    _isScreenLocked = !_isScreenLocked;
    notifyListeners();
  }

  void triggerSpecialEvent(String eventName) {
    _activeSpecialEvent = eventName;
    _notifyScoreboardBridge(toastOverride: eventName);
    notifyListeners();

    _specialEventTimer?.cancel();
    _specialEventTimer = Timer(const Duration(seconds: 4), () {
      _activeSpecialEvent = null;
      _notifyScoreboardBridge();
      notifyListeners();
    });
  }

  void startNewMatch({
    required String teamA,
    required String teamB,
    String? teamAShort,
    String? teamBShort,
    Color teamAColor = const Color(0xFF00E5FF),
    Color teamBColor = const Color(0xFFFFAB00),
    MatchSport sport = MatchSport.volleyball,
    String? pairingCode,
    String? tournamentName,
  }) {
    _engine.clearHistory();
    _currentSession = MatchSession(
      id: _uuid.v4(),
      createdAt: DateTime.now(),
      sport: sport,
      teamA: teamA.trim().isEmpty ? 'DRUŻYNA A' : teamA.trim().toUpperCase(),
      teamB: teamB.trim().isEmpty ? 'DRUŻYNA B' : teamB.trim().toUpperCase(),
      teamAShort: teamAShort?.trim().isNotEmpty == true
          ? teamAShort!.trim().toUpperCase()
          : null,
      teamBShort: teamBShort?.trim().isNotEmpty == true
          ? teamBShort!.trim().toUpperCase()
          : null,
      teamAColor: teamAColor,
      teamBColor: teamBColor,
      pairingCode: pairingCode ?? 'VL-${(1000 + DateTime.now().millisecond % 9000)}',
      tournamentName: tournamentName,
    );
    _notifyScoreboardBridge();
    notifyListeners();
  }

  void setSport(MatchSport sport) {
    if (_currentSession.sport != sport) {
      _currentSession = _currentSession.copyWith(sport: sport);
      _notifyScoreboardBridge();
      notifyListeners();
    }
  }

  void updateTeamColors({required Color colorA, required Color colorB}) {
    _currentSession = _currentSession.copyWith(
      teamAColor: colorA,
      teamBColor: colorB,
    );
    _notifyScoreboardBridge();
    notifyListeners();
  }

  void updateTeamsInfo({
    String? teamA,
    String? teamB,
    String? teamAShort,
    String? teamBShort,
    String? tournamentName,
  }) {
    _currentSession = _currentSession.copyWith(
      teamA: teamA != null
          ? (teamA.trim().isEmpty ? 'DRUŻYNA A' : teamA.trim().toUpperCase())
          : _currentSession.teamA,
      teamB: teamB != null
          ? (teamB.trim().isEmpty ? 'DRUŻYNA B' : teamB.trim().toUpperCase())
          : _currentSession.teamB,
      teamAShort: teamAShort != null
          ? (teamAShort.trim().isEmpty ? null : teamAShort.trim().toUpperCase())
          : _currentSession.teamAShort,
      teamBShort: teamBShort != null
          ? (teamBShort.trim().isEmpty ? null : teamBShort.trim().toUpperCase())
          : _currentSession.teamBShort,
      tournamentName: tournamentName ?? _currentSession.tournamentName,
    );
    _notifyScoreboardBridge();
    notifyListeners();
  }

  void _emitLatestEvent() {
    if (_engine.history.isNotEmpty) {
      _scoreEventsController.add(_engine.history.last);
    }
  }

  void addPointA({String? tag, int points = 1}) {
    _currentSession = _engine.addPointA(_currentSession, points: points);
    _emitLatestEvent();
    if (tag != null) triggerSpecialEvent(tag);
    _notifyScoreboardBridge(toastOverride: tag);
    notifyListeners();
  }

  void addPointB({String? tag, int points = 1}) {
    _currentSession = _engine.addPointB(_currentSession, points: points);
    _emitLatestEvent();
    if (tag != null) triggerSpecialEvent(tag);
    _notifyScoreboardBridge(toastOverride: tag);
    notifyListeners();
  }

  void subtractPointA([int points = 1]) {
    _currentSession = _engine.subtractPointA(_currentSession, points: points);
    _emitLatestEvent();
    _notifyScoreboardBridge();
    notifyListeners();
  }

  void subtractPointB([int points = 1]) {
    _currentSession = _engine.subtractPointB(_currentSession, points: points);
    _emitLatestEvent();
    _notifyScoreboardBridge();
    notifyListeners();
  }

  void addFoulA() {
    _currentSession = _engine.addFoulA(_currentSession);
    _emitLatestEvent();
    final msg = 'FAUL: ${_currentSession.teamA} (Suma: ${_currentSession.foulsA})';
    triggerSpecialEvent(msg);
    _notifyScoreboardBridge(toastOverride: msg);
    notifyListeners();
  }

  void addFoulB() {
    _currentSession = _engine.addFoulB(_currentSession);
    _emitLatestEvent();
    final msg = 'FAUL: ${_currentSession.teamB} (Suma: ${_currentSession.foulsB})';
    triggerSpecialEvent(msg);
    _notifyScoreboardBridge(toastOverride: msg);
    notifyListeners();
  }

  void nextPeriod() {
    _currentSession = _engine.nextPeriod(_currentSession);
    _emitLatestEvent();
    final msg = 'ROZPOCZĘTO: ${_currentSession.periodDisplay}';
    triggerSpecialEvent(msg);
    _notifyScoreboardBridge(toastOverride: msg);
    notifyListeners();
  }

  void incrementSetNumber() {
    _currentSession = _currentSession.copyWith(
      currentSetNumber: _currentSession.currentSetNumber + 1,
      currentSetPointsA: 0,
      currentSetPointsB: 0,
    );
    _notifyScoreboardBridge();
    notifyListeners();
  }

  void decrementSetNumber() {
    if (_currentSession.currentSetNumber > 1) {
      _currentSession = _currentSession.copyWith(
        currentSetNumber: _currentSession.currentSetNumber - 1,
      );
      _notifyScoreboardBridge();
      notifyListeners();
    }
  }

  void requestSubstitutionA() {
    _currentSession = _engine.requestSubstitutionA(_currentSession);
    _emitLatestEvent();
    final msg = 'ZMIANA: ${_currentSession.teamA} (${_currentSession.substitutionsA}/6)';
    triggerSpecialEvent(msg);
    _notifyScoreboardBridge(toastOverride: msg);
    notifyListeners();
  }

  void requestSubstitutionB() {
    _currentSession = _engine.requestSubstitutionB(_currentSession);
    _emitLatestEvent();
    final msg = 'ZMIANA: ${_currentSession.teamB} (${_currentSession.substitutionsB}/6)';
    triggerSpecialEvent(msg);
    _notifyScoreboardBridge(toastOverride: msg);
    notifyListeners();
  }

  void toggleRotation() {
    _currentSession = _engine.toggleServer(_currentSession);
    _emitLatestEvent();
    _notifyScoreboardBridge();
    notifyListeners();
  }

  void undo() {
    final prev = _engine.undo(_currentSession);
    if (prev != null) {
      _currentSession = prev;
      _emitLatestEvent();
      _notifyScoreboardBridge();
      notifyListeners();
    }
  }

  void startTimeout(ServingTeam team) {
    if (_isTimeoutActive) return;

    if (team == ServingTeam.teamA) {
      _currentSession = _engine.requestTimeoutA(_currentSession);
    } else {
      _currentSession = _engine.requestTimeoutB(_currentSession);
    }

    _isTimeoutActive = true;
    _timeoutCallingTeam = team;
    _timeoutSecondsRemaining = 30;
    _notifyScoreboardBridge(toastOverride: 'TIMEOUT');
    notifyListeners();

    _timeoutTimer?.cancel();
    _timeoutTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_timeoutSecondsRemaining > 0) {
        _timeoutSecondsRemaining--;
        notifyListeners();
      } else {
        cancelTimeout();
      }
    });
  }

  void cancelTimeout() {
    _timeoutTimer?.cancel();
    _isTimeoutActive = false;
    _timeoutSecondsRemaining = 0;
    _timeoutCallingTeam = ServingTeam.none;
    _notifyScoreboardBridge();
    notifyListeners();
  }

  @override
  void dispose() {
    _tickerTimer?.cancel();
    _timeoutTimer?.cancel();
    _specialEventTimer?.cancel();
    _scoreEventsController.close();
    _sessionStreamController.close();
    _matchClockController.close();
    super.dispose();
  }
}
