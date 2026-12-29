//! Playback queue with `Sequential`, `LoopAll`, `LoopOne`, and `Shuffle` modes.

use std::collections::hash_map::RandomState;
use std::hash::{BuildHasher, Hasher};

use bilibeats_core::models::{PlayMode, QueueSnapshot, Track};

/// Ordered playback queue with deterministic shuffle support.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PlaybackQueue {
    items: Vec<Track>,
    current_index: Option<usize>,
    play_mode: PlayMode,
    shuffle_order: Vec<usize>,
    shuffle_pos: Option<usize>,
}

impl Default for PlaybackQueue {
    fn default() -> Self {
        Self::new()
    }
}

impl PlaybackQueue {
    pub fn new() -> Self {
        Self {
            items: Vec::new(),
            current_index: None,
            play_mode: PlayMode::Sequential,
            shuffle_order: Vec::new(),
            shuffle_pos: None,
        }
    }

    pub fn items(&self) -> &[Track] {
        &self.items
    }

    pub fn len(&self) -> usize {
        self.items.len()
    }

    pub fn is_empty(&self) -> bool {
        self.items.is_empty()
    }

    pub fn current_index(&self) -> Option<usize> {
        self.current_index
    }

    pub fn current_track(&self) -> Option<&Track> {
        self.current_index.and_then(|idx| self.items.get(idx))
    }

    pub fn play_mode(&self) -> PlayMode {
        self.play_mode
    }

    /// Replace all queue items and select `start_index` (clamped when non-empty).
    pub fn replace(&mut self, tracks: Vec<Track>, start_index: usize) -> Option<usize> {
        self.items = tracks;
        if self.items.is_empty() {
            self.current_index = None;
            self.shuffle_order.clear();
            self.shuffle_pos = None;
            return None;
        }
        let idx = start_index.min(self.items.len() - 1);
        self.current_index = Some(idx);
        if self.play_mode == PlayMode::Shuffle {
            self.shuffle();
        } else {
            self.shuffle_order.clear();
            self.shuffle_pos = None;
        }
        Some(idx)
    }

    /// Append a track to the end of the queue and return its index.
    pub fn enqueue(&mut self, track: Track) -> usize {
        let idx = self.items.len();
        self.items.push(track);
        if self.play_mode == PlayMode::Shuffle {
            if self.shuffle_order.len() + 1 == self.items.len() {
                self.shuffle_order.push(idx);
            } else {
                self.shuffle();
            }
        }
        idx
    }

    /// Remove the track at `index`, keeping `current_index` and shuffle order consistent.
    pub fn remove_at(&mut self, index: usize) -> Option<Track> {
        if index >= self.items.len() {
            return None;
        }
        let removed = self.items.remove(index);
        if self.items.is_empty() {
            self.current_index = None;
            self.shuffle_order.clear();
            self.shuffle_pos = None;
            return Some(removed);
        }

        self.current_index = self.current_index.map(|cur| {
            if index < cur {
                cur - 1
            } else if index == cur {
                cur.min(self.items.len() - 1)
            } else {
                cur
            }
        });

        if !self.shuffle_order.is_empty() {
            self.shuffle_order.retain(|&i| i != index);
            for slot in &mut self.shuffle_order {
                if *slot > index {
                    *slot -= 1;
                }
            }
            self.sync_shuffle_pos();
        }

        Some(removed)
    }

    /// Clear all items and reset active index.
    pub fn clear(&mut self) {
        self.items.clear();
        self.current_index = None;
        self.shuffle_order.clear();
        self.shuffle_pos = None;
    }

    /// Select `index` as the active track; returns `false` if out of bounds.
    pub fn set_current_index(&mut self, index: Option<usize>) -> bool {
        match index {
            None => {
                self.current_index = None;
                self.shuffle_pos = None;
                true
            }
            Some(idx) if idx < self.items.len() => {
                self.current_index = Some(idx);
                if self.play_mode == PlayMode::Shuffle {
                    self.sync_shuffle_pos();
                }
                true
            }
            Some(_) => false,
        }
    }

    /// Update play mode; entering `Shuffle` builds a shuffled permutation keeping the
    /// current track at position 0 when set.
    pub fn set_play_mode(&mut self, mode: PlayMode) {
        let entering_shuffle = mode == PlayMode::Shuffle && self.play_mode != PlayMode::Shuffle;
        self.play_mode = mode;
        if entering_shuffle {
            self.shuffle();
        } else if mode != PlayMode::Shuffle {
            self.shuffle_order.clear();
            self.shuffle_pos = None;
        }
    }

    /// Shuffle playback order using an ephemeral standard-library random seed.
    pub fn shuffle(&mut self) {
        let mut hasher = RandomState::new().build_hasher();
        hasher.write_usize(self.items.len());
        hasher.write_usize(self.current_index.unwrap_or(usize::MAX));
        self.shuffle_with_seed(hasher.finish());
    }

    /// Shuffle playback order deterministically using Fisher-Yates with `seed`.
    pub fn shuffle_with_seed(&mut self, seed: u64) {
        let len = self.items.len();
        if len == 0 {
            self.shuffle_order.clear();
            self.shuffle_pos = None;
            return;
        }

        let mut order: Vec<usize> = (0..len).collect();
        if let Some(cur) = self.current_index.filter(|&i| i < len) {
            order.swap(0, cur);
            fisher_yates(&mut order[1..], seed);
            self.shuffle_pos = Some(0);
        } else {
            fisher_yates(&mut order, seed);
            self.shuffle_pos = Some(0);
        }
        self.shuffle_order = order;
    }

    /// Next track index for automatic progression (EOS).
    ///
    /// `LoopOne` returns the current index; `Sequential` stops with `None` at the end.
    pub fn next_index(&self) -> Option<usize> {
        self.step_index(true, false)
    }

    /// Previous track index for automatic progression.
    pub fn prev_index(&self) -> Option<usize> {
        self.step_index(false, false)
    }

    /// Next track index for explicit user skip (treats `LoopOne` as `LoopAll`).
    pub fn manual_next_index(&self) -> Option<usize> {
        self.step_index(true, true)
    }

    /// Previous track index for explicit user skip (treats `LoopOne` as `LoopAll`).
    pub fn manual_prev_index(&self) -> Option<usize> {
        self.step_index(false, true)
    }

    /// Snapshot suitable for UI streams and SQLite persistence.
    pub fn snapshot(&self, position_ms: u64) -> QueueSnapshot {
        QueueSnapshot {
            items: self.items.clone(),
            current_index: self.current_index,
            position_ms,
            play_mode: self.play_mode,
        }
    }

    fn step_index(&self, forward: bool, manual: bool) -> Option<usize> {
        let len = self.items.len();
        if len == 0 {
            return None;
        }
        let Some(cur) = self.current_index.filter(|&i| i < len) else {
            return Some(0);
        };

        let mode = if manual && self.play_mode == PlayMode::LoopOne {
            PlayMode::LoopAll
        } else {
            self.play_mode
        };

        match mode {
            PlayMode::Sequential => {
                if forward {
                    (cur + 1 < len).then_some(cur + 1)
                } else {
                    cur.checked_sub(1)
                }
            }
            PlayMode::LoopAll => {
                if forward {
                    Some((cur + 1) % len)
                } else {
                    Some((cur + len - 1) % len)
                }
            }
            PlayMode::LoopOne => Some(cur),
            PlayMode::Shuffle => {
                if self.shuffle_order.len() != len {
                    return Some((cur + 1) % len);
                }
                let pos = self
                    .shuffle_pos
                    .filter(|&p| self.shuffle_order.get(p) == Some(&cur))
                    .or_else(|| self.shuffle_order.iter().position(|&i| i == cur))
                    .unwrap_or(0);
                let next_pos = if forward {
                    (pos + 1) % len
                } else {
                    (pos + len - 1) % len
                };
                self.shuffle_order.get(next_pos).copied()
            }
        }
    }

    fn sync_shuffle_pos(&mut self) {
        if self.shuffle_order.len() != self.items.len() {
            self.shuffle();
            return;
        }
        if let Some(cur) = self.current_index {
            self.shuffle_pos = self.shuffle_order.iter().position(|&i| i == cur);
        } else {
            self.shuffle_pos = None;
        }
    }
}

fn fisher_yates(slice: &mut [usize], seed: u64) {
    let mut state = seed;
    for i in (1..slice.len()).rev() {
        let r = splitmix64(&mut state);
        let j = (r as usize) % (i + 1);
        slice.swap(i, j);
    }
}

fn splitmix64(state: &mut u64) -> u64 {
    *state = state.wrapping_add(0x9e37_79b9_7f4a_7c15);
    let mut z = *state;
    z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    z ^ (z >> 31)
}
