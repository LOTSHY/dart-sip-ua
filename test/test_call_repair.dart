import 'package:test/test.dart';

import 'package:sip_ua/src/event_manager/events.dart';
import 'package:sip_ua/src/socket_transport.dart';
import 'package:sip_ua/src/transports/socket_interface.dart';
import 'package:sip_ua/src/utils.dart' as Utils;

/// A socket that connects and drops only when the test says so.
class _FakeSocket extends SIPUASocketInterface {
  int connects = 0;
  bool _connected = false;

  @override
  String? get url => 'ws://fake.invalid/sip';
  @override
  String? get sip_uri => 'sip:fake.invalid;transport=ws';
  @override
  String via_transport = 'WS';
  @override
  int? get weight => 0;

  @override
  void connect() => connects++;
  @override
  void disconnect() => _connected = false;
  @override
  bool send(dynamic message) => _connected;
  @override
  bool isConnected() => _connected;
  @override
  bool isConnecting() => false;

  void open() {
    _connected = true;
    onconnect!();
  }

  void drop() {
    _connected = false;
    ondisconnect!(this, true, 1006, 'gone');
  }
}

SocketTransport _transport(_FakeSocket socket) {
  // The recovery timer is far away, so a connect seen in a test can only
  // come from reconnectNow().
  SocketTransport transport = SocketTransport(<SIPUASocketInterface>[socket],
      <String, int>{'min_interval': 30, 'max_interval': 30});
  transport.onconnecting = (SIPUASocketInterface? socket, int? attempts) {};
  transport.onconnect = (SocketTransport transport) {};
  transport.ondisconnect = (SIPUASocketInterface? socket, ErrorCause cause) {};
  transport.ondata = (SocketTransport transport, String data) {};
  // Stops the recovery timer when the test is over.
  addTearDown(transport.disconnect);
  return transport;
}

List<void Function()> testFunctions = <void Function()>[
  () => test('reconnectNow: connects at once after a lost socket', () {
        _FakeSocket socket = _FakeSocket();
        SocketTransport transport = _transport(socket);
        transport.connect();
        socket.open();
        expect(socket.connects, 1);

        socket.drop();
        expect(transport.isConnected(), isFalse);
        expect(socket.connects, 1, reason: 'the recovery timer is waiting');

        transport.reconnectNow();
        expect(socket.connects, 2);
        expect(transport.isConnecting(), isTrue);

        socket.open();
        expect(transport.isConnected(), isTrue);
      }),
  () => test('reconnectNow: nothing while connected or connecting', () {
        _FakeSocket socket = _FakeSocket();
        SocketTransport transport = _transport(socket);
        transport.connect();
        transport.reconnectNow();
        expect(socket.connects, 1, reason: 'connecting');

        socket.open();
        transport.reconnectNow();
        expect(socket.connects, 1, reason: 'connected');
      }),
  () => test('reconnectNow: nothing after the application closed', () {
        _FakeSocket socket = _FakeSocket();
        SocketTransport transport = _transport(socket);
        transport.connect();
        socket.open();
        transport.disconnect();

        transport.reconnectNow();
        expect(socket.connects, 1);
        expect(transport.isConnecting(), isFalse);
      }),
  () => test('countIceCandidates: counts candidate lines only', () {
        expect(Utils.countIceCandidates(null), 0);
        expect(Utils.countIceCandidates(''), 0);
        // What a restart offer looks like when it is taken before any
        // candidate was gathered.
        expect(
            Utils.countIceCandidates('v=0\r\n'
                'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
                'a=ice-ufrag:abcd\r\n'
                'a=ice-options:trickle\r\n'
                'a=end-of-candidates\r\n'),
            0);
        expect(
            Utils.countIceCandidates('v=0\r\n'
                'm=audio 50000 UDP/TLS/RTP/SAVPF 111\r\n'
                'a=ice-ufrag:abcd\r\n'
                'a=candidate:1 1 udp 2122260223 192.0.2.1 50000 typ host\r\n'
                'a=candidate:2 1 udp 1686052607 198.51.100.7 50001 typ srflx '
                'raddr 192.0.2.1 rport 50000\n'),
            2);
      }),
];

void main() {
  for (Function func in testFunctions) {
    func();
  }
}
