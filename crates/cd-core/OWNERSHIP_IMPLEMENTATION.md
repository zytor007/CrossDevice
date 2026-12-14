# Input ownership

`OwnershipMachine` in `src/ownership.rs` routes local input between two device identities. It returns actions to its caller. `cd-sync/src/input.rs` drives one machine at each end of a trusted QUIC connection and binds each handoff to a monotonically increasing request number.

| Current state | Event | Result |
| --- | --- | --- |
| LocalOwned | Cross edge or request a handoff | HandoffOut |
| HandoffOut | Target accepts | RemoteOwned |
| HandoffOut | Target rejects, deadline expires or local input takes priority | LocalOwned |
| RemoteOwned | Request return | HandoffBack |
| HandoffBack | Peer confirms return | LocalOwned |
| RemoteOwned or HandoffBack | Local input takes priority | LocalOwned |
| Any active state | Lock, sleep, permission loss or interruption | Suspended |
| Suspended | Resume | LocalOwned |

Both handoff deadlines are 7.5 seconds. Call `check_timeouts(now)` to advance them. The standalone machine permits recovery to the previous owner after an unanswered return request. A network session takes back local control on expiry and discards input carrying an old request number. Loss of its peer or revocation of trust ends that session.

Fullscreen on the local device and an active file drag block automatic edge crossing. During a drag, `take_ready_drop_target(now)` reports a target once after a continuous 300 ms hover. Dropping, cancelling or suspending clears the hover. The AppKit input pad sends a file when its user drops it into a session with an enabled inbox.

Run `cargo test --locked -p cd-core` for state and deadline tests. Run `cargo test --locked -p cd-sync --test quic_process` for the two-process pairing, transfer and handoff workflows.
