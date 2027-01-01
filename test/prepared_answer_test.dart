// The answer to an incoming call made ahead of the answer, while the call
// rings (RTCSession.prepareAnswer), and sent by answer().
import 'dart:async';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:test/test.dart';

import 'package:sip_ua/src/enums.dart';
import 'package:sip_ua/src/event_manager/event_manager.dart';
import 'package:sip_ua/src/event_manager/internal_events.dart';
import 'call_fakes.dart';

/// The offer as the call server sends it: several candidates, and lines of
/// other kinds around them.
final String serverOffer = '${offer}a=candidate:2 1 udp 1694498815 '
    '198.51.100.4 54400 typ srflx raddr 203.0.113.1 rport 54400\r\n'
    'a=end-of-candidates\r\n'
    'a=rtcp-mux\r\n'
    'a=ssrc:1234 cname:server\r\n';

const List<String> serverCandidates = <String>[
  'candidate:1 1 udp 2113937151 203.0.113.1 54400 typ host',
  'candidate:2 1 udp 1694498815 198.51.100.4 54400 typ srflx '
      'raddr 203.0.113.1 rport 54400',
];

void main() {
  /// The offer a session gives to a peer connection when nothing was
  /// prepared.
  Future<String> unpreparedOffer() async {
    RingingCall call = RingingCall();
    await call.start(invite: serverOffer);
    await call.answer();
    expect(call.connections.single.added, isEmpty);
    return call.connections.single.remoteSdp!;
  }

  test('prepareAnswer: the answer is made, nothing is sent, no microphone',
      () async {
    RingingCall call = RingingCall();
    await call.start();
    List<int> before = List<int>.of(call.socket.statuses);

    expect(await call.session.prepareAnswer(call.options), isTrue);
    await turn();

    expect(asked, <String>[
      'createPeerConnection#1',
      'setRemoteDescription#1',
      'setDirection:SendRecv',
      'createAnswer#1',
      'setLocalDescription#1',
    ]);
    // Trying and ringing, as before; no 200 OK.
    expect(call.socket.statuses, before);
    expect(call.socket.statuses, isNot(contains(200)));
    expect(asked, isNot(contains('getUserMedia')));
    expect(call.events, isEmpty);
    expect(call.session.isInProgress(), isTrue);
    expect(call.session.answeredFromPrepared, isFalse);
  });

  test('answer after prepareAnswer: the kept answer goes out at once, and the '
      'microphone is opened beside it', () async {
    RingingCall call = RingingCall();
    await call.start();
    await call.session.prepareAnswer(call.options);
    call.holdMicrophone = Completer<void>();

    call.session.answer(call.options);
    await turn();

    // Sent while the microphone is still being opened.
    expect(call.socket.statuses.last, 200);
    expect(call.socket.response(200), contains('s=sdp-of-connection-1'));
    expect(call.count<EventCallAccepted>(), 1);
    expect(asked.last, 'getUserMedia');
    expect(asked, isNot(contains('replaceTrack#1')));
    expect(call.connections, hasLength(1));
    expect(call.session.answeredFromPrepared, isTrue);

    call.holdMicrophone!.complete();
    await turn();
    expect(asked.last, 'replaceTrack#1');
    expect(call.connections.single.transceiver.sender.given,
        same(call.microphone!.track));
    expect(call.microphone!.track.enabled, isTrue);
    EventStream stream = call.events.whereType<EventStream>().single;
    expect(stream.originator, Originator.local);
    expect(stream.stream, same(call.microphone));
    // Nothing of the full answer was done again.
    expect(asked.where((String step) => step.startsWith('createAnswer')),
        hasLength(1));
    expect(asked, isNot(contains('addTrack#1')));
  });

  test('answer without prepareAnswer works as before', () async {
    RingingCall call = RingingCall();
    await call.start();

    call.session.answer(call.options);
    await turn();

    expect(asked, <String>[
      'createPeerConnection#1',
      'getUserMedia',
      'addTrack#1',
      'setRemoteDescription#1',
      'createAnswer#1',
      'setLocalDescription#1',
    ]);
    expect(call.socket.statuses.last, 200);
    expect(call.session.answeredFromPrepared, isFalse);
    expect(call.count<EventCallAccepted>(), 1);
  });

  test('answer pressed while the answer is being prepared: it waits for it, '
      'and sends it once', () async {
    RingingCall call = RingingCall();
    await call.start();
    FakeConnection.holdAnswer = Completer<void>();
    Future<bool> preparing = call.session.prepareAnswer(call.options);
    await turn();

    call.session.answer(call.options);
    await turn();
    expect(call.socket.statuses, isNot(contains(200)));
    expect(asked, isNot(contains('getUserMedia')));

    FakeConnection.holdAnswer!.complete();
    expect(await preparing, isTrue);
    await turn();
    expect(
        call.socket.statuses.where((int status) => status == 200), hasLength(1));
    expect(call.connections, hasLength(1));
    expect(call.session.answeredFromPrepared, isTrue);
    expect(asked.last, 'replaceTrack#1');
  });

  test('the caller gives up while the answer is prepared: the connection is '
      'closed, and no microphone was opened', () async {
    RingingCall call = RingingCall();
    await call.start();
    await call.session.prepareAnswer(call.options);

    call.socket.ondata!(call.request('CANCEL'));
    await turn();

    expect(call.socket.statuses, contains(487));
    expect(call.count<EventCallFailed>(), 1);
    expect(call.connections.single.closed, isTrue);
    expect(call.connections.single.disposed, isTrue);
    expect(asked, isNot(contains('getUserMedia')));
    expect(call.socket.statuses, isNot(contains(200)));
  });

  test('declined while the answer is prepared: the connection is closed',
      () async {
    RingingCall call = RingingCall();
    await call.start();
    await call.session.prepareAnswer(call.options);

    call.session.terminate(<String, dynamic>{'status_code': 603});
    await turn();

    expect(call.socket.statuses.last, 603);
    expect(call.connections.single.closed, isTrue);
    expect(call.connections.single.disposed, isTrue);
    expect(asked, isNot(contains('getUserMedia')));
  });

  test('the call ends while its connection is still being made: that '
      'connection is closed when it arrives', () async {
    RingingCall call = RingingCall();
    await call.start();
    call.holdConnection = Completer<void>();
    Future<bool> preparing = call.session.prepareAnswer(call.options);
    await turn();

    call.socket.ondata!(call.request('CANCEL'));
    await turn();
    call.holdConnection!.complete();

    expect(await preparing, isFalse);
    await turn();
    expect(call.connections.single.closed, isTrue);
    expect(call.connections.single.disposed, isTrue);
    expect(asked, isNot(contains('setRemoteDescription#1')));
  });

  test('the connectivity checks fail while the call rings: the call goes on '
      'ringing, and answer makes a new answer', () async {
    RingingCall call = RingingCall();
    await call.start();
    await call.session.prepareAnswer(call.options);
    FakeConnection first = call.connections.single;

    first.iceConnectionState = RTCIceConnectionState.RTCIceConnectionStateFailed;
    first.onIceConnectionState!(
        RTCIceConnectionState.RTCIceConnectionStateFailed);
    await turn();
    expect(call.events, isEmpty);
    expect(call.session.isInProgress(), isTrue);

    call.session.answer(call.options);
    await turn();
    expect(first.closed, isTrue);
    expect(first.disposed, isTrue);
    // Closed without a word to the session: its end would end the call.
    expect(first.onIceConnectionState, isNull);
    expect(call.connections, hasLength(2));
    expect(call.socket.statuses.last, 200);
    expect(call.socket.response(200), contains('s=sdp-of-connection-2'));
    expect(call.session.answeredFromPrepared, isFalse);
    expect(asked.sublist(asked.indexOf('createPeerConnection#2')), <String>[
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
    RingingCall call = RingingCall();
    await call.start();
    await call.session.prepareAnswer(call.options);

    call.session.discardPreparedAnswer();
    call.session.answer(call.options);
    await turn();

    expect(call.connections, hasLength(2));
    expect(call.connections.first.disposed, isTrue);
    expect(call.socket.response(200), contains('s=sdp-of-connection-2'));
    expect(call.session.answeredFromPrepared, isFalse);
  });

  test('the microphone fails after the prepared answer went out: the call is '
      'ended, with that as its cause', () async {
    RingingCall call = RingingCall();
    await call.start();
    await call.session.prepareAnswer(call.options);
    call.holdMicrophone = Completer<void>();

    call.session.answer(call.options);
    await turn();
    expect(call.socket.statuses.last, 200);
    call.holdMicrophone!.completeError(StateError('no microphone'));
    await turn();

    expect(call.count<EventGetUserMediaFailed>(), 1);
    EventCallEnded ended = call.events.whereType<EventCallEnded>().single;
    expect(ended.originator, Originator.local);
    expect(ended.cause?.cause, 'User Denied Media Access');
    expect(call.connections.single.closed, isTrue);
    expect(asked, isNot(contains('replaceTrack#1')));
  });

  test('muted before the microphone is there: its track starts switched off',
      () async {
    RingingCall call = RingingCall();
    await call.start();
    await call.session.prepareAnswer(call.options);
    call.holdMicrophone = Completer<void>();
    call.session.answer(call.options);
    await turn();

    call.session.mute(true, false);
    call.holdMicrophone!.complete();
    await turn();

    expect(asked.last, 'replaceTrack#1');
    expect(call.microphone!.track.enabled, isFalse);
    call.session.unmute(true, false);
    expect(call.microphone!.track.enabled, isTrue);
  });

  test('the call ends while the microphone is being opened: the microphone '
      'is closed again', () async {
    RingingCall call = RingingCall();
    await call.start();
    await call.session.prepareAnswer(call.options);
    call.holdMicrophone = Completer<void>();
    call.session.answer(call.options);
    await turn();

    call.session.terminate();
    await turn();
    call.holdMicrophone!.complete();
    await turn();

    expect(asked, containsAllInOrder(<String>['track.stop', 'stream.dispose']));
    expect(asked, isNot(contains('replaceTrack#1')));
  });

  test('prepareAnswer again while the call rings: the answer before is '
      'released, and the new one is the one sent', () async {
    RingingCall call = RingingCall();
    await call.start();
    expect(await call.session.prepareAnswer(call.options), isTrue);
    FakeConnection first = call.connections.single;

    expect(await call.session.prepareAnswer(call.options), isTrue);
    await turn();
    expect(call.connections, hasLength(2));
    expect(first.closed, isTrue);
    expect(first.disposed, isTrue);
    expect(first.onIceConnectionState, isNull);
    // Still only ringing: nothing sent, no microphone.
    expect(call.socket.statuses, isNot(contains(200)));
    expect(asked, isNot(contains('getUserMedia')));
    expect(call.events, isEmpty);
    expect(call.session.isInProgress(), isTrue);

    call.session.answer(call.options);
    await turn();
    expect(call.socket.response(200), contains('s=sdp-of-connection-2'));
    expect(call.session.answeredFromPrepared, isTrue);
    expect(call.connections, hasLength(2));
    expect(asked.last, 'replaceTrack#2');
  });

  test('the answer is made again after its checks failed: it is sent',
      () async {
    RingingCall call = RingingCall();
    await call.start();
    await call.session.prepareAnswer(call.options);
    FakeConnection first = call.connections.single;
    first.iceConnectionState = RTCIceConnectionState.RTCIceConnectionStateFailed;
    first.onIceConnectionState!(
        RTCIceConnectionState.RTCIceConnectionStateFailed);

    expect(await call.session.prepareAnswer(call.options), isTrue);
    call.session.answer(call.options);
    await turn();
    expect(call.socket.response(200), contains('s=sdp-of-connection-2'));
  });

  test('answer pressed while the answer is made again: it waits for the new '
      'one, and sends it once', () async {
    RingingCall call = RingingCall();
    await call.start();
    await call.session.prepareAnswer(call.options);
    FakeConnection.holdAnswer = Completer<void>();
    Future<bool> again = call.session.prepareAnswer(call.options);
    await turn();
    // One at a time.
    expect(await call.session.prepareAnswer(call.options), isFalse);

    call.session.answer(call.options);
    await turn();
    expect(call.socket.statuses, isNot(contains(200)));
    expect(asked, isNot(contains('getUserMedia')));

    FakeConnection.holdAnswer!.complete();
    expect(await again, isTrue);
    await turn();
    expect(
        call.socket.statuses.where((int status) => status == 200), hasLength(1));
    expect(call.socket.response(200), contains('s=sdp-of-connection-2'));
    expect(call.connections, hasLength(2));
  });

  test('the new answer cannot be made: answer makes its own, and does not '
      'hang', () async {
    RingingCall call = RingingCall();
    await call.start();
    await call.session.prepareAnswer(call.options);
    FakeConnection.failOffer = true;
    Future<bool> again = call.session.prepareAnswer(call.options);
    call.session.answer(call.options);
    expect(await again, isFalse);
    FakeConnection.failOffer = false;
    await turn();

    expect(call.connections, hasLength(3));
    expect(call.connections[0].disposed, isTrue);
    expect(call.connections[1].disposed, isTrue);
    expect(call.socket.response(200), contains('s=sdp-of-connection-3'));
    expect(call.session.answeredFromPrepared, isFalse);
  });

  test('the call ends while the answer is made again: both connections are '
      'closed', () async {
    RingingCall call = RingingCall();
    await call.start();
    await call.session.prepareAnswer(call.options);
    call.holdConnection = Completer<void>();
    Future<bool> again = call.session.prepareAnswer(call.options);
    await turn();

    call.socket.ondata!(call.request('CANCEL'));
    await turn();
    call.holdConnection!.complete();
    expect(await again, isFalse);
    await turn();

    expect(call.connections, hasLength(2));
    expect(call.connections.every((FakeConnection c) => c.disposed), isTrue);
    expect(asked, isNot(contains('getUserMedia')));
  });

  test('while the call rings the offer is set without its candidates, and '
      'every other line as it is', () async {
    String full = await unpreparedOffer();
    for (String candidate in serverCandidates) {
      expect(full, contains('a=$candidate\r\n'));
    }
    expect(full, contains('a=end-of-candidates\r\n'));

    RingingCall call = RingingCall();
    await call.start(invite: serverOffer);
    expect(await call.session.prepareAnswer(call.options), isTrue);
    await turn();

    FakeConnection connection = call.connections.single;
    expect(
        connection.remoteSdp!.split('\r\n'),
        full.split('\r\n').where((String line) =>
            !line.startsWith('a=candidate:') &&
            line != 'a=end-of-candidates'));
    expect(connection.remoteSdp, contains('a=ice-ufrag:F7gI\r\n'));
    expect(connection.remoteSdp, endsWith('\r\n'));
    // Nothing to check against before the answer.
    expect(connection.added, isEmpty);
  });

  test('answer after prepareAnswer: each held candidate is added once, right '
      'after the 200 OK', () async {
    RingingCall call = RingingCall();
    await call.start(invite: serverOffer);
    await call.session.prepareAnswer(call.options);

    await call.answer();

    FakeConnection connection = call.connections.single;
    expect(connection.added.map((RTCIceCandidate c) => c.candidate),
        serverCandidates);
    expect(connection.added.map((RTCIceCandidate c) => c.sdpMid),
        everyElement('0'));
    expect(connection.added.map((RTCIceCandidate c) => c.sdpMLineIndex),
        everyElement(0));
    expect(connection.addedAfter, <int>[200, 200]);
    // Our own candidates are still in the answer.
    expect(call.socket.response(200), contains('a=candidate:1 1 udp'));
    expect(asked.sublist(asked.indexOf('addCandidate#1')), <String>[
      'addCandidate#1',
      'addCandidate#1',
      'getUserMedia',
      'replaceTrack#1',
    ]);
  });

  test('a held candidate that is refused does not end the call, and the '
      'others are still added', () async {
    RingingCall call = RingingCall();
    await call.start(invite: serverOffer);
    await call.session.prepareAnswer(call.options);
    FakeConnection.failCandidates = true;

    await call.answer();

    expect(call.connections.single.added, hasLength(2));
    expect(asked.last, 'replaceTrack#1');
    expect(call.count<EventCallFailed>(), 0);
    expect(call.count<EventCallEnded>(), 0);
  });

  test('a discarded answer takes its held candidates with it, and the new '
      'answer sets the full offer', () async {
    String full = await unpreparedOffer();
    RingingCall call = RingingCall();
    await call.start(invite: serverOffer);
    await call.session.prepareAnswer(call.options);

    call.session.discardPreparedAnswer();
    await call.answer();

    expect(call.connections, hasLength(2));
    expect(call.connections.last.remoteSdp, full);
    expect(asked, isNot(contains(startsWith('addCandidate'))));
  });

  test('the answer is made again: only its own held candidates are added',
      () async {
    RingingCall call = RingingCall();
    await call.start(invite: serverOffer);
    await call.session.prepareAnswer(call.options);
    await call.session.prepareAnswer(call.options);

    await call.answer();

    expect(call.connections.first.added, isEmpty);
    expect(call.connections.last.added, hasLength(2));
  });

  test('a call that is cancelled adds no held candidate', () async {
    RingingCall call = RingingCall();
    await call.start(invite: serverOffer);
    await call.session.prepareAnswer(call.options);

    call.socket.ondata!(call.request('CANCEL'));
    await turn();

    expect(call.connections.single.closed, isTrue);
    expect(call.connections.single.added, isEmpty);
  });

  test('only an audio call is prepared', () async {
    RingingCall call = RingingCall();
    await call.start();
    Map<String, dynamic> video = call.options
      ..['mediaConstraints'] = <String, dynamic>{'audio': true, 'video': true};

    expect(await call.session.prepareAnswer(video), isFalse);
    expect(asked, isEmpty);
    expect(await call.session.prepareAnswer(call.options), isTrue);
    expect(call.connections, hasLength(1));
  });
}
