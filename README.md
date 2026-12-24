# Local Note Taker

Press **⌃⌥K T** when a call starts, press it again when it's over, and the transcript is there, with who said what.

- **Works with any call app.** Zoom, Slack huddles, Google Meet, Teams, FaceTime: it listens to your microphone and to what your Mac plays, so nothing joins the call.
- **Knows who is speaking.** Your side is always you. Voices on the other side are told apart; name a speaker once and they're recognized in later calls.
- **Uses the Mac's own speech recognition.** No third-party speech-to-text, no account, no cloud. Audio is never saved.
- **Stays out of the way.** It lives in the menu bar and shows a small live transcript that never takes the keyboard from your call.

## Install

You need a Mac with Apple silicon and macOS 26 or later.

```bash
git clone https://github.com/ccomkhj/local-note-taker
cd local-note-taker
./install.sh
```

The first time, a window walks you through the two permissions (microphone and system audio), your languages and the shortcut. Run `./install.sh` again to update.

> [!NOTE]
> Without an Apple developer certificate on your Mac, macOS treats every new build as a new app and asks for the permissions again after an update.

## Use

| | |
|---|---|
| Start and stop | **⌃⌥K T** (hold Control and Option, press K, then T), or the menu bar icon. Change it in Settings, to a single key if you like. |
| Name a speaker | Click their name at the top of the note. Two speakers who are the same person? Give them the same name. |
| Fix a line | Right-click it: change who said it, or edit the text. |
| Get the text out | ⇧⌘C copies the whole transcript. Each note is also a Markdown file in `~/Meeting Notes`. |
| Speak several languages | Tick them in Settings. The app finds out which one a call is in; the button in the live transcript changes it by hand. |
| Leave yourself out for a moment | Click **You** in the live transcript. Muting yourself in the call app doesn't mute the notes. |

If you forget to stop, it stops by itself shortly after the call app lets go of the microphone and the others have gone quiet.

In a meeting room without a call it separates the voices the microphone hears.

## Good to know

- **Headphones give the best result.** With loudspeakers, your microphone hears the others too. The app removes those doubled words, but it can't undo two people talking at once.
- **Speaker separation makes mistakes**, mostly with short interjections, people talking over each other and very similar voices. [How well it does](docs/voice-model.md).
- **Not yet tried in live calls.** The whole path from live sound to the saved note is tested automatically, with synthetic voices played aloud and with recorded meetings. Do a short trial call before you rely on it.
- **One language per call.** Apple's recognizer can't follow a conversation that mixes them.
- **Tell people you're taking notes.** In many places recording or transcribing a conversation without consent is illegal.

## How it works

[docs/design.md](docs/design.md) explains the parts and why they are built the way they are.

```bash
swift test              # the logic; also runs on Linux
scripts/build-app.sh    # builds build/Local Note Taker.app
"build/Local Note Taker.app/Contents/MacOS/LocalNoteTaker" --transcribe me.wav others.wav en-US
```
