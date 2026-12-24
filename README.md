<img src="Examples/SkydiveMac/Icon.png" width="128" height="128" alt="App icon: a Mac and an iPhone that share one sound wave">

# Muse Control All Devices

Talk to [Muse](https://muse.ai) and have it use your iPhone and Mac for you: open apps, send texts, look things up, and read the screen out loud. It works by voice or from the Muse app, with your own Muse account.

> [!WARNING]
> This is an experiment, not a finished product. It gives an AI real control of your devices, and it can make mistakes. It is not an official Meta, OpenAI or Apple project.

## What it can do

- **Live voice calls.** Talk while you walk, and talk over Muse to interrupt it.
- **Hand simple things to Siri.** Music, timers, alarms, reminders and settings go straight to Siri, which is faster than tapping through apps. Muse works out what you mean first, so "play the Iron Man song" becomes "Play Back in Black by AC/DC".
- **Work in any app.** Muse reads the screen, taps, types, scrolls and opens apps.
- **Keep working while you talk.** Longer tasks run in the background, and you can ask how they are going or stop them.
- **Pick the right device.** The iPhone for texts, calls, music and notes. The Mac for websites, documents and files.
- **Stay out of your main chat.** Calls and device control happen in their own side chat in Muse.

| Device | State |
|:--|:--|
| iPhone | Works with Muse, including live voice calls |
| Mac | Works with Muse, including live voice calls |
| iPad | Not started |

Some newer parts are not yet confirmed on real devices. [Docs/muse.md](Docs/muse.md) lists them, explains how everything works, and shows how to add a device.

## Using it

- **Mac:** press Control-Space and speak. A small glass pill shows a wave: green when Muse listens, indigo when it talks, blue when it works. Click the wave to start a call, and again to end it. The microphone button mutes you while the call goes on, and so does squeezing your AirPods. The red square stops Muse, and so does pressing Escape twice.
- **iPhone:** open Skydive, tap the microphone and speak. The call goes on in every other app, and the Dynamic Island has buttons to mute yourself and to end the call. Squeezing your AirPods mutes you too. Muse keeps working while you are muted.
- **Talking to someone else:** say "Muse, hang on", and "Muse, I'm back" when you want it again. Muse may not always follow this, so mute if it has to be certain.

## Privacy and control

- While a session is on, Muse can see whatever is on the screen, including notifications. Your voice, screen text and pictures go to Meta’s Muse service.
- Banking, payment and password apps are refused, and so are screens that ask for a passcode or card.
- Buttons such as Send, Buy and Delete need your OK. Muse can still make mistakes, so keep an eye on it.

## What you need

- A Muse account, and a token from [gadgets.muse.ai/settings/sdk-tokens](https://gadgets.muse.ai/settings/sdk-tokens). Treat the token like a password.
- **For the Mac:** an Apple silicon Mac with macOS 26 or later, Xcode, and a Developer ID Application certificate.
- **For the iPhone:** a real iPhone with iOS 27 and Developer Mode on, a Mac with Xcode 27, and an Apple developer team that supports Network Extensions.

There is no ready-made download. You build and sign the apps yourself.

## Set up the Mac

```sh
git clone https://github.com/Ajitesh-lab/muse-control-all-devices.git
cd muse-control-all-devices
bash Scripts/build-mac.sh --install
bash Scripts/link-muse.sh --mac
```

The last command asks for your token, then links this Mac to Muse over Bluetooth. Follow the steps in Skydive Mac to finish.

## Set up the iPhone

[Build and install the app](#build-for-iphone) first. Then link it to Muse, with the iPhone unlocked and on the same Wi-Fi or connected by cable:

```sh
bash Scripts/link-muse.sh
```

<details>
<summary><strong>Pair this iPhone for the first time</strong></summary>

In **Settings → Phone control**, tap **Start pairing**. Wait for six digits to appear before leaving Skydive. Open the iPhone’s **Settings → Privacy & Security → Developer Mode**, select **Skydive**, and enter the code. Keep it private.

Return to Skydive and tap **Done** when the screen and touch checks finish. Future sessions reuse the saved pairing.

</details>

<details>
<summary><strong>Using Tailscale or another VPN?</strong></summary>

Skydive’s [embedded tunnel](Docs/embedded-tunnel.md) routes phone-control traffic back to the iPhone. Activating it can disconnect another VPN, including Tailscale. Stopping a session leaves the tunnel available for the next session.

To turn it off, open **Settings → Phone control → … → Disconnect** in Skydive. Reconnect your usual VPN if needed.

</details>

## Start it with one tap on iPhone

If Skydive keeps saying **Reconnecting**, the Muse app is probably not open. Open Muse first, then Skydive. A shortcut can do both for you.

**Make the shortcut**

1. Open Apple's **Shortcuts** app and tap **+**.
2. Add **Open App** and choose **Muse**.
3. Add **Wait** and set it to 2 seconds. Use a little more if Skydive still says Reconnecting.
4. Add **Hand off to Skydive**. It opens Skydive and starts talking to Muse. To only open the app, use **Open App** with **Skydive** instead.
5. Name it something like **Muse Time**. Avoid the words "call" and "ring", because Siri may phone someone.

Open Skydive once by hand before this, so you can allow the session, the microphone and phone control.

**Choose how to start it**

| Start with | Where to set it up |
|:--|:--|
| Your voice | Say "Hey Siri, Muse Time" |
| Action button | **Settings → Action Button → Shortcut** |
| Double or triple tap on the back | **Settings → Accessibility → Touch → Back Tap** |
| Home Screen icon | The shortcut's share menu → **Add to Home Screen** |
| A time, a place, or your headphones connecting | **Shortcuts → Automation → +**, then run this shortcut |

The iPhone has to be unlocked. "Hey Siri, hand off to Skydive" also works without a shortcut, but does not open Muse first.

## Build for iPhone

Use a **physical iPhone running iOS 27** with Developer Mode enabled. On the Mac, select Xcode 27, prepare the phone in Xcode, and use an Apple development team that supports the Network Extensions capability.

If you have not already cloned the project, do that as shown under [Set up the Mac](#set-up-the-mac). Install Git, Python 3, XcodeGen, ripgrep and Rust via rustup. Ensure both `cargo` and `rustup` are on your path.

```sh
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

Set your unique bundle ID and team ID in the ignored local configuration.

```xcconfig
PROBE_BUNDLE_ID = com.example.skydive
PROBE_TEAM = YOUR_TEAM_ID
```

```sh
bash Scripts/build-macos.sh
open CellUseDemo.xcodeproj
```

The [build script](Scripts/build-macos.sh) fetches the pinned dependencies, builds the Rust bridge, generates the Xcode project, compiles an unsigned device build, and runs the Swift package tests. Select the **CellUseDemo** scheme and your iPhone in Xcode. Choose **Product → Run** to sign and install **Skydive**.

## Inside

| Part | Code |
|:--|:--|
| iPhone screens, Muse connection and commands | `Examples/CellUseDemo/Muse/` |
| iPhone pairing and screen control | `Examples/CellUseDemo/ProbeModel.swift` |
| Dynamic Island and Lock Screen | `Examples/SkydiveActivity/` |
| Mac app | `Examples/SkydiveMac/` |
| Colours and wave shared by all of them | `Examples/SharedBrand/MuseTone.swift` |

Run every test with `bash Scripts/test-all.sh`, after building for iPhone once.

## License and credits

The code is under the [Apache License 2.0](LICENSE).

Grew from [Skydive for iOS](https://github.com/JuanQuenga/skydive-ios), where ChatGPT controls the iPhone. Built on [cell-use](https://github.com/Raynan00/cell-use/tree/61871a1df2ffe9850c13b599318b6c4e4292daee), [DeviceHub](https://github.com/JaviSoto/device-hub-ios) and [idevice](https://github.com/jkcoxson/idevice).

The app icon was made for this project. This project is independent of OpenAI. See [LICENSE](LICENSE), [NOTICE](NOTICE) and [third-party notices](THIRD_PARTY_NOTICES.md) for attribution.
