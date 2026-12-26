//! One real remaining allowance, shared by optional CPU/GPU preparation.
use std::{
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

pub(crate) type Wake = Arc<dyn Fn() + Send + Sync>;
#[derive(Clone, Default)]
pub(crate) struct CompletionWake(Arc<Mutex<Option<Wake>>>);
impl CompletionWake {
    pub fn set(&self, wake: Option<Wake>) {
        *self.0.lock().unwrap() = wake;
    }
    pub fn notify(&self) {
        let wake = self.0.lock().unwrap().clone();
        if let Some(wake) = wake {
            wake();
        }
    }
}
pub(crate) struct Budget {
    deadline: std::cell::Cell<Instant>,
    idle: bool,
    allowance: u64,
}
impl Budget {
    pub fn new(nanos: u64) -> Self {
        Self::with_idle(nanos, false)
    }
    pub fn with_idle(nanos: u64, idle: bool) -> Self {
        Self {
            deadline: std::cell::Cell::new(
                Instant::now() + Duration::from_nanos(nanos.min(4_000_000)),
            ),
            idle,
            allowance: nanos,
        }
    }
    pub fn maintenance(&self) -> bool {
        self.idle && self.allowance >= 1_000_000 && self.allows(100_000)
    }
    pub fn charge(&self, nanos: u64) {
        self.deadline.set(
            self.deadline
                .get()
                .checked_sub(Duration::from_nanos(nanos))
                .unwrap_or_else(Instant::now),
        );
    }
    pub fn allows(&self, predicted: u64) -> bool {
        self.deadline
            .get()
            .saturating_duration_since(Instant::now())
            .as_nanos()
            > predicted as u128
    }
    pub fn bytes(&self, nanos_per_byte: f64, stride: usize) -> usize {
        let remaining = self
            .deadline
            .get()
            .saturating_duration_since(Instant::now())
            .as_nanos() as f64;
        let bytes = ((remaining - 100_000.).max(0.) / nanos_per_byte.max(1.)).min(65_536.) as usize;
        bytes / stride * stride
    }
}

/// Frames that all run long leave no spare time, and work done only in spare time (route
/// lines, names) would then never be done. Once it has waited [WAIT], it is given [SHARE]
/// of one frame at most every [APART].
#[derive(Default)]
pub(crate) struct Patience {
    since: Option<Instant>,
    given: Option<Instant>,
}
impl Patience {
    const WAIT: Duration = Duration::from_millis(250);
    const APART: Duration = Duration::from_millis(100);
    const SHARE: u64 = 2_000_000;
    /// This frame's allowance: [nanos], or more when [waiting] work has waited too long.
    pub fn allowance(&mut self, nanos: u64, waiting: bool, now: Instant) -> u64 {
        if !waiting {
            self.since = None;
            return nanos;
        }
        let since = *self.since.get_or_insert(now);
        if nanos >= Self::SHARE
            || now.duration_since(since) < Self::WAIT
            || self.given.is_some_and(|at| now.duration_since(at) < Self::APART)
        {
            return nanos;
        }
        self.given = Some(now);
        Self::SHARE
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn work_is_done_even_when_no_frame_has_time_to_spare() {
        let t = Instant::now();
        let at = |ms| t + Duration::from_millis(ms);
        let mut p = Patience::default();
        assert_eq!(p.allowance(0, true, at(0)), 0);
        assert_eq!(p.allowance(0, true, at(200)), 0);
        assert_eq!(p.allowance(0, true, at(260)), Patience::SHARE);
        // Not every frame, so a gesture stays smooth.
        assert_eq!(p.allowance(0, true, at(276)), 0);
        assert_eq!(p.allowance(0, true, at(370)), Patience::SHARE);
        assert_eq!(p.allowance(4_000_000, true, at(500)), 4_000_000);
        // Nothing waiting: the wait starts again.
        assert_eq!(p.allowance(0, false, at(600)), 0);
        assert_eq!(p.allowance(0, true, at(700)), 0);
    }
    #[test]
    fn zero_deadline_never_admits_first_work() {
        let b = Budget::new(0);
        assert!(!b.allows(0));
        assert_eq!(b.bytes(4., 64), 0);
    }
    #[test]
    fn wake_releases_lock_before_callback() {
        let w = CompletionWake::default();
        let c = w.clone();
        w.set(Some(Arc::new(move || c.set(None))));
        w.notify();
        w.notify();
    }
}
