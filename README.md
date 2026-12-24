# Local Note Taker

Press **⌃⌥K T** when a call starts, press it again when it's over, and the transcript is there, with who said what.

- **Works with any call app.** Zoom, Slack huddles, Google Meet, Teams, FaceTime: it listens to your microphone and to what your Mac plays, so nothing joins the call.
- **Knows who is speaking.** Your side is always you. Voices on the other side are told apart; name a speaker once and they're recognized in later calls.
- **Recognizes speech on your Mac.** Open models, downloaded once; no account, no cloud. Audio is never saved.
- **Hands the rest to Claude, if you like.** One click turns a transcript into a report, written by Claude Code on your Mac after a template you can edit.
- **Stays out of the way.** It lives in the menu bar and shows a small live transcript that never takes the keyboard from your call.

## Install

You need a Mac with Apple silicon, macOS 15 or later, and room for the speech models: 3.9 GB for English, 1.6 GB for other languages. 16 GB of memory is recommended.

```bash
git clone -b main https://github.com/ccomkhj/local-note-taker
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
| Get a report | **Write Report** (⌘R) in the note. See [below](#reports-by-claude). |
| Hide the live transcript | The crossed-out eye, for example while you share your screen. The menu bar icon brings it back. |
| Fix a line | Right-click it: change who said it, or edit the text. |
| Get the text out | ⇧⌘C copies the whole transcript. Each note is also a Markdown file in `~/Meeting Notes`. |
| Speak several languages | Tick them in Settings. The app finds out which one a call is in; the button in the live transcript changes it by hand. |
| Leave yourself out for a moment | Click **You** in the live transcript. Muting yourself in the call app doesn't mute the notes. |

If you forget to start, a small window offers it when a call begins. If you forget to stop, it stops by itself shortly after the call app lets go of the microphone and the others have gone quiet.

### In the office

Put the Mac on the table and press the same shortcut; no call is needed. The voices in the room are told apart, and people who join by video get their own names next to them. You start out as one of the speakers: click yours and choose **This is me**, and the app will try to recognize you next time.

Put it in the middle of the table if you can: the closer the voices, the better the notes. If you wear AirPods, the app uses the Mac's own microphone anyway, because theirs would only pick up you. Expect more mistakes than in a call, both in the words and in who said them.

The note ends when you press the shortcut, close the lid, or nobody has talked for 20 minutes. The display may go dark in between.

### Reports by Claude

With [Claude Code](https://claude.com/claude-code) on your Mac (run `claude` once in the Terminal to log in), the app can hand a transcript over and keep the answer: a title, decisions, tasks with names, open questions and what was discussed. It appears in the note and as a second Markdown file next to it. Turn on **Write one after every recording** in Settings and you don't even have to click. Name the speakers whenever you like: the names are filled in afterwards.

What the report looks like is up to the template, a page of plain instructions: **Settings > Reports by Claude > Template**.

There is no API key and nothing to set up: the app runs `claude -p` with the template and the transcript on its standard input. You can change that command, for example to let Claude use a tool, or to call another program. The standard one gives Claude no tools, so nothing said in a meeting can make it do anything but write.

**The transcript leaves your Mac for this**, to Anthropic and under your account. Without reports, nothing does.

## Good to know

- **Headphones give the best result.** With loudspeakers, your microphone hears the others too. The app removes those doubled words, but it can't undo two people talking at once.
- **Speaker separation makes mistakes**, mostly with short interjections, people talking over each other and very similar voices. [How well it does](docs/voice-model.md).
- **Not yet tried in live calls.** The whole path from live sound to the saved note is tested automatically, with synthetic voices played aloud and with recorded meetings. Do a short trial call before you rely on it.
- **One language per call**, out of 14: Arabic, Chinese, Dutch, English, French, German, Greek, Italian, Japanese, Korean, Polish, Portuguese, Spanish and Vietnamese.
- **Tell people you're taking notes.** In many places recording or transcribing a conversation without consent is illegal.

## How it works

[docs/design.md](docs/design.md) explains the parts and why they are built the way they are.

```bash
swift test              # the logic; also runs on Linux
scripts/build-app.sh    # builds build/Local Note Taker.app
"build/Local Note Taker.app/Contents/MacOS/LocalNoteTaker" --transcribe me.wav others.wav en-US
```

## Models

Downloaded from [Hugging Face](https://huggingface.co/handy-computer) and run by [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp) (MIT). They come with licences of their own:

| | For | Licence |
|---|---|---|
| Cohere Transcribe 2.0 and 03-2026 | words | Apache 2.0 |
| Parakeet RNNT 1.1B, by NVIDIA | words (English) | CC BY 4.0 |
| Nemotron 3 Diarization, by NVIDIA | who speaks when | [OpenMDW 1.1](https://openmdw.ai/license/1-1/) |
| VoxLingua107 ECAPA | which language it is | Apache 2.0 |
