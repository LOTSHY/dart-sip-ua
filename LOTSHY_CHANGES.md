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
