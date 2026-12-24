# Muse Control All Devices

One Muse account that can use all of your devices. Each device runs a small Skydive app that joins the account as a Muse device and offers commands, such as "open an app" or "text someone". No API keys and no server of our own.

This started as [skydive-ios](https://github.com/JuanQuenga/skydive-ios), where ChatGPT controls the iPhone. Here, Muse does. See `NOTICE` for credits. This is not an official Meta, OpenAI or Apple project.

## Devices

| Device | Name in Muse | Code | State |
|:--|:--|:--|:--|
| iPhone | Skydive iPhone | `Examples/CellUseDemo/Muse/` | Works with real Muse. Live voice calls work. One-step texting, talking over Muse and blocking repeated actions are not yet confirmed on the phone. |
| Mac | Skydive Mac | `Examples/SkydiveMac/` | Works with real Muse. Live voice calls connect and Muse answers; the latest screen-reading fixes and talking over Muse are not yet confirmed on a call. |
| iPad | | | Not started. Needs landscape, its own pairing and its own link. |

### Which device Muse uses

- **Named device:** always that one.
- **Email and calendar:** Muse's own Gmail and Google Calendar connectors.
- **iPhone:** texts, WhatsApp, Snapchat, calls, alarms, notes, reminders, music and anything only on the phone.
- **Mac:** websites, browser tabs, documents, files and Mac apps.

Each device tells Muse this in `whenToUse` (`MuseCatalog.swift`, `MacCatalog.swift`). Keep them in agreement when adding a device.

## Talking on the Mac

Control-Space, or a click on the wave, starts a live voice call with the user's own Muse. There is nothing to type.

- `MuseCall` opens its own encrypted connection for the call. `MuseCallRules` decides what may be heard, and is tested without a network. Both follow Meta's Muse Gadget SDK.
- Every call, on every device, happens in one side chat, never in the user's main Muse chat. `MuseSideChat` works out its id from the user's Muse, so the iPhone and the Mac share it. `MuseLink` finds or starts the chat when it connects. A call that Muse puts in any other chat is ended.
- `MuseSound` runs the microphone and speaker with echo cancellation, so the user can talk over Muse. Without it, the microphone rests while Muse speaks.
- `MuseTalk` reconnects a dropped call and keeps what was said while connecting. It stops after 5 quiet minutes or when the Mac is locked.
- Escape twice stops everything. Moving the mouse while Muse works stops the action, until the user speaks again or lets go for 10 seconds without a call.
- The pill shows only the wave at rest. Each control does one thing: the wave starts and ends a call, the microphone button mutes, the square stops everything, the dots show more. Words appear when Muse talks or the user has to know something. Stop stays visible while Muse can use the Mac. `MuseTone` holds the colours for every device.
- Muting keeps the call open and sends Muse silence (`MuseSound.isMuted`). `MacMute` lets an AirPods squeeze do the same, through the mute gesture macOS offers during a call. Every call starts unmuted. Muse cannot press the button, because it may not use Skydive itself. The squeeze is not yet confirmed on a call.
- Muse cannot press Control-Space, so it can never switch the microphone on itself.

## Talking on the iPhone

The microphone button in Skydive starts phone control and the same live call as on the Mac. The call goes on in every other app.

- During a call there are three buttons: the microphone mutes, the phone ends the call, the square stops everything. Muting does not stop what Muse is doing. Without it, Muse listens also while it works, so the user can always stop it by speaking.
- The Dynamic Island and Lock Screen have a button to start a call, and to mute or end one. Muting works on a locked iPhone; unmuting (`UnmuteIntent`) needs it unlocked. Not yet confirmed on a call. The **Talk to Muse** shortcut does the same and can be put on the Action button. It opens Skydive only when no session is running, because phone control has to start there.
- **"Hey Siri, hand off to Skydive"** (`CallSkydiveIntent`) opens Skydive, starts phone control if needed, and starts the call. It never hangs up. Phrases must not contain "call" or "ring", because Siri then phones a real number. A locked iPhone has to be unlocked first.
- The call starts at once. Phone control connects beside it (`MuseSession.attach`) and can take many seconds. Commands from Muse wait up to 8 seconds for it. If it cannot connect, the call goes on without it.
- The user can hear how the call is doing (`MuseChime`): a ring while calling, two low blips while reconnecting, a rising sound when Muse is there and a falling one when the call is lost. `MuseCall` pings Muse, so a lost network is noticed after about 8 seconds instead of staying silent.
- One press of the AirPods mutes and unmutes (`PhoneMute`). iOS sends it without CallKit, and silences the microphone itself as well. Not yet confirmed on a call.
- `MuseAudioSession` is the only place that sets up the iPhone's sound. `MuseKeepAlive` plays silence all the time, and would switch the microphone off if it set it up itself.
- `MuseEngine` holds the microphone and speaker of a call. iOS stops the sound whenever headphones or the speaker take over, also right after a call starts. Always resume the same engine: building a new one makes iOS switch again, in an endless loop with no sound and a frozen screen. Starting and stopping runs on `MuseSoundQueue`, never on the main thread. `muse-sound.json` lists the iPhone's error codes, also when a call could not start.
- Talking over Muse: `MuseEar` notices the user from the microphone's loudness and silences Muse at once, without waiting for Muse to notice. Tapping the wave does the same. `Library/Caches/muse-sound.json` holds numbers about the last call's sound, with no sound and no words.
- `MuseRepeats` stops Muse from opening an app again that the user closed, or sending the same text twice within 90 seconds. It also stops the same longer text from being typed a third time within 4 minutes, and tells Muse to check what is missing instead.
- `phone.siri` types one request to Siri in the Home Screen search ("Search or Ask" in iOS 27) and presses Return. It is the quickest way to do one thing that is built into the iPhone, such as music, timers, alarms, reminders and settings. Muse works out what the user means, such as the title and artist of a song. Texts, other apps and anything with several steps stay with the other commands. Requests that call, text, delete or unlock need a yes, and payment apps stay blocked (`MuseGuard.check(siri:)`). Not yet confirmed on the phone, including whether typing to Siri ends a call the way speaking to it does.
- `MuseSiriFirst` turns back the first try to open Clock, Music or Reminders and points Muse to `phone.siri`. The next try within a minute goes through, for when Siri failed or the user wants to see the app.
- `Library/Caches/muse-steps.json` lists the last 40 actions with their time and result, and why Siri or an app did not open. It holds no typed text and nothing from the screen.
- If Muse has not been open for a while, Skydive can stay on "Reconnecting". Opening the Muse app first fixes it. The README shows a shortcut that does both.
- A phone call or Siri ends the call with Muse, because iOS may not give the microphone back in the background. The session goes on. In the first 10 seconds of a call `MuseSound` takes the microphone back instead, because Siri may still be finishing.

## Talking while Muse works

- Talking over Muse silences its voice only. `MuseCall.interrupt` does not send `response.cancel`, because that also cancels the task behind the answer.
- `phone.run` and `mac.run` with `background=true` hand the device up to 60 steps (`MuseJobs`). They go on while Muse talks. Several tasks wait in line, because there is one pair of hands. Muse can look at the screen between two steps, and `phone.jobs` / `mac.jobs` shows progress or stops a task.
- On the Mac, a longer task pauses while the user has the mouse and then goes on.
- `MuseBusy` keeps "working" steady between two actions, so the pill and the Dynamic Island do not blink.
- On a call, Muse says "Okay, on it" when it starts, never "I'll try", and then stays silent until it is done. This is only an instruction in the catalogs, so Muse may not always follow it.

### Talking to other people

- If the user is clearly talking to someone else, Muse should do nothing and stay silent. If it is not sure, it should not act.
- **"Muse, hang on"** makes Muse ignore everything until **"Muse, I'm back"**. A task that is already running goes on, and telling Muse to stop still works. The microphone stays on, so a call still ends after 5 quiet minutes.
- `MuseManners` holds the wording for every device. It is part of the main commands and goes along with every result on a call. These are only instructions, so Muse may not always follow them, and they are not yet confirmed on a call. Muting is the sure way.
- `MuseEar` goes by loudness, so someone nearby can still cut Muse off while it speaks.
- Muse has a filter of its own for speech that is not meant for it, but only for calls from its wearable class (`mcu-wearable`). It is off here, because Meta's SDK notes that it loses the first sentences of a call.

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
