// terminate() on an incoming call that was answered and whose ACK has not
// come yet: the session ends at once, and the BYE follows the ACK.
import 'package:test/test.dart';

import 'package:sip_ua/src/event_manager/event_manager.dart';
import 'call_fakes.dart';

void main() {
  test('hang-up before the ACK: the session ends, and no BYE goes out yet',
      () async {
    RingingCall call = RingingCall();
    await call.start();
    await call.answer();

    call.session.terminate();
    await turn();

    expect(call.count<EventCallEnded>(), 1);
    expect(call.session.isEnded(), isTrue);
    expect(call.connections.single.closed, isTrue);
    expect(call.socket.requests('BYE'), isEmpty);
  });

  test('hang-up before the ACK: the BYE is sent when the ACK comes', () async {
    RingingCall call = RingingCall();
    await call.start();
    await call.answer();
    call.session.terminate();
    await turn();

    await call.ack();

    expect(call.socket.requests('BYE'), hasLength(1));
    expect(call.count<EventCallEnded>(), 1);
  });

  test('hang-up after the ACK: the BYE is sent at once', () async {
    RingingCall call = RingingCall();
    await call.start();
    await call.answer();
    await call.ack();
    expect(call.count<EventCallConfirmed>(), 1);

    call.session.terminate();
    await turn();

    expect(call.socket.requests('BYE'), hasLength(1));
    expect(call.count<EventCallEnded>(), 1);
  });
}
