//! Local feedback for screen encoders. The control and audio streams never wait on this policy.
use std::time::{Duration, Instant};

#[derive(Debug, PartialEq)]
pub(crate) enum VideoPath {
    Direct(usize),
    Iroh(iroh::endpoint::PathId),
}

pub(crate) struct PathSample {
    pub path: VideoPath,
    pub rtt: Duration,
    pub lan: bool,
    pub sent: u64,
    pub lost: u64,
    pub estimate_bps: Option<u64>,
}

#[derive(Default)]
pub(crate) struct VideoPacer {
    queued_since: Option<Instant>,
    writing_since: Option<Instant>,
    pressure: u32,
    previous: Option<(Instant, PathSample)>,
    // Zero means leave the host's quality / RTT policy in charge.
    cap_kbps: u32,
    clean_intervals: u32,
    floor_rtt: Option<Duration>,
    delayed: u8,
    clean_since: Option<Instant>,
}

impl VideoPacer {
    pub fn enqueued(&mut self, now: Instant) {
        self.queued_since.get_or_insert(now);
    }

    // The writer drains the channel into a local batch. A slow write still counts
    // as backlog, even though try_send now sees an empty channel.
    pub fn begin_batch(&mut self, now: Instant) {
        self.writing_since = Some(self.queued_since.take().unwrap_or(now));
    }

    pub fn end_batch(&mut self) {
        self.writing_since = None;
    }

    pub fn budget(&mut self, now: Instant, queued: usize) -> (bool, u32) {
        let oldest = self.writing_since.or(self.queued_since);
        let defer = queued >= 2
            || oldest.is_some_and(|at| now.duration_since(at) >= Duration::from_millis(45));
        if defer {
            self.pressure = self.pressure.saturating_add(1);
        }
        (defer, self.cap_kbps)
    }

    // Only infer a ceiling when the path is under load. A static screen with
    // very little traffic says nothing about how much bandwidth is available.
    pub fn sample(&mut self, now: Instant, current: PathSample) {
        let pressure = std::mem::take(&mut self.pressure);
        let previous = self.previous.replace((now, current));
        let Some((then, prev)) = previous else {
            self.floor_rtt = self.previous.as_ref().map(|(_, p)| p.rtt);
            return;
        };
        let cur = &self.previous.as_ref().unwrap().1;
        let elapsed = now.duration_since(then);
        if cur.path != prev.path || cur.lan != prev.lan
            || elapsed > Duration::from_secs(3)
            || cur.sent < prev.sent
            || cur.lost < prev.lost
        {
            self.cap_kbps = 0;
            self.floor_rtt = Some(cur.rtt);
            self.delayed = 0;
            self.clean_since = None;
            self.clean_intervals = 0;
            return;
        }
        let sent = cur.sent - prev.sent;
        let lost = cur.lost - prev.lost;
        let loss = sent >= 64 * 1024 && lost >= sent / 20;
        let floor = self.floor_rtt.get_or_insert(cur.rtt);
        *floor = (*floor).min(cur.rtt);
        let rising = cur.lan && sent >= 32 * 1024 && cur.rtt >= Duration::from_millis(35)
            && cur.rtt.saturating_sub(*floor) >= Duration::from_millis(20);
        self.delayed = if rising { self.delayed.saturating_add(1) } else { 0 };
        if pressure >= 2 || loss || self.delayed >= 2 {
            self.clean_since = None;
            self.clean_intervals = 0;
            // Reserve 15% for audio, controls and fluctuations. The byte delta
            // includes retransmissions; it is a proxy, not an ACKed video rate.
            let kbps =
                sent.saturating_sub(lost).saturating_mul(8) / (elapsed.as_millis() as u64).max(1);
            let usable = match cur.estimate_bps {
                Some(bps) if bps > 0 => kbps.min(bps / 1000),
                _ => kbps,
            };
            let target = (usable * 85 / 100).clamp(600, 16_000) as u32;
            if self.cap_kbps == 0 || target < self.cap_kbps {
                self.cap_kbps = target;
            }
        } else if self.cap_kbps != 0 {
            if cur.lan {
                if rising { self.clean_since = None; return; }
                let since = self.clean_since.get_or_insert(now);
                if now.duration_since(*since) < Duration::from_secs(3) { return; }
            }
            self.clean_intervals += 1;
            if self.clean_intervals >= 2 {
                // Probe gradually instead of immediately undoing the downshift.
                self.cap_kbps = self.cap_kbps * 5 / 4 + 100;
                if self.cap_kbps >= 16_000 {
                    self.cap_kbps = 0;
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn path(sent: u64, lost: u64) -> PathSample {
        PathSample {
            path: VideoPath::Direct(1),
            rtt: Duration::from_millis(8),
            lan: false,
            sent,
            lost,
            estimate_bps: None,
        }
    }

    #[test]
    fn stalled_write_is_visible_after_drain_and_does_not_hide_new_backlog() {
        let mut pacer = VideoPacer::default();
        let t = Instant::now();
        pacer.enqueued(t);
        pacer.begin_batch(t + Duration::from_millis(20));
        assert!(!pacer.budget(t + Duration::from_millis(44), 0).0);
        assert!(pacer.budget(t + Duration::from_millis(45), 0).0);
        pacer.enqueued(t + Duration::from_millis(50));
        pacer.end_batch();
        assert!(!pacer.budget(t + Duration::from_millis(80), 1).0);
        assert!(pacer.budget(t + Duration::from_millis(100), 1).0);
        pacer.begin_batch(t + Duration::from_millis(105));
        pacer.end_batch();
        assert!(!pacer.budget(t + Duration::from_secs(10), 0).0);
    }

    #[test]
    fn pressure_cuts_rate_then_probes_and_resets_on_handoff() {
        let mut p = VideoPacer::default();
        let t = Instant::now();
        p.sample(t, path(0, 0));
        for i in 1..=3 {
            assert!(p.budget(t + Duration::from_millis(30 * i), 2).0);
        }
        p.sample(t + Duration::from_secs(1), path(250_000, 0));
        assert_eq!(p.cap_kbps, 1700);
        p.sample(t + Duration::from_secs(2), path(420_000, 0));
        assert_eq!(p.cap_kbps, 1700);
        p.sample(t + Duration::from_secs(3), path(590_000, 0));
        assert!(p.cap_kbps > 1700);
        p.sample(
            t + Duration::from_secs(4),
            PathSample {
                path: VideoPath::Direct(2),
                ..path(610_000, 0)
            },
        );
        assert_eq!(p.cap_kbps, 0);
    }

    #[test]
    fn lan_rtt_inflation_needs_confirmation_and_clean_recovery() {
        let mut p = VideoPacer::default();
        let t = Instant::now();
        let sample = |i: u64, ms| PathSample {
            rtt: Duration::from_millis(ms), lan: true, ..path(i * 200_000, 0)
        };
        for (i, ms) in [8, 110, 9, 65].into_iter().enumerate() {
            p.sample(t + Duration::from_millis(250 * i as u64), sample(i as u64, ms));
            assert_eq!(p.cap_kbps, 0);
        }
        p.sample(t + Duration::from_secs(1), sample(4, 100));
        assert_eq!(p.cap_kbps, 5440);
        for i in 5..17 {
            p.sample(t + Duration::from_millis(250 * i), sample(i, 10));
            assert_eq!(p.cap_kbps, 5440);
        }
        for i in 17..=18 { p.sample(t + Duration::from_millis(250 * i), sample(i, 10)); }
        assert!(p.cap_kbps > 5440);
    }

    #[test]
    fn idle_does_not_throttle_but_loss_on_busy_path_does() {
        let mut p = VideoPacer::default();
        let t = Instant::now();
        p.sample(t, path(0, 0));
        p.sample(t + Duration::from_secs(1), path(1024, 128));
        assert_eq!(p.cap_kbps, 0);
        p.sample(
            t + Duration::from_secs(2),
            PathSample {
                estimate_bps: Some(1_000_000),
                ..path(251_024, 25_128)
            },
        );
        assert_eq!(p.cap_kbps, 850);
        p.sample(t + Duration::from_secs(12), path(251_024, 25_128));
        assert_eq!(p.cap_kbps, 0);
    }
}
