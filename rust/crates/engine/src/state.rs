//! Orthogonal playback, network, and audio output device state machines.

use bilibeats_core::error::{BiliError, Result};

/// Playback lifecycle state, orthogonal to network and audio output state.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum PlaybackState {
    #[default]
    Idle,
    Loading,
    Buffering,
    Playing,
    Paused,
    Seeking,
    Recovering,
    Failed,
}

impl PlaybackState {
    /// Returns whether transitioning from `self` to `next` is valid.
    pub fn can_transition_to(self, next: Self) -> bool {
        if self == next {
            return true;
        }
        matches!(
            (self, next),
            (Self::Idle, Self::Loading | Self::Failed)
                | (
                    Self::Loading,
                    Self::Idle
                        | Self::Buffering
                        | Self::Playing
                        | Self::Paused
                        | Self::Seeking
                        | Self::Recovering
                        | Self::Failed
                )
                | (
                    Self::Buffering,
                    Self::Idle
                        | Self::Loading
                        | Self::Playing
                        | Self::Paused
                        | Self::Seeking
                        | Self::Recovering
                        | Self::Failed
                )
                | (
                    Self::Playing,
                    Self::Idle
                        | Self::Loading
                        | Self::Buffering
                        | Self::Paused
                        | Self::Seeking
                        | Self::Recovering
                        | Self::Failed
                )
                | (
                    Self::Paused,
                    Self::Idle
                        | Self::Loading
                        | Self::Buffering
                        | Self::Playing
                        | Self::Seeking
                        | Self::Recovering
                        | Self::Failed
                )
                | (
                    Self::Seeking,
                    Self::Idle
                        | Self::Loading
                        | Self::Buffering
                        | Self::Playing
                        | Self::Paused
                        | Self::Recovering
                        | Self::Failed
                )
                | (
                    Self::Recovering,
                    Self::Idle
                        | Self::Loading
                        | Self::Buffering
                        | Self::Playing
                        | Self::Paused
                        | Self::Failed
                )
                | (Self::Failed, Self::Idle | Self::Loading | Self::Recovering)
        )
    }
}

/// Network streaming state, orthogonal to playback and audio output state.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum NetworkState {
    #[default]
    Disconnected,
    Connecting,
    Streaming,
    Retrying,
    Exhausted,
}

impl NetworkState {
    /// Returns whether transitioning from `self` to `next` is valid.
    pub fn can_transition_to(self, next: Self) -> bool {
        if self == next {
            return true;
        }
        matches!(
            (self, next),
            (Self::Disconnected, Self::Connecting)
                | (
                    Self::Connecting,
                    Self::Disconnected | Self::Streaming | Self::Retrying | Self::Exhausted
                )
                | (
                    Self::Streaming,
                    Self::Disconnected | Self::Connecting | Self::Retrying | Self::Exhausted
                )
                | (
                    Self::Retrying,
                    Self::Disconnected | Self::Connecting | Self::Streaming | Self::Exhausted
                )
                | (Self::Exhausted, Self::Disconnected | Self::Connecting)
        )
    }
}

/// Audio output device state, orthogonal to playback and network state.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum OutputDeviceState {
    #[default]
    Uninitialized,
    Ready,
    Switching,
    Unavailable,
    Recovering,
}

impl OutputDeviceState {
    /// Returns whether transitioning from `self` to `next` is valid.
    pub fn can_transition_to(self, next: Self) -> bool {
        if self == next {
            return true;
        }
        matches!(
            (self, next),
            (Self::Uninitialized, Self::Ready | Self::Unavailable)
                | (
                    Self::Ready,
                    Self::Uninitialized | Self::Switching | Self::Unavailable | Self::Recovering
                )
                | (
                    Self::Switching,
                    Self::Uninitialized | Self::Ready | Self::Unavailable | Self::Recovering
                )
                | (
                    Self::Unavailable,
                    Self::Uninitialized | Self::Ready | Self::Recovering
                )
                | (
                    Self::Recovering,
                    Self::Uninitialized | Self::Ready | Self::Switching | Self::Unavailable
                )
        )
    }
}

/// Combined orthogonal engine states with validated transition helpers.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct EngineStates {
    pub playback: PlaybackState,
    pub network: NetworkState,
    pub output_device: OutputDeviceState,
}

impl EngineStates {
    pub fn new() -> Self {
        Self::default()
    }

    /// Transition playback state, leaving the current state unchanged on error.
    pub fn transition_playback(&mut self, next: PlaybackState) -> Result<()> {
        if !self.playback.can_transition_to(next) {
            return Err(BiliError::InvalidArgument(format!(
                "invalid playback state transition: {:?} -> {:?}",
                self.playback, next
            )));
        }
        self.playback = next;
        Ok(())
    }

    /// Transition network state, leaving the current state unchanged on error.
    pub fn transition_network(&mut self, next: NetworkState) -> Result<()> {
        if !self.network.can_transition_to(next) {
            return Err(BiliError::InvalidArgument(format!(
                "invalid network state transition: {:?} -> {:?}",
                self.network, next
            )));
        }
        self.network = next;
        Ok(())
    }

    /// Transition output device state, leaving the current state unchanged on error.
    pub fn transition_output_device(&mut self, next: OutputDeviceState) -> Result<()> {
        if !self.output_device.can_transition_to(next) {
            return Err(BiliError::InvalidArgument(format!(
                "invalid output device state transition: {:?} -> {:?}",
                self.output_device, next
            )));
        }
        self.output_device = next;
        Ok(())
    }
}
