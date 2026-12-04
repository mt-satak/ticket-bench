use laravel::config::Section;

/// Switches for the benchmark (docs/PLAN.md).
#[derive(Debug, Clone, Section)]
pub struct Bench {
    /// Builds QR codes on the blocking thread pool instead of the request's async worker thread.
    #[env("QR_SPAWN_BLOCKING", default = false)]
    pub qr_spawn_blocking: bool,
}
