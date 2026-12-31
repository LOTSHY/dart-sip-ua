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

## Answer prepared while the call rings

Goal: the 200 OK of an incoming call goes out at the moment the user answers. Before, `answer()` made the peer connection, opened the microphone, set the offer, made the answer and waited for network addresses first, about 0.6 s on a phone.

| Change | Why |
| --- | --- |
| `RTCSession.prepareAnswer(options)` (also on `Call`) makes the answer while the call rings: peer connection, offer set, one audio line that sends and receives with no track, answer made, addresses gathered. It sends no SIP message, opens no microphone and does not answer the call. It returns true when the answer is ready. | The slow steps are done before the tap. |
| `answer()` after a `prepareAnswer()` that is ready sends the kept answer in the 200 OK at once, then opens the microphone and gives its track to the audio sender with `replaceTrack`. `answeredFromPrepared` says whether it did. | Nothing of the microphone is needed to send the answer. |
| `answer()` while `prepareAnswer()` is still under way waits for it and then sends its answer. | Its steps are the ones `answer()` would do itself. |
| `prepareAnswer()` called again while the call still rings releases the answer before, with its peer connection, and makes a new one. `answer()` meanwhile waits for the new one; if it cannot be made, `answer()` makes its own. A further call while one is under way returns false. `preparedAnswerTimes` counts the preparations. | A call server that does not reply to connectivity checks before the 200 OK lets the prepared peer connection fail after about 15 s of ringing. An application whose calls ring longer prepares again before that. |
| `answer()` makes a new answer, as upstream does, when nothing was prepared, when the preparation failed, when the signaling connection dropped since, when the peer connection's ICE state is failed, disconnected or closed, or after `discardPreparedAnswer()` (also on `Call`). The prepared peer connection is closed first, with its listeners removed. | The addresses in a prepared answer belong to the network it was made on. |
| While the session waits for the answer, ICE state changes of the prepared peer connection are only logged. | The peer connection starts its connectivity checks when the answer is made. A check that fails while the call rings must not end or "repair" a call that is not answered yet. |
| A session that ends while an answer is prepared, or while one is being prepared, closes the peer connection, also when the connection is made only after the end. | No peer connection is left behind by a call that was cancelled, declined or answered elsewhere. |
| The microphone cannot be opened after the prepared answer went out: `getUserMediaFailed` is emitted and the session ends with a BYE, cause `User Denied Media Access`, reason 480. | The 200 OK is already sent, so the call cannot be refused with 480 as upstream does. The cause is the same one. |
| `mute()` before the microphone is attached: the track is switched off before it is given to the sender. | A user who mutes at once is never heard. |
| `terminate()` on an incoming session that waits for its ACK registers its transaction listener with the event's type. | The listener was refused at run time (the request is not typed), `terminate()` threw, and the session never ended locally. The end after a microphone failure uses this path. |
| `sessionPeerConnection` and `sessionUserMedia` in `rtc_session.dart` are what a session calls to make its peer connection and to open the microphone for an incoming call. | Tests replace them. They are not for applications. |

`prepareAnswer(options, withoutRemoteStream: true)` sets the offer with its audio track in no stream (`a=msid:- track`). On Android the audio library puts the device in call mode and takes the audio focus as soon as a remote audio track arrives with a stream, which here would be while the call still rings. Without a stream it does that when the microphone is opened, after the answer, as before. No remote 'stream' event is emitted for such a session; Android plays the remote audio without it. Not for a browser.

`preparedAnswerNote`, `answerWaitedForPrepared`, `preparedIceStateAtAnswer` and `preparedIceFailedAfter` on the session say, for an application's own records, what `answer()` did with the prepared answer and why, and whether the prepared peer connection's checks failed while the call still rang. Nothing is rebuilt when they fail: `answer()` makes its own answer.

Only an audio-only answer to an offer of one audio line that sends and receives is prepared (unified plan, no `mediaStream` option). For anything else `prepareAnswer()` returns false and does nothing.

What leaves the device before the answer: the peer connection's connectivity checks (STUN) towards the addresses in the offer, and a DTLS handshake if those checks succeed. No audio: the sender has no track, and the microphone is not opened.

## Behaviour that differs from upstream without calling the new methods

- ICE `failed` ends the session up to 15 seconds later than before, and a restart is tried first.
- The restart that upstream already sent after 20 seconds of ICE `disconnected` now follows the rules above: real restart on web, new candidates, retry, at most 2 restarts.
- A failed or unanswered restart re-INVITE no longer ends the session by itself. A 408 or 481 response still does.
- A BYE for a session that ends while disconnected is sent later, on the next connection, where before it was dropped.
- `terminate()` on an answered incoming session whose ACK has not come yet ends the session locally and sends the BYE when the ACK comes, as it was meant to; before, it threw and the session stayed.

Everything else behaves as upstream.

## Tests

`test/test_call_repair.dart` covers `reconnectNow()` and the candidate count. The session changes need a real peer connection and are not unit tested here.

`test/prepared_answer_test.dart` covers the prepared answer with a fake peer connection and a fake microphone: nothing sent and no microphone before `answer()`, the 200 OK before the microphone is open, the fallbacks, the session ending at each stage, the microphone failing, and mute before the track. It does not cover what a real peer connection does with a line that has no track.
