// Only the active paired screenshot session may consume a launch request.
// It may open only apps that this phone listed itself. No arguments, environment, or process controls.
mod quick_launch {
    use std::sync::Mutex;
    use std::time::{Duration, Instant};

    use tokio::sync::Notify;
    static WAKE: Notify = Notify::const_new();

    struct Request {
        picked: Option<Instant>,
        finished: Option<Instant>,
        id: u64,
        bundle: String,
        link: Option<String>,
        created: Instant,
        status: i32,
    }
    /// Installed apps as "bundle\tname" lines. Stays on the phone.
    static APPS: Mutex<String> = Mutex::new(String::new());
    static SLOT: Mutex<(bool, u64, Option<Request>)> = Mutex::new((false, 0, None));

    pub(super) struct Owner;
    impl Owner {
        pub(super) fn register() -> Option<Self> {
            let mut slot = SLOT.lock().ok()?;
            if slot.0 { return None; }
            slot.0 = true;
            Some(Self)
        }

        pub(super) fn next(&self) -> Option<(u64, String, Option<String>)> {
            let mut slot = SLOT.lock().ok()?;
            let r = slot.2.as_mut()?;
            if r.status != 0 { return None; }
            if r.created.elapsed() > Duration::from_millis(1200) {
                r.status = -1;
                return None;
            }
            r.picked = Some(Instant::now());
            r.status = 2;
            Some((r.id, r.bundle.clone(), r.link.clone()))
        }
    }
    impl Drop for Owner {
        fn drop(&mut self) {
            if let Ok(mut slot) = SLOT.lock() {
                slot.0 = false;
                slot.2 = None;
            }
            if let Ok(mut apps) = APPS.lock() { apps.clear(); }
        }
    }

    pub(super) fn set_apps(apps: impl Iterator<Item = (String, String)>) {
        let lines: Vec<String> = apps
            .filter(|(bundle, name)| !format!("{bundle}{name}").contains(['\t', '\n']))
            .map(|(bundle, name)| format!("{bundle}\t{name}"))
            .collect();
        if let Ok(mut slot) = APPS.lock() { *slot = lines.join("\n"); }
    }

    /// Copies the app list when it fits. Always returns the size it needs.
    ///
    /// # Safety
    /// `buffer` must be valid for `capacity` bytes, or null with zero capacity.
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn skydive_apps_copy(buffer: *mut u8, capacity: usize) -> usize {
        let Ok(apps) = APPS.lock() else { return 0 };
        if !buffer.is_null() && capacity >= apps.len() {
            unsafe { std::ptr::copy_nonoverlapping(apps.as_ptr(), buffer, apps.len()) };
        }
        apps.len()
    }

    /// Open an app from the phone's own list. Returns zero when it is not listed or no session can accept it.
    ///
    /// # Safety
    /// `bundle` must be valid for `length` bytes.
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn skydive_launch_bundle(bundle: *const u8, length: usize) -> u64 {
        if bundle.is_null() || length == 0 || length > 255 { return 0; }
        let Ok(bundle) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(bundle, length) }) else { return 0 };
        let listed = APPS.lock().is_ok_and(|apps| {
            apps.lines().any(|line| line.split('\t').next() == Some(bundle))
        });
        if listed { begin(bundle.into(), None) } else { 0 }
    }

    /// Start a fixed launch, returning zero when no session can accept it.
    #[unsafe(no_mangle)]
    pub extern "C" fn skydive_launch_begin(target: u32) -> u64 {
        let bundle = match target {
            1 => "com.apple.mobiletimer",
            2 => "com.spotify.client",
            3 => "com.apple.Maps",
            _ => return 0,
        };
        begin(bundle.into(), None)
    }

    /// Open Messages with a prepared, unsent text. No other app and no other kind of link.
    ///
    /// # Safety
    /// `link` must be valid for `length` bytes.
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn skydive_open_message(link: *const u8, length: usize) -> u64 {
        if link.is_null() || length == 0 || length > 8192 { return 0; }
        let Ok(link) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(link, length) }) else { return 0 };
        if !link.starts_with("sms:") || !link.bytes().all(|byte| byte.is_ascii_graphic()) { return 0; }
        begin("com.apple.MobileSMS".into(), Some(link.into()))
    }

    fn begin(bundle: String, link: Option<String>) -> u64 {
        let Ok(mut slot) = SLOT.lock() else { return 0 };
        if !slot.0 || slot.2.is_some() { return 0; }
        slot.1 = slot.1.wrapping_add(1).max(1);
        slot.2 = Some(Request { id: slot.1, bundle, link, created: Instant::now(), status: 0, picked: None, finished: None });
        WAKE.notify_one();
        slot.1
    }

    /// Zero pending, one accepted, negative unavailable/connection/rejection/timeout.
    #[unsafe(no_mangle)]
    pub extern "C" fn skydive_launch_poll(id: u64, clear: bool) -> i32 {
        let Ok(mut slot) = SLOT.lock() else { return -1 };
        let Some(r) = slot.2.as_ref().filter(|r| r.id == id) else { return -1 };
        let status = r.status;
        if clear { slot.2 = None; }
        if status == 2 { 0 } else { status }
    }

    pub(super) fn finish(id: u64, status: i32) {
        if let Ok(mut slot) = SLOT.lock() {
            if let Some(r) = slot.2.as_mut().filter(|r| r.id == id) {
                r.finished = Some(Instant::now());
                r.status = status;
            }
        }
    }

    /// Only advertise the app service when this phone exposes it.
    #[unsafe(no_mangle)]
    pub extern "C" fn skydive_launch_available() -> bool {
        SLOT.lock().is_ok_and(|slot| slot.0)
    }

    /// Monotonic queue or service time. No app identifiers are recorded.
    #[unsafe(no_mangle)]
    pub extern "C" fn skydive_launch_ms(id: u64, service: bool) -> i32 {
        let Ok(slot) = SLOT.lock() else { return -1 };
        let Some(r) = slot.2.as_ref().filter(|r| r.id == id) else { return -1 };
        let Some(picked) = r.picked else { return -1 };
        let elapsed = if service {
            r.finished.unwrap_or_else(Instant::now).duration_since(picked)
        } else { picked.duration_since(r.created) };
        elapsed.as_millis().min(i32::MAX as u128) as i32
    }

    pub(super) async fn serve(mut adapter: super::tcp::handle::AdapterHandle,
                              mut handshake: super::RsdHandshake) {
        use idevice::{RsdService, core_device::AppServiceClient};
        use tokio::time::timeout;
        if super::require_prepared_service(&handshake, &AppServiceClient::rsd_service_name()).is_err() {
            return std::future::pending().await;
        }
        let Some(owner) = Owner::register() else { return std::future::pending().await };
        let mut client = None;
        let mut listed = false;
        loop {
            // Prewarm when first polled. Never replay a possibly delivered
            // command. Discard an interrupted XPC stream before the next use.
            if client.is_none() {
                client = timeout(Duration::from_millis(850),
                    AppServiceClient::connect_rsd(&mut adapter, &mut handshake)).await.ok().and_then(Result::ok);
            }
            if !listed && let Some(active) = client.as_mut() {
                listed = true;
                match timeout(Duration::from_secs(8), active.list_apps(false, true, false, false, true)).await {
                    Ok(Ok(apps)) => set_apps(apps.into_iter().map(|app| (app.bundle_identifier, app.name))),
                    // A late answer must not be taken for the answer to a launch.
                    _ => { client = None; continue; }
                }
            }
            WAKE.notified().await;
            let Some((id, bundle, link)) = owner.next() else { continue };
            let Some(active) = client.as_mut() else {
                finish(id, -2);
                continue;
            };
            let result = timeout(Duration::from_millis(2500), async {
                match link {
                    Some(link) => active.open_link(&bundle, &link).await,
                    None => active.launch_application(&bundle, &[], false, false, None, None, None).await.map(|_| ()),
                }
            }).await;
            let status = match result {
                Ok(Ok(_)) => 1,
                Ok(Err(_)) => -3,
                Err(_) => -4,
            };
            if status != 1 { client = None; }
            finish(id, status);
        }
    }

    #[cfg(test)]
    #[test]
    fn scoped_requests() {
        assert_eq!(skydive_launch_begin(1), 0);
        let owner = Owner::register().unwrap();
        assert!(Owner::register().is_none());
        assert!(skydive_launch_available());
        let rt = tokio::runtime::Builder::new_current_thread().enable_time().build().unwrap();
        rt.block_on(async {
            let id = skydive_launch_begin(3);
            tokio::time::timeout(Duration::from_millis(50), WAKE.notified()).await.unwrap();
            assert_eq!(owner.next(), Some((id, "com.apple.Maps".into(), None)));
            finish(id, 1);
            assert!(skydive_launch_ms(id, false) >= 0 && skydive_launch_ms(id, true) >= 0);
            skydive_launch_poll(id, true);
        });
        assert_eq!(skydive_launch_begin(4), 0);
        let first = skydive_launch_begin(1);
        assert_ne!(first, 0);
        assert_eq!(skydive_launch_begin(2), 0);
        assert_eq!(owner.next(), Some((first, "com.apple.mobiletimer".into(), None)));
        assert_eq!(owner.next(), None);
        skydive_launch_poll(first, true);
        let second = skydive_launch_begin(2);
        finish(first, 1);
        assert_eq!(skydive_launch_poll(second, false), 0);
        assert_eq!(owner.next(), Some((second, "com.spotify.client".into(), None)));
        finish(second, 1);
        assert_eq!(skydive_launch_poll(second, false), 1);
        skydive_launch_poll(second, true);

        let open = |bundle: &str| unsafe { skydive_launch_bundle(bundle.as_ptr(), bundle.len()) };
        assert_eq!(open("com.apple.Preferences"), 0);
        set_apps([("com.apple.Preferences".into(), "Settings".into()), ("bad".into(), "a\tb".into())].into_iter());
        assert_eq!(open("com.apple"), 0);
        assert_eq!(open("bad"), 0);
        let mut buffer = [0u8; 64];
        let size = unsafe { skydive_apps_copy(buffer.as_mut_ptr(), buffer.len()) };
        assert_eq!(&buffer[..size], b"com.apple.Preferences\tSettings");
        assert_eq!(unsafe { skydive_apps_copy(std::ptr::null_mut(), 0) }, size);
        let settings = open("com.apple.Preferences");
        assert_eq!(owner.next(), Some((settings, "com.apple.Preferences".into(), None)));
        skydive_launch_poll(settings, true);
        let message = |link: &str| unsafe { skydive_open_message(link.as_ptr(), link.len()) };
        assert_eq!(message("https://example.com"), 0);
        assert_eq!(message("sms:1&body=a b"), 0);
        let text = message("sms:1&body=hi");
        assert_eq!(owner.next(), Some((text, "com.apple.MobileSMS".into(), Some("sms:1&body=hi".into()))));
        drop(owner);
        assert_eq!(unsafe { skydive_apps_copy(std::ptr::null_mut(), 0) }, 0);
        assert!(!skydive_launch_available());
        assert_eq!(skydive_launch_poll(settings, false), -1);
    }
}
