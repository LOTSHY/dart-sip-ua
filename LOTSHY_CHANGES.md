# LOTSHY changes

This fork of [flutter-webrtc/dart-sip-ua](https://github.com/flutter-webrtc/dart-sip-ua) carries a small set of changes on top of the original, on the branch `lotshy/clean`. The license is unchanged.

Based on upstream commit `7128d9020f475cd0224315a6c9d21ee8d12c8e77`. Everything not listed here behaves as upstream.

## 1. Hang-up before the ACK

`terminate()` on an incoming session that was answered and still waits for its ACK.

| Change | Why |
| --- | --- |
| The listener for the INVITE transaction's end is registered with its event type. | The request is not typed, so the listener was refused at run time: `terminate()` threw and the session never ended. |
| `_close()` closes the signaling (timers, dialogs, the session's entry in the UA) before the media, not after. | Closing the media is waited for. `terminate()` puts the dialog back right after `_close()` so that the ACK can arrive and the BYE can be sent; the part of `_close()` that ran after the wait removed it again, and the BYE was never sent. |

`sessionPeerConnection` and `sessionUserMedia` in `rtc_session.dart` are what a session calls to make its peer connection and to open the microphone for an incoming call. Tests replace them (`test/call_fakes.dart`). They are not for applications.

Tests: `test/hangup_before_ack_test.dart`.

## 2. ICE restart that repairs a call

Goal: a confirmed call survives a network that disappears and comes back, or a change of network.

| Change | Why |
| --- | --- |
| ICE state `failed` no longer ends the session at once. The session ends with 408 `ICE Connection Failed` if ICE is still not connected `RTCSession.iceFailedGracePeriod` (15 seconds) later. A restart is tried at once if the signaling connection is up. | `failed` is often temporary. A restart on the new network brings the media back. |
| `RTCSession.restartIce()` restarts ICE with a re-INVITE. It returns false and sends nothing when the session is not confirmed, a restart is under way, the signaling connection is down, or another re-INVITE is in progress. | After a lost signaling connection the application knows when the UA is registered again, and repairs the media path then, without waiting for ICE to notice. |
| The flag that says a restart is under way follows the re-INVITE: it is cleared when the re-INVITE is answered or has failed. | Upstream cleared it only when ICE connected, so one failed restart blocked every later one. |
| A restart re-INVITE that was not sent, got no answer or lost its connection does not end the session, and is tried again a second later while ICE is not connected. A 408 or 481 response still ends it. | The restart is a repair attempt. Losing it should not end a call that could still go on. |
| The restart calls `RTCPeerConnection.restartIce()` before it creates the offer. | A browser ignores the legacy `IceRestart` offer constraint, so no restart happened on web. |
| A restart offer waits for its new candidates, for at most 3 seconds, and is not sent with no candidate or while disconnected. | The gathering state kept from the first negotiation was `complete`, so the offer was taken before any new candidate existed. |

Tests: `test/ice_restart_test.dart`.
