// The answer to an incoming call made ahead of the answer, while the call
// rings (RTCSession.prepareAnswer), and sent by answer().
import 'dart:async';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:test/test.dart';

import 'package:sip_ua/src/enums.dart';
import 'package:sip_ua/src/event_manager/event_manager.dart';
import 'package:sip_ua/src/event_manager/internal_events.dart';
import 'call_fakes.dart';

void main() {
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
