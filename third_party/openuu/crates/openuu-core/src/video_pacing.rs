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
    pub is_relay: bool,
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
    last_rtt: Duration,
    is_relay: bool,
    is_lan: bool,
    unlimited_direct: bool,
    delayed: u8,
    clean_since: Option<Instant>,
}

impl VideoPacer {
    const LAN_MIN_FLOOR_KBPS: u64 = 4_000;

    pub fn set_unlimited_direct(&mut self, enabled: bool) {
        self.unlimited_direct = enabled;
        if enabled && !self.is_relay {
            self.cap_kbps = 0;
            self.pressure = 0;
            self.delayed = 0;
        }
    }

    pub fn is_unlimited_direct(&self) -> bool {
        self.unlimited_direct && !self.is_relay
    }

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

    fn backlog_thresholds(&self) -> (usize, Duration) {
        if self.is_relay {
            let rtt_ms = self.last_rtt.as_millis() as u64;
            let age_ms = (rtt_ms.saturating_mul(3) / 2).clamp(100, 180);
            (3, Duration::from_millis(age_ms))
        } else if self.unlimited_direct {
            (6, Duration::from_millis(250))
        } else if !self.is_lan && !self.last_rtt.is_zero() {
            let rtt_ms = self.last_rtt.as_millis() as u64;
            let age_ms = (rtt_ms.saturating_mul(3) / 2).clamp(60, 110);
            (2, Duration::from_millis(age_ms))
        } else {
            (2, Duration::from_millis(45))
        }
    }

    pub fn budget(&mut self, now: Instant, queued: usize) -> (bool, u32) {
        let oldest = self.writing_since.or(self.queued_since);
        let (max_queued, max_age) = self.backlog_thresholds();
        let defer = queued >= max_queued
            || oldest.is_some_and(|at| now.duration_since(at) >= max_age);
        if self.unlimited_direct && !self.is_relay {
            return (defer, 0);
        }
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
            if let Some((_, p)) = self.previous.as_ref() {
                self.floor_rtt = Some(p.rtt);
                self.last_rtt = p.rtt;
                self.is_relay = p.is_relay;
                self.is_lan = p.lan;
            }
            return;
        };
        let cur = &self.previous.as_ref().unwrap().1;
        self.last_rtt = cur.rtt;
        self.is_relay = cur.is_relay;
        self.is_lan = cur.lan;
        if self.unlimited_direct && !cur.is_relay {
            self.cap_kbps = 0;
            self.delayed = 0;
            self.clean_since = None;
            self.clean_intervals = 0;
            return;
        }
        let elapsed = now.duration_since(then);
        if cur.path != prev.path || cur.lan != prev.lan || cur.is_relay != prev.is_relay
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
        let severe_loss = sent >= 64 * 1024 && lost >= sent / 10;
        let floor = self.floor_rtt.get_or_insert(cur.rtt);
        *floor = (*floor).min(cur.rtt);
        let inflation_margin = if cur.is_relay {
            Duration::from_millis(30).max(*floor / 2)
        } else {
            Duration::from_millis(20)
        };
        let rising = if cur.lan {
            sent >= 32 * 1024
                && cur.rtt >= Duration::from_millis(35)
                && cur.rtt.saturating_sub(*floor) >= Duration::from_millis(20)
        } else if cur.is_relay {
            sent >= 64 * 1024
                && cur.rtt >= Duration::from_millis(65)
                && cur.rtt.saturating_sub(*floor) >= inflation_margin
        } else {
            false
        };
        self.delayed = if rising { self.delayed.saturating_add(1) } else { 0 };
        let pressure_tripped = if cur.is_relay { pressure >= 3 } else { pressure >= 2 };
        let delay_tripped = self.delayed >= 2;
        if pressure_tripped || loss || delay_tripped {
            self.clean_since = None;
            self.clean_intervals = 0;
            let elapsed_ms = (elapsed.as_millis() as u64).max(1);
            let measured_kbps = sent.saturating_sub(lost).saturating_mul(8) / elapsed_ms;
            let estimate_kbps = cur.estimate_bps.filter(|&bps| bps > 0).map(|bps| bps / 1000);
            if cur.is_relay && sent < 96 * 1024 && estimate_kbps.is_none() && !loss {
                // On a semi-quiet desktop screen over relay, low sent bytes reflect screen idleness,
                // not a 600 kbps pipe. Gently step down an existing cap instead of clamping to floor.
                if self.cap_kbps > 0 {
                    self.cap_kbps = ((u64::from(self.cap_kbps) * 85) / 100).max(900) as u32;
                }
                return;
            }
            // Reserve 15% for audio, controls and fluctuations. The byte delta
            // includes retransmissions; it is a proxy, not an ACKed video rate.
            let usable = match estimate_kbps {
                Some(est) if cur.is_relay && sent < 96 * 1024 => est,
                Some(est) => measured_kbps.min(est),
                None => measured_kbps,
            };
            let min_floor = if cur.lan && !severe_loss {
                // Wi-Fi RTT jitter or a quiet screen must never collapse a LAN stream to a
                // few hundred kbps: sent bytes measure screen activity, not link capacity.
                Self::LAN_MIN_FLOOR_KBPS
            } else if cur.is_relay && !severe_loss && estimate_kbps.is_none_or(|e| e >= 1_050) {
                900
            } else {
                600
            };
            let raw_target = (usable * 85 / 100).clamp(min_floor, 16_000) as u32;
            let target = if cur.is_relay && self.cap_kbps > 0 && !severe_loss {
                // Smooth step-down on relay (at least 75% of previous cap) to prevent violent sawtooth drops.
                let gentle = ((u64::from(self.cap_kbps) * 75) / 100).max(min_floor) as u32;
                raw_target.max(gentle).min(self.cap_kbps)
            } else {
                raw_target
            };
            if self.cap_kbps == 0 || target < self.cap_kbps {
                self.cap_kbps = target;
            }
        } else {
            // Allow floor RTT to drift gently (+1ms every 10 clean samples) if the route shifts upward.
            if cur.is_relay && !rising && self.clean_intervals > 0 && self.clean_intervals % 10 == 0 && cur.rtt > *floor {
                *floor = (*floor + Duration::from_millis(1)).min(cur.rtt);
            }
            if self.cap_kbps != 0 {
                if cur.lan {
                    if rising { self.clean_since = None; return; }
                    let since = self.clean_since.get_or_insert(now);
                    if now.duration_since(*since) < Duration::from_secs(3) { return; }
                }
                self.clean_intervals += 1;
                let required_clean = if cur.is_relay { 3 } else { 2 };
                if self.clean_intervals >= required_clean {
                    // Probe gradually instead of immediately undoing the downshift.
                    if cur.is_relay {
                        self.cap_kbps = (self.cap_kbps.saturating_mul(110) / 100).saturating_add(80);
                        if self.cap_kbps >= 6_000 {
                            self.cap_kbps = 0;
                        }
                    } else {
                        self.cap_kbps = self.cap_kbps * 5 / 4 + 100;
                        if self.cap_kbps >= 16_000 {
                            self.cap_kbps = 0;
                        }
                    }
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
            is_relay: false,
            sent,
            lost,
            estimate_bps: None,
        }
    }

    fn relay_path(sent: u64, lost: u64, rtt_ms: u64) -> PathSample {
        PathSample {
            path: VideoPath::Direct(9),
            rtt: Duration::from_millis(rtt_ms),
            lan: false,
            is_relay: true,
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
    fn lan_quiet_screen_rtt_jitter_never_collapses_below_floor() {
        let mut p = VideoPacer::default();
        let t = Instant::now();
        let sample = |ms, sent: u64| PathSample {
            rtt: Duration::from_millis(ms), lan: true, ..path(sent, 0)
        };
        p.sample(t, sample(8, 0));
        // ~35 KB per 250 ms (quiet screen) with sustained Wi-Fi RTT inflation.
        p.sample(t + Duration::from_millis(250), sample(90, 40_000));
        p.sample(t + Duration::from_millis(500), sample(95, 80_000));
        assert!(p.cap_kbps >= 4_000, "cap collapsed to {}", p.cap_kbps);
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

    #[test]
    fn relay_tolerates_normal_burst_age_and_avoids_quiet_screen_floor_clamp() {
        let mut p = VideoPacer::default();
        let t = Instant::now();
        p.sample(t, relay_path(0, 0, 80));
        // Relay at 80ms RTT uses 120ms age threshold and queued >= 3, so a 60ms IDR serialization does not defer.
        p.enqueued(t);
        p.begin_batch(t + Duration::from_millis(10));
        assert!(!p.budget(t + Duration::from_millis(60), 2).0);
        assert!(p.budget(t + Duration::from_millis(125), 2).0);
        assert!(p.budget(t + Duration::from_millis(130), 2).0);
        assert!(p.budget(t + Duration::from_millis(135), 2).0);
        p.end_batch();
        // Semi-quiet screen (< 96 KiB sent in 1s) must not slam cap_kbps to 600 kbps.
        p.sample(t + Duration::from_secs(1), relay_path(40_000, 0, 82));
        assert_eq!(p.cap_kbps, 0);
        // Sustained relay RTT inflation under real load trims smoothly and recovers gently after 3 clean intervals.
        p.sample(t + Duration::from_secs(2), relay_path(340_000, 0, 150));
        assert_eq!(p.cap_kbps, 0); // first inflated sample waits for confirmation
        p.sample(t + Duration::from_secs(3), relay_path(640_000, 0, 155));
        assert_eq!(p.cap_kbps, 2040);
        p.sample(t + Duration::from_secs(4), relay_path(900_000, 0, 80));
        p.sample(t + Duration::from_secs(5), relay_path(1_160_000, 0, 80));
        assert_eq!(p.cap_kbps, 2040);
        p.sample(t + Duration::from_secs(6), relay_path(1_420_000, 0, 80));
        assert!(p.cap_kbps > 2040 && p.cap_kbps < 2450);
    }

    #[test]
    fn unlimited_direct_bypasses_cap_on_direct_only_not_relay() {
        let mut p = VideoPacer::default();
        let t = Instant::now();
        p.set_unlimited_direct(true);
        p.sample(t, path(0, 0));
        // Direct link with pressure/loss stays uncapped when unlimited_direct is enabled.
        for i in 1..=4 {
            let (defer, cap) = p.budget(t + Duration::from_millis(20 * i), 3);
            assert!(!defer);
            assert_eq!(cap, 0);
        }
        p.sample(t + Duration::from_secs(1), path(400_000, 40_000));
        assert_eq!(p.cap_kbps, 0);
        assert!(p.is_unlimited_direct());

        // Switching onto a relay path immediately restores relay congestion protection.
        p.sample(t + Duration::from_secs(2), relay_path(0, 0, 90));
        assert!(!p.is_unlimited_direct());
        p.sample(t + Duration::from_secs(3), relay_path(300_000, 30_000, 150));
        assert!(p.cap_kbps > 0);
    }
}
