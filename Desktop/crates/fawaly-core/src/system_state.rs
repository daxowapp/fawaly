//! What long work needs to know about the computer it runs on.

use std::net::UdpSocket;
use std::path::Path;
use std::time::{Duration, SystemTime};

/// Whether there is a way to the internet at all. A service that is down is not this. It
/// only asks this computer for a route: connecting a UDP socket sends nothing.
pub fn online() -> bool {
    let route = |local: &str, remote: &str| UdpSocket::bind(local).and_then(|socket| socket.connect(remote)).is_ok();
    route("0.0.0.0:0", "1.1.1.1:53") || route("[::]:0", "[2606:4700:4700::1111]:53")
}

/// Time that does not pass while the computer sleeps.
pub fn awake_time() -> Duration {
    #[cfg(windows)]
    {
        #[link(name = "kernel32")]
        unsafe extern "system" {
            fn QueryUnbiasedInterruptTime(time: *mut u64) -> i32;
        }
        let mut time = 0u64;
        unsafe { QueryUnbiasedInterruptTime(&mut time) };
        Duration::from_nanos(time.saturating_mul(100))
    }
    #[cfg(not(windows))]
    {
        // The monotonic clock of Linux stands still during suspend, and so does Instant.
        use std::sync::OnceLock;
        use std::time::Instant;
        static START: OnceLock<Instant> = OnceLock::new();
        START.get_or_init(Instant::now).elapsed()
    }
}

/// Which file is at a path. It changes when an update puts another one there.
pub fn identity(path: &Path) -> Option<(u64, SystemTime)> {
    let info = std::fs::metadata(path).ok()?;
    Some((info.len(), info.modified().ok()?))
}

/// Keeps a plugged-in Windows computer from falling asleep in the middle of long work. The
/// screen may still turn off, and on battery it sleeps as it always does. Elsewhere the
/// computer's own setting holds, and the work goes on after a sleep.
pub fn keep_awake(wanted: bool) {
    #[cfg(windows)]
    {
        #[repr(C)]
        #[derive(Default)]
        struct PowerStatus {
            plugged_in: u8,
            battery: u8,
            percent: u8,
            saver: u8,
            left: u32,
            full: u32,
        }
        #[link(name = "kernel32")]
        unsafe extern "system" {
            fn SetThreadExecutionState(state: u32) -> u32;
            fn GetSystemPowerStatus(status: *mut PowerStatus) -> i32;
        }
        const CONTINUOUS: u32 = 0x8000_0000;
        const SYSTEM: u32 = 1;
        let mut power = PowerStatus::default();
        let on_battery = unsafe { GetSystemPowerStatus(&mut power) } != 0 && power.plugged_in == 0;
        unsafe { SetThreadExecutionState(if wanted && !on_battery { CONTINUOUS | SYSTEM } else { CONTINUOUS }) };
    }
    #[cfg(not(windows))]
    let _ = wanted;
}
