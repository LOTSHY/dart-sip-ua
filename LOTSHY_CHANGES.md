# LOTSHY changes

This fork of [flutter-webrtc/dart-sip-ua](https://github.com/flutter-webrtc/dart-sip-ua) carries a small set of changes on top of the original. The license is unchanged.

Based on upstream commit `7128d9020f475cd0224315a6c9d21ee8d12c8e77`.

## Call repair

Goal: a call in progress survives a network that disappears and comes back, or a change of network.

| Change | Why |
| --- | --- |
| `SocketTransport.reconnectNow()` and `UA.reconnectNow()` connect again at once. | After a lost socket the next attempt waits 2 to 30 seconds. An application that knows the network is back should not have to wait. |
| `RTCSession.restartIce([reason])` restarts ICE with a re-INVITE. At most 2 restarts are sent for one loss. It returns false and sends nothing while the signaling connection is down. | The application can repair the media path when the UA registers again after a loss, without waiting for ICE to notice. |
| ICE state `failed` no longer ends the session at once. A restart is tried, and the session ends with 408 `ICE Connection Failed` if ICE is still not connected 15 seconds later. | `failed` is often temporary. A restart on the new network brings the media back. |
| The restart calls `RTCPeerConnection.restartIce()` before it creates the offer. | A browser ignores the legacy `IceRestart` offer constraint, so no restart happened on web. |
| A restart offer waits for new candidates, for at most 3 seconds, and is not sent with 0 candidates or while disconnected. | The gathering state kept from the first negotiation was `complete`, so the offer was taken before any new candidate existed. |
| A restart re-INVITE that got no answer, or lost its connection, is tried again and does not end the session. | The restart is a repair attempt. Losing it should not end a call that could still go on. |
| After a restart is answered, ICE has 8 seconds to connect. If it does not, a second restart is sent. If that fails too, the session ends with 408. | An answered re-INVITE does not prove that media flows. |
| `terminate()` on a confirmed session while disconnected: the session ends locally as before, and the BYE is sent when the connection is back, within 30 seconds. | A BYE sent on a dead connection is lost, and the other side keeps the call until its own timeout. |

## Behaviour that differs from upstream without calling the new methods

- ICE `failed` ends the session up to 15 seconds later than before, and a restart is tried first.
- The restart that upstream already sent after 20 seconds of ICE `disconnected` now follows the rules above: real restart on web, new candidates, retry, at most 2 restarts.
- A failed or unanswered restart re-INVITE no longer ends the session by itself. A 408 or 481 response still does.
- A BYE for a session that ends while disconnected is sent later, on the next connection, where before it was dropped.

Everything else behaves as upstream.

## Tests

`test/test_call_repair.dart` covers `reconnectNow()` and the candidate count. The session changes need a real peer connection and are not unit tested here.
