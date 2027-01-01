// The media path of a confirmed call is repaired with an ICE restart, and
// the call is given up only when that did not help in time.
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:test/test.dart';

import 'package:sip_ua/src/event_manager/event_manager.dart';
import 'package:sip_ua/src/rtc_session.dart';
import 'call_fakes.dart';

const RTCIceConnectionState failed =
    RTCIceConnectionState.RTCIceConnectionStateFailed;
const RTCIceConnectionState connected =
    RTCIceConnectionState.RTCIceConnectionStateConnected;

Future<RingingCall> joinedCall() async {
  RingingCall call = RingingCall();
  await call.start();
  await call.answer();
  await call.ack();
  call.connections.single.ice(connected);
  return call;
}

void main() {
  setUp(() {
    Duration grace = RTCSession.iceFailedGracePeriod;
    addTearDown(() => RTCSession.iceFailedGracePeriod = grace);
  });

  test('ICE fails: the call goes on, and an ICE restart is sent', () async {
    RingingCall call = await joinedCall();

    call.connections.single.ice(failed);
    await turn();

    expect(call.count<EventCallEnded>(), 0);
    expect(asked, containsAllInOrder(<String>[
      'restartIce#1',
      'createRestartOffer#1',
    ]));
    expect(call.socket.requests('INVITE'), hasLength(1));
    expect(call.socket.requests('INVITE').single, contains('a=candidate:'));
    expect(call.socket.requests('BYE'), isEmpty);
  });

  test('ICE is still not connected after the grace period: the call ends '
      'with 408', () async {
    RTCSession.iceFailedGracePeriod = const Duration(milliseconds: 50);
    RingingCall call = await joinedCall();

    call.connections.single.ice(failed);
    await Future<void>.delayed(const Duration(milliseconds: 150));

    EventCallEnded ended = call.events.whereType<EventCallEnded>().single;
    expect(ended.cause?.status_code, 408);
    expect(ended.cause?.reason_phrase, 'ICE Connection Failed');
    expect(call.socket.requests('BYE'), hasLength(1));
  });

  test('ICE connects again within the grace period: the call goes on',
      () async {
    RTCSession.iceFailedGracePeriod = const Duration(milliseconds: 50);
    RingingCall call = await joinedCall();

    call.connections.single.ice(failed);
    await turn();
    call.connections.single.ice(connected);
    await Future<void>.delayed(const Duration(milliseconds: 150));

    expect(call.count<EventCallEnded>(), 0);
    expect(call.session.isEstablished(), isTrue);
  });

  test('restartIce: false while a restart is under way, true again once it '
      'was answered', () async {
    RingingCall call = await joinedCall();

    expect(call.session.restartIce(), isTrue);
    await turn();
    expect(call.socket.requests('INVITE'), hasLength(1));
    expect(call.session.restartIce(), isFalse);

    call.socket.ondata!(call.ok('INVITE', body: offer));
    await turn();
    expect(call.socket.requests('ACK'), hasLength(1));
    expect(call.count<EventCallEnded>(), 0);

    expect(call.session.restartIce(), isTrue);
    await turn();
    expect(call.socket.requests('INVITE'), hasLength(2));
  });

  test('restartIce: nothing while the signaling connection is down, and not '
      'before the call is confirmed', () async {
    RingingCall call = RingingCall();
    await call.start();
    expect(call.session.restartIce(), isFalse);
    await call.answer();
    expect(call.session.restartIce(), isFalse);
    await call.ack();

    call.socket.drop();
    await turn();
    expect(call.session.restartIce(), isFalse);
    await turn();
    expect(call.socket.requests('INVITE'), isEmpty);
    expect(call.count<EventCallEnded>(), 0);
  });

  test('the restart is lost with the signaling connection: the call goes on, '
      'and a restart on the new connection is sent', () async {
    RingingCall call = await joinedCall();
    call.connections.single.ice(failed);
    await turn();
    expect(call.socket.requests('INVITE'), hasLength(1));

    call.socket.drop();
    await turn();
    expect(call.count<EventCallEnded>(), 0);
    expect(call.session.isEstablished(), isTrue);

    call.socket.connect();
    await turn();
    expect(call.session.restartIce(), isTrue);
    await turn();
    expect(call.socket.requests('INVITE'), hasLength(2));
  });

  test('a restart offer with no candidate is not sent, and is tried again',
      () async {
    RingingCall call = await joinedCall();
    FakeConnection.noCandidates = true;

    call.connections.single.ice(failed);
    await turn();
    expect(call.socket.requests('INVITE'), isEmpty);
    expect(call.count<EventCallEnded>(), 0);

    FakeConnection.noCandidates = false;
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(call.socket.requests('INVITE'), hasLength(1));
  });
}
