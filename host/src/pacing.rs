// SPDX-License-Identifier: Apache-2.0

use std::ffi::OsStr;
use std::thread;
use std::time::{Duration, Instant};

// CFA10 averaged 48,803,488 clocks over 602,003 GDP instructions.
const ESTIMATED_CLOCKS_PER_STEP: u16 = 81;
const SLEEP_INTERVAL_NS: u128 = 200_000;
const MAX_CATCH_UP: Duration = Duration::from_millis(50);

#[derive(Clone, Copy)]
pub struct ClockRate(u8);

impl ClockRate {
    pub fn parse(value: &OsStr) -> Option<Self> {
        match value.to_str()? {
            "4" => Some(Self(4)),
            "5" => Some(Self(5)),
            "7" => Some(Self(7)),
            "8" => Some(Self(8)),
            _ => None,
        }
    }
}

struct Schedule {
    rate: ClockRate,
    clocks: u128,
    next_sleep_ns: u128,
    host_stall_time: Duration,
}

impl Schedule {
    fn new(rate: ClockRate) -> Self {
        Self {
            rate,
            clocks: 0,
            next_sleep_ns: SLEEP_INTERVAL_NS,
            host_stall_time: Duration::ZERO,
        }
    }

    fn charge(&mut self, clocks: u16, flush: bool) -> Option<Duration> {
        self.clocks += u128::from(clocks);
        // Round cumulative time to avoid per-step drift.
        let target_ns = (self.clocks * 1_000).div_ceil(u128::from(self.rate.0));
        if target_ns < self.next_sleep_ns && !flush {
            return None;
        }
        self.next_sleep_ns = target_ns + SLEEP_INTERVAL_NS;
        Some(Duration::new(
            (target_ns / 1_000_000_000) as u64,
            (target_ns % 1_000_000_000) as u32,
        ))
    }

    fn wait_time(&mut self, target: Duration, elapsed: Duration) -> Duration {
        let scheduled_elapsed = elapsed.saturating_sub(self.host_stall_time);
        let lag = scheduled_elapsed.saturating_sub(target);
        if lag > MAX_CATCH_UP {
            self.host_stall_time += lag;
            return Duration::ZERO;
        }
        target.saturating_sub(scheduled_elapsed)
    }
}

pub struct RateLimiter {
    schedule: Schedule,
    started: Instant,
}

impl RateLimiter {
    pub fn new(rate: ClockRate) -> Self {
        Self {
            schedule: Schedule::new(rate),
            started: Instant::now(),
        }
    }

    pub fn complete_step(&mut self, flush: bool) {
        if let Some(target) = self.schedule.charge(ESTIMATED_CLOCKS_PER_STEP, flush) {
            let remaining = self.schedule.wait_time(target, self.started.elapsed());
            if !remaining.is_zero() {
                thread::sleep(remaining);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn deadlines_scale_with_clock_rate() {
        for (mhz, micros) in [("4", 70), ("5", 56), ("7", 40), ("8", 35)] {
            let mut schedule = Schedule::new(ClockRate::parse(OsStr::new(mhz)).unwrap());
            assert_eq!(
                schedule.charge(280, true),
                Some(Duration::from_micros(micros))
            );
        }
    }

    #[test]
    fn fractional_nanoseconds_do_not_accumulate_rounding_error() {
        let mut schedule = Schedule::new(ClockRate(7));
        for _ in 0..6 {
            assert_eq!(schedule.charge(1, false), None);
        }
        assert_eq!(schedule.charge(1, true), Some(Duration::from_micros(1)));
    }

    #[test]
    fn batches_waits_and_flushes_the_last_partial_batch() {
        let mut schedule = Schedule::new(ClockRate(8));
        assert_eq!(schedule.charge(1_599, false), None);
        assert_eq!(schedule.charge(1, false), Some(Duration::from_micros(200)));
        assert_eq!(schedule.charge(32, false), None);
        assert_eq!(schedule.charge(8, true), Some(Duration::from_micros(205)));
    }

    #[test]
    fn long_host_stall_rebases_the_next_batch_deadline() {
        let mut schedule = Schedule::new(ClockRate(7));
        let first = schedule.charge(1_400, false).unwrap();
        let resumed = Duration::from_secs(10);
        assert_eq!(schedule.wait_time(first, resumed), Duration::ZERO);

        assert_eq!(schedule.charge(1_399, false), None);
        let next = schedule.charge(2, false).unwrap();
        assert_eq!(
            schedule.wait_time(next, resumed + Duration::from_micros(5)),
            Duration::from_nanos(195_143)
        );
    }

    #[test]
    fn ordinary_timer_jitter_does_not_rebase() {
        let mut schedule = Schedule::new(ClockRate(8));
        let first = schedule.charge(1_600, false).unwrap();
        assert_eq!(
            schedule.wait_time(first, first + Duration::from_millis(16)),
            Duration::ZERO
        );
        for _ in 0..2 {
            schedule.charge(64_000, false);
        }
        let next = schedule.charge(64_000, false).unwrap();
        assert_eq!(
            schedule.wait_time(next, next - Duration::from_micros(100)),
            Duration::from_micros(100)
        );
    }
}
