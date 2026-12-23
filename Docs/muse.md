# Muse Control All Devices

One Muse account that can use all of your devices. Each device runs a small Skydive app that joins the account as a Muse device and offers commands, such as "open an app" or "text someone". No API keys and no server of our own.

This started as [skydive-ios](https://github.com/JuanQuenga/skydive-ios), where ChatGPT controls the iPhone. Here, Muse does. The older ChatGPT files are still in the repo but are not part of the app. See `NOTICE` for credits. This is not an official Meta, OpenAI or Apple project.

## Devices

| Device | Name in Muse | Code | State |
|:--|:--|:--|:--|
| iPhone | Skydive iPhone | `Examples/CellUseDemo/Muse/` | Works with real Muse. One-step texting is new and not yet confirmed on the phone. |
| Mac | Skydive Mac | `Examples/SkydiveMac/` | Works with real Muse. Live voice calls connect and Muse answers; the latest screen-reading fixes are not yet confirmed on a call. |
| iPad | | | Not started. Needs landscape, its own pairing and its own link. |

### Which device Muse uses

- **Named device:** always that one.
- **Email and calendar:** Muse's own Gmail and Google Calendar connectors.
- **iPhone:** texts, WhatsApp, Snapchat, calls, alarms, notes, reminders, music and anything only on the phone.
- **Mac:** websites, browser tabs, documents, files and Mac apps.

Each device tells Muse this in `whenToUse` (`MuseCatalog.swift`, `MacCatalog.swift`). Keep them in agreement when adding a device.

## Talking on the Mac

Control-Space, or the microphone button, starts a live voice call with the user's own Muse. There is nothing to type.

- `MuseCall` opens its own encrypted connection for the call. `MuseCallRules` decides what may be heard, and is tested without a network. Both follow Meta's Muse Gadget SDK.
- `MacSound` runs the microphone and speaker with echo cancellation, so the user can talk over Muse. Without it, the microphone rests while Muse speaks.
- `MacTalk` reconnects a dropped call and keeps what was said while connecting. It stops after 5 quiet minutes or when the Mac is locked.
- Escape twice stops everything. Moving the mouse while Muse works stops the action, until the user speaks again or lets go for 10 seconds without a call.
- Muse cannot press Control-Space, so it can never switch the microphone on itself.

## How it fits together

1. **Link** (`MusePairing`, `MuseAPI`, `MuseVault`): a one-time setup over Bluetooth. The result is kept in the device's Keychain.
2. **Connection** (`MuseNoise`, `MuseChannel`, `MuseLink`): an encrypted connection to Muse. It registers the device's name, commands and guide.
3. **Commands** (`MuseCommands`, `MacCommands`): everything Muse sends is checked before anything happens.
4. **Safety** (`MuseGuard`, `MacGuard`, `MuseIcon`): blocks banking and password apps and private screens, and asks for a yes before sending, buying or deleting.
5. **Hands and eyes** (`MusePhone`, `MacPilot`, `MuseScreen`): taps, types, and reads the screen on the device itself.

## Add another device

1. Make a `MuseProfile` with its own display name, commands and guide. Say plainly when Muse should use it.
2. Write the commands and their checks, with tests that use a fake device, as in `Tests/Muse/` and `Tests/Mac/`.
3. Give it its own link. Two devices must never share one.
4. Add its tests to `Scripts/test-all.sh`.

## Everyday commands

| Command | What it does |
|:--|:--|
| `bash Scripts/build-glide-pairing.sh` | Builds the iPhone control library |
| `bash Scripts/test-all.sh` | Builds the iPhone app and runs every test. Needs the library, and `xcodegen generate --spec project.yml`. |
| `bash Scripts/build-mac.sh --install` | Builds and installs Skydive Mac |
| `bash Scripts/link-muse.sh` | Links the iPhone to Muse. Add `--mac` for this Mac. |

Never commit Muse tokens, pairing files or `Config/Local.xcconfig`. Git already ignores the last one.
