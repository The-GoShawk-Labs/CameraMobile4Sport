import 'dart:async';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:volleylive/core/services/power_guard_service.dart';
import 'package:volleylive/data/models/p2p_message.dart';
import 'package:volleylive/data/services/local_signaling_service.dart';
import 'package:volleylive/data/services/webrtc_transport_service.dart';
import 'package:volleylive/domain/models/connection_state.dart';

class _FakeSignalingService implements ISignalingService {
  final _messageController = StreamController<P2PMessage>.broadcast();
  final _videoController = StreamController<Uint8List>.broadcast();
  final _connectedController = StreamController<bool>.broadcast();
  final _clientCountController = StreamController<int>.broadcast();

  bool _connected = false;
  int connectCalls = 0;
  int disconnectCalls = 0;
  bool failNextConnect = false;
  final List<P2PMessage> sentMessages = [];

  @override
  Stream<P2PMessage> get incomingMessages => _messageController.stream;

  @override
  Stream<Uint8List> get incomingVideoFrames => _videoController.stream;

  @override
  Stream<bool> get isConnectedStream => _connectedController.stream;

  @override
  Stream<int> get clientCountStream => _clientCountController.stream;

  @override
  bool get isConnected => _connected;

  @override
  int get clientCount => _connected ? 1 : 0;

  @override
  String? get currentHostAddress => '192.168.1.50';

  void simulateDrop() {
    _connected = false;
    _connectedController.add(false);
  }

  void simulateIncomingMessage(P2PMessage msg) {
    _messageController.add(msg);
  }

  @override
  Future<void> connect(String uriOrIp, {int port = 8080}) async {
    connectCalls++;
    if (failNextConnect) {
      failNextConnect = false;
      throw Exception('Simulated network timeout');
    }
    _connected = true;
    _connectedController.add(true);
  }

  @override
  Future<void> disconnect() async {
    disconnectCalls++;
    _connected = false;
    _connectedController.add(false);
  }

  @override
  Future<String> getLocalIpAddress() async => '192.168.1.50';

  @override
  void sendMessage(P2PMessage message) {
    sentMessages.add(message);
  }

  @override
  void sendVideoFrame(Uint8List frameBytes) {}

  @override
  Future<void> startLocalServer({int port = 8080}) async {}

  @override
  Future<void> stopServer() async {}

  void dispose() {
    _messageController.close();
    _videoController.close();
    _connectedController.close();
    _clientCountController.close();
  }
}

void main() {
  group('WebRtcTransportService Reconnect & Watchdog Tests', () {
    test(
      'Client auto-reconnects with backoff after socket drop and re-sends syncState',
      () async {
        final fakeSignaling = _FakeSignalingService();
        final transport = WebRtcTransportService(
          signalingService: fakeSignaling,
          heartbeatTimeout: const Duration(seconds: 10),
          healthCheckInterval: const Duration(seconds: 5),
          reconnectBackoff: const [
            Duration(milliseconds: 25),
            Duration(milliseconds: 40),
          ],
        );

        final states = <CameraConnectionState>[];
        final sub = transport.connectionStateStream.listen(states.add);

        await transport.initializeAsClient(
          hostAddress: '192.168.1.50',
          pairingCode: '1234',
          myRole: 'phone_a_camera',
        );
        expect(transport.currentState, CameraConnectionState.connected);
        expect(fakeSignaling.connectCalls, 1);

        // Simulate unexpected Wi-Fi drop, first retry fails, second succeeds
        fakeSignaling.failNextConnect = true;
        fakeSignaling.simulateDrop();

        await Future<void>.delayed(const Duration(milliseconds: 140));

        expect(states, contains(CameraConnectionState.reconnecting));
        expect(transport.currentState, CameraConnectionState.connected);
        expect(fakeSignaling.connectCalls, 3);
        expect(
          fakeSignaling.sentMessages.any(
            (m) =>
                m.type == P2PMessageType.syncState &&
                m.payload['reconnected'] == true,
          ),
          isTrue,
        );

        await sub.cancel();
        await transport.close();
        fakeSignaling.dispose();
      },
    );

    test(
      'Heartbeat watchdog triggers disconnect and reconnect when peer is silent',
      () async {
        final fakeSignaling = _FakeSignalingService();
        final transport = WebRtcTransportService(
          signalingService: fakeSignaling,
          heartbeatTimeout: const Duration(milliseconds: 60),
          healthCheckInterval: const Duration(milliseconds: 25),
          reconnectBackoff: const [Duration(milliseconds: 20)],
        );

        await transport.initializeAsClient(
          hostAddress: '192.168.1.50',
          pairingCode: '1234',
          myRole: 'phone_a_camera',
        );

        // Wait longer than heartbeatTimeout without any heartbeatAck
        await Future<void>.delayed(const Duration(milliseconds: 160));

        expect(fakeSignaling.disconnectCalls, greaterThanOrEqualTo(1));
        expect(fakeSignaling.connectCalls, greaterThanOrEqualTo(2));
        expect(transport.currentState, CameraConnectionState.connected);

        await transport.close();
        fakeSignaling.dispose();
      },
    );

    test('Explicit close() stops client without triggering reconnect', () async {
      final fakeSignaling = _FakeSignalingService();
      final transport = WebRtcTransportService(
        signalingService: fakeSignaling,
        heartbeatTimeout: const Duration(seconds: 5),
        healthCheckInterval: const Duration(seconds: 5),
        reconnectBackoff: const [Duration(milliseconds: 20)],
      );

      await transport.initializeAsClient(
        hostAddress: '192.168.1.50',
        pairingCode: '1234',
        myRole: 'phone_a_camera',
      );
      await transport.close();
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(transport.currentState, CameraConnectionState.disconnected);
      expect(fakeSignaling.connectCalls, 1);

      fakeSignaling.dispose();
    });

    test('sendHeartbeat uses real deviceHealthProvider telemetry', () async {
      final fakeSignaling = _FakeSignalingService();
      final transport = WebRtcTransportService(
        signalingService: fakeSignaling,
        heartbeatTimeout: const Duration(seconds: 10),
        healthCheckInterval: const Duration(seconds: 5),
        deviceHealthProvider: () async => const DevicePowerHealth(
          batteryLevel: 47,
          isCharging: false,
          batteryTempC: 39.5,
          thermalState: 'moderate',
          isIgnoringBatteryOptimizations: true,
        ),
      );

      await transport.initializeAsClient(
        hostAddress: '192.168.1.50',
        pairingCode: '1234',
        myRole: 'phone_a_camera',
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      transport.sendHeartbeat();

      final hb = fakeSignaling.sentMessages.lastWhere(
        (m) => m.type == P2PMessageType.heartbeat,
      );
      expect(hb.payload['batteryLevel'], 47);
      expect(hb.payload['thermalState'], 'moderate');

      await transport.close();
      fakeSignaling.dispose();
    });
  });
}
