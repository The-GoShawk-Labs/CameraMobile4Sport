import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:volleylive/core/theme/app_theme.dart';
import 'package:volleylive/domain/models/connection_state.dart';
import 'package:volleylive/domain/models/streaming_config.dart';
import 'package:volleylive/presentation/providers/match_provider.dart';
import 'package:volleylive/presentation/providers/p2p_connection_provider.dart';
import 'package:volleylive/presentation/providers/streamer_provider.dart';
import 'package:volleylive/presentation/providers/youtube_broadcast_provider.dart';
import 'package:volleylive/presentation/widgets/youtube_broadcast_creator_card.dart';

class StreamSettingsModal extends StatefulWidget {
  const StreamSettingsModal({super.key});

  @override
  State<StreamSettingsModal> createState() => _StreamSettingsModalState();
}

class _StreamSettingsModalState extends State<StreamSettingsModal> {
  final _keyController = TextEditingController();
  final _urlController = TextEditingController();
  Map<String, dynamic>? _hardwareValidationResult;
  bool _isValidatingHardware = false;
  bool _isStreamKeyObscured = true;
  bool _hasManualKeyEdits = false;
  bool _showManualRtmpTab = false;
  StreamerProvider? _streamerRef;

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

  P2PConnectionProvider? _maybeWatchP2P(BuildContext context) {
    try {
      return Provider.of<P2PConnectionProvider>(context, listen: true);
    } on ProviderNotFoundException {
      return null;
    }
  }

  P2PConnectionProvider? _maybeReadP2P(BuildContext context) {
    try {
      return Provider.of<P2PConnectionProvider>(context, listen: false);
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

  Future<void> _syncToPhoneA(
    P2PConnectionProvider? p2p,
    StreamerProvider streamer,
  ) async {
    if (p2p == null || p2p.isSinglePhoneMode) return;
    final rawKey = _keyController.text.trim();
    final effectiveLocal = await streamer.config.resolveEffectiveStreamKey();
    final resolvedKey = rawKey.isNotEmpty
        ? rawKey
        : (effectiveLocal.isNotEmpty
              ? effectiveLocal
              : (p2p.phoneAStatus?.streamKey?.trim() ?? ''));
    await p2p.sendUpdateStreamConfig(
      streamer.config.copyWith(streamKey: resolvedKey),
    );
  }

  @override
  void initState() {
    super.initState();
    final streamer = context.read<StreamerProvider>();
    final p2p = _maybeReadP2P(context);
    _urlController.text = streamer.config.serverUrl;
    if (streamer.config.streamKey.isNotEmpty) {
      _keyController.text = streamer.config.streamKey;
    } else if (p2p != null &&
        !p2p.isSinglePhoneMode &&
        (p2p.phoneAStatus?.streamKey?.trim().isNotEmpty ?? false)) {
      _keyController.text = p2p.phoneAStatus!.streamKey!.trim();
    } else {
      streamer.config.resolveEffectiveStreamKey().then((resolved) {
        if (mounted && _keyController.text.isEmpty && resolved.isNotEmpty) {
          setState(() {
            _keyController.text = resolved;
          });
        }
      });
    }
    _runHardwareValidation();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _streamerRef = context.read<StreamerProvider>();
  }

  Future<void> _runHardwareValidation() async {
    setState(() => _isValidatingHardware = true);
    final streamer = context.read<StreamerProvider>();
    final result = await streamer.validateHardwareCapabilities();
    if (mounted) {
      setState(() {
        _hardwareValidationResult = result;
        _isValidatingHardware = false;
      });
    }
  }

  @override
  void dispose() {
    final key = _keyController.text.trim();
    if (_hasManualKeyEdits && key.isNotEmpty && _streamerRef != null) {
      unawaited(_streamerRef!.saveStreamKey(key));
    }
    _keyController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final streamer = context.watch<StreamerProvider>();
    final p2p = _maybeWatchP2P(context);
    final yt = _maybeWatchYouTube(context);
    final hasYouTubeProvider = yt != null;
    final isSingleMode = p2p == null || p2p.isSinglePhoneMode;
    final config = streamer.config;
    final complianceIssues = config.complianceIssues;
    final isCurrentlyLive = isSingleMode
        ? (streamer.streamingState == StreamingState.live ||
              streamer.streamingState == StreamingState.connecting ||
              streamer.streamingState == StreamingState.reconnecting)
        : (p2p.isRemoteStreamLive || p2p.isRemoteStreamConnecting);
    final showYouTubeTab = hasYouTubeProvider && !_showManualRtmpTab;

    final viewInsets = MediaQuery.of(context).viewInsets;

    return Container(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 24,
        bottom: 24 + viewInsets.bottom,
      ),
      decoration: const BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Expanded(
                  child: Row(
                    children: [
                      Icon(Icons.live_tv, color: AppTheme.redLive, size: 22),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Konfiguracja RTMP / YouTube Live',
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: Colors.white),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close, color: Colors.white),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
            const SizedBox(height: 10),

            if (!isSingleMode) ...[
              _buildDualSyncBanner(p2p, streamer),
              const SizedBox(height: 12),
            ],

            // KROK 2 (styl SportCam): Przejrzysty wybór źródła — YouTube Live vs Własny RTMP / OBS
            if (hasYouTubeProvider) ...[
              Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceCard,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white12),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(9),
                        onTap: () => setState(() => _showManualRtmpTab = false),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 9),
                          decoration: BoxDecoration(
                            color: showYouTubeTab
                                ? AppTheme.redLive
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.play_circle_fill,
                                size: 16,
                                color: showYouTubeTab
                                    ? Colors.white
                                    : Colors.white60,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                'YouTube Live',
                                style: TextStyle(
                                  color: showYouTubeTab
                                      ? Colors.white
                                      : Colors.white70,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(9),
                        onTap: () => setState(() => _showManualRtmpTab = true),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 9),
                          decoration: BoxDecoration(
                            color: !showYouTubeTab
                                ? AppTheme.cyanAccent.withValues(alpha: 0.25)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.settings_input_antenna,
                                size: 15,
                                color: !showYouTubeTab
                                    ? AppTheme.cyanAccent
                                    : Colors.white60,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                'Własny RTMP / OBS',
                                style: TextStyle(
                                  color: !showYouTubeTab
                                      ? Colors.white
                                      : Colors.white70,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],

            if (showYouTubeTab) ...[
              // KROKI 3-7: Uproszczony kreator YouTube Live (bez jawnego klucza RTMP)
              YouTubeBroadcastCreatorCard(
                isStreamCurrentlyLive: isCurrentlyLive,
                onBroadcastCreated: (info) {
                  setState(() {
                    _urlController.text = info.ingestionAddress;
                    _keyController.clear();
                    _hasManualKeyEdits = false;
                  });
                  unawaited(_syncToPhoneA(p2p, streamer));
                },
                onStartStreamRequested: () async {
                  await _startActiveStreamFromModal(
                    context,
                    streamer: streamer,
                    p2p: p2p,
                    isSingleMode: isSingleMode,
                  );
                },
                onStopStreamRequested: () async {
                  await _stopActiveStreamOnly(
                    streamer: streamer,
                    p2p: p2p,
                    isSingleMode: isSingleMode,
                  );
                },
                onStopActiveStreamForFinalize: isCurrentlyLive
                    ? () => _stopActiveStreamOnly(
                          streamer: streamer,
                          p2p: p2p,
                          isSingleMode: isSingleMode,
                        )
                    : null,
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white70,
                  side: const BorderSide(color: Colors.white24),
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: () => Navigator.pop(context, false),
                child: const Text(
                  'WRÓĆ DO KAMERY',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                ),
              ),
            ] else ...[

            // PRESET SELECTOR (YouTube Live Presets & Custom)
            const Text(
              'Profil Transmisji (Preset Enkodera):',
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 12, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            DropdownButtonFormField<YouTubeLivePreset>(
              initialValue: config.preset,
              isExpanded: true,
              dropdownColor: AppTheme.surfaceCard,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
              decoration: InputDecoration(
                filled: true,
                fillColor: AppTheme.surfaceCard,
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
              items: YouTubeLivePreset.values.map((preset) {
                return DropdownMenuItem(
                  value: preset,
                  child: Text(preset.label, overflow: TextOverflow.ellipsis),
                );
              }).toList(),
              onChanged: (newPreset) {
                if (newPreset != null) {
                  streamer.selectPreset(newPreset);
                  unawaited(_syncToPhoneA(p2p, streamer));
                }
              },
            ),

            const SizedBox(height: 8),

            // TECHNICAL SPECIFICATIONS CARD
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.surfaceCard,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: (config.isCustomRtmp || config.isYouTubeCompliant)
                      ? AppTheme.greenLive.withValues(alpha: 0.4)
                      : AppTheme.amberAccent.withValues(alpha: 0.4),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        (config.isCustomRtmp || config.isYouTubeCompliant)
                            ? Icons.check_circle
                            : Icons.warning_amber_rounded,
                        color: (config.isCustomRtmp || config.isYouTubeCompliant)
                            ? AppTheme.greenLive
                            : AppTheme.amberAccent,
                        size: 16,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          config.isCustomRtmp
                              ? 'Własny RTMP (PC/Lokalna sieć) - gotowy do transmisji'
                              : (config.isYouTubeCompliant
                                  ? 'Zgodność z YouTube Live Ingestion: 100%'
                                  : 'Wymagana korekta parametrów dla YouTube'),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: (config.isCustomRtmp || config.isYouTubeCompliant)
                                ? AppTheme.greenLive
                                : AppTheme.amberAccent,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      _buildSpecBadge('Rozdzielczość: ${config.resolution}'),
                      _buildSpecBadge('FPS: ${config.fps} fps'),
                      _buildSpecBadge('Wideo: ${config.videoBitrateKbps} kbps (CBR)'),
                      _buildSpecBadge('Profil: H.264 High 4.1'),
                      _buildSpecBadge('GOP: 2.0 s (Ścisłe)'),
                      _buildSpecBadge('Audio: AAC-LC 128 kbps (48kHz)'),
                    ],
                  ),
                  if (complianceIssues.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    ...complianceIssues.map((issue) => Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text('• $issue', style: const TextStyle(color: AppTheme.amberAccent, fontSize: 11)),
                        )),
                  ],
                ],
              ),
            ),

            // CUSTOM CONFIGURATION CONTROLS (If preset == Custom)
            if (config.preset == YouTubeLivePreset.custom) ...[
              const SizedBox(height: 14),
              const Text('Własne parametry wideo:', style: TextStyle(color: AppTheme.textSecondary, fontSize: 12)),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: config.width == 1920 ? '1080p' : '720p',
                      dropdownColor: AppTheme.surfaceCard,
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                      decoration: InputDecoration(
                        labelText: 'Rozdzielczość',
                        labelStyle: const TextStyle(color: AppTheme.cyanAccent, fontSize: 11),
                        filled: true,
                        fillColor: AppTheme.surfaceCard,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      items: const [
                        DropdownMenuItem(value: '1080p', child: Text('1080p (1920x1080)')),
                        DropdownMenuItem(value: '720p', child: Text('720p (1280x720)')),
                      ],
                      onChanged: (val) {
                        final is1080 = val == '1080p';
                        streamer.updateStreamConfig(config.copyWith(
                          width: is1080 ? 1920 : 1280,
                          height: is1080 ? 1080 : 720,
                        ));
                        unawaited(_syncToPhoneA(p2p, streamer));
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<int>(
                      initialValue: config.fps,
                      dropdownColor: AppTheme.surfaceCard,
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                      decoration: InputDecoration(
                        labelText: 'Klatki (FPS)',
                        labelStyle: const TextStyle(color: AppTheme.cyanAccent, fontSize: 11),
                        filled: true,
                        fillColor: AppTheme.surfaceCard,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      items: const [
                        DropdownMenuItem(value: 60, child: Text('60 FPS')),
                        DropdownMenuItem(value: 30, child: Text('30 FPS')),
                      ],
                      onChanged: (val) {
                        if (val != null) {
                          streamer.updateStreamConfig(config.copyWith(fps: val));
                          unawaited(_syncToPhoneA(p2p, streamer));
                        }
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Text('Bitrate wideo: ${config.videoBitrateKbps} kbps', style: const TextStyle(color: Colors.white, fontSize: 12)),
                  const Spacer(),
                  const Text('CBR', style: TextStyle(color: AppTheme.cyanAccent, fontWeight: FontWeight.bold, fontSize: 11)),
                ],
              ),
              Slider(
                value: config.videoBitrateKbps.toDouble().clamp(1000, 12000),
                min: 1000,
                max: 12000,
                divisions: 22,
                activeColor: AppTheme.cyanAccent,
                onChanged: (val) {
                  streamer.updateStreamConfig(config.copyWith(videoBitrate: val.toInt() * 1000));
                  unawaited(_syncToPhoneA(p2p, streamer));
                },
              ),
            ],

            const SizedBox(height: 14),

            // INGEST SERVER URL
            TextField(
              controller: _urlController,
              style: const TextStyle(color: Colors.white, fontSize: 13),
              decoration: InputDecoration(
                labelText: 'Punkt końcowy (Ingest Server URL)',
                labelStyle: const TextStyle(color: AppTheme.cyanAccent),
                hintText: StreamConfig.defaultYouTubeRtmpUrl,
                filled: true,
                fillColor: AppTheme.surfaceCard,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                suffixIcon: PopupMenuButton<String>(
                  icon: const Icon(Icons.arrow_drop_down, color: AppTheme.cyanAccent),
                  onSelected: (url) async {
                    _urlController.text = url;
                    final nextConfig = config.copyWith(serverUrl: url);
                    streamer.updateStreamConfig(nextConfig);
                    unawaited(_syncToPhoneA(p2p, streamer));
                  },
                  itemBuilder: (context) => [
                    const PopupMenuItem(
                      value: 'rtmps://a.rtmps.youtube.com/live2',
                      child: Text('YouTube Live Główny (RTMPS - szyfrowany, zalecany)'),
                    ),
                    const PopupMenuItem(
                      value: 'rtmp://a.rtmp.youtube.com/live2',
                      child: Text('YouTube Live Główny (RTMP - awaryjny)'),
                    ),
                    const PopupMenuItem(
                      value: 'rtmps://b.rtmps.youtube.com/live2?backup=1',
                      child: Text('YouTube Live Zapasowy (Backup)'),
                    ),
                    const PopupMenuItem(
                      value: 'rtmps://live-api-s.facebook.com:443/rtmp/',
                      child: Text('Facebook / Meta Live (RTMPS)'),
                    ),
                    const PopupMenuItem(
                      value: 'rtmp://127.0.0.1:1935/live/sport',
                      child: Text('Kabel USB / ADB Reverse (127.0.0.1:1935/live/sport)'),
                    ),
                    const PopupMenuItem(
                      value: 'rtmp://192.168.68.58:1935/live/sport',
                      child: Text('Wi-Fi komputer PC (192.168.68.58:1935/live/sport)'),
                    ),
                    const PopupMenuItem(
                      value: 'rtmp://192.168.1.100:1935/live/sport',
                      child: Text('Lokalny RTMP (Szablon: IP/live/sport)'),
                    ),
                    const PopupMenuItem(
                      value: 'rtmp://',
                      child: Text('Własny RTMP (Wpisz ręcznie)'),
                    ),
                  ],
                ),
              ),
              onChanged: (val) {
                streamer.updateStreamConfig(config.copyWith(serverUrl: val));
                if (val.trim().isNotEmpty) {
                  unawaited(_syncToPhoneA(p2p, streamer));
                }
              },
              onSubmitted: (val) {
                if (val.trim().isNotEmpty) {
                  streamer.setServerUrl(val.trim());
                  unawaited(_syncToPhoneA(p2p, streamer));
                }
              },
            ),

            const SizedBox(height: 14),

            // STREAM KEY
            TextField(
              controller: _keyController,
              obscureText: _isStreamKeyObscured,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.visiblePassword,
              style: TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontFamily: 'monospace',
                letterSpacing: _isStreamKeyObscured ? 1.5 : 0.6,
              ),
              decoration: InputDecoration(
                labelText: config.isCustomRtmp
                    ? 'Klucz Transmisji (Opcjonalny dla własnego RTMP)'
                    : 'Klucz Transmisji (Stream Key)',
                labelStyle: const TextStyle(color: AppTheme.amberAccent),
                hintText: config.isCustomRtmp
                    ? 'Wpisz klucz lub zostaw puste jeśli jest w URL'
                    : 'Wklej klucz strumienia YouTube',
                hintStyle: const TextStyle(color: Colors.white30),
                helperText: _keyController.text.trim().isNotEmpty
                    ? 'Długość klucza: ${_keyController.text.trim().length} zn. • ${_isStreamKeyObscured ? 'Kliknij ikonę oka, aby podejrzeć' : 'Podgląd jawny aktywny'}'
                    : (config.isCustomRtmp
                          ? 'Opcjonalny dla własnego RTMP z pełną ścieżką'
                          : 'Format YouTube np. xxxx-xxxx-xxxx-xxxx-xxxx • Kliknij oko, aby podejrzeć'),
                helperMaxLines: 2,
                helperStyle: const TextStyle(color: Colors.white54, fontSize: 10),
                filled: true,
                fillColor: AppTheme.surfaceCard,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      constraints: const BoxConstraints(minWidth: 36, minHeight: 40),
                      padding: EdgeInsets.zero,
                      iconSize: 19,
                      icon: Icon(
                        _isStreamKeyObscured
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        color: _isStreamKeyObscured
                            ? Colors.white70
                            : AppTheme.cyanAccent,
                      ),
                      tooltip: _isStreamKeyObscured
                          ? 'Pokaż klucz transmisji'
                          : 'Ukryj klucz transmisji',
                      onPressed: () {
                        setState(() {
                          _isStreamKeyObscured = !_isStreamKeyObscured;
                        });
                      },
                    ),
                    IconButton(
                      constraints: const BoxConstraints(minWidth: 36, minHeight: 40),
                      padding: EdgeInsets.zero,
                      iconSize: 18,
                      icon: const Icon(
                        Icons.content_paste_rounded,
                        color: AppTheme.cyanAccent,
                      ),
                      tooltip: 'Wklej klucz ze schowka',
                      onPressed: () async {
                        final data = await Clipboard.getData(Clipboard.kTextPlain);
                        final pasted = data?.text?.trim() ?? '';
                        if (pasted.isEmpty) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).hideCurrentSnackBar();
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Schowek jest pusty.')),
                            );
                          }
                          return;
                        }
                        _keyController.text = pasted;
                        _keyController.selection = TextSelection.collapsed(
                          offset: pasted.length,
                        );
                        _hasManualKeyEdits = false;
                        await streamer.saveStreamKey(pasted);
                        await _syncToPhoneA(p2p, streamer);
                        if (mounted) {
                          setState(() {});
                        }
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).hideCurrentSnackBar();
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Wklejono i zapisano klucz transmisji!'),
                            ),
                          );
                        }
                      },
                    ),
                    if (_keyController.text.isNotEmpty)
                      IconButton(
                        constraints: const BoxConstraints(minWidth: 34, minHeight: 40),
                        padding: EdgeInsets.zero,
                        iconSize: 18,
                        icon: const Icon(Icons.clear, color: Colors.white54),
                        tooltip: 'Wyczyść pole klucza',
                        onPressed: () async {
                          _keyController.clear();
                          _hasManualKeyEdits = false;
                          await streamer.clearStreamKey();
                          setState(() {});
                        },
                      ),
                    IconButton(
                      constraints: const BoxConstraints(minWidth: 36, minHeight: 40),
                      padding: EdgeInsets.zero,
                      iconSize: 19,
                      icon: const Icon(Icons.save, color: AppTheme.greenLive),
                      tooltip: 'Zapisz bezpiecznie w Keystore',
                      onPressed: () async {
                        if (_keyController.text.trim().isNotEmpty) {
                          await streamer.saveStreamKey(_keyController.text.trim());
                          await _syncToPhoneA(p2p, streamer);
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Klucz zapisany w sprzętowym magazynie Keystore!')),
                            );
                          }
                        }
                      },
                    ),
                  ],
                ),
              ),
              onChanged: (val) {
                _hasManualKeyEdits = true;
                streamer.updateStreamConfig(config.copyWith(streamKey: val.trim()));
                unawaited(_syncToPhoneA(p2p, streamer));
                setState(() {});
              },
              onSubmitted: (val) async {
                if (val.trim().isNotEmpty) {
                  _hasManualKeyEdits = false;
                  await streamer.saveStreamKey(val.trim());
                  await _syncToPhoneA(p2p, streamer);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Klucz zapisany w sprzętowym magazynie Keystore!')),
                    );
                  }
                }
              },
            ),

            const SizedBox(height: 8),

            // SECURITY SHIELD
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: AppTheme.greenLive.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppTheme.greenLive.withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.shield, color: AppTheme.greenLive, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Zapisany klucz: ${(!isSingleMode && streamer.maskedStreamKey == 'Brak klucza' && (p2p.phoneAStatus?.hasStreamKey == true)) ? (p2p.phoneAStatus?.maskedStreamKey ?? 'Zapisany na Phone A') : streamer.maskedStreamKey}\n(Szyfrowany w Android Keystore / iOS Keychain)',
                      style: const TextStyle(fontSize: 11, color: AppTheme.greenLive),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 12),

            // HARDWARE ENCODER VALIDATION STATUS
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFF131E2E),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppTheme.cyanAccent.withValues(alpha: 0.3)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.memory, color: AppTheme.cyanAccent, size: 16),
                      const SizedBox(width: 6),
                      const Text(
                        'Walidacja sprzętowa enkodera:',
                        style: TextStyle(color: AppTheme.cyanAccent, fontSize: 11, fontWeight: FontWeight.bold),
                      ),
                      const Spacer(),
                      if (_isValidatingHardware)
                        const SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.cyanAccent),
                        )
                      else
                        IconButton(
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                          icon: const Icon(Icons.refresh, color: AppTheme.cyanAccent, size: 16),
                          onPressed: _runHardwareValidation,
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  if (_hardwareValidationResult != null) ...[
                    Text(
                      '• H.264 / AVC: ${_hardwareValidationResult!['isH264Supported'] == true ? "Wspierany (Hardware)" : "Brak wsparcia"}',
                      style: const TextStyle(color: Colors.white70, fontSize: 10),
                    ),
                    Text(
                      '• Profil High (AVCProfileHigh): ${_hardwareValidationResult!['isHighProfileSupported'] == true ? "Wspierany" : "Brak wsparcia"}',
                      style: const TextStyle(color: Colors.white70, fontSize: 10),
                    ),
                    Text(
                      '• Tryb stałego bitrate (CBR): ${_hardwareValidationResult!['isCbrSupported'] == true ? "Wspierany" : "Wspierany programowo"}',
                      style: const TextStyle(color: Colors.white70, fontSize: 10),
                    ),
                  ] else
                    const Text('Sprawdzanie kodeków urządzenia...', style: TextStyle(color: Colors.white54, fontSize: 10)),
                ],
              ),
            ),

            const SizedBox(height: 12),

            // AUDIO MUTE / UNMUTE SWITCH
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Dźwięk transmisji Live (Audio AAC)', style: TextStyle(color: Colors.white, fontSize: 13)),
              subtitle: Text(
                config.isAudioMuted
                    ? 'Mikrofon wyciszony na strumieniu RTMP (MUTE)'
                    : 'Mikrofon aktywny (48 kHz Stereo AAC)',
                style: TextStyle(
                  color: config.isAudioMuted ? AppTheme.amberAccent : AppTheme.textSecondary,
                  fontSize: 10,
                ),
              ),
              value: !config.isAudioMuted,
              activeThumbColor: AppTheme.greenLive,
              onChanged: (audioEnabled) {
                streamer.toggleAudioMuted(!audioEnabled);
                unawaited(_syncToPhoneA(p2p, streamer));
              },
            ),

            // PROGRAM RECORDING SWITCH
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Lokalne Nagrywanie Programowe (MP4)', style: TextStyle(color: Colors.white, fontSize: 13)),
              subtitle: const Text('Równoległy zapis meczu na dysk z wypalonym scoreboardem', style: TextStyle(color: AppTheme.textSecondary, fontSize: 10)),
              value: config.isLocalProgramRecordingEnabled,
              activeThumbColor: AppTheme.cyanAccent,
              onChanged: (val) {
                streamer.updateStreamConfig(config.copyWith(isLocalProgramRecordingEnabled: val));
                unawaited(_syncToPhoneA(p2p, streamer));
              },
            ),

            const SizedBox(height: 14),

            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.cyanAccent,
                      side: const BorderSide(color: AppTheme.cyanAccent, width: 1.5),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    onPressed: () async {
                      if (_urlController.text.trim().isNotEmpty) {
                        streamer.setServerUrl(_urlController.text.trim());
                      }
                      if (_keyController.text.trim().isNotEmpty) {
                        await streamer.saveStreamKey(_keyController.text.trim());
                      }
                      await _syncToPhoneA(p2p, streamer);
                      if (context.mounted) {
                        Navigator.pop(context, false);
                      }
                    },
                    child: const Text('ZAPISZ', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.greenLive,
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    icon: const Icon(Icons.sensors, size: 18),
                    label: Text(
                      isSingleMode ? 'ZAPISZ I START LIVE' : 'ZAPISZ I START NA KAMERZE',
                      style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12),
                    ),
                    onPressed: () async {
                      final match = _maybeReadMatch(context);
                      if (_urlController.text.trim().isNotEmpty) {
                        streamer.setServerUrl(_urlController.text.trim());
                      }
                      final rawKey = _keyController.text.trim();
                      if (rawKey.isNotEmpty) {
                        await streamer.saveStreamKey(rawKey);
                      }
                      final storedKey = await streamer.config.resolveEffectiveStreamKey();
                      final resolvedKey = rawKey.isNotEmpty
                          ? rawKey
                          : (storedKey.isNotEmpty
                                ? storedKey
                                : (p2p?.phoneAStatus?.streamKey?.trim() ?? ''));
                      final phoneAHasKey =
                          !isSingleMode && (p2p.phoneAStatus?.hasStreamKey == true);
                      final effectiveCfg = streamer.config.copyWith(
                        serverUrl: _urlController.text.trim().isNotEmpty
                            ? _urlController.text.trim()
                            : streamer.config.serverUrl,
                        streamKey: resolvedKey,
                      );
                      if (effectiveCfg.serverUrl.trim().isEmpty ||
                          (effectiveCfg.requiresStreamKey &&
                              resolvedKey.isEmpty &&
                              !phoneAHasKey)) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).hideCurrentSnackBar();
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              backgroundColor: Color(0xFFE53935),
                              content: Text(
                                'Wklej klucz strumienia YouTube przed rozpoczęciem transmisji Live!',
                                style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                              ),
                              duration: Duration(seconds: 3),
                            ),
                          );
                        }
                        return;
                      }
                      streamer.updateStreamConfig(effectiveCfg);
                      if (!isSingleMode) {
                        if (p2p.connectionState != CameraConnectionState.connected) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).hideCurrentSnackBar();
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                backgroundColor: Color(0xFFE53935),
                                content: Text(
                                  'Brak połączenia P2P z kamerą Phone A. Połącz urządzenia przed uruchomieniem transmisji Live.',
                                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                                ),
                                duration: Duration(seconds: 3),
                              ),
                            );
                          }
                          return;
                        }
                        if (match != null) {
                          await p2p.sendUpdateOverlayConfig(
                            streamer.buildOverlayBurnInState(match.session),
                            useThreeLetterAcronyms: streamer.useThreeLetterAcronyms,
                            showServeIndicator: streamer.showServeIndicator,
                            showTimeoutCountdown: streamer.showTimeoutCountdown,
                          );
                        }
                        await p2p.sendUpdateStreamConfig(effectiveCfg);
                        await p2p.sendCommandStream(
                          action: 'start',
                          config: effectiveCfg,
                        );
                      }
                        if (context.mounted) {
                        Navigator.pop(context, true);
                      }
                    },
                  ),
                ),
              ],
            ),
            ],
          ],
        ),
      ),
    ),
  );
}

  Future<void> _startActiveStreamFromModal(
    BuildContext context, {
    required StreamerProvider streamer,
    required P2PConnectionProvider? p2p,
    required bool isSingleMode,
  }) async {
    final yt = _maybeReadYouTube(context);
    final match = _maybeReadMatch(context);
    final resolvedKey = await streamer.config.resolveEffectiveStreamKey();
    final effectiveCfg = streamer.config.copyWith(streamKey: resolvedKey);

    if (!isSingleMode) {
      if (p2p == null || p2p.connectionState != CameraConnectionState.connected) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              backgroundColor: Color(0xFFE53935),
              content: Text(
                'Brak połączenia P2P z kamerą Phone A. Połącz urządzenia przed uruchomieniem transmisji.',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
              ),
            ),
          );
        }
        return;
      }
      if (match != null) {
        await p2p.sendUpdateOverlayConfig(
          streamer.buildOverlayBurnInState(match.session),
          useThreeLetterAcronyms: streamer.useThreeLetterAcronyms,
          showServeIndicator: streamer.showServeIndicator,
          showTimeoutCountdown: streamer.showTimeoutCountdown,
        );
      }
      await p2p.sendUpdateStreamConfig(effectiveCfg);
      await p2p.sendCommandStream(action: 'start', config: effectiveCfg);
      yt?.markStreamStarted();
    }
    if (context.mounted) {
      Navigator.pop(context, true);
    }
  }

  Future<void> _stopActiveStreamOnly({
    required StreamerProvider streamer,
    required P2PConnectionProvider? p2p,
    required bool isSingleMode,
  }) async {
    final yt = _maybeReadYouTube(context);
    if (!isSingleMode && p2p != null) {
      await p2p.sendCommandStream(action: 'stop');
    } else if (streamer.streamingState == StreamingState.live ||
        streamer.streamingState == StreamingState.connecting ||
        streamer.streamingState == StreamingState.reconnecting) {
      await streamer.toggleLiveStream();
    }
    yt?.markStreamPaused();
  }

  Widget _buildDualSyncBanner(
    P2PConnectionProvider p2p,
    StreamerProvider streamer,
  ) {
    final isConnected = p2p.connectionState == CameraConnectionState.connected;
    final phoneAStatus = p2p.phoneAStatus;
    final hasRemoteKey =
        (phoneAStatus?.hasStreamKey ?? false) ||
        streamer.config.streamKey.trim().isNotEmpty ||
        streamer.config.credentialReference.isNotEmpty;
    final keyLabel =
        (phoneAStatus?.maskedStreamKey != null &&
                phoneAStatus!.maskedStreamKey!.isNotEmpty &&
                phoneAStatus.maskedStreamKey != 'Brak klucza')
            ? phoneAStatus.maskedStreamKey!
            : streamer.maskedStreamKey;
    final color = isConnected ? AppTheme.greenLive : AppTheme.amberAccent;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.55)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            isConnected ? Icons.sync : Icons.sync_problem,
            color: color,
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isConnected
                      ? 'TRYB DUAL: Zsynchronizowano z kamerą Phone A (${p2p.remoteDeviceName})'
                      : 'TRYB DUAL: Kamera Phone A niepołączona — zapisz ustawienia, zostaną wysłane po połączeniu',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: color,
                  ),
                ),
                if (isConnected) ...[
                  const SizedBox(height: 2),
                  Text(
                    hasRemoteKey
                        ? 'Klucz transmisji gotowy na Phone A ($keyLabel)'
                        : 'Wpisz klucz YouTube / RTMP — zostanie wysłany bezpośrednio na kamerę Phone A',
                    style: const TextStyle(
                      fontSize: 10,
                      color: Colors.white70,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSpecBadge(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.black38,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Colors.white12),
      ),
      child: Text(text, style: const TextStyle(color: Colors.white70, fontSize: 10)),
    );
  }
}
