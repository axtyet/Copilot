//! Upstream's `concord-ios`, for a host that runs MITM. Its host profile turns MITM off, so the
//! profile is changed where the core is built; everything else is upstream's own source.

#![allow(unsafe_code, reason = "the exported C functions and syslog")]

#[path = "../../concord/bins/ios/src/abi.rs"]
mod abi;
mod file_memory;
#[path = "../../concord/bins/ios/src/log.rs"]
mod log;
#[path = "../../concord/bins/ios/src/platform.rs"]
mod platform;
#[path = "../../concord/bins/ios/src/core.rs"]
mod upstream;

mod core {
    use std::io;
    use std::num::NonZeroUsize;

    use concord_engine::HostProfile;

    use crate::upstream;
    pub use crate::upstream::DEFAULT_WORKERS;

    pub struct Core(upstream::Core);

    impl Core {
        pub fn new(mut host: HostProfile, workers: NonZeroUsize) -> io::Result<Self> {
            host.mitm = true;
            upstream::Core::new(host, workers).map(Core)
        }

        pub fn set_pressure(&self, level: i32) {
            self.0.set_pressure(level);
        }
    }

    impl AsRef<concord_embed::Core> for Core {
        fn as_ref(&self) -> &concord_embed::Core {
            self.0.as_ref()
        }
    }
}

/// Adds a line to the core's log, which the app shows and exports.
///
/// # Safety
/// `message` is a valid C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn flc_log(message: *const std::ffi::c_char) {
    // SAFETY: forwarded from this function's contract.
    let message = unsafe { std::ffi::CStr::from_ptr(message) };
    tracing::info!("{}", message.to_string_lossy());
}

pub use abi::{ConcordIosOptions, concord_memory_pressure, concord_start};
pub use file_memory::{flc_file_memory, flc_file_memory_used};
