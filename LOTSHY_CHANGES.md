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

## 3. Answer prepared while the call rings

Goal: the 200 OK of an incoming call goes out at the moment the user answers. Without it, `answer()` makes the peer connection, opens the microphone, sets the offer, makes the answer and waits for network addresses first.

| Change | Why |
| --- | --- |
| `RTCSession.prepareAnswer(options)` (also on `Call`) makes the answer while the call rings: peer connection, offer set, one audio line that sends and receives with no track, answer made, addresses gathered. It sends no SIP message, opens no microphone and does not answer the call. It returns true when the answer is ready. | The slow steps are done before the user answers. |
| `answer()` after a `prepareAnswer()` that is ready sends the kept answer in the 200 OK at once, then opens the microphone and gives its track to the audio sender with `replaceTrack`. `answeredFromPrepared` says whether it did. `answer()` while a preparation is under way waits for it. | Nothing of the microphone is needed to send the answer. |
| The candidates in the offer are held back while the call rings: the offer is set without its `a=candidate` and `a=end-of-candidates` lines, and `answer()` gives the candidates to the peer connection with `addCandidate` right after the 200 OK. An answer that was not prepared sets the full offer, as upstream. | With the candidates the peer connection starts its connectivity checks while the call rings. A call server that replies to them only after the 200 OK makes the first round trip as long as the ring. The DTLS resend timer is set from that round trip (up to 3 seconds), and the audio starts that much later when the first DTLS packet is lost. |
| `prepareAnswer()` called again while the call still rings releases the answer before, with its peer connection, and makes a new one. A further call while one is under way returns false. | An application can replace a prepared answer whose peer connection is no longer usable. Before the candidates were held back, the checks failed after some seconds of ringing when the call server did not reply. |
| `answer()` makes a new answer, as upstream does, when nothing was prepared, when the preparation failed, when the peer connection's ICE state is failed, disconnected or closed, after `discardPreparedAnswer()` (also on `Call`), or when its options ask for something else. The prepared peer connection is closed first, with its listeners removed. | The addresses in a prepared answer belong to the network it was made on, and the application knows when that changed. |
| While the session waits for the answer, ICE state changes of the prepared peer connection are only logged. | A change of the peer connection while the call rings must not end or repair a call that is not answered yet. |
| A session that ends while an answer is prepared, or is being prepared, closes the peer connection, also when the connection is made only after the end. | No peer connection is left behind by a call that was cancelled, declined or answered elsewhere. |
| The microphone cannot be opened after the prepared answer went out: `getUserMediaFailed` is emitted and the session ends with a BYE, cause `User Denied Media Access`. | The 200 OK is already sent, so the call cannot be refused with 480 as upstream does. |
| `mute()` before the microphone is attached: the track is switched off before it is given to the sender. | A user who mutes at once is never heard. |

Only an audio-only answer to an offer of one audio line that sends and receives is prepared (unified plan, no `mediaStream` option). For anything else `prepareAnswer()` returns false and does nothing.

What leaves the device before the answer: only the requests that gather its own addresses, to the STUN and TURN servers in `pcConfig`. No connectivity checks and no DTLS: the peer connection does not have the far side's candidates yet. No audio: the sender has no track, and the microphone is not opened. The remote `stream` event is emitted when the offer is set, while the call rings: an application that must stay silent until the answer holds the playout back itself.

Tests: `test/prepared_answer_test.dart`.
