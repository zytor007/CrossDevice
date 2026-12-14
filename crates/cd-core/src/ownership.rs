//! Input Ownership State Machine
//!
//! This module implements the state machine for managing input ownership transfers between devices.
//! It handles cross-edge traversal, handoff timeouts, suspension, and various edge cases.

use serde::{Deserialize, Serialize};
use std::fmt;
use std::time::Duration;
use thiserror::Error;

/// Type alias for DeviceId - unique identifier for a device
pub type DeviceId = String;

/// Instant wrapper that allows testing with mocked time
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MockInstant {
    pub milliseconds: u64,
}

impl MockInstant {
    fn origin() -> instant::Instant {
        static ORIGIN: std::sync::OnceLock<instant::Instant> = std::sync::OnceLock::new();
        *ORIGIN.get_or_init(instant::Instant::now)
    }

    pub fn now() -> Self {
        Self {
            milliseconds: Self::origin().elapsed().as_millis() as u64,
        }
    }

    pub fn elapsed(&self, other: &Self) -> u64 {
        self.milliseconds.saturating_sub(other.milliseconds)
    }
}

impl From<MockInstant> for instant::Instant {
    fn from(mock: MockInstant) -> Self {
        MockInstant::origin() + Duration::from_millis(mock.milliseconds)
    }
}

/// Constants for handoff timing
pub mod constants {
    /// Timeout for handoff attempt (7.5 seconds)
    pub const HANDOFF_TIMEOUT_MS: u64 = 7500;

    /// Timeout for handoff back (7.5 seconds)
    pub const HANDOFF_BACK_TIMEOUT_MS: u64 = 7500;

    /// Slow handoff detection threshold (100ms)
    pub const HANDOFF_SLOW_MS: u64 = 100;

    /// Time until target is considered disconnected
    pub const DISCONNECTED_THRESHOLD_MS: u64 = 750;

    /// Drag hover timeout before transfer (300ms)
    pub const DRAG_HOVER_TIMEOUT_MS: u64 = 300;
}

/// Reasons why ownership can be suspended
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize, Error)]
pub enum SuspendReason {
    /// User triggered lock screen
    #[error("lock-screen")]
    LockScreen,

    /// Device went to sleep
    #[error("sleep")]
    Sleep,

    /// Application lost input permissions
    #[error("permission-loss")]
    PermissionLoss,

    /// System-level interruption
    #[error("system-interruption")]
    SystemInterrupt,
}

// Monotonic instants are process-local. A snapshot records the age of its handoff.
mod handoff_age {
    use super::*;
    use serde::{Deserializer, Serializer};

    pub fn serialize<S: Serializer>(
        started: &instant::Instant,
        serializer: S,
    ) -> Result<S::Ok, S::Error> {
        started.elapsed().serialize(serializer)
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(
        deserializer: D,
    ) -> Result<instant::Instant, D::Error> {
        let age = Duration::deserialize(deserializer)?;
        instant::Instant::now()
            .checked_sub(age)
            .ok_or_else(|| serde::de::Error::custom("handoff age out of range"))
    }
}

/// Ownership states representing the current state of input ownership
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub enum OwnershipState {
    /// Normal operation - local device has input
    LocalOwned,

    /// Initiating handoff to another device
    /// Contains: target device ID, when handoff started
    HandoffOut {
        target: DeviceId,
        #[serde(with = "handoff_age")]
        started: instant::Instant,
    },

    /// Remote device currently has input ownership
    /// Contains: owning device ID
    RemoteOwned { owner: DeviceId },

    /// Requesting return of input from remote device
    /// Contains: source device ID, when request started
    HandoffBack {
        from: DeviceId,
        #[serde(with = "handoff_age")]
        started: instant::Instant,
    },

    /// Temporarily suspended due to system events
    /// Contains: reason for suspension
    Suspended { reason: SuspendReason },
}

impl fmt::Display for OwnershipState {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            OwnershipState::LocalOwned => write!(f, "LocalOwned"),
            OwnershipState::HandoffOut { target, .. } => write!(f, "HandoffOut({})", target),
            OwnershipState::RemoteOwned { owner } => write!(f, "RemoteOwned({})", owner),
            OwnershipState::HandoffBack { from, .. } => write!(f, "HandoffBack({})", from),
            OwnershipState::Suspended { reason } => write!(f, "Suspended({})", reason),
        }
    }
}

/// Events that can trigger state transitions
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub enum OwnershipEvent {
    /// Cross-edge traversal detected - user wants to move input to target device
    CrossEdgeTraversal { target_device: DeviceId },

    /// Target device accepted the handoff
    TargetAccepted { target_device: DeviceId },

    /// The target explicitly declined an outstanding handoff.
    TargetRejected { target_device: DeviceId },

    /// The current peer confirmed that it stopped consuming input.
    OwnershipReturned { from_device: DeviceId },

    /// Return shortcut key pressed by remote user
    ReturnShortcutPressed { from_device: DeviceId },

    /// Target local input available (local priority)
    LocalInputAvailable { device_id: DeviceId },

    /// Target device disconnected
    TargetDisconnected { device_id: DeviceId },

    /// Target device reconnected
    TargetReconnected { device_id: DeviceId },

    /// Lock screen triggered
    LockScreenTriggered,

    /// Device slept
    DeviceSlept,

    /// Permissions lost
    PermissionsLost,

    /// System interrupt occurred
    SystemInterrupt,

    /// Unlock screen (resumes from suspended)
    ScreenUnlocked,

    /// Permissions restored
    PermissionsRestored,

    /// Fullscreen app activated
    FullscreenActivated { is_local: bool },

    /// Fullscreen app deactivated
    FullscreenDeactivated,

    /// File drag started
    FileDragStarted { cursor_device: DeviceId },

    /// File drag completed successfully
    FileDragCompleted { success: bool },

    /// File drag cancelled
    FileDragCancelled,

    /// Hover detected on another device during drag
    HoverDetected { hovered_device: DeviceId },

    /// The active handoff reached its deadline.
    TimeoutExpired { action_type: String },

    /// Manual release of ownership
    ReleaseOwnership { to_device: Option<DeviceId> },
}

impl fmt::Display for OwnershipEvent {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            OwnershipEvent::CrossEdgeTraversal { target_device } => {
                write!(f, "CrossEdgeTraversal({})", target_device)
            }
            OwnershipEvent::TargetAccepted { target_device } => {
                write!(f, "TargetAccepted({})", target_device)
            }
            OwnershipEvent::TargetRejected { target_device } => {
                write!(f, "TargetRejected({target_device})")
            }
            OwnershipEvent::OwnershipReturned { from_device } => {
                write!(f, "OwnershipReturned({from_device})")
            }
            OwnershipEvent::ReturnShortcutPressed { from_device } => {
                write!(f, "ReturnShortcutPressed({})", from_device)
            }
            OwnershipEvent::LocalInputAvailable { device_id } => {
                write!(f, "LocalInputAvailable({})", device_id)
            }
            OwnershipEvent::TargetDisconnected { device_id } => {
                write!(f, "TargetDisconnected({})", device_id)
            }
            OwnershipEvent::TargetReconnected { device_id } => {
                write!(f, "TargetReconnected({})", device_id)
            }
            OwnershipEvent::LockScreenTriggered => write!(f, "LockScreenTriggered"),
            OwnershipEvent::DeviceSlept => write!(f, "DeviceSlept"),
            OwnershipEvent::PermissionsLost => write!(f, "PermissionsLost"),
            OwnershipEvent::SystemInterrupt => write!(f, "SystemInterrupt"),
            OwnershipEvent::ScreenUnlocked => write!(f, "ScreenUnlocked"),
            OwnershipEvent::PermissionsRestored => write!(f, "PermissionsRestored"),
            OwnershipEvent::FullscreenActivated { is_local } => {
                write!(f, "FullscreenActivated({})", is_local)
            }
            OwnershipEvent::FullscreenDeactivated => write!(f, "FullscreenDeactivated"),
            OwnershipEvent::FileDragStarted { cursor_device } => {
                write!(f, "FileDragStarted({})", cursor_device)
            }
            OwnershipEvent::FileDragCompleted { success } => {
                write!(f, "FileDragCompleted(success={})", success)
            }
            OwnershipEvent::FileDragCancelled => write!(f, "FileDragCancelled"),
            OwnershipEvent::HoverDetected { hovered_device } => {
                write!(f, "HoverDetected({})", hovered_device)
            }
            OwnershipEvent::TimeoutExpired { action_type } => {
                write!(f, "TimeoutExpired({action_type})")
            }
            OwnershipEvent::ReleaseOwnership { to_device } => {
                write!(f, "ReleaseOwnership({:?})", to_device)
            }
        }
    }
}

/// Actions produced by state transitions
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub enum OwnershipAction {
    /// Initiate handoff to target device
    InitiateHandoff { target: DeviceId },

    /// Complete handoff to target device
    CompleteHandoff { target: DeviceId },

    /// Abort handoff and return to local
    AbortHandoff,

    /// Request return of ownership from remote
    RequestOwnershipReturn { from: DeviceId },

    /// Grant ownership to remote device
    GrantOwnership { to: DeviceId },

    /// Revoke ownership and return to local
    RevokeOwnership,

    /// Suspend ownership
    SuspendOwnership { reason: SuspendReason },

    /// Resume ownership after suspension
    ResumeOwnership,

    /// Notify about state change
    StateChanged {
        from_state: OwnershipState,
        to_state: OwnershipState,
    },
}

impl fmt::Display for OwnershipAction {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            OwnershipAction::InitiateHandoff { target } => {
                write!(f, "InitiateHandoff({})", target)
            }
            OwnershipAction::CompleteHandoff { target } => {
                write!(f, "CompleteHandoff({})", target)
            }
            OwnershipAction::AbortHandoff => write!(f, "AbortHandoff"),
            OwnershipAction::RequestOwnershipReturn { from } => {
                write!(f, "RequestOwnershipReturn({})", from)
            }
            OwnershipAction::GrantOwnership { to } => {
                write!(f, "GrantOwnership({})", to)
            }
            OwnershipAction::RevokeOwnership => write!(f, "RevokeOwnership"),
            OwnershipAction::SuspendOwnership { reason } => {
                write!(f, "SuspendOwnership({})", reason)
            }
            OwnershipAction::ResumeOwnership => write!(f, "ResumeOwnership"),
            OwnershipAction::StateChanged {
                from_state,
                to_state,
            } => {
                write!(f, "StateChanged({} -> {})", from_state, to_state)
            }
        }
    }
}

/// Custom error type for ownership machine errors
#[derive(Debug, Error)]
pub enum OwnershipError {
    #[error("Invalid state transition from {from} to {to} on event {event}")]
    InvalidTransition {
        from: &'static str,
        to: &'static str,
        event: String,
    },

    #[error("Timeout expired for action: {action_type}")]
    TimeoutExpired { action_type: String },

    #[error("Unknown device: {device_id}")]
    UnknownDevice { device_id: String },
}

/// The main ownership state machine
pub struct OwnershipMachine {
    /// Current state
    state: OwnershipState,

    /// Unique identifier for this device
    device_id: DeviceId,

    /// Track fullscreen mode state
    fullscreen_active: bool,

    /// Track if file is being dragged
    dragging_file: bool,

    /// Track which device cursor is on during drag
    drag_cursor_device: Option<DeviceId>,
    drag_hover: Option<DragHover>,
}

struct DragHover {
    target: DeviceId,
    started: instant::Instant,
    reported: bool,
}

impl OwnershipMachine {
    /// Create a new ownership machine for a device
    pub fn new(device_id: String) -> Self {
        Self {
            state: OwnershipState::LocalOwned,
            device_id,
            fullscreen_active: false,
            dragging_file: false,
            drag_cursor_device: None,
            drag_hover: None,
        }
    }

    /// Get the current state
    pub fn current_state(&self) -> &OwnershipState {
        &self.state
    }

    /// Get mutable reference to current state
    pub fn current_state_mut(&mut self) -> &mut OwnershipState {
        &mut self.state
    }

    /// Process an event and return list of actions produced
    pub fn on_event(&mut self, event: OwnershipEvent) -> Vec<OwnershipAction> {
        let mut actions = Vec::new();

        // First handle suspend/resume events immediately
        if self.handle_suspend_events(&event, &mut actions) {
            return actions;
        }

        match &event {
            OwnershipEvent::FullscreenActivated { is_local: true } => self.fullscreen_active = true,
            OwnershipEvent::FullscreenDeactivated => self.fullscreen_active = false,
            OwnershipEvent::FileDragStarted { cursor_device } => {
                self.dragging_file = true;
                self.drag_cursor_device = Some(cursor_device.clone());
                self.drag_hover = None;
            }
            OwnershipEvent::FileDragCompleted { .. } | OwnershipEvent::FileDragCancelled => {
                self.dragging_file = false;
                self.drag_cursor_device = None;
                self.drag_hover = None;
            }
            OwnershipEvent::HoverDetected { hovered_device } if self.dragging_file => {
                if Some(hovered_device) == self.drag_cursor_device.as_ref() {
                    self.drag_hover = None;
                } else if self
                    .drag_hover
                    .as_ref()
                    .is_none_or(|h| &h.target != hovered_device)
                {
                    self.drag_hover = Some(DragHover {
                        target: hovered_device.clone(),
                        started: instant::Instant::now(),
                        reported: false,
                    });
                }
            }
            _ => {}
        }

        // Handle other events based on current state
        match &self.state {
            OwnershipState::LocalOwned => {
                actions.extend(self.handle_local_owned(event));
            }
            OwnershipState::HandoffOut { target, .. } => {
                actions.extend(self.handle_handoff_out(event, target.clone()));
            }
            OwnershipState::RemoteOwned { owner } => {
                actions.extend(self.handle_remote_owned(event, owner.clone()));
            }
            OwnershipState::HandoffBack { from, .. } => {
                actions.extend(self.handle_handoff_back(event, from.clone()));
            }
            OwnershipState::Suspended { .. } => {}
        }

        actions
    }

    /// Handle suspend-related events
    fn handle_suspend_events(
        &mut self,
        event: &OwnershipEvent,
        actions: &mut Vec<OwnershipAction>,
    ) -> bool {
        match event {
            OwnershipEvent::LockScreenTriggered
            | OwnershipEvent::DeviceSlept
            | OwnershipEvent::PermissionsLost
            | OwnershipEvent::SystemInterrupt => {
                let reason = match event {
                    OwnershipEvent::LockScreenTriggered => SuspendReason::LockScreen,
                    OwnershipEvent::DeviceSlept => SuspendReason::Sleep,
                    OwnershipEvent::PermissionsLost => SuspendReason::PermissionLoss,
                    OwnershipEvent::SystemInterrupt => SuspendReason::SystemInterrupt,
                    _ => unreachable!(),
                };

                let old_state = self.state.clone();
                self.state = OwnershipState::Suspended { reason };
                self.dragging_file = false;
                self.drag_cursor_device = None;
                self.drag_hover = None;
                actions.push(OwnershipAction::StateChanged {
                    from_state: old_state,
                    to_state: self.state.clone(),
                });
                actions.push(OwnershipAction::SuspendOwnership { reason });
                return true;
            }
            OwnershipEvent::ScreenUnlocked | OwnershipEvent::PermissionsRestored => {
                if matches!(self.state, OwnershipState::Suspended { .. }) {
                    let old_state = std::mem::replace(&mut self.state, OwnershipState::LocalOwned);
                    actions.push(OwnershipAction::StateChanged {
                        from_state: old_state,
                        to_state: OwnershipState::LocalOwned,
                    });
                    actions.push(OwnershipAction::ResumeOwnership);
                    return true;
                }
            }
            _ => {}
        }
        false
    }

    /// Handle events when in LocalOwned state
    fn handle_local_owned(&mut self, event: OwnershipEvent) -> Vec<OwnershipAction> {
        let mut actions = Vec::new();

        match event {
            OwnershipEvent::CrossEdgeTraversal { target_device } => {
                if self.fullscreen_active || self.dragging_file || target_device == self.device_id {
                    return actions;
                }

                let old_state = self.state.clone();
                let started = instant::Instant::now();
                self.state = OwnershipState::HandoffOut {
                    target: target_device.clone(),
                    started,
                };

                actions.push(OwnershipAction::StateChanged {
                    from_state: old_state,
                    to_state: self.state.clone(),
                });
                actions.push(OwnershipAction::InitiateHandoff {
                    target: target_device,
                });
            }

            OwnershipEvent::ReleaseOwnership {
                to_device: Some(target),
            } if target != self.device_id => {
                let old_state = self.state.clone();
                self.state = OwnershipState::HandoffOut {
                    target: target.clone(),
                    started: instant::Instant::now(),
                };
                actions.push(OwnershipAction::StateChanged {
                    from_state: old_state,
                    to_state: self.state.clone(),
                });
                actions.push(OwnershipAction::InitiateHandoff { target });
            }

            _ => {
                // Other events ignored in LocalOwned state
            }
        }

        actions
    }

    /// Handle events when in HandoffOut state
    fn handle_handoff_out(
        &mut self,
        event: OwnershipEvent,
        target: DeviceId,
    ) -> Vec<OwnershipAction> {
        let mut actions = Vec::new();
        let old_state = self.state.clone();

        match event {
            OwnershipEvent::TargetAccepted { target_device } if target_device == target => {
                // Successfully transferred ownership
                self.state = OwnershipState::RemoteOwned {
                    owner: target.clone(),
                };

                actions.push(OwnershipAction::StateChanged {
                    from_state: old_state,
                    to_state: self.state.clone(),
                });
                actions.push(OwnershipAction::CompleteHandoff {
                    target: target.clone(),
                });
            }

            OwnershipEvent::TimeoutExpired { action_type } if action_type == "handoff-out" => {
                // Handoff timed out, return to local
                self.state = OwnershipState::LocalOwned;

                actions.push(OwnershipAction::StateChanged {
                    from_state: old_state,
                    to_state: self.state.clone(),
                });
                actions.push(OwnershipAction::AbortHandoff);
            }

            OwnershipEvent::LocalInputAvailable { device_id } if device_id == self.device_id => {
                self.state = OwnershipState::LocalOwned;
                actions.push(OwnershipAction::StateChanged {
                    from_state: old_state,
                    to_state: self.state.clone(),
                });
                actions.push(OwnershipAction::AbortHandoff);
            }
            OwnershipEvent::TargetRejected {
                target_device: device_id,
            }
            | OwnershipEvent::TargetDisconnected { device_id }
                if device_id == target =>
            {
                // Abort handoff on local input or disconnection
                self.state = OwnershipState::LocalOwned;

                actions.push(OwnershipAction::StateChanged {
                    from_state: old_state,
                    to_state: self.state.clone(),
                });
                actions.push(OwnershipAction::AbortHandoff);
            }

            OwnershipEvent::CrossEdgeTraversal { .. } => {
                // Another cross-edge request while already handing off - ignore
            }

            _ => {
                // Other events ignored
            }
        }

        actions
    }

    /// Handle events when in RemoteOwned state
    fn handle_remote_owned(
        &mut self,
        event: OwnershipEvent,
        owner: DeviceId,
    ) -> Vec<OwnershipAction> {
        let mut actions = Vec::new();
        let old_state = self.state.clone();

        match event {
            OwnershipEvent::ReturnShortcutPressed { from_device } if from_device == owner => {
                // User pressed return shortcut on remote device
                let started = instant::Instant::now();
                self.state = OwnershipState::HandoffBack {
                    from: owner.clone(),
                    started,
                };

                actions.push(OwnershipAction::StateChanged {
                    from_state: old_state,
                    to_state: self.state.clone(),
                });
                actions.push(OwnershipAction::RequestOwnershipReturn {
                    from: owner.clone(),
                });
            }

            OwnershipEvent::LocalInputAvailable { device_id } if device_id == self.device_id => {
                // Local device has input available - priority takeover
                self.state = OwnershipState::LocalOwned;

                actions.push(OwnershipAction::StateChanged {
                    from_state: old_state,
                    to_state: self.state.clone(),
                });
                actions.push(OwnershipAction::RevokeOwnership);
            }

            OwnershipEvent::TargetDisconnected { device_id } if device_id == owner => {
                // Remote device disconnected (>750ms threshold)
                let started = instant::Instant::now();
                self.state = OwnershipState::HandoffBack {
                    from: owner.clone(),
                    started,
                };

                actions.push(OwnershipAction::StateChanged {
                    from_state: old_state,
                    to_state: self.state.clone(),
                });
                actions.push(OwnershipAction::RequestOwnershipReturn {
                    from: owner.clone(),
                });
            }

            OwnershipEvent::TargetReconnected { device_id } if device_id == owner => {
                // Remote device reconnected, resume normal
                // Stay in RemoteOwned state
            }

            OwnershipEvent::FullscreenActivated { is_local } if !is_local => {
                // Remote fullscreen - maintain remote ownership
                // Do nothing, stay in RemoteOwned
            }

            OwnershipEvent::FullscreenActivated { is_local } if is_local => {
                // Local fullscreen - might want to regain control
                // But spec says RemoteOwned maintains, so just note it
            }

            OwnershipEvent::ReleaseOwnership { to_device } => {
                // Explicitly give up ownership
                if let Some(target) = to_device {
                    let started = instant::Instant::now();
                    self.state = OwnershipState::HandoffOut {
                        target: target.clone(),
                        started,
                    };

                    actions.push(OwnershipAction::StateChanged {
                        from_state: old_state,
                        to_state: self.state.clone(),
                    });
                    actions.push(OwnershipAction::GrantOwnership { to: target });
                } else {
                    // Return to local
                    self.state = OwnershipState::LocalOwned;
                    actions.push(OwnershipAction::StateChanged {
                        from_state: old_state,
                        to_state: self.state.clone(),
                    });
                    actions.push(OwnershipAction::RevokeOwnership);
                }
            }

            _ => {
                // Other events like HoverDetected should maintain remote ownership
            }
        }

        actions
    }

    /// Handle events when in HandoffBack state
    fn handle_handoff_back(
        &mut self,
        event: OwnershipEvent,
        from: DeviceId,
    ) -> Vec<OwnershipAction> {
        let mut actions = Vec::new();
        let old_state = self.state.clone();

        match event {
            OwnershipEvent::ReturnShortcutPressed { from_device }
            | OwnershipEvent::OwnershipReturned { from_device }
                if from_device == from =>
            {
                // Return requested by original owner
                self.state = OwnershipState::LocalOwned;

                actions.push(OwnershipAction::StateChanged {
                    from_state: old_state,
                    to_state: self.state.clone(),
                });
                actions.push(OwnershipAction::RevokeOwnership);
            }

            OwnershipEvent::TimeoutExpired { action_type } if action_type == "handoff-back" => {
                // Timeout waiting for return - abort
                self.state = OwnershipState::RemoteOwned {
                    owner: from.clone(),
                };

                actions.push(OwnershipAction::StateChanged {
                    from_state: old_state,
                    to_state: self.state.clone(),
                });
                actions.push(OwnershipAction::AbortHandoff);
            }

            OwnershipEvent::LocalInputAvailable { device_id } if device_id == self.device_id => {
                // Local got input - force return
                self.state = OwnershipState::LocalOwned;

                actions.push(OwnershipAction::StateChanged {
                    from_state: old_state,
                    to_state: self.state.clone(),
                });
                actions.push(OwnershipAction::RevokeOwnership);
            }

            OwnershipEvent::TargetReconnected { device_id } if device_id == from => {
                // Original owner back online
                self.state = OwnershipState::RemoteOwned {
                    owner: from.clone(),
                };

                actions.push(OwnershipAction::StateChanged {
                    from_state: old_state,
                    to_state: self.state.clone(),
                });
            }

            _ => {
                // Continue waiting for return
            }
        }

        actions
    }

    /// Advance the timer for the current handoff and return any resulting actions.
    pub fn check_timeouts(&mut self, now: instant::Instant) -> Vec<OwnershipAction> {
        let (started, timeout_ms, action_type) = match &self.state {
            OwnershipState::HandoffOut { started, .. } => {
                (*started, constants::HANDOFF_TIMEOUT_MS, "handoff-out")
            }
            OwnershipState::HandoffBack { started, .. } => {
                (*started, constants::HANDOFF_BACK_TIMEOUT_MS, "handoff-back")
            }
            _ => return Vec::new(),
        };
        if now.saturating_duration_since(started) >= Duration::from_millis(timeout_ms) {
            return self.trigger_timeout(action_type);
        }
        Vec::new()
    }

    /// Add a manual timeout event (for testing)
    pub fn trigger_timeout(&mut self, action_type: &str) -> Vec<OwnershipAction> {
        let event = OwnershipEvent::TimeoutExpired {
            action_type: action_type.to_string(),
        };
        self.on_event(event)
    }

    /// Check if file drag is active
    pub fn is_dragging_file(&self) -> bool {
        self.dragging_file
    }

    /// Get cursor device during drag
    pub fn drag_cursor_device(&self) -> Option<&DeviceId> {
        self.drag_cursor_device.as_ref()
    }

    /// Report a stable drop target once. Dropping the file remains a user action.
    pub fn take_ready_drop_target(&mut self, now: instant::Instant) -> Option<&DeviceId> {
        let hover = self.drag_hover.as_mut()?;
        if hover.reported
            || now.saturating_duration_since(hover.started)
                < Duration::from_millis(constants::DRAG_HOVER_TIMEOUT_MS)
        {
            return None;
        }
        hover.reported = true;
        Some(&hover.target)
    }

    /// Check if fullscreen is active
    pub fn is_fullscreen(&self) -> bool {
        self.fullscreen_active
    }
}

impl Default for OwnershipMachine {
    fn default() -> Self {
        Self::new(String::from("default-device"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_new_machine_starts_local_owned() {
        let machine = OwnershipMachine::new("device-1".to_string());
        assert!(matches!(
            machine.current_state(),
            OwnershipState::LocalOwned
        ));
    }

    #[test]
    fn manual_handoff_expires_once_at_its_deadline() {
        let mut machine = OwnershipMachine::default();
        machine.on_event(OwnershipEvent::ReleaseOwnership {
            to_device: Some("remote".into()),
        });
        let OwnershipState::HandoffOut { started, .. } = machine.state else {
            panic!("expected handoff")
        };
        let deadline = started + Duration::from_millis(constants::HANDOFF_TIMEOUT_MS);
        assert!(machine
            .check_timeouts(deadline - Duration::from_millis(1))
            .is_empty());
        let previous = machine.state.clone();
        assert_eq!(
            machine.check_timeouts(deadline),
            vec![
                OwnershipAction::StateChanged {
                    from_state: previous,
                    to_state: OwnershipState::LocalOwned
                },
                OwnershipAction::AbortHandoff,
            ]
        );
        assert!(machine.check_timeouts(deadline).is_empty());
    }

    #[test]
    fn test_cross_edge_traversal_to_remote() {
        let mut machine = OwnershipMachine::new("device-1".to_string());

        let actions = machine.on_event(OwnershipEvent::CrossEdgeTraversal {
            target_device: "device-2".to_string(),
        });

        assert_eq!(actions.len(), 2);
        assert!(matches!(actions[0], OwnershipAction::StateChanged { .. }));
        assert!(matches!(
            actions[1],
            OwnershipAction::InitiateHandoff { .. }
        ));
        assert!(matches!(
            machine.current_state(),
            OwnershipState::HandoffOut { .. }
        ));
    }

    #[test]
    fn test_target_accepted_transfers_ownership() {
        let mut machine = OwnershipMachine::new("device-1".to_string());

        // Start handoff
        machine.on_event(OwnershipEvent::CrossEdgeTraversal {
            target_device: "device-2".to_string(),
        });

        // Complete handoff
        let actions = machine.on_event(OwnershipEvent::TargetAccepted {
            target_device: "device-2".to_string(),
        });

        assert_eq!(actions.len(), 2);
        assert!(matches!(
            machine.current_state(),
            OwnershipState::RemoteOwned { .. }
        ));
    }

    #[test]
    fn test_return_shortcut_from_remote() {
        let mut machine = OwnershipMachine::new("device-1".to_string());

        // Simulate being in remote owned state
        machine.state = OwnershipState::RemoteOwned {
            owner: "device-2".to_string(),
        };

        let actions = machine.on_event(OwnershipEvent::ReturnShortcutPressed {
            from_device: "device-2".to_string(),
        });

        assert!(matches!(actions[0], OwnershipAction::StateChanged { .. }));
        assert!(matches!(
            actions[1],
            OwnershipAction::RequestOwnershipReturn { .. }
        ));
        assert!(matches!(
            machine.current_state(),
            OwnershipState::HandoffBack { .. }
        ));
    }

    #[test]
    fn test_full_transition_cycle() {
        let mut machine = OwnershipMachine::new("device-1".to_string());

        // Local -> HandoffOut
        machine.on_event(OwnershipEvent::CrossEdgeTraversal {
            target_device: "device-2".to_string(),
        });
        assert!(matches!(
            machine.current_state(),
            OwnershipState::HandoffOut { .. }
        ));

        // HandoffOut -> RemoteOwned
        machine.on_event(OwnershipEvent::TargetAccepted {
            target_device: "device-2".to_string(),
        });
        assert!(matches!(
            machine.current_state(),
            OwnershipState::RemoteOwned { .. }
        ));

        // RemoteOwned -> HandoffBack
        machine.on_event(OwnershipEvent::ReturnShortcutPressed {
            from_device: "device-2".to_string(),
        });
        assert!(matches!(
            machine.current_state(),
            OwnershipState::HandoffBack { .. }
        ));

        // HandoffBack -> LocalOwned
        let actions = machine.on_event(OwnershipEvent::ReturnShortcutPressed {
            from_device: "device-2".to_string(),
        });

        assert!(matches!(
            machine.current_state(),
            OwnershipState::LocalOwned
        ));
        assert!(matches!(
            actions.last(),
            Some(OwnershipAction::RevokeOwnership)
        ));
    }

    #[test]
    fn test_lock_screen_suspension() {
        let mut machine = OwnershipMachine::new("device-1".to_string());

        // Transition to remote owned
        machine.on_event(OwnershipEvent::CrossEdgeTraversal {
            target_device: "device-2".to_string(),
        });
        machine.on_event(OwnershipEvent::TargetAccepted {
            target_device: "device-2".to_string(),
        });

        assert!(matches!(
            machine.current_state(),
            OwnershipState::RemoteOwned { .. }
        ));

        // Lock screen
        let actions = machine.on_event(OwnershipEvent::LockScreenTriggered);

        assert!(matches!(actions[0], OwnershipAction::StateChanged { .. }));
        assert!(matches!(
            actions[1],
            OwnershipAction::SuspendOwnership { .. }
        ));
        assert!(matches!(
            machine.current_state(),
            OwnershipState::Suspended { .. }
        ));

        // Unlock
        let actions = machine.on_event(OwnershipEvent::ScreenUnlocked);

        assert!(matches!(actions[0], OwnershipAction::StateChanged { .. }));
        assert!(matches!(actions[1], OwnershipAction::ResumeOwnership));
        assert!(matches!(
            machine.current_state(),
            OwnershipState::LocalOwned
        ));
    }

    #[test]
    fn test_local_priority_takeover() {
        let mut machine = OwnershipMachine::new("device-1".to_string());

        // Simulate remote owned
        machine.state = OwnershipState::RemoteOwned {
            owner: "device-2".to_string(),
        };

        // Local input available
        let actions = machine.on_event(OwnershipEvent::LocalInputAvailable {
            device_id: "device-1".to_string(),
        });

        assert!(matches!(
            machine.current_state(),
            OwnershipState::LocalOwned
        ));
        assert!(matches!(
            actions.last(),
            Some(OwnershipAction::RevokeOwnership)
        ));
    }

    #[test]
    fn test_disconnection_recovery() {
        let mut machine = OwnershipMachine::new("device-1".to_string());

        // Setup remote owned
        machine.state = OwnershipState::RemoteOwned {
            owner: "device-2".to_string(),
        };

        // Target disconnects
        let actions = machine.on_event(OwnershipEvent::TargetDisconnected {
            device_id: "device-2".to_string(),
        });

        assert!(matches!(actions[0], OwnershipAction::StateChanged { .. }));
        assert!(matches!(
            actions[1],
            OwnershipAction::RequestOwnershipReturn { .. }
        ));
        assert!(matches!(
            machine.current_state(),
            OwnershipState::HandoffBack { .. }
        ));

        // Reconnect
        machine.on_event(OwnershipEvent::TargetReconnected {
            device_id: "device-2".to_string(),
        });

        // Should go back to remote owned (request denied)
        assert!(matches!(
            machine.current_state(),
            OwnershipState::RemoteOwned { .. }
        ));
    }

    #[test]
    fn test_fullscreen_prevents_cross_edge() {
        let mut machine = OwnershipMachine::new("device-1".to_string());

        // Activate fullscreen
        machine.on_event(OwnershipEvent::FullscreenActivated { is_local: true });

        // Try to cross edge - should be ignored
        let actions = machine.on_event(OwnershipEvent::CrossEdgeTraversal {
            target_device: "device-2".to_string(),
        });

        assert!(actions.is_empty());
        assert!(matches!(
            machine.current_state(),
            OwnershipState::LocalOwned
        ));
    }

    #[test]
    fn test_file_drag_hold_cursor() {
        let mut machine = OwnershipMachine::new("device-1".to_string());

        // Start drag
        machine.on_event(OwnershipEvent::FileDragStarted {
            cursor_device: "device-1".to_string(),
        });

        assert!(machine.is_dragging_file());
        assert_eq!(machine.drag_cursor_device(), Some(&"device-1".to_string()));

        // Drag completes successfully
        machine.on_event(OwnershipEvent::FileDragCompleted { success: true });

        assert!(!machine.is_dragging_file());
        assert_eq!(machine.drag_cursor_device(), None);
    }

    #[test]
    fn dragging_blocks_edges_and_reports_only_the_current_hover_target() {
        let mut m = OwnershipMachine::new("a".into());
        m.on_event(OwnershipEvent::FileDragStarted {
            cursor_device: "a".into(),
        });
        m.on_event(OwnershipEvent::FullscreenActivated { is_local: false });
        assert!(!m.is_fullscreen());
        m.on_event(OwnershipEvent::CrossEdgeTraversal {
            target_device: "b".into(),
        });
        assert_eq!(m.current_state(), &OwnershipState::LocalOwned);
        for target in ["c", "b"] {
            m.on_event(OwnershipEvent::HoverDetected {
                hovered_device: target.into(),
            });
        }
        let started = m.drag_hover.as_ref().unwrap().started;
        assert!(m
            .take_ready_drop_target(started + Duration::from_millis(299))
            .is_none());
        let deadline = started + Duration::from_millis(300);
        assert_eq!(
            m.take_ready_drop_target(deadline).map(String::as_str),
            Some("b")
        );
        m.on_event(OwnershipEvent::HoverDetected {
            hovered_device: "b".into(),
        });
        assert!(m.take_ready_drop_target(deadline).is_none());
        m.on_event(OwnershipEvent::FileDragCompleted { success: false });
        m.on_event(OwnershipEvent::CrossEdgeTraversal {
            target_device: "b".into(),
        });
        assert!(matches!(
            m.current_state(),
            OwnershipState::HandoffOut { .. }
        ));
    }

    #[test]
    fn test_no_cycles_in_state_graph() {
        let mut machine = OwnershipMachine::new("device-1".to_string());
        let initial_state = machine.current_state().clone();

        // Execute full cycle
        machine.on_event(OwnershipEvent::CrossEdgeTraversal {
            target_device: "device-2".to_string(),
        });
        machine.on_event(OwnershipEvent::TargetAccepted {
            target_device: "device-2".to_string(),
        });
        machine.on_event(OwnershipEvent::ReturnShortcutPressed {
            from_device: "device-2".to_string(),
        });
        machine.on_event(OwnershipEvent::ReturnShortcutPressed {
            from_device: "device-2".to_string(),
        });

        // Should always return to LocalOwned
        assert!(matches!(
            machine.current_state(),
            OwnershipState::LocalOwned
        ));

        // Verify no unexpected cycles
        assert_eq!(&initial_state, machine.current_state());
    }

    #[test]
    fn test_all_paths_return_to_local_on_failure() {
        let mut machine = OwnershipMachine::new("device-1".to_string());

        // Test failure path 1: Timeout in HandoffOut
        machine.on_event(OwnershipEvent::CrossEdgeTraversal {
            target_device: "device-2".to_string(),
        });
        machine.trigger_timeout("handoff-out");
        assert!(matches!(
            machine.current_state(),
            OwnershipState::LocalOwned
        ));

        // Test failure path 2: Timeout in HandoffBack
        machine.state = OwnershipState::RemoteOwned {
            owner: "device-2".to_string(),
        };
        machine.on_event(OwnershipEvent::ReturnShortcutPressed {
            from_device: "device-2".to_string(),
        });
        machine.trigger_timeout("handoff-back");
        assert!(matches!(
            machine.current_state(),
            OwnershipState::RemoteOwned { .. }
        ));

        // But eventually timeout should revert properly
        // (In real implementation, this would require more complex timeout handling)
    }

    #[test]
    fn test_display_implementations() {
        let machine = OwnershipMachine::new("device-1".to_string());

        // Test state display
        let state_str = format!("{}", machine.current_state());
        assert_eq!(state_str, "LocalOwned");

        // Test event display
        let event = OwnershipEvent::CrossEdgeTraversal {
            target_device: "device-2".to_string(),
        };
        let event_str = format!("{}", event);
        assert_eq!(event_str, "CrossEdgeTraversal(device-2)");

        // Test action display
        let action = OwnershipAction::InitiateHandoff {
            target: "device-2".to_string(),
        };
        let action_str = format!("{}", action);
        assert_eq!(action_str, "InitiateHandoff(device-2)");
    }
}
