// One UA with an incoming call on it, for tests of RTCSession.
//
// The peer connection and the microphone are fakes that write down what is
// asked of them, in order; the SIP messages are those the UA hands to its
// socket.
import 'dart:async';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

import 'package:sip_ua/src/config.dart';
import 'package:sip_ua/src/event_manager/event_manager.dart';
import 'package:sip_ua/src/event_manager/internal_events.dart';
import 'package:sip_ua/src/logger.dart' as sip_logger;
import 'package:sip_ua/src/rtc_session.dart';
import 'package:sip_ua/src/transport_type.dart';
import 'package:sip_ua/src/transports/socket_interface.dart';
import 'package:sip_ua/src/ua.dart';
import 'package:sip_ua/src/utils.dart' as utils;

const String offer = 'v=0\r\n'
    'o=- 20518 0 IN IP4 203.0.113.1\r\n'
    's=-\r\n'
    't=0 0\r\n'
    'm=audio 54400 UDP/TLS/RTP/SAVPF 111\r\n'
    'c=IN IP4 203.0.113.1\r\n'
    'a=rtpmap:111 opus/48000/2\r\n'
    'a=mid:0\r\n'
    'a=sendrecv\r\n'
    'a=ice-ufrag:F7gI\r\n'
    'a=ice-pwd:x9cml/YzichV2+XlhiMu8g\r\n'
    'a=fingerprint:sha-256 '
    '4A:AD:B9:B1:3F:82:18:3B:54:02:12:DF:3E:5D:49:6B:19:E5:7C:AB:'
    '4A:AD:B9:B1:3F:82:18:3B:54:02:12:DF\r\n'
    'a=setup:actpass\r\n'
    'a=candidate:1 1 udp 2113937151 203.0.113.1 54400 typ host\r\n';

/// What connection [connection] gives as its local description.
String localSdp(int connection) => 'v=0\r\n'
    'o=- 1 2 IN IP4 127.0.0.1\r\n'
    's=sdp-of-connection-$connection\r\n'
    't=0 0\r\n'
    'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
    'c=IN IP4 0.0.0.0\r\n'
    'a=mid:0\r\n'
    'a=sendrecv\r\n'
    '${FakeConnection.noCandidates ? '' : 'a=candidate:1 1 udp 2113937151 192.0.2.7 50000 typ host\r\n'}';

/// A socket that is connected, and keeps what the UA sends.
class FakeSocket extends SIPUASocketInterface {
  final List<String> sent = <String>[];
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
  void connect() {
    _connected = true;
    onconnect!();
  }

  @override
  void disconnect() => _connected = false;
  @override
  bool send(dynamic message) {
    sent.add(message.toString());
    return _connected;
  }

  @override
  bool isConnected() => _connected;
  @override
  bool isConnecting() => false;

  void drop() {
    _connected = false;
    ondisconnect!(this, true, 1006, 'gone');
  }

  /// The status codes of the responses sent to the INVITE, in order.
  List<int> get statuses => <int>[
        for (String message in sent)
          if (message.startsWith('SIP/2.0 ') && message.contains(' INVITE\r\n'))
            int.parse(message.substring(8, 11))
      ];

  String response(int status) => sent
      .firstWhere((String message) => message.startsWith('SIP/2.0 $status'));

  /// The requests of [method] sent, in order.
  List<String> requests(String method) => <String>[
        for (String message in sent)
          if (message.startsWith('$method ')) message
      ];
}

/// What was asked of the audio library, in order, by every fake.
final List<String> asked = <String>[];

class FakeTrack implements MediaStreamTrack {
  @override
  bool enabled = true;
  @override
  String? get kind => 'audio';
  @override
  Future<void> stop() async => asked.add('track.stop');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeMicrophone implements MediaStream {
  final FakeTrack track = FakeTrack();

  @override
  List<MediaStreamTrack> getTracks() => <MediaStreamTrack>[track];
  @override
  List<MediaStreamTrack> getAudioTracks() => <MediaStreamTrack>[track];
  @override
  List<MediaStreamTrack> getVideoTracks() => <MediaStreamTrack>[];
  @override
  Future<void> dispose() async => asked.add('stream.dispose');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeSender implements RTCRtpSender {
  FakeSender(this.connection);
  final int connection;
  MediaStreamTrack? given;

  @override
  Future<void> replaceTrack(MediaStreamTrack? track) async {
    asked.add('replaceTrack#$connection');
    given = track;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeTransceiver implements RTCRtpTransceiver {
  FakeTransceiver(int connection) : sender = FakeSender(connection);
  @override
  final FakeSender sender;

  @override
  Future<void> setDirection(TransceiverDirection direction) async {
    asked.add('setDirection:${direction.name}');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeConnection extends RTCPeerConnection {
  FakeConnection(this.number) : transceiver = FakeTransceiver(number);
  final int number;
  final FakeTransceiver transceiver;
  bool closed = false;
  bool disposed = false;

  /// The offer it was given.
  String? remoteSdp;

  /// The candidates it was given one by one, and for each the status of the
  /// last response to the INVITE at that moment.
  final List<RTCIceCandidate> added = <RTCIceCandidate>[];
  final List<int> addedAfter = <int>[];

  /// The status of the last response sent to the INVITE.
  late final int Function() lastStatus;

  /// Adding a candidate fails.
  static bool failCandidates = false;

  /// When set, createAnswer waits for it.
  static Completer<void>? holdAnswer;

  /// Setting the offer fails.
  static bool failOffer = false;

  /// No network address is found for a local description.
  static bool noCandidates = false;

  @override
  RTCIceConnectionState? iceConnectionState =
      RTCIceConnectionState.RTCIceConnectionStateNew;
  @override
  RTCSignalingState? get signalingState => null;
  @override
  RTCIceGatheringState? get iceGatheringState => null;
  @override
  RTCPeerConnectionState? get connectionState => null;

  /// The ICE state changes, as the audio library would say it.
  void ice(RTCIceConnectionState state) {
    iceConnectionState = state;
    onIceConnectionState?.call(state);
  }

  @override
  Future<void> setRemoteDescription(RTCSessionDescription description) async {
    asked.add('setRemoteDescription#$number');
    remoteSdp = description.sdp;
    if (failOffer) {
      throw StateError('the offer cannot be set');
    }
  }

  @override
  Future<void> addCandidate(RTCIceCandidate candidate) async {
    asked.add('addCandidate#$number');
    added.add(candidate);
    addedAfter.add(lastStatus());
    if (failCandidates) {
      throw StateError('the candidate cannot be added');
    }
  }

  @override
  Future<List<RTCRtpTransceiver>> getTransceivers() async =>
      <RTCRtpTransceiver>[transceiver];

  @override
  Future<RTCSessionDescription> createAnswer(
      [Map<String, dynamic>? constraints]) async {
    asked.add('createAnswer#$number');
    await holdAnswer?.future;
    return RTCSessionDescription(localSdp(number), 'answer');
  }

  @override
  Future<void> restartIce() async => asked.add('restartIce#$number');

  @override
  Future<RTCSessionDescription> createOffer(
      [Map<String, dynamic>? constraints]) async {
    asked.add(constraints?['mandatory']?['IceRestart'] == true
        ? 'createRestartOffer#$number'
        : 'createOffer#$number');
    return RTCSessionDescription(localSdp(number), 'offer');
  }

  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {
    asked.add('setLocalDescription#$number');
    // The addresses are all there a moment later.
    scheduleMicrotask(() => onIceGatheringState
        ?.call(RTCIceGatheringState.RTCIceGatheringStateComplete));
  }

  @override
  Future<RTCSessionDescription?> getLocalDescription() async =>
      RTCSessionDescription(localSdp(number), 'answer');

  @override
  Future<RTCRtpSender> addTrack(MediaStreamTrack track,
      [MediaStream? stream]) async {
    asked.add('addTrack#$number');
    return transceiver.sender..given = track;
  }

  @override
  Future<void> close() async {
    asked.add('close#$number');
    closed = true;
  }

  @override
  Future<void> dispose() async {
    asked.add('dispose#$number');
    disposed = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// One UA with a call that rings on it.
class RingingCall {
  final FakeSocket socket = FakeSocket();
  late final UA ua;
  late final RTCSession session;
  final List<FakeConnection> connections = <FakeConnection>[];
  final List<EventType> events = <EventType>[];

  /// When set, opening the microphone waits for it; an error fails it.
  Completer<void>? holdMicrophone;
  FakeMicrophone? microphone;

  /// When set, making a peer connection waits for it.
  Completer<void>? holdConnection;

  Map<String, dynamic> get options => <String, dynamic>{
        'extraHeaders': <dynamic>[],
        'pcConfig': <String, dynamic>{
          'sdpSemantics': 'unified-plan',
          'iceServers': <dynamic>[],
        },
        'mediaConstraints': <String, dynamic>{'audio': true, 'video': false},
        'rtcAnswerConstraints': <String, dynamic>{
          'mandatory': <String, dynamic>{},
          'optional': <dynamic>[],
        },
      };

  Future<void> start({String invite = offer}) async {
    // The package's own logger cannot read a Windows path in a stack trace
    // and throws when it is first used; these tests do not need it.
    sip_logger.logger = Logger(level: Level.off);
    asked.clear();
    FakeConnection.holdAnswer = null;
    FakeConnection.failOffer = false;
    FakeConnection.noCandidates = false;
    FakeConnection.failCandidates = false;
    sessionPeerConnection = (Map<String, dynamic> configuration,
        [Map<String, dynamic>? constraints]) async {
      FakeConnection connection = FakeConnection(connections.length + 1)
        ..lastStatus = () => socket.statuses.last;
      connections.add(connection);
      asked.add('createPeerConnection#${connection.number}');
      await holdConnection?.future;
      return connection;
    };
    sessionUserMedia = (Map<String, dynamic> constraints) async {
      asked.add('getUserMedia');
      await holdMicrophone?.future;
      return microphone = FakeMicrophone();
    };

    Settings settings = Settings()
      ..sockets = <SIPUASocketInterface>[socket]
      ..uri = utils.normalizeTarget('sip:alice@127.0.0.1')
      ..transportType = TransportType.WS
      ..register = false;
    ua = UA(settings);
    Completer<RTCSession> rings = Completer<RTCSession>();
    ua.on(EventNewRTCSession(), (EventNewRTCSession event) {
      rings.complete(event.session!);
    });
    ua.start();
    await turn();
    socket.ondata!(request('INVITE', body: invite));
    session = await rings.future.timeout(const Duration(seconds: 5));
    session.on(EventCallEnded(), events.add);
    session.on(EventCallFailed(), events.add);
    session.on(EventCallAccepted(), events.add);
    session.on(EventCallConfirmed(), events.add);
    session.on(EventStream(), events.add);
    session.on(EventGetUserMediaFailed(), events.add);
    addTearDown(() {
      holdMicrophone = null;
      if (!session.isEnded()) {
        session.terminate();
      }
      ua.stop();
    });
  }

  /// A request of the far side in this call. After the 200 OK it carries
  /// the tag of this side, as a request inside the call must.
  String request(String method, {String body = ''}) {
    String tag = '';
    if (socket.statuses.contains(200)) {
      tag = RegExp(r'\r\nTo: [^\r]*(;tag=[^;\r]+)')
          .firstMatch(socket.response(200))!
          .group(1)!;
    }
    // A CANCEL belongs to the INVITE's transaction; anything else is new.
    String branch = method == 'CANCEL' ? '' : method.replaceFirst('INVITE', '');
    return '$method sip:alice@127.0.0.1 SIP/2.0\r\n'
        'Via: SIP/2.0/WS server.invalid;branch=z9hG4bK776asdhds$branch\r\n'
        'Max-Forwards: 70\r\n'
        'To: <sip:alice@127.0.0.1>$tag\r\n'
        'From: "Caller" <sip:server@server.invalid>;tag=1928301774\r\n'
        'Call-ID: a84b4c76e66710\r\n'
        'CSeq: 314159 $method\r\n'
        'Contact: <sip:server@server.invalid;transport=ws>\r\n'
        '${body.isEmpty ? '' : 'Content-Type: application/sdp\r\n'}'
        'Content-Length: ${body.length}\r\n'
        '\r\n'
        '$body';
  }

  /// The far side's 200 OK to the last [method] request this side sent.
  String ok(String method, {String body = ''}) {
    String sent = socket.requests(method).last;
    String header(String name) =>
        RegExp('\r\n$name: [^\r]*').firstMatch(sent)!.group(0)!;
    return 'SIP/2.0 200 OK'
        '${header('Via')}${header('To')}${header('From')}'
        '${header('Call-ID')}${header('CSeq')}\r\n'
        'Contact: <sip:server@server.invalid;transport=ws>\r\n'
        '${body.isEmpty ? '' : 'Content-Type: application/sdp\r\n'}'
        'Content-Length: ${body.length}\r\n'
        '\r\n'
        '$body';
  }

  /// Answers the call; the ACK of the far side is not in yet.
  Future<void> answer() async {
    session.answer(options);
    await turn();
    expect(socket.statuses.last, 200);
  }

  /// The far side confirms the answer.
  Future<void> ack() async {
    socket.ondata!(request('ACK'));
    await turn();
  }

  int count<T>() => events.whereType<T>().length;
}

/// Lets everything that is ready to run, run.
Future<void> turn() async {
  for (int i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}
