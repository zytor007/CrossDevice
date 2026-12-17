//! Input routing for a single mutually trusted connection. The receiver approves each handoff.

use crate::{NetworkNode, TrustedConnection};
pub mod preview;
pub mod screens;
use cd_core::ownership::constants::DISCONNECTED_THRESHOLD_MS;
use cd_core::{Instant, OwnershipEvent as Event, OwnershipMachine, OwnershipState};
use cd_geometry::Side;
pub use cd_proto::collaboration::{Button, EditKey, InputEvent};
use cd_proto::collaboration::{InputFrame as Frame, COLLAB_VERSION};
use cd_transport::quic::{read_frame, write_frame, TransportError};
use preview::{Display, Exchange, Placement, Selection};
use quinn::{RecvStream, SendStream};
use std::path::{Path, PathBuf};
use std::time::Duration;
use tokio::sync::mpsc;
use tokio::time::{interval, timeout, MissedTickBehavior};

/// Opt-in timing markers for the sequential loopback probe only. Never emit
/// input, grant identifiers, peer details, file paths or any wire data.
#[doc(hidden)]
pub fn trace_move(stage: &'static str) {
    static ENABLED: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    if *ENABLED.get_or_init(|| std::env::var("CROSSDEVICE_TRACE_MOVE").as_deref() == Ok("1")) {
        let us = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_micros();
        eprintln!("move_us {stage} {us}");
    }
}

const LIVENESS: Duration = Duration::from_millis(DISCONNECTED_THRESHOLD_MS);
const PULSE: Duration = Duration::from_millis(200);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Role {
    Controller,
    Receiver,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Phase {
    Local,
    Pending,
    Remote,
    Returning,
    Suspended,
}

#[derive(Debug)]
pub enum Command {
    Handoff,
    Edge,
    Map(Selection),
    Unmap(u64),
    Border(Side, [u16; 2]),
    PreviewPosition(u64, [u16; 2]),
    Accept(u64),
    Reject(u64),
    Return,
    Take,
    Suspend,
    Resume,
    Locked(bool),
    Permission(bool),
    Fullscreen(bool),
    Drag(bool),
    Input(InputEvent),
    File(PathBuf),
    Quit,
}

#[derive(Debug)]
pub enum Notice {
    State(Phase, u64),
    Screens(Vec<Display>, String),
    Mapped(u64, Option<Side>, Option<preview::Preview>),
    Input(InputEvent),
    Ignored(&'static str),
    FileSupport(bool),
    File {
        sent: bool,
        path: PathBuf,
        bytes: u64,
    },
    FileError(String),
    DropTargetReady,
}

#[derive(Debug, thiserror::Error)]
pub enum InputError {
    #[error(transparent)]
    Transport(#[from] TransportError),
    #[error("input session timed out")]
    Timeout,
    #[error("unexpected input protocol message")]
    Protocol,
    #[error("peer trust was revoked")]
    Revoked,
    #[error("input destination: {0}")]
    Destination(#[from] std::io::Error),
}

type Result<T> = std::result::Result<T, InputError>;

struct Routing {
    machine: OwnershipMachine,
    role: Role,
    local: String,
    peer: String,
    serial: u64,
    locked: bool,
    interrupted: bool,
    denied: bool,
    placement: Option<Placement>,
    pointer: Option<preview::PointerMap>,
    preview_open: bool,
}

impl Routing {
    fn new(role: Role, local: String, peer: String) -> Self {
        Self {
            machine: OwnershipMachine::new(local.clone()),
            local,
            peer,
            role,
            serial: 0,
            locked: false,
            interrupted: false,
            denied: false,
            placement: None,
            pointer: None,
            preview_open: false,
        }
    }

    fn phase(&self) -> Phase {
        match self.machine.current_state() {
            OwnershipState::LocalOwned => Phase::Local,
            OwnershipState::HandoffOut { .. } => Phase::Pending,
            OwnershipState::RemoteOwned { .. } => Phase::Remote,
            OwnershipState::HandoffBack { .. } => Phase::Returning,
            OwnershipState::Suspended { .. } => Phase::Suspended,
        }
    }

    fn take(&mut self) {
        self.pointer = None;
        self.preview_open = false;
        self.machine.on_event(Event::LocalInputAvailable {
            device_id: self.local.clone(),
        });
    }

    fn accepted(&mut self) {
        self.machine.on_event(Event::TargetAccepted {
            target_device: self.peer.clone(),
        });
    }

    fn rejected(&mut self) {
        self.pointer = None;
        self.preview_open = false;
        self.machine.on_event(Event::TargetRejected {
            target_device: self.peer.clone(),
        });
    }

    fn release_frame(&self) -> Frame {
        match self.role {
            Role::Controller => Frame::Release(self.serial),
            Role::Receiver => Frame::Released(self.serial),
        }
    }

    fn expire(&mut self, now: Instant) -> Option<Frame> {
        let phase = self.phase();
        if self.machine.check_timeouts(now).is_empty() {
            return None;
        }
        // A missing return acknowledgement must never restart forwarding.
        self.take();
        Some(match (self.role, phase) {
            (Role::Receiver, Phase::Pending) => Frame::Rejected(self.serial),
            _ => self.release_frame(),
        })
    }

    fn command(&mut self, cmd: Command) -> std::result::Result<Option<Frame>, &'static str> {
        use Command as C;
        let phase = self.phase();
        let frame = match cmd {
            C::Border(side, position) if self.role == Role::Controller && phase == Phase::Local => {
                let pointer = self
                    .placement
                    .as_ref()
                    .and_then(|p| p.pointer_map(side, position))
                    .ok_or("edge outside active mapping")?;
                let offer = self.command(C::Edge)?;
                self.pointer = Some(pointer);
                self.preview_open = true;
                return Ok(offer);
            }
            C::Handoff | C::Edge if self.role == Role::Controller && phase == Phase::Local => {
                let target = self.peer.clone();
                let event = if matches!(cmd, C::Edge) {
                    Event::CrossEdgeTraversal {
                        target_device: target,
                    }
                } else {
                    Event::ReleaseOwnership {
                        to_device: Some(target),
                    }
                };
                self.machine.on_event(event);
                if self.phase() != Phase::Pending {
                    return Err("edge crossing blocked");
                }
                self.pointer = None;
                self.preview_open = false;
                self.serial += 1;
                Frame::Offer(self.serial)
            }
            C::PreviewPosition(serial, position)
                if self.role == Role::Controller
                    && serial == self.serial
                    && matches!(phase, Phase::Pending | Phase::Remote)
                    && self.preview_open
                    && self.pointer.is_some() =>
            {
                let side = self
                    .pointer
                    .map(|map| map.side)
                    .ok_or("edge mapping expired")?;
                let pointer = self
                    .placement
                    .as_ref()
                    .and_then(|placement| placement.pointer_map(side, position));
                // Keep the last valid landing point in a dead zone, but anchor
                // subsequent movement at the latest physical pad position.
                let Some(pointer) = pointer else {
                    if let Some(map) = self.pointer.as_mut() {
                        map.start = position;
                    }
                    return Ok(None);
                };
                self.pointer = Some(pointer);
                if phase == Phase::Pending {
                    return Ok(None);
                }
                Frame::Input {
                    serial,
                    event: pointer.moved(position[0], position[1]),
                }
            }
            C::Accept(id) | C::Reject(id)
                if self.role == Role::Receiver && phase == Phase::Pending && id == self.serial =>
            {
                if matches!(cmd, C::Accept(_)) {
                    self.accepted();
                    Frame::Granted(id)
                } else {
                    self.rejected();
                    Frame::Rejected(id)
                }
            }
            C::Input(event) if self.role == Role::Controller && phase == Phase::Remote => {
                if !event.is_valid() {
                    return Err("invalid input");
                }
                let event = match (self.pointer.as_mut(), event) {
                    (Some(map), InputEvent::Move { x, y }) => map.advance(x, y),
                    (_, event) => event,
                };
                // A regular input closes the small window that accepts
                // previews still queued before the grant. A later preview
                // must not rewrite the landing map and make the pointer jump.
                self.preview_open = false;
                Frame::Input {
                    serial: self.serial,
                    event,
                }
            }
            C::Return if self.role == Role::Controller && phase == Phase::Remote => {
                self.machine.on_event(Event::ReturnShortcutPressed {
                    from_device: self.peer.clone(),
                });
                Frame::Release(self.serial)
            }
            C::Take if matches!(phase, Phase::Pending | Phase::Remote | Phase::Returning) => {
                self.take();
                self.release_frame()
            }
            C::Suspend | C::Resume | C::Locked(_) | C::Permission(_) => {
                // Unlock must never restore a missing permission, or vice versa.
                let event = match cmd {
                    C::Suspend | C::Resume => {
                        self.interrupted = matches!(cmd, C::Suspend);
                        Event::SystemInterrupt
                    }
                    C::Locked(value) => {
                        self.locked = value;
                        Event::LockScreenTriggered
                    }
                    C::Permission(allowed) => {
                        self.denied = !allowed;
                        Event::PermissionsLost
                    }
                    _ => unreachable!(),
                };
                if !self.locked && !self.interrupted && !self.denied {
                    self.machine.on_event(Event::ScreenUnlocked);
                    return Ok(None);
                }
                self.pointer = None;
                self.machine.on_event(event);
                return Ok(
                    matches!(phase, Phase::Pending | Phase::Remote | Phase::Returning)
                        .then(|| self.release_frame()),
                );
            }
            C::Fullscreen(on) => {
                self.machine.on_event(if on {
                    Event::FullscreenActivated { is_local: true }
                } else {
                    Event::FullscreenDeactivated
                });
                return Ok(None);
            }
            C::Drag(on) => {
                self.machine.on_event(if on {
                    Event::FileDragStarted {
                        cursor_device: self.local.clone(),
                    }
                } else {
                    Event::FileDragCancelled
                });
                if on {
                    self.machine.on_event(Event::HoverDetected {
                        hovered_device: self.peer.clone(),
                    });
                }
                return Ok(None);
            }
            _ => return Err("command unavailable in the current state"),
        };
        Ok(Some(frame))
    }

    fn incoming(
        &mut self,
        frame: Frame,
        notify: &mut impl FnMut(Notice) -> std::io::Result<()>,
    ) -> Result<Option<Frame>> {
        let phase = self.phase();
        let reply = match (self.role, frame) {
            (Role::Receiver, Frame::Offer(id)) if id > self.serial => {
                if !matches!(phase, Phase::Local | Phase::Suspended) {
                    return Err(InputError::Protocol);
                }
                self.serial = id;
                if phase == Phase::Suspended {
                    return Ok(Some(Frame::Rejected(id)));
                }
                self.machine.on_event(Event::ReleaseOwnership {
                    to_device: Some(self.peer.clone()),
                });
                None
            }
            (Role::Controller, Frame::Granted(id))
                if id == self.serial && phase == Phase::Pending =>
            {
                self.accepted();
                self.pointer.map(|map| Frame::Input {
                    serial: id,
                    event: map.first(),
                })
            }
            (Role::Controller, Frame::Rejected(id))
                if id == self.serial && phase == Phase::Pending =>
            {
                self.rejected();
                None
            }
            (Role::Receiver, Frame::Release(id)) if id == self.serial => {
                self.take();
                Some(Frame::Released(id))
            }
            (Role::Controller, Frame::Released(id)) if id == self.serial => {
                if phase == Phase::Returning {
                    self.machine.on_event(Event::OwnershipReturned {
                        from_device: self.peer.clone(),
                    });
                } else {
                    self.take();
                }
                None
            }
            (Role::Receiver, Frame::Input { serial, event })
                if serial == self.serial && phase == Phase::Remote =>
            {
                if !event.is_valid() {
                    return Err(InputError::Protocol);
                }
                notify(Notice::Input(event))?;
                None
            }
            // The peer can already have written input or a reply when we take back or time out.
            (Role::Receiver, Frame::Input { serial, .. } | Frame::Release(serial))
            | (
                Role::Controller,
                Frame::Granted(serial) | Frame::Rejected(serial) | Frame::Released(serial),
            ) if serial <= self.serial => None,
            (_, Frame::Heartbeat) => None,
            _ => return Err(InputError::Protocol),
        };
        Ok(reply)
    }
}

async fn send_frame(send: &mut SendStream, frame: &Frame) -> Result<()> {
    let moving = matches!(
        frame,
        Frame::Input {
            event: InputEvent::Move { .. },
            ..
        }
    );
    if moving {
        trace_move("write");
    }
    timeout(LIVENESS, write_frame(send, frame))
        .await
        .map_err(|_| InputError::Timeout)??;
    if moving {
        trace_move("queued");
    }
    Ok(())
}

async fn negotiate(
    session: &TrustedConnection,
    role: Role,
    inbox: bool,
    local: Option<Vec<Display>>,
    node: &NetworkNode,
) -> Result<(SendStream, RecvStream, bool, Option<Exchange>)> {
    if local
        .as_deref()
        .is_some_and(|d| !preview::valid_snapshot(d))
    {
        return Err(InputError::Protocol);
    }

    let hello = Frame::Hello {
        version: COLLAB_VERSION,
        screens_v1: local.is_some(),
    };
    let (mut send, mut recv, peer_inbox, enabled) = match role {
        Role::Controller => {
            let (mut send, mut recv) = session
                .connection
                .open_bi()
                .await
                .map_err(TransportError::from)?;
            write_frame(&mut send, &hello).await?;
            let Frame::Ready { inbox, screens_v1 } = read_frame::<Frame>(&mut recv).await? else {
                return Err(InputError::Protocol);
            };
            (send, recv, inbox, screens_v1 && local.is_some())
        }
        Role::Receiver => {
            let (mut send, mut recv) = session
                .connection
                .accept_bi()
                .await
                .map_err(TransportError::from)?;
            let Frame::Hello {
                version: COLLAB_VERSION,
                screens_v1,
            } = read_frame::<Frame>(&mut recv).await?
            else {
                return Err(InputError::Protocol);
            };
            let screens_v1 = screens_v1 && local.is_some();
            write_frame(&mut send, &Frame::Ready { inbox, screens_v1 }).await?;
            (send, recv, false, screens_v1)
        }
    };
    // The session can also carry a large attachment. Schedule control frames
    // ahead of queued file data in both directions.
    send.set_priority(1).map_err(TransportError::from)?;
    // Older peers silently ignore the optional hello field. Never send geometry
    // before the positive reply, even when our local user opted in.
    let exchange = if let Some(displays) = local.filter(|_| enabled) {
        if !node.is_peer_trusted(&session.peer_fingerprint) {
            return Err(InputError::Revoked);
        }
        write_frame(&mut send, &Frame::ScreensV1(displays.clone())).await?;
        let Frame::ScreensV1(remote) = read_frame::<Frame>(&mut recv).await? else {
            return Err(InputError::Protocol);
        };
        if !node.is_peer_trusted(&session.peer_fingerprint) {
            return Err(InputError::Revoked);
        }
        Some(Exchange::new(displays, remote).ok_or(InputError::Protocol)?)
    } else {
        None
    };
    Ok((send, recv, peer_inbox, exchange))
}

async fn next_frame(
    mut recv: RecvStream,
) -> (RecvStream, std::result::Result<Frame, TransportError>) {
    let frame = read_frame(&mut recv).await;
    (recv, frame)
}

/// Only collapse consecutive absolute moves already waiting for this grant.
/// Never wait for a batch or read past a key, button, or session boundary.
async fn next_command(
    commands: &mut mpsc::Receiver<Command>,
    deferred: &mut Option<Command>,
    active: bool,
    pointer: &mut Option<preview::PointerMap>,
) -> Option<Command> {
    use Command as C;
    let first = match deferred.take() {
        Some(cmd) => cmd,
        None => commands.recv().await?,
    };
    if !active {
        return Some(first);
    }
    let C::Input(InputEvent::Move { mut x, mut y }) = first else {
        return Some(first);
    };
    // A continuously refilled pipe must still yield to incoming revocation,
    // heartbeats and the trust check after at most one channel capacity.
    for _ in 1..commands.max_capacity().min(32) {
        match commands.try_recv() {
            Ok(C::Input(InputEvent::Move { x: u, y: v })) => {
                // Moving through the center can re-anchor either axis. Keep
                // that trajectory even when the network sees only its end.
                if let Some(map) = pointer {
                    map.advance(x, y);
                }
                (x, y) = (u, v);
            }
            Ok(
                stop @ (C::Take
                | C::Return
                | C::Quit
                | C::Suspend
                | C::Locked(true)
                | C::Permission(false)
                | C::Unmap(_)),
            ) => return Some(stop),
            Ok(cmd) => {
                *deferred = Some(cmd);
                break;
            }
            Err(_) => break,
        }
    }
    Some(C::Input(InputEvent::Move { x, y }))
}

/// Run until either user quits, the peer disappears, or trust is revoked.
/// Every exit publishes the final local routing state, including I/O errors.
pub async fn run_session(
    node: &NetworkNode,
    session: &TrustedConnection,
    role: Role,
    inbox: Option<&Path>,
    local: Option<Vec<Display>>,
    mut commands: mpsc::Receiver<Command>,
    mut notify: impl FnMut(Notice) -> std::io::Result<()>,
) -> Result<()> {
    let requested = local.is_some();
    let (mut send, recv, peer_inbox, exchange) = timeout(
        Duration::from_secs(10),
        negotiate(session, role, inbox.is_some(), local, node),
    )
    .await
    .map_err(|_| InputError::Timeout)??;
    let mut routing = Routing::new(role, node.fingerprint(), session.peer_fingerprint.clone());
    let mut pulse = interval(PULSE);
    pulse.set_missed_tick_behavior(MissedTickBehavior::Skip);
    let mut last_seen = Instant::now();
    // The timer may lose select! to a buffered heartbeat, approval or local
    // command after a scheduler stall. Check before refreshing the timestamp.
    let check_liveness = |last: Instant| {
        if last.elapsed() >= LIVENESS {
            Err(InputError::Timeout)
        } else {
            Ok(())
        }
    };
    let mut deferred = None;
    let mut ending = false;
    let mut reported = (Phase::Local, 0);
    notify(Notice::State(reported.0, 0))?;
    notify(Notice::FileSupport(peer_inbox))?;
    if let Some(e) = &exchange {
        notify(Notice::Screens(e.remote.clone(), e.revision.clone()))?;
    } else if requested {
        notify(Notice::Screens(vec![], String::new()))?;
    }
    let mut sending = tokio::task::JoinSet::new();
    let receive_file = || crate::transfer::receive_in_session(node, session, inbox);
    let mut receiving = Box::pin(receive_file());
    // Keep half-read frames alive across timer ticks and local commands.
    let mut incoming = Box::pin(next_frame(recv));
    let result = async {
        loop {
            let update = tokio::select! {
                received = &mut receiving, if !ending && inbox.is_some() && session.connection.close_reason().is_none() => {
                    match received {
                        Ok((path, bytes)) => notify(Notice::File { sent: false, path, bytes })?,
                        Err(error) => notify(Notice::FileError(error.to_string()))?,
                    }
                    receiving.as_mut().set(receive_file());
                    None
                }
                Some(result) = sending.join_next(), if !sending.is_empty() => {
                    let (path, transfer) = result.map_err(std::io::Error::other)?;
                    match transfer {
                        Ok(bytes) => notify(Notice::File { sent: true, path, bytes })?,
                        Err(error) => notify(Notice::FileError(format!("{error}")))?,
                    }
                    None
                }
                _ = pulse.tick() => {
                    check_liveness(last_seen)?;
                    if !node.is_peer_trusted(&session.peer_fingerprint) { return Err(InputError::Revoked); }
                    if routing.machine.take_ready_drop_target(Instant::now()).is_some() { notify(Notice::DropTargetReady)?; }
                    if ending { None } else { Some(routing.expire(Instant::now()).unwrap_or(Frame::Heartbeat)) }
                }
                (recv, message) = &mut incoming => {
                    let frame = message?;
                    let moving = matches!(&frame, Frame::Input{event:InputEvent::Move{..}, ..});
                    if moving { trace_move("read"); }
                    if matches!(frame, Frame::Input{..}|Frame::Granted(_)|Frame::Offer(_)) && !node.is_peer_trusted(&session.peer_fingerprint) {
                        return Err(InputError::Revoked);
                    }
                    if !ending {
                        check_liveness(last_seen)?;
                        last_seen = Instant::now();
                    }
                    incoming.as_mut().set(next_frame(recv));
                    if frame == Frame::End {
                        if !ending {
                            send_frame(&mut send, &Frame::End).await?;
                            send.finish().map_err(TransportError::from)?;
                            let _ = timeout(LIVENESS, session.connection.closed()).await;
                        } else {
                            // The peer may have initiated shutdown independently.
                            // Its End alone does not acknowledge ours. Keep QUIC
                            // alive long enough to deliver our final stream bytes.
                            let _ = timeout(LIVENESS, send.stopped()).await;
                        }
                        break;
                    }
                    if ending { None } else {
                        if let Some(expired) = routing.expire(last_seen) { send_frame(&mut send, &expired).await?; }
                        let reply = routing.incoming(frame, &mut notify)?;
                        if moving { trace_move("routed"); }
                        reply
                    }
                }
                command = next_command(
                    &mut commands, &mut deferred,
                    role == Role::Controller && routing.phase() == Phase::Remote,
                    &mut routing.pointer,
                ), if !ending => {
                    if matches!(command, Some(Command::Input(InputEvent::Move { .. }))) { trace_move("dispatch"); }
                    check_liveness(last_seen)?;
                    if let Some(expired) = routing.expire(Instant::now()) { send_frame(&mut send, &expired).await?; }
                    if command.is_some() && !node.is_peer_trusted(&session.peer_fingerprint) {
                        return Err(InputError::Revoked);
                    }
                    match command {
                        Some(Command::Map(selection)) if routing.phase()==Phase::Local => {
                            let placement = exchange.as_ref().and_then(|e| e.select(&selection));
                            let preview = placement.as_ref().and_then(Placement::preview);
                            routing.placement = placement.filter(|_| preview.as_ref().is_some_and(|p| p.usable.is_some()) && role==Role::Controller);
                            notify(Notice::Mapped(selection.request,routing.placement.as_ref().map(|p| p.side),preview))?;
                            None
                        }
                        // A focus loss may race the very first state notification, or
                        // follow a border outside the overlap. Acknowledge even a no-op
                        // so the local UI can safely finish withdrawing the request.
                        Some(Command::Take) if routing.phase() == Phase::Local => {
                            notify(Notice::State(Phase::Local, routing.serial))?;
                            None
                        }
                        Some(Command::Unmap(request)) => {
                            routing.placement = None;
                            routing.pointer = None;
                            notify(Notice::Mapped(request,None,None))?;
                            routing.command(Command::Take).unwrap_or(None)
                        }
                        Some(Command::File(path)) => {
                            if !peer_inbox {
                                notify(Notice::Ignored("the peer has no file inbox"))?;
                            } else if !sending.is_empty() {
                                notify(Notice::Ignored("another file is being sent"))?;
                            } else {
                                let peer = session.clone();
                                sending.spawn(async move {
                                    let result = crate::transfer::send_file(&peer, &path).await;
                                    (path, result)
                                });
                            }
                            None
                        }
                        None | Some(Command::Quit) => {
                            ending = true;
                            routing.take();
                            send_frame(&mut send, &Frame::End).await?;
                            send.finish().map_err(TransportError::from)?;
                            None
                        }
                        Some(cmd) => match routing.command(cmd) {
                            Ok(update) => update,
                            Err(reason) => { notify(Notice::Ignored(reason))?; None }
                        },
                    }
                }
            };
            if let Some(frame) = update { send_frame(&mut send, &frame).await?; }
            let phase = routing.phase();
            if phase == Phase::Suspended && routing.placement.take().is_some() {
                notify(Notice::Mapped(0, None, None))?;
            }
            if (phase, routing.serial) != reported {
                reported = (phase, routing.serial);
                notify(Notice::State(phase, routing.serial))?;
            }
        }
        Ok(())
    }.await;
    session
        .connection
        .close(0u32.into(), b"input session ended");
    if reported.0 != Phase::Local {
        notify(Notice::State(Phase::Local, routing.serial))?;
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use preview::PointerMap;

    #[tokio::test]
    async fn burst_keeps_landing_reanchor_and_click_order_then_prioritizes_take() {
        let (tx, mut rx) = mpsc::channel(32);
        let mut deferred = None;
        let mut pointer = Some(PointerMap {
            start: [0, 0],
            entry: [32768, 32768],
            side: Side::Right,
        });
        let movement = |x| Command::Input(InputEvent::Move { x, y: x });
        for cmd in [
            movement(32768),
            movement(0),
            Command::Input(InputEvent::Click(Button::Left)),
            movement(10),
            movement(20),
            Command::Take,
            movement(30),
            movement(40),
        ] {
            tx.try_send(cmd).unwrap();
        }
        let last = next_command(&mut rx, &mut deferred, true, &mut pointer).await;
        assert!(matches!(
            last,
            Some(Command::Input(InputEvent::Move { x: 0, y: 0 }))
        ));
        assert_eq!(
            pointer.unwrap().moved(0, 0),
            InputEvent::Move { x: 65535, y: 0 }
        );
        assert!(matches!(
            next_command(&mut rx, &mut deferred, true, &mut pointer).await,
            Some(Command::Input(InputEvent::Click(Button::Left)))
        ));
        assert!(matches!(
            next_command(&mut rx, &mut deferred, true, &mut pointer).await,
            Some(Command::Take)
        ));
        assert!(matches!(
            next_command(&mut rx, &mut deferred, false, &mut pointer).await,
            Some(Command::Input(InputEvent::Move { x: 30, .. }))
        ));
    }

    #[test]
    fn expired_grant_and_return_cannot_restart_input() {
        let mut state = Routing::new(Role::Controller, "local".into(), "peer".into());
        assert_eq!(state.command(Command::Handoff), Ok(Some(Frame::Offer(1))));
        let later = || Instant::now() + Duration::from_secs(8);
        assert_eq!(state.expire(later()), Some(Frame::Release(1)));
        let mut no_input = |_| panic!("unexpected input");
        state.incoming(Frame::Granted(1), &mut no_input).unwrap();
        assert_eq!(state.phase(), Phase::Local);
        assert_eq!(state.command(Command::Handoff), Ok(Some(Frame::Offer(2))));
        state.incoming(Frame::Granted(1), &mut no_input).unwrap();
        assert_eq!(state.phase(), Phase::Pending);
        state.incoming(Frame::Granted(2), &mut no_input).unwrap();
        assert_eq!(state.command(Command::Return), Ok(Some(Frame::Release(2))));
        assert_eq!(state.expire(later()), Some(Frame::Release(2)));
        assert_eq!(state.phase(), Phase::Local);
    }

    #[test]
    fn edge_position_moves_during_approval_and_late_updates_remain_serial_bound() {
        let mut state = Routing::new(Role::Controller, "local".into(), "peer".into());
        state.command(Command::Handoff).unwrap();
        state.serial = 1;
        let map = PointerMap {
            start: [0, 32767],
            entry: [65534, 24576],
            side: Side::Left,
        };
        state.pointer = Some(map);
        state.preview_open = true;
        let display = preview::Display {
            x: 0,
            y: 0,
            width: 1440,
            height: 900,
            pixels_w: Some(2880),
            pixels_h: Some(1800),
            scale: 2.,
            mm_w: Some(320.),
            mm_h: Some(200.),
            rotation: Some(0),
        };
        state.placement = Some(Placement {
            source: display.clone(),
            target: Some(display),
            side: Side::Left,
            dead: 0,
            offset: 0,
            position: 50,
        });

        let moved_during_approval = [0, 50000];
        assert_eq!(
            state.command(Command::PreviewPosition(1, moved_during_approval)),
            Ok(None)
        );
        let updated = state.pointer.expect("updated mapping");
        assert_eq!(updated.moved(0, 50000), updated.first());
        let expected_first = state.pointer.expect("mapping").first();
        let mut no_input = |_| panic!("unexpected receiver input");
        let Some(Frame::Input {
            serial: 1,
            event: InputEvent::Move { x, y },
        }) = state.incoming(Frame::Granted(1), &mut no_input).unwrap()
        else {
            panic!("grant must place the pointer at its latest approved position");
        };
        assert_eq!(InputEvent::Move { x, y }, expected_first);
        assert_ne!(expected_first, map.first());

        assert_eq!(
            state.command(Command::PreviewPosition(0, [0, 65535])),
            Err("command unavailable in the current state")
        );
        let late_position = [1000, 52000];
        assert_eq!(
            state.command(Command::PreviewPosition(1, late_position)),
            Ok(Some(Frame::Input {
                serial: 1,
                event: state
                    .pointer
                    .expect("mapping")
                    .moved(late_position[0], late_position[1]),
            }))
        );
        assert_eq!(state.command(Command::Take), Ok(Some(Frame::Release(1))));
        assert_eq!(
            state.command(Command::PreviewPosition(1, [0, 60000])),
            Err("command unavailable in the current state")
        );
    }

    #[test]
    fn pending_corner_motion_keeps_entry_without_a_jump_on_grant() {
        let display = preview::Display {
            x: -1440,
            y: -200,
            width: 1440,
            height: 900,
            pixels_w: Some(2880),
            pixels_h: Some(1800),
            scale: 2.,
            mm_w: Some(320.),
            mm_h: Some(200.),
            rotation: None,
        };
        let mut state = Routing::new(Role::Controller, "local".into(), "peer".into());
        for side in [Side::Left, Side::Top, Side::Right, Side::Bottom] {
            let pos = |n, t| if side.is_vertical() { [n, t] } else { [t, n] };
            let edge = if matches!(side, Side::Left | Side::Top) {
                0
            } else {
                u16::MAX
            };
            state.placement = Some(Placement {
                source: display.clone(),
                target: Some(display.clone()),
                side,
                dead: 10,
                offset: 0,
                position: 50,
            });
            for last in [pos(edge, 0), pos(edge, 65535), pos(edge ^ 65534, 32768)] {
                let start = pos(edge, 32768);
                state.command(Command::Border(side, start)).unwrap();
                let id = state.serial;
                let entry = state.pointer.unwrap().first();
                state.command(Command::PreviewPosition(id, last)).unwrap();
                let frame = |event| Some(Frame::Input { serial: id, event });
                assert_eq!(
                    state
                        .incoming(Frame::Granted(id), &mut |_| panic!())
                        .unwrap(),
                    frame(entry.clone())
                );
                let motion = |[x, y]: [u16; 2]| Command::Input(InputEvent::Move { x, y });
                assert_eq!(
                    state.command(motion(last)).unwrap(),
                    frame(entry.clone()),
                    "{side:?} {last:?}"
                );
                let Some(Frame::Input {
                    event: InputEvent::Move { x, y },
                    ..
                }) = state.command(motion(last.map(|v| v ^ 1))).unwrap()
                else {
                    panic!()
                };
                let InputEvent::Move { x: ex, y: ey } = entry else {
                    panic!()
                };
                assert!(
                    x.abs_diff(ex) <= 2 && y.abs_diff(ey) <= 2,
                    "{side:?}: {ex},{ey} -> {x},{y}"
                );
                // A grant in a corner leaves too little travel on one side.
                // Moving back through the middle should recover both ends
                // without a new grant, including a fast diagonal reversal.
                let mut prev = (last.map(|v| v ^ 1), [x, y]);
                for v in [32767, 32768, 32767, 32768, 65535, 0, 65535, 0] {
                    let input = pos(v, v);
                    let Some(Frame::Input {
                        event: InputEvent::Move { x, y },
                        ..
                    }) = state.command(motion(input)).unwrap()
                    else {
                        panic!()
                    };
                    let output = [x, y];
                    for i in 0..2 {
                        assert!(
                            output[i].abs_diff(prev.1[i])
                                <= input[i].abs_diff(prev.0[i]).saturating_mul(2)
                        );
                    }
                    if v == 0 || v == u16::MAX {
                        assert_eq!(output, pos(!v, v), "{side:?}, grant at {last:?}");
                    }
                    prev = (input, output);
                }
                assert!(state.command(Command::PreviewPosition(id, start)).is_err());
                state.command(Command::Take).unwrap();
            }
        }
    }

    #[test]
    fn pending_preview_can_leave_and_reenter_an_edge_dead_zone() {
        let mut state = Routing::new(Role::Controller, "local".into(), "peer".into());
        state.command(Command::Handoff).unwrap();
        state.serial = 1;
        let display = preview::Display {
            x: 0,
            y: 0,
            width: 1440,
            height: 900,
            pixels_w: Some(2880),
            pixels_h: Some(1800),
            scale: 2.,
            mm_w: Some(320.),
            mm_h: Some(200.),
            rotation: Some(0),
        };
        let placement = Placement {
            source: display.clone(),
            target: Some(display),
            side: Side::Left,
            dead: 40,
            offset: 0,
            position: 50,
        };
        state.pointer = placement.pointer_map(Side::Left, [0, 32768]);
        state.preview_open = true;
        state.placement = Some(placement);
        let initial = state.pointer.expect("initial active edge position").first();

        // The top edge is within the configured dead zone. It must not erase
        // the last valid landing point or prevent a later re-entry update.
        assert_eq!(state.command(Command::PreviewPosition(1, [0, 0])), Ok(None));
        assert_eq!(state.pointer.expect("last valid map").first(), initial);
        assert_eq!(
            state.command(Command::PreviewPosition(1, [0, 36000])),
            Ok(None)
        );
        assert_ne!(state.pointer.expect("re-entered map").first(), initial);
    }
}
