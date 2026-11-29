#[cfg(target_os = "android")]
pub fn init_logging() {
    log_panics::init();

    android_logger::init_once(
        android_logger::Config::default()
            // `flutter` tool ignores non-flutter tagged logs.
            .with_tag("flutter")
            .with_max_level(log::LevelFilter::Info),
    );
    shorebird_debug!("Logging initialized");
}

#[cfg(any(target_os = "ios", target_os = "macos"))]
pub fn init_logging() {
    let init_result = oslog::OsLogger::new("dev.shorebird")
        .level_filter(log::LevelFilter::Info)
        .init();
    match init_result {
        Ok(_) => shorebird_debug!("Logging initialized"),
        Err(e) => shorebird_error!("Failed to initialize logging: {}", e),
    }
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
pub fn init_logging() {
    use std::ffi::CString;

    extern "C" {
        fn OH_LOG_Print(
            log_type: std::ffi::c_int,
            level: std::ffi::c_int,
            domain: std::ffi::c_uint,
            tag: *const std::ffi::c_char,
            fmt: *const std::ffi::c_char,
            ...
        ) -> std::ffi::c_int;
    }

    struct OhosLogger;
    impl log::Log for OhosLogger {
        fn enabled(&self, metadata: &log::Metadata) -> bool {
            metadata.level() <= log::Level::Info
        }
        fn log(&self, record: &log::Record) {
            if !self.enabled(record.metadata()) {
                return;
            }
            let level = match record.level() {
                log::Level::Error => 6, // LOG_ERROR
                log::Level::Warn => 5,  // LOG_WARN
                log::Level::Info => 4,  // LOG_INFO
                log::Level::Debug | log::Level::Trace => 3, // LOG_DEBUG
            };
            let msg = format!("{}", record.args());
            if let Ok(c_msg) = CString::new(msg) {
                unsafe {
                    OH_LOG_Print(
                        0, // LOG_APP
                        level,
                        0x0000,
                        c"shorebird".as_ptr(),
                        c"%{public}s".as_ptr(),
                        c_msg.as_ptr(),
                    );
                }
            }
        }
        fn flush(&self) {}
    }

    static LOGGER: OhosLogger = OhosLogger;
    let _ = log::set_logger(&LOGGER);
    log::set_max_level(log::LevelFilter::Info);
    shorebird_debug!("OHOS HiLog logging initialized");
}

#[cfg(any(
    all(target_os = "linux", not(target_env = "ohos")),
    target_os = "windows"
))]
pub fn init_logging() {
    let _ = simple_logger::SimpleLogger::new().init();
}

#[cfg(all(
    not(target_os = "android"),
    not(target_os = "ios"),
    not(target_os = "linux"),
    not(target_os = "macos"),
    not(target_os = "windows")
))]
pub fn init_logging() {
    // Nothing to do on non-Android, non-iOS platforms.
}
