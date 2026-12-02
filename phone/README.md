# Symbiscord for Symbian Belle (Qt Quick 1.1)

A native-feeling QML client: Belle status bar and toolbar, Symbian Qt Quick Components,
a dark Discord-ish theme for the AMOLED. All networking goes to the relay over plain HTTP.

## What's in it

| File | What |
|---|---|
| `main.cpp` | Tiny launcher. Loads QML from the memory card if present (dev loop), else from the `.sis` |
| `qml/main.qml` | `PageStackWindow`, navigation, mention tone/haptics/banner, clipboard |
| `qml/Client.qml` | All networking + state: bootstrap, long-poll, reconnect/backoff, outbox, models |
| `qml/ChatPage.qml` | Conversation: header with typing indicator, list, composer, swipe to hop channels |
| `qml/MessageDelegate.qml` | One message, kept deliberately cheap to render |
| `qml/ServersPage.qml`, `ChannelsPage.qml`, `SetupPage.qml` | The other screens |
| `qml/js/util.js` | Pure helpers (grouping, time formatting, model flattening) |

## Build the .sis (one time)

You need a Windows machine or VM with the archived **Qt SDK 1.2.1**, which bundles the Symbian
toolchain, Qt 4.7.4/4.8 and Qt Quick Components 1.1 for Symbian. (This is from memory of the 2012
SDK layout and has not been checked against a current archive mirror. Community mirrors and
Symbian dev forums are the place to find the installer today.)

1. Open `symbiscord.pro` in Qt Creator → select the **Symbian Belle** (or Anna) device target.
2. Build → **Release**. Then *Build → Create Symbian package* (or run `make sis` in the build dir).
3. Copy `Symbiscord.sis` to the phone and open it. Delight's InstallServer mod installs unsigned packages.
   If it complains about Qt Quick Components / Qt Mobility, install those `.sis` from the SDK's
   `Symbian/sis/` folder first (Belle firmwares usually already have them).

## The fast dev loop (no rebuilds)

Build once with `qmake CONFIG+=dev` (release builds ignore the memory card, since
`E:\Data` is writable by every app). A dev build checks these paths in order and loads the first `main.qml` it finds:

```
E:\Data\Symbiscord\qml\main.qml     (N8 mass memory)
F:\Data\Symbiscord\qml\main.qml     (microSD)
C:\Data\Symbiscord\qml\main.qml
```

So: connect the N8 by USB in Mass Storage mode, copy this repo's `phone/qml` folder to
`E:\Data\Symbiscord\qml`, unplug and launch. Edit, copy, relaunch. Delete the folder to go
back to the QML baked into the `.sis`.

## Things that only hardware can confirm

The QML can't run on the Mac this was written on (no Qt 4 / Symbian runtime). It was checked
structurally: all JS parses, the model-flattening logic is unit-tested against real relay output,
and the relay side is fully tested. These parts rely on platform behaviour I could not execute:

- **Swipe between channels**: the vertical list sits in a horizontal rubber-band `Flickable`.
  Nested flickables steal drags by direction in Qt 4, but the feel needs tuning on the device
  (threshold is 70 px in `ChatPage.qml`). The `‹ ›` arrows in the header do the same thing either way.
- **Split-screen keyboard**: `ChatPage.kbHeight` lifts the composer by `inputContext.height`.
  If the composer ends up hidden or floating, adjust that one binding.
- **Mention tone**: `Sound.qml` plays `C:\Data\Symbiscord\sounds\ping.wav` (installed by the
  `.sis`). Haptics use `ThemeEffect`/`HapticsEffect` from QtMobility. Both sit behind `Loader`s,
  so if a module is missing the app still runs, just silently.
- **`Text.StyledText`** for message formatting (Qt Quick 1.1). If your Qt build lacks it, change
  `textFormat` in `MessageDelegate.qml` to `Text.RichText` (slower) or `Text.PlainText` with `body`.

## Performance notes (why the UI code looks the way it does)

- One `ListView` with plain delegates, `cacheBuffer` for smooth flicks, about 100 messages kept in memory
  (older pages load as you scroll up, and get trimmed again when you return to the bottom).
- No `clip`, no `Loader`, no animations inside delegates. Images are async, fixed `sourceSize`,
  `smooth: false`, already the right size and pre-rounded by the relay.
- Markdown, mention resolution and emoji handling are done on the relay, never in phone JS.
- Recent channels are cached in JS, so switching back is instant (then it quietly fetches anything newer).
- Long timestamps live in JS, never in QML `real` properties: `qreal` is a 32-bit float on Symbian ARM.
