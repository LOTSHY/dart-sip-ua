// The answer to an incoming call made ahead of the answer, while the call
// rings (RTCSession.prepareAnswer), and sent by answer().
//
// The peer connection and the microphone are fakes that write down what is
// asked of them, in order; the SIP messages are those the UA hands to its
// socket.
import 'dart:async';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

import 'package:sip_ua/src/config.dart';
import 'package:sip_ua/src/enums.dart';
import 'package:sip_ua/src/event_manager/event_manager.dart';
import 'package:sip_ua/src/event_manager/internal_events.dart';
import 'package:sip_ua/src/logger.dart' as sip_logger;
import 'package:sip_ua/src/rtc_session.dart';
import 'package:sip_ua/src/transport_type.dart';
import 'package:sip_ua/src/transports/socket_interface.dart';
import 'package:sip_ua/src/ua.dart';
import 'package:sip_ua/src/utils.dart' as utils;

const String _offer = 'v=0\r\n'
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

String _answerOf(int connection) => 'v=0\r\n'
    'o=- 1 2 IN IP4 127.0.0.1\r\n'
    's=answer-of-connection-$connection\r\n'
    't=0 0\r\n'
    'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
    'c=IN IP4 0.0.0.0\r\n'
    'a=mid:0\r\n'
    'a=sendrecv\r\n';

String _request(String method, {String body = ''}) =>
    '$method sip:alice@127.0.0.1 SIP/2.0\r\n'
    'Via: SIP/2.0/WS server.invalid;branch=z9hG4bK776asdhds\r\n'
    'Max-Forwards: 70\r\n'
    'To: <sip:alice@127.0.0.1>\r\n'
    'From: "Huda" <sip:server@server.invalid>;tag=1928301774\r\n'
    'Call-ID: a84b4c76e66710\r\n'
    'CSeq: 314159 $method\r\n'
    'Contact: <sip:server@server.invalid;transport=ws>\r\n'
    '${body.isEmpty ? '' : 'Content-Type: application/sdp\r\n'}'
    'Content-Length: ${body.length}\r\n'
    '\r\n'
    '$body';

/// A socket that is connected, and keeps what the UA sends.
class _Socket extends SIPUASocketInterface {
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

  String response(int status) =>
      sent.firstWhere((String message) => message.startsWith('SIP/2.0 $status'));
}

/// What was asked of the audio library, in order, by every fake.
final List<String> _asked = <String>[];

class _Track implements MediaStreamTrack {
  @override
  bool enabled = true;
  @override
  String? get kind => 'audio';
  @override
  Future<void> stop() async => _asked.add('track.stop');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Microphone implements MediaStream {
  final _Track track = _Track();

  @override
  List<MediaStreamTrack> getTracks() => <MediaStreamTrack>[track];
  @override
  List<MediaStreamTrack> getAudioTracks() => <MediaStreamTrack>[track];
  @override
  List<MediaStreamTrack> getVideoTracks() => <MediaStreamTrack>[];
  @override
  Future<void> dispose() async => _asked.add('stream.dispose');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Sender implements RTCRtpSender {
  _Sender(this.connection);
  final int connection;
  MediaStreamTrack? given;

  @override
  Future<void> replaceTrack(MediaStreamTrack? track) async {
    _asked.add('replaceTrack#$connection');
    given = track;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Transceiver implements RTCRtpTransceiver {
  _Transceiver(int connection) : sender = _Sender(connection);
  @override
  final _Sender sender;
  TransceiverDirection? direction;

  @override
  Future<void> setDirection(TransceiverDirection direction) async {
    _asked.add('setDirection:${direction.name}');
    this.direction = direction;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Connection extends RTCPeerConnection {
  _Connection(this.number) : transceiver = _Transceiver(number);
  final int number;
  final _Transceiver transceiver;
  bool closed = false;
  bool disposed = false;

  /// When set, createAnswer waits for it.
  static Completer<void>? holdAnswer;

  /// Setting the offer fails.
  static bool failAnswer = false;

  @override
  RTCIceConnectionState? iceConnectionState =
      RTCIceConnectionState.RTCIceConnectionStateNew;
  @override
  RTCSignalingState? get signalingState => null;
  @override
  RTCIceGatheringState? get iceGatheringState => null;
  @override
  RTCPeerConnectionState? get connectionState => null;

  String? offer;

  @override
  Future<void> setRemoteDescription(RTCSessionDescription description) async {
    _asked.add('setRemoteDescription#$number');
    if (failAnswer) {
      throw StateError('the offer cannot be set');
    }
    offer = description.sdp;
  }

  @override
  Future<List<RTCRtpTransceiver>> getTransceivers() async =>
      <RTCRtpTransceiver>[transceiver];

  @override
  Future<RTCSessionDescription> createAnswer(
      [Map<String, dynamic>? constraints]) async {
    _asked.add('createAnswer#$number');
    await holdAnswer?.future;
    return RTCSessionDescription(_answerOf(number), 'answer');
  }

  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {
    _asked.add('setLocalDescription#$number');
    // The addresses are all there a moment later.
    scheduleMicrotask(() => onIceGatheringState
        ?.call(RTCIceGatheringState.RTCIceGatheringStateComplete));
  }

  @override
  Future<RTCSessionDescription?> getLocalDescription() async =>
      RTCSessionDescription(_answerOf(number), 'answer');

  @override
  Future<RTCRtpSender> addTrack(MediaStreamTrack track,
      [MediaStream? stream]) async {
    _asked.add('addTrack#$number');
    return transceiver.sender..given = track;
  }

  @override
  Future<void> close() async {
    _asked.add('close#$number');
    closed = true;
  }

  @override
  Future<void> dispose() async {
    _asked.add('dispose#$number');
    disposed = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// One UA with a call that rings on it.
class _Ringing {
  final _Socket socket = _Socket();
  late final UA ua;
  late final RTCSession session;
  final List<_Connection> connections = <_Connection>[];
  final List<EventType> events = <EventType>[];

  /// When set, opening the microphone waits for it; an error fails it.
  Completer<void>? holdMicrophone;
  _Microphone? microphone;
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

  Future<void> start() async {
    _asked.clear();
    _Connection.holdAnswer = null;
    _Connection.failAnswer = false;
    sessionPeerConnection = (Map<String, dynamic> configuration,
        [Map<String, dynamic>? constraints]) async {
      _Connection connection = _Connection(connections.length + 1);
      connections.add(connection);
      _asked.add('createPeerConnection#${connection.number}');
      await holdConnection?.future;
      return connection;
    };
    sessionUserMedia = (Map<String, dynamic> constraints) async {
      _asked.add('getUserMedia');
      await holdMicrophone?.future;
      return microphone = _Microphone();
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
    await _turn();
    socket.ondata!(_request('INVITE', body: _offer));
    session = await rings.future.timeout(const Duration(seconds: 5));
    for (EventType type in <EventType>[
      EventCallEnded(),
      EventCallFailed(),
      EventCallAccepted(),
      EventStream(),
      EventGetUserMediaFailed(),
    ]) {
      _listen(type);
    }
    addTearDown(() {
      holdMicrophone = null;
      if (!session.isEnded()) {
        session.terminate();
      }
      ua.stop();
    });
  }

  void _listen<T extends EventType>(T type) {
    if (type is EventCallEnded) {
      session.on(EventCallEnded(), events.add);
    } else if (type is EventCallFailed) {
      session.on(EventCallFailed(), events.add);
    } else if (type is EventCallAccepted) {
      session.on(EventCallAccepted(), events.add);
    } else if (type is EventStream) {
      session.on(EventStream(), events.add);
    } else if (type is EventGetUserMediaFailed) {
      session.on(EventGetUserMediaFailed(), events.add);
    }
  }

  int count<T>() => events.whereType<T>().length;
}

/// Lets everything that is ready to run, run.
Future<void> _turn() async {
  for (int i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  setUp(() {
    // The package's own logger cannot read a Windows path in a stack trace
    // and throws when it is first used; these tests do not need it.
    sip_logger.logger = Logger(level: Level.off);
  });

  test('prepareAnswer: the answer is made, nothing is sent, no microphone',
      () async {
    _Ringing call = _Ringing();
    await call.start();
    List<int> before = List<int>.of(call.socket.statuses);

    expect(await call.session.prepareAnswer(call.options), isTrue);
    await _turn();

    expect(_asked, <String>[
      'createPeerConnection#1',
      'setRemoteDescription#1',
      'setDirection:SendRecv',
      'createAnswer#1',
      'setLocalDescription#1',
    ]);
    // Trying and ringing, as before; no 200 OK.
    expect(call.socket.statuses, before);
    expect(call.socket.statuses, isNot(contains(200)));
    expect(_asked, isNot(contains('getUserMedia')));
    expect(call.events, isEmpty);
    expect(call.session.isInProgress(), isTrue);
    expect(call.session.answeredFromPrepared, isFalse);
  });

  test('answer after prepareAnswer: the kept answer goes out at once, and the '
      'microphone is opened beside it', () async {
    _Ringing call = _Ringing();
    await call.start();
    await call.session.prepareAnswer(call.options);
    call.holdMicrophone = Completer<void>();

    call.session.answer(call.options);
    await _turn();

    // Sent while the microphone is still being opened.
    expect(call.socket.statuses.last, 200);
    expect(call.socket.response(200), contains('s=answer-of-connection-1'));
    expect(call.count<EventCallAccepted>(), 1);
    expect(_asked.last, 'getUserMedia');
    expect(_asked, isNot(contains('replaceTrack#1')));
    expect(call.connections, hasLength(1));
    expect(call.session.answeredFromPrepared, isTrue);
    expect(call.session.preparedAnswerNote, 'sent');
    expect(call.session.answerWaitedForPrepared, isFalse);
    expect(call.session.preparedIceStateAtAnswer, 'new');
    expect(call.session.preparedIceFailedAfter, isNull);

    call.holdMicrophone!.complete();
    await _turn();
    expect(_asked.last, 'replaceTrack#1');
    expect(call.connections.single.transceiver.sender.given,
        same(call.microphone!.track));
    expect(call.microphone!.track.enabled, isTrue);
    EventStream stream = call.events.whereType<EventStream>().single;
    expect(stream.originator, Originator.local);
    expect(stream.stream, same(call.microphone));
    // Nothing of the full answer was done again.
    expect(_asked.where((String step) => step.startsWith('createAnswer')),
        hasLength(1));
    expect(_asked, isNot(contains('addTrack#1')));
  });

  test('answer without prepareAnswer works as before', () async {
    _Ringing call = _Ringing();
    await call.start();

    call.session.answer(call.options);
    await _turn();

    expect(_asked, <String>[
      'createPeerConnection#1',
      'getUserMedia',
      'addTrack#1',
      'setRemoteDescription#1',
      'createAnswer#1',
      'setLocalDescription#1',
    ]);
    expect(call.socket.statuses.last, 200);
    expect(call.session.answeredFromPrepared, isFalse);
    expect(call.session.preparedAnswerNote, 'notPrepared');
    expect(call.session.preparedIceStateAtAnswer, isNull);
    expect(call.count<EventCallAccepted>(), 1);
  });

  test('answer pressed while the answer is being prepared: it waits for it, '
      'and sends it once', () async {
    _Ringing call = _Ringing();
    await call.start();
    _Connection.holdAnswer = Completer<void>();
    Future<bool> preparing = call.session.prepareAnswer(call.options);
    await _turn();

    call.session.answer(call.options);
    await _turn();
    expect(call.socket.statuses, isNot(contains(200)));
    expect(_asked, isNot(contains('getUserMedia')));

    _Connection.holdAnswer!.complete();
    expect(await preparing, isTrue);
    await _turn();
    expect(
        call.socket.statuses.where((int status) => status == 200), hasLength(1));
    expect(call.connections, hasLength(1));
    expect(call.session.answeredFromPrepared, isTrue);
    expect(call.session.answerWaitedForPrepared, isTrue);
    expect(_asked.last, 'replaceTrack#1');
  });

  test('the caller gives up while the answer is prepared: the connection is '
      'closed, and no microphone was opened', () async {
    _Ringing call = _Ringing();
    await call.start();
    await call.session.prepareAnswer(call.options);

    call.socket.ondata!(_request('CANCEL'));
    await _turn();

    expect(call.socket.statuses, contains(487));
    expect(call.count<EventCallFailed>(), 1);
    expect(call.connections.single.closed, isTrue);
    expect(call.connections.single.disposed, isTrue);
    expect(_asked, isNot(contains('getUserMedia')));
    expect(call.socket.statuses, isNot(contains(200)));
  });

  test('declined while the answer is prepared: the connection is closed',
      () async {
    _Ringing call = _Ringing();
    await call.start();
    await call.session.prepareAnswer(call.options);

    call.session.terminate(<String, dynamic>{'status_code': 603});
    await _turn();

    expect(call.socket.statuses.last, 603);
    expect(call.connections.single.closed, isTrue);
    expect(call.connections.single.disposed, isTrue);
    expect(_asked, isNot(contains('getUserMedia')));
  });

  test('the call ends while its connection is still being made: that '
      'connection is closed when it arrives', () async {
    _Ringing call = _Ringing();
    await call.start();
    call.holdConnection = Completer<void>();
    Future<bool> preparing = call.session.prepareAnswer(call.options);
    await _turn();

    call.socket.ondata!(_request('CANCEL'));
    await _turn();
    call.holdConnection!.complete();

    expect(await preparing, isFalse);
    await _turn();
    expect(call.connections.single.closed, isTrue);
    expect(call.connections.single.disposed, isTrue);
    expect(_asked, isNot(contains('setRemoteDescription#1')));
  });

  test('the connectivity checks fail while the call rings: the call goes on '
      'ringing, and answer makes a new answer', () async {
    _Ringing call = _Ringing();
    await call.start();
    await call.session.prepareAnswer(call.options);
    _Connection first = call.connections.single;

    first.iceConnectionState = RTCIceConnectionState.RTCIceConnectionStateFailed;
    first.onIceConnectionState!(
        RTCIceConnectionState.RTCIceConnectionStateFailed);
    await _turn();
    expect(call.events, isEmpty);
    expect(call.session.isInProgress(), isTrue);
    // Noted, for whoever wants to know how long a ring it took.
    expect(call.session.preparedIceFailedAfter, isNotNull);

    call.session.answer(call.options);
    await _turn();
    expect(first.closed, isTrue);
    expect(first.disposed, isTrue);
    // Closed without a word to the session: its end would end the call.
    expect(first.onIceConnectionState, isNull);
    expect(call.connections, hasLength(2));
    expect(call.socket.statuses.last, 200);
    expect(call.socket.response(200), contains('s=answer-of-connection-2'));
    expect(call.session.answeredFromPrepared, isFalse);
    expect(call.session.preparedAnswerNote, 'connectionFailed');
    expect(call.session.preparedIceStateAtAnswer, 'failed');
    expect(_asked.sublist(_asked.indexOf('createPeerConnection#2')), <String>[
      'createPeerConnection#2',
      'getUserMedia',
      'addTrack#2',
      'setRemoteDescription#2',
      'createAnswer#2',
      'setLocalDescription#2',
    ]);
    expect(call.count<EventCallFailed>(), 0);
    expect(call.count<EventCallEnded>(), 0);
  });

  test('the network changed since the answer was prepared: answer makes a new '
      'one', () async {
    _Ringing call = _Ringing();
    await call.start();
    await call.session.prepareAnswer(call.options);

    call.session.discardPreparedAnswer();
    call.session.answer(call.options);
    await _turn();

    expect(call.connections, hasLength(2));
    expect(call.connections.first.disposed, isTrue);
    expect(call.socket.response(200), contains('s=answer-of-connection-2'));
    expect(call.session.answeredFromPrepared, isFalse);
    expect(call.session.preparedAnswerNote, 'networkChanged');
  });

  test('the signaling connection dropped since the answer was prepared: '
      'answer makes a new one', () async {
    _Ringing call = _Ringing();
    await call.start();
    await call.session.prepareAnswer(call.options);

    call.socket.drop();
    await _turn();
    call.socket.connect();
    await _turn();
    call.session.answer(call.options);
    await _turn();

    expect(call.connections, hasLength(2));
    expect(call.connections.first.disposed, isTrue);
    expect(call.session.answeredFromPrepared, isFalse);
  });

  test('the microphone fails after the prepared answer went out: the call is '
      'ended, with that as its cause', () async {
    _Ringing call = _Ringing();
    await call.start();
    await call.session.prepareAnswer(call.options);
    call.holdMicrophone = Completer<void>();

    call.session.answer(call.options);
    await _turn();
    expect(call.socket.statuses.last, 200);
    call.holdMicrophone!.completeError(StateError('no microphone'));
    await _turn();

    expect(call.count<EventGetUserMediaFailed>(), 1);
    EventCallEnded ended = call.events.whereType<EventCallEnded>().single;
    expect(ended.originator, Originator.local);
    expect(ended.cause?.cause, 'User Denied Media Access');
    expect(call.connections.single.closed, isTrue);
    expect(_asked, isNot(contains('replaceTrack#1')));
  });

  test('muted before the microphone is there: its track starts switched off',
      () async {
    _Ringing call = _Ringing();
    await call.start();
    await call.session.prepareAnswer(call.options);
    call.holdMicrophone = Completer<void>();
    call.session.answer(call.options);
    await _turn();

    call.session.mute(true, false);
    call.holdMicrophone!.complete();
    await _turn();

    expect(_asked.last, 'replaceTrack#1');
    expect(call.microphone!.track.enabled, isFalse);
    call.session.unmute(true, false);
    expect(call.microphone!.track.enabled, isTrue);
  });

  test('the call ends while the microphone is being opened: the microphone '
      'is closed again', () async {
    _Ringing call = _Ringing();
    await call.start();
    await call.session.prepareAnswer(call.options);
    call.holdMicrophone = Completer<void>();
    call.session.answer(call.options);
    await _turn();

    call.session.terminate();
    await _turn();
    call.holdMicrophone!.complete();
    await _turn();

    expect(_asked, containsAllInOrder(<String>['track.stop', 'stream.dispose']));
    expect(_asked, isNot(contains('replaceTrack#1')));
  });

  test('withoutRemoteStream: the offer is set with its track in no stream',
      () async {
    _Ringing call = _Ringing();
    await call.start();
    await call.session
        .prepareAnswer(call.options, withoutRemoteStream: true);
    // The offer of this test names no stream at all: said outright.
    expect(call.connections.single.offer, contains('a=msid:- audio\r\n'));

    const String named = 'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
        'a=msid-semantic: WMS 5f1c\r\n'
        'a=mid:0\r\n'
        'a=msid:5f1c 9a2b\r\n'
        'a=ssrc:1001 cname:x\r\n'
        'a=ssrc:1001 msid:5f1c 9a2b\r\n'
        'a=ssrc:1001 mslabel:5f1c\r\n'
        'a=ssrc:1001 label:9a2b\r\n';
    expect(
        sdpWithoutRemoteStream(named),
        'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
        'a=msid-semantic: WMS\r\n'
        'a=mid:0\r\n'
        'a=msid:- 9a2b\r\n'
        'a=ssrc:1001 cname:x\r\n');
  });

  test('without withoutRemoteStream the offer is set as it came', () async {
    _Ringing call = _Ringing();
    await call.start();
    await call.session.prepareAnswer(call.options);
    expect(call.connections.single.offer, isNot(contains('a=msid')));
  });

  test('prepareAnswer again while the call rings: the answer before is '
      'released, and the new one is the one sent', () async {
    _Ringing call = _Ringing();
    await call.start();
    expect(await call.session.prepareAnswer(call.options), isTrue);
    _Connection first = call.connections.single;
    expect(call.session.preparedAnswerTimes, 1);

    expect(await call.session.prepareAnswer(call.options), isTrue);
    await _turn();
    expect(call.session.preparedAnswerTimes, 2);
    expect(call.connections, hasLength(2));
    expect(first.closed, isTrue);
    expect(first.disposed, isTrue);
    expect(first.onIceConnectionState, isNull);
    // Still only ringing: nothing sent, no microphone.
    expect(call.socket.statuses, isNot(contains(200)));
    expect(_asked, isNot(contains('getUserMedia')));
    expect(call.events, isEmpty);
    expect(call.session.isInProgress(), isTrue);

    call.session.answer(call.options);
    await _turn();
    expect(call.socket.response(200), contains('s=answer-of-connection-2'));
    expect(call.session.answeredFromPrepared, isTrue);
    expect(call.session.answerWaitedForPrepared, isFalse);
    expect(call.connections, hasLength(2));
    expect(_asked.last, 'replaceTrack#2');
  });

  test('the answer is made again after its checks failed: it is sent',
      () async {
    _Ringing call = _Ringing();
    await call.start();
    await call.session.prepareAnswer(call.options);
    _Connection first = call.connections.single;
    first.iceConnectionState = RTCIceConnectionState.RTCIceConnectionStateFailed;
    first.onIceConnectionState!(
        RTCIceConnectionState.RTCIceConnectionStateFailed);

    expect(await call.session.prepareAnswer(call.options), isTrue);
    call.session.answer(call.options);
    await _turn();
    expect(call.session.preparedAnswerNote, 'sent');
    expect(call.session.preparedIceStateAtAnswer, 'new');
    expect(call.socket.response(200), contains('s=answer-of-connection-2'));
  });

  test('answer pressed while the answer is made again: it waits for the new '
      'one, and sends it once', () async {
    _Ringing call = _Ringing();
    await call.start();
    await call.session.prepareAnswer(call.options);
    _Connection.holdAnswer = Completer<void>();
    Future<bool> again = call.session.prepareAnswer(call.options);
    await _turn();
    // One at a time.
    expect(await call.session.prepareAnswer(call.options), isFalse);
    expect(call.session.preparedAnswerTimes, 2);

    call.session.answer(call.options);
    await _turn();
    expect(call.socket.statuses, isNot(contains(200)));
    expect(_asked, isNot(contains('getUserMedia')));

    _Connection.holdAnswer!.complete();
    expect(await again, isTrue);
    await _turn();
    expect(
        call.socket.statuses.where((int status) => status == 200), hasLength(1));
    expect(call.socket.response(200), contains('s=answer-of-connection-2'));
    expect(call.session.answerWaitedForPrepared, isTrue);
    expect(call.connections, hasLength(2));
  });

  test('the new answer cannot be made: answer makes its own, and does not '
      'hang', () async {
    _Ringing call = _Ringing();
    await call.start();
    await call.session.prepareAnswer(call.options);
    _Connection.failAnswer = true;
    Future<bool> again = call.session.prepareAnswer(call.options);
    call.session.answer(call.options);
    expect(await again, isFalse);
    _Connection.failAnswer = false;
    await _turn();

    expect(call.connections, hasLength(3));
    expect(call.connections[0].disposed, isTrue);
    expect(call.connections[1].disposed, isTrue);
    expect(call.socket.response(200), contains('s=answer-of-connection-3'));
    expect(call.session.preparedAnswerNote, 'preparationFailed');
    expect(call.session.answeredFromPrepared, isFalse);
  });

  test('the call ends while the answer is made again: both connections are '
      'closed', () async {
    _Ringing call = _Ringing();
    await call.start();
    await call.session.prepareAnswer(call.options);
    call.holdConnection = Completer<void>();
    Future<bool> again = call.session.prepareAnswer(call.options);
    await _turn();

    call.socket.ondata!(_request('CANCEL'));
    await _turn();
    call.holdConnection!.complete();
    expect(await again, isFalse);
    await _turn();

    expect(call.connections, hasLength(2));
    expect(call.connections.every((_Connection c) => c.disposed), isTrue);
    expect(_asked, isNot(contains('getUserMedia')));
  });

  test('only an audio call is prepared', () async {
    _Ringing call = _Ringing();
    await call.start();
    Map<String, dynamic> video = call.options
      ..['mediaConstraints'] = <String, dynamic>{'audio': true, 'video': true};

    expect(await call.session.prepareAnswer(video), isFalse);
    expect(_asked, isEmpty);
    expect(call.session.preparedAnswerTimes, 0);
    expect(await call.session.prepareAnswer(call.options), isTrue);
    expect(call.connections, hasLength(1));
  });
}
