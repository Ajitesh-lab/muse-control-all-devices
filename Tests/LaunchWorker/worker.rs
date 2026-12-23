#![allow(dead_code)]
extern crate self as idevice;
use std::sync::atomic::{AtomicUsize, Ordering::SeqCst};
static CONNECTIONS: AtomicUsize = AtomicUsize::new(0);
static REQUESTS: AtomicUsize = AtomicUsize::new(0);
mod tcp {
    pub mod handle {
        pub struct AdapterHandle;
    }
}
struct RsdHandshake;
fn require_prepared_service(_: &RsdHandshake, _: &str) -> Result<(), ()> {
    Ok(())
}
trait RsdService {
    fn rsd_service_name() -> String;
}
mod core_device {
    use super::*;
    pub struct AppServiceClient;
    pub struct AppListEntry {
        pub bundle_identifier: String,
        pub name: String,
    }
    impl RsdService for AppServiceClient {
        fn rsd_service_name() -> String {
            "appservice".into()
        }
    }
    impl AppServiceClient {
        pub async fn connect_rsd(
            _: &mut tcp::handle::AdapterHandle,
            _: &mut RsdHandshake,
        ) -> Result<Self, ()> {
            CONNECTIONS.fetch_add(1, SeqCst);
            Ok(Self)
        }
        pub async fn list_apps(
            &mut self,
            clips: bool,
            removable: bool,
            hidden: bool,
            internal: bool,
            default: bool,
        ) -> Result<Vec<AppListEntry>, ()> {
            assert!(!clips && removable && !hidden && !internal && default);
            Ok(vec![AppListEntry { bundle_identifier: "com.apple.Preferences".into(), name: "Settings".into() }])
        }
        pub async fn open_link(&mut self, target: &str, link: &str) -> Result<(), ()> {
            assert_eq!((target, link), ("com.apple.MobileSMS", "sms:1&body=hi"));
            REQUESTS.fetch_add(1, SeqCst);
            Ok(())
        }
        pub async fn launch_application(
            &mut self,
            target: &str,
            args: &[&str],
            kill: bool,
            suspended: bool,
            _: Option<()>,
            _: Option<()>,
            _: Option<()>,
        ) -> Result<(), ()> {
            assert!(args.is_empty() && !kill && !suspended);
            REQUESTS.fetch_add(1, SeqCst);
            if target == "com.apple.Maps" {
                std::future::pending().await
            } else {
                Ok(())
            }
        }
    }
}
include!("quick-launch.rs");

#[tokio::test(start_paused = true)]
async fn connection_reuse_and_timeout() {
    use quick_launch::*;
    let worker = tokio::spawn(serve(tcp::handle::AdapterHandle, RsdHandshake));
    tokio::task::yield_now().await;
    for target in [1, 2, 3, 1] {
        let id = skydive_launch_begin(target);
        assert_ne!(id, 0);
        tokio::task::yield_now().await;
        if target == 3 {
            assert_eq!(CONNECTIONS.load(SeqCst), 1);
            tokio::time::advance(std::time::Duration::from_secs(3)).await;
            tokio::task::yield_now().await;
        }
        assert_eq!(
            skydive_launch_poll(id, true),
            if target == 3 { -4 } else { 1 }
        );
    }
    let open = |bundle: &str| unsafe { skydive_launch_bundle(bundle.as_ptr(), bundle.len()) };
    assert_eq!(open("com.example.unknown"), 0);
    let id = open("com.apple.Preferences");
    assert_ne!(id, 0);
    tokio::task::yield_now().await;
    assert_eq!(skydive_launch_poll(id, true), 1);
    let link = "sms:1&body=hi";
    let id = unsafe { skydive_open_message(link.as_ptr(), link.len()) };
    tokio::task::yield_now().await;
    assert_eq!(skydive_launch_poll(id, true), 1);
    assert_eq!(REQUESTS.load(SeqCst), 6);
    assert_eq!(CONNECTIONS.load(SeqCst), 2);
    worker.abort();
    let _ = worker.await;
    assert!(!skydive_launch_available());
}
