import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:volleylive/data/models/p2p_message.dart';

abstract class ISignalingService {
  Stream<P2PMessage> get incomingMessages;
  Stream<Uint8List> get incomingVideoFrames;
  Stream<bool> get isConnectedStream;
  Stream<int> get clientCountStream;
  bool get isConnected;
  int get clientCount;
  String? get currentHostAddress;

  Future<String> getLocalIpAddress();
  Future<void> startLocalServer({int port = 8080});
  Future<void> stopServer();

  Future<void> connect(String uriOrIp, {int port = 8080});
  Future<void> disconnect();

  void sendMessage(P2PMessage message);
  void sendVideoFrame(Uint8List frameBytes);
}

/// Serwis sygnalizacji lokalnej (WebSocket Host w LAN/Hotspot oraz Klient P2P)
class LocalSignalingService implements ISignalingService {
  HttpServer? _server;
  final List<WebSocket> _serverClients = [];
  WebSocket? _clientSocket;

  final _messageController = StreamController<P2PMessage>.broadcast();
  final _videoFrameController = StreamController<Uint8List>.broadcast();
  final _connectionStateController = StreamController<bool>.broadcast();
  final _clientCountController = StreamController<int>.broadcast();

  bool _isConnected = false;
  String? _currentHostAddress;

  @override
  Stream<P2PMessage> get incomingMessages => _messageController.stream;

  @override
  Stream<Uint8List> get incomingVideoFrames => _videoFrameController.stream;

  @override
  Stream<bool> get isConnectedStream => _connectionStateController.stream;

  @override
  Stream<int> get clientCountStream => _clientCountController.stream;

  @override
  bool get isConnected => _isConnected;

  @override
  int get clientCount => _serverClients.length + (_clientSocket != null && _isConnected ? 1 : 0);

  @override
  String? get currentHostAddress => _currentHostAddress;

  /// Wykrywa rzeczywisty lokalny adres IPv4 interfejsu Wi-Fi lub Hotspota
  static Future<String?> findLocalIpAddress() async {
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );

      InternetAddress? wifiOrHotspotCandidate;
      InternetAddress? privateIpCandidate;
      InternetAddress? anyCandidate;

      for (final iface in interfaces) {
        final name = iface.name.toLowerCase();
        final isWifiOrHotspot = name.contains('wlan') ||
            name.contains('ap') ||
            name.contains('wifi') ||
            name.contains('hotspot') ||
            name.contains('rndis') ||
            name.contains('swlan');

        for (final addr in iface.addresses) {
          if (addr.type == InternetAddressType.IPv4 && !addr.isLoopback) {
            anyCandidate ??= addr;

            final ip = addr.address;
            final isPrivate = ip.startsWith('192.168.') ||
                ip.startsWith('10.') ||
                _is172Private(ip);

            if (isWifiOrHotspot) {
              wifiOrHotspotCandidate ??= addr;
            } else if (isPrivate) {
              privateIpCandidate ??= addr;
            }
          }
        }
      }

      if (wifiOrHotspotCandidate != null) {
        return wifiOrHotspotCandidate.address;
      }
      if (privateIpCandidate != null) {
        return privateIpCandidate.address;
      }
      if (anyCandidate != null) {
        return anyCandidate.address;
      }
    } catch (_) {
      // W środowiskach testowych lub przy braku uprawnień
    }
    return null;
  }

  static bool _is172Private(String ip) {
    if (!ip.startsWith('172.')) return false;
    final parts = ip.split('.');
    if (parts.length >= 2) {
      final second = int.tryParse(parts[1]);
      if (second != null && second >= 16 && second <= 31) {
        return true;
      }
    }
    return false;
  }

  @override
  Future<String> getLocalIpAddress() async {
    final ip = await findLocalIpAddress();
    return ip ?? '127.0.0.1';
  }

  /// Uruchomienie lokalnego serwera WebSocket (np. na telefonie kontrolującym Phone B)
  @override
  Future<void> startLocalServer({int port = 8080}) async {
    await stopServer();

    try {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, port);
      final detectedIp = await findLocalIpAddress();
      _currentHostAddress = detectedIp ?? '127.0.0.1';

      _server?.listen((HttpRequest request) async {
        if (WebSocketTransformer.isUpgradeRequest(request)) {
          final socket = await WebSocketTransformer.upgrade(request);
          socket.pingInterval = const Duration(seconds: 5);
          _serverClients.add(socket);
          _setConnected(true);

          socket.listen(
            (data) {
              if (data is List<int>) {
                final bytes = data is Uint8List ? data : Uint8List.fromList(data);
                if (!_videoFrameController.isClosed) {
                  _videoFrameController.add(bytes);
                }
                _broadcastToOtherClients(data, socket);
              } else if (data is String) {
                _handleRawMessage(data, fromSocket: socket);
                // SEC-1: Nie rozgłaszaj wrażliwych komunikatów z konfiguracją strumienia
                // do pozostałych klientów podłączonych w lokalnej sieci Wi-Fi.
                if (!_isSensitiveStreamControlPayload(data)) {
                  _broadcastToOtherClients(data, socket);
                }
              }
            },
            onDone: () {
              _serverClients.remove(socket);
              _updateClientCount();
              if (_serverClients.isEmpty && _clientSocket == null) {
                _setConnected(false);
              }
            },
            onError: (err) {
              _serverClients.remove(socket);
              _updateClientCount();
            },
            cancelOnError: true,
          );
          _updateClientCount();
        } else {
          request.response
            ..statusCode = HttpStatus.forbidden
            ..close();
        }
      });
    } catch (e) {
      _setConnected(false);
      rethrow;
    }
  }

  /// Połączenie jako klient (np. z Phone A do Phone B lub do chmury WSS)
  @override
  Future<void> connect(String uriOrIp, {int port = 8080}) async {
    await disconnect();

    final String wsUrl;
    if (uriOrIp.startsWith('ws://') || uriOrIp.startsWith('wss://')) {
      wsUrl = uriOrIp;
    } else {
      wsUrl = 'ws://$uriOrIp:$port';
    }

    try {
      _clientSocket = await WebSocket.connect(wsUrl).timeout(const Duration(seconds: 5));
      _clientSocket?.pingInterval = const Duration(seconds: 5);
      _setConnected(true);
      _updateClientCount();

      _clientSocket?.listen(
        (data) {
          if (data is List<int>) {
            final bytes = data is Uint8List ? data : Uint8List.fromList(data);
            if (!_videoFrameController.isClosed) {
              _videoFrameController.add(bytes);
            }
          } else if (data is String) {
            _handleRawMessage(data);
          }
        },
        onDone: () {
          _setConnected(false);
          _updateClientCount();
        },
        onError: (err) {
          _setConnected(false);
          _updateClientCount();
        },
        cancelOnError: true,
      );
    } catch (e) {
      _setConnected(false);
      _updateClientCount();
      rethrow;
    }
  }

  @override
  void sendMessage(P2PMessage message) {
    final raw = message.toJson();

    // Wyślij przez klienta, jeśli jesteśmy podłączeni jako klient
    try {
      if (_clientSocket != null && _clientSocket?.readyState == WebSocket.open) {
        _clientSocket?.add(raw);
      }
    } catch (e) {
      debugPrint('[LocalSignalingService] client sendMessage error: $e');
    }

    // Lub wyślij do wszystkich połączonych klientów, jeśli jesteśmy serwerem
    final deadClients = <WebSocket>[];
    for (final client in List.of(_serverClients)) {
      if (client.readyState == WebSocket.open) {
        try {
          client.add(raw);
        } catch (e) {
          debugPrint('[LocalSignalingService] server client sendMessage error: $e');
          deadClients.add(client);
        }
      } else if (client.readyState == WebSocket.closed ||
          client.readyState == WebSocket.closing) {
        deadClients.add(client);
      }
    }
    if (deadClients.isNotEmpty) {
      _serverClients.removeWhere((c) => deadClients.contains(c));
      _updateClientCount();
      if (_serverClients.isEmpty && _clientSocket == null) {
        _setConnected(false);
      }
    }
  }

  @override
  void sendVideoFrame(Uint8List frameBytes) {
    try {
      if (_clientSocket != null && _clientSocket?.readyState == WebSocket.open) {
        _clientSocket?.add(frameBytes);
      }

      final deadClients = <WebSocket>[];
      for (final client in List.of(_serverClients)) {
        if (client.readyState == WebSocket.open) {
          try {
            client.add(frameBytes);
          } catch (_) {
            deadClients.add(client);
          }
        }
      }
      if (deadClients.isNotEmpty) {
        _serverClients.removeWhere((c) => deadClients.contains(c));
        _updateClientCount();
      }
    } catch (e) {
      debugPrint('[LocalSignalingService] sendVideoFrame error: $e');
    }
  }

  @override
  Future<void> disconnect() async {
    if (_clientSocket != null) {
      await _clientSocket?.close();
      _clientSocket = null;
    }
    _setConnected(false);
    _updateClientCount();
  }

  @override
  Future<void> stopServer() async {
    for (final client in List.of(_serverClients)) {
      await client.close();
    }
    _serverClients.clear();
    await _server?.close(force: true);
    _server = null;
    _currentHostAddress = null;
    _setConnected(false);
    _updateClientCount();
  }

  /// SEC-1: Komunikaty mogące zawierać konfigurację strumienia / klucz RTMP
  /// nigdy nie są rozgłaszane do pozostałych podłączonych klientów (np. statystyka).
  static bool isSensitiveStreamControlPayload(String rawJson) {
    try {
      final msg = P2PMessage.fromJson(rawJson);
      return msg.type == P2PMessageType.updateStreamConfig ||
          msg.type == P2PMessageType.commandStream;
    } catch (_) {
      return rawJson.contains('updateStreamConfig') ||
          rawJson.contains('commandStream') ||
          rawJson.contains('streamKey');
    }
  }

  bool _isSensitiveStreamControlPayload(String rawJson) =>
      isSensitiveStreamControlPayload(rawJson);

  void _handleRawMessage(dynamic data, {WebSocket? fromSocket}) {
    try {
      if (data is String) {
        final msg = P2PMessage.fromJson(data);
        _messageController.add(msg);
      }
    } catch (_) {
      // Ignoruj uszkodzone pakiety
    }
  }

  void _broadcastToOtherClients(dynamic data, WebSocket sender) {
    final deadClients = <WebSocket>[];
    for (final client in List.of(_serverClients)) {
      if (client != sender && client.readyState == WebSocket.open) {
        try {
          client.add(data);
        } catch (_) {
          deadClients.add(client);
        }
      }
    }
    if (deadClients.isNotEmpty) {
      _serverClients.removeWhere((c) => deadClients.contains(c));
      _updateClientCount();
    }
  }

  void _setConnected(bool connected) {
    _isConnected = connected;
    if (!_connectionStateController.isClosed) {
      _connectionStateController.add(connected);
    }
  }

  void _updateClientCount() {
    if (!_clientCountController.isClosed) {
      _clientCountController.add(clientCount);
    }
  }

  void dispose() {
    disconnect();
    stopServer();
    _messageController.close();
    _videoFrameController.close();
    _connectionStateController.close();
    _clientCountController.close();
  }
}
