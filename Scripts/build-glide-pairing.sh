#!/bin/bash
# Work on a private build copy. Keep DeviceHub's pinned checkout and verification intact.
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_root/.build/devicehub"
python3 BuildSupport/bootstrap_idevice.py
out="$PWD/../glide-pairing"
mkdir -p "$out"/{Rust,Vendor}
cp -R Scripts BuildSupport "$out/"
rsync -a --exclude=.git Vendor/idevice/ "$out/Vendor/idevice/"
cp -R Rust/{Cargo.toml,Cargo.lock,DeviceHubFFI} "$out/Rust/"
cd "$out"
python3 - "$project_root" <<'PY'
import hashlib
import json
from pathlib import Path
import subprocess
import sys

project = Path(sys.argv[1])
lock = Path('Rust/Cargo.lock')
lock_spec = json.loads((project / 'dependencies.json').read_text())['deviceHub']['rustLockPatch']
lock_patch = project / lock_spec['path']
if hashlib.sha256(lock.read_bytes()).hexdigest() != lock_spec['before']:
    raise SystemExit('Pinned Device Hub Cargo.lock checksum differs.')
if hashlib.sha256(lock_patch.read_bytes()).hexdigest() != lock_spec['sha256']:
    raise SystemExit('Device Hub Cargo.lock patch checksum differs.')
subprocess.run(['patch', '--batch', '--forward', '-F', '0', str(lock), str(lock_patch)], check=True)
if hashlib.sha256(lock.read_bytes()).hexdigest() != lock_spec['after']:
    raise SystemExit('Patched Device Hub Cargo.lock checksum differs.')

def patch(path, changes):
    p = Path(path)
    s = p.read_text()
    for before,after in changes:
        assert s.count(before)==1, before
        s = s.replace(before,after)
    p.write_text(s)
patch('Vendor/idevice/idevice/Cargo.toml', [
('rsa = { version = "0.9", optional = true, features = ["sha2"] }',
 'rsa = { version = "0.9", optional = true, features = ["sha2"] }\nrand_core = { version = "0.6", optional = true, features = ["getrandom"] }'),
('  "dep:sha2",\n  "dep:rsa",\n]\nrestore = [', '  "dep:sha2",\n  "dep:rand_core",\n]\nrestore = [')])
# Remote pairing uses Ed25519. Import its signing trait and the OS RNG directly.
patch('Vendor/idevice/idevice/src/services/core_device/app_service.rs', [
    ('    pub async fn list_processes(', '''    /// Bring an app forward and hand it a link. A URL is encoded as its relative part, like `ExecutableUrl`.
    pub async fn open_link(&mut self, bundle_id: &str, link: &str) -> Result<(), IdeviceError> {
        let req = crate::plist!({
            "applicationSpecifier": { "bundleIdentifier": { "_0": bundle_id } },
            "options": {
                "arguments": Vec::<String>::new(),
                "environmentVariables": plist::Dictionary::new(),
                "standardIOUsesPseudoterminals": true,
                "startStopped": false,
                "terminateExisting": false,
                "user": { "active": true },
                "payloadURL": { "relative": link },
                "platformSpecificOptions": plist::Value::Data(plist_to_xml_bytes(&plist::Dictionary::new())),
            },
        });
        let req: XPCObject = req.into();
        let mut req = req.to_dictionary().unwrap();
        req.insert("standardIOIdentifiers".into(), crate::xpc::Dictionary::new().into());
        let res = self.inner.invoke("com.apple.coredevice.feature.launchapplication", Some(req)).await?;
        match res.as_dictionary().and_then(|r| r.get("processToken")) {
            Some(_) => Ok(()),
            None => Err(IdeviceError::UnexpectedResponse("missing processToken in launch response".into())),
        }
    }

    pub async fn list_processes('''),
])
patch('Vendor/idevice/idevice/src/remote_pairing/mod.rs', [
('use ed25519_dalek::{Signature, VerifyingKey};', 'use ed25519_dalek::{Signature, Signer, VerifyingKey};'),
('use rsa::{rand_core::OsRng, signature::SignerMut};', 'use rand_core::OsRng;')])
patch('Vendor/idevice/idevice/src/remote_pairing/rp_pairing_file.rs', [
('use rsa::rand_core::OsRng;', 'use rand_core::OsRng;')])
patch('Vendor/idevice/idevice/src/remote_pairing/responder.rs', [
('use rsa::signature::SignerMut as _;', 'use ed25519_dalek::Signer as _;'),
('    inner: R,\n    host_info: PairableHostInfo,','    inner: R,\n    pending_code: Option<Zeroizing<String>>,\n    host_info: PairableHostInfo,'),
('            sequence_number: 0,','            pending_code: None,\n            sequence_number: 0,'),
('    pub fn new(inner: R, host_info: PairableHostInfo) -> Self {','''    pub fn new_code() -> Zeroizing<String> {
        Zeroizing::new(format!("{:06}", rand::rng().random_range(0..1_000_000)))
    }

    pub fn with_code(mut self, code: Zeroizing<String>) -> Self {
        self.pending_code = Some(code);
        self
    }

    pub fn new(inner: R, host_info: PairableHostInfo) -> Self {'''),
('let pin = format!("{:06}", rand::rng().random_range(0..1_000_000));','let pin = self.pending_code.take().unwrap_or_else(Self::new_code);'),
('deliver_pin_before_m2(pin, pin_callback,','deliver_pin_before_m2(pin.to_string(), pin_callback,')])
# iOS reads a key before a modifier that arrives in the same report, so Command-A typed "a".
# Press and release modifiers around the key, as a real keyboard does. Hold keys briefly.
patch('Rust/DeviceHubFFI/src/protocol.rs',[
('const INPUT_TAP_HOLD: Duration = Duration::from_millis(50);\n', '''const INPUT_TAP_HOLD: Duration = Duration::from_millis(50);
const KEY_TAP_HOLD: Duration = Duration::from_millis(20);
const MODIFIER_LEAD: Duration = Duration::from_millis(20);
const ACTIVE_CAPTURE: Duration = Duration::from_secs(4);
const IDLE_CAPTURE: Duration = Duration::from_millis(850);
'''),
('''            sink.replace(keyboard_usages(&next)?)
                .await
                .map_err(|error| classify_hid_error(error, "keyboard_input"))?;
            cleanup.pressed_keys = next;
            tokio::time::sleep(INPUT_TAP_HOLD).await;
            sink.replace(keyboard_usages(&previous)?)
''', '''            let full = keyboard_usages(&next)?;
            let mut held = full.clone();
            if !previous.contains_key(&usage) {
                held.remove(
                    &KeyboardUsage::new(usage)
                        .map_err(|error| classify_hid_error(error.into(), "keyboard_input"))?,
                );
            }
            // Cleanup must also release modifiers if a later report fails.
            cleanup.pressed_keys = next;
            if modifiers != 0 {
                sink.replace(held.clone())
                    .await
                    .map_err(|error| classify_hid_error(error, "keyboard_input"))?;
                tokio::time::sleep(MODIFIER_LEAD).await;
            }
            sink.replace(full)
                .await
                .map_err(|error| classify_hid_error(error, "keyboard_input"))?;
            tokio::time::sleep(KEY_TAP_HOLD).await;
            if modifiers != 0 {
                sink.replace(held)
                    .await
                    .map_err(|error| classify_hid_error(error, "keyboard_input"))?;
                tokio::time::sleep(MODIFIER_LEAD).await;
            }
            sink.replace(keyboard_usages(&previous)?)
'''),
('            vec![vec![0x04, 0x05, 0xE0, 0xE1], vec![0x05, 0xE1]]\n', '''            vec![
                vec![0x05, 0xE0, 0xE1],
                vec![0x04, 0x05, 0xE0, 0xE1],
                vec![0x05, 0xE0, 0xE1],
                vec![0x05, 0xE1]
            ]
'''),
('''        let mut failed_keyboard = MockKeyboardStateSink {
            fail_at: Some(2),''', '''        let mut failed_keyboard = MockKeyboardStateSink {
            fail_at: Some(3),'''),
('            vec![vec![0x04, 0xE0, 0xE7], Vec::new()]\n', '            vec![vec![0xE0, 0xE7], vec![0x04, 0xE0, 0xE7], vec![0xE0, 0xE7]]\n'),
])
patch('Rust/DeviceHubFFI/src/protocol.rs',[
('    let deadline = tokio::time::sleep(Duration::from_secs(120));\n    tokio::pin!(deadline);\n',''),
("                _ = &mut deadline => break 'probe Ok(()),\n",""),
('            tokio::time::sleep(Duration::from_secs(1)).await;\n            Ok::<(), PublicFailure>(())','''            // Full-size pictures all the time heat the phone. Go fast only around input.
            let taken = tokio::time::Instant::now();
            loop {
                tokio::time::sleep(Duration::from_millis(65)).await;
                let input = Duration::from_millis(last_input.load(std::sync::atomic::Ordering::Relaxed));
                if began.elapsed() < input + ACTIVE_CAPTURE || taken.elapsed() >= IDLE_CAPTURE { break; }
            }
            Ok::<(), PublicFailure>(())'''),
('                     ControlCommand::ReleaseAllInput)','''                     ControlCommand::HardwareButton(crate::model::HardwareButtonIntent {
                         button: DhHardwareButton::Home, phase: DhButtonPhase::Tap
                     }) | ControlCommand::ReleaseAllInput)'''),
('    let screenshot = stage(\n        SCREENSHOT_TIMEOUT,','''    read_probe_frame(&mut screenshot_client, emitter).await
}

async fn read_probe_frame(
    screenshot_client: &mut ScreenCaptureServiceClient<Box<dyn idevice::ReadWrite>>,
    emitter: &EventEmitter,
) -> Result<crate::png::PngDimensions, PublicFailure> {
    let screenshot = stage(
        SCREENSHOT_TIMEOUT,'''),
("    let result = 'probe: loop {", """    let mut screen = open_screenshot_service(readiness, adapter, handshake).await?;
    let began = tokio::time::Instant::now();
    let last_input = std::sync::atomic::AtomicU64::new(0);
    let result = 'probe: loop {"""),
('                    // The PNG runtime admits touch, keyboard and cleanup only.\n', '''                    last_input.store(began.elapsed().as_millis() as u64, std::sync::atomic::Ordering::Relaxed);
                    // The PNG runtime admits touch, keyboard and cleanup only.
'''),
('            let dimensions = capture_screenshot(readiness, adapter, handshake, emitter).await?;', '''            // Reuse the service between frames. Reconnect if iOS closes it.
            let dimensions = match read_probe_frame(&mut screen, emitter).await {
                Ok(frame) => frame,
                Err(_) => {
                    screen = open_screenshot_service(readiness, adapter, handshake).await?;
                    read_probe_frame(&mut screen, emitter).await?
                }
            };'''),
('    emitter.listener_ready(port)?;', '''    emitter.listener_ready(port)?;
    let code = PairableHost::<RpPairingSocket<TcpStream>>::new_code();
    emitter.pairing_code(code.to_string())?;'''),
('let mut host = PairableHost::new(socket, host_info);','let mut host = PairableHost::new(socket, host_info).with_code(code);')])
# The dependency in this build directory is the verified snapshot with the change above.
p=Path('Scripts/build-protocol-xcframework.sh')
s=p.read_text().replace('python3 "$REPOSITORY_ROOT/BuildSupport/bootstrap_idevice.py"','')
p.write_text(s)
PY
python3 ../../Scripts/enable-quick-launch.py
bash Scripts/build-protocol-xcframework.sh
rsync -a Rust/Artifacts/DeviceHubFFI.xcframework/ ../devicehub/Rust/Artifacts/DeviceHubFFI.xcframework/
