# Local Note Taker

Press **⌃⌥K T** when a call starts, press it again when it's over, and the transcript is there, with who said what.

[![How a call becomes a note: the microphone and the Mac's sound, side by side](docs/demo/call-to-note.jpg)](docs/demo/call-to-note.mp4)

**[▶ Watch how it works](docs/demo/call-to-note.mp4)** (1:27, with sound), or download the [interactive tour](docs/demo/call-to-note-tour.html) and open it in a browser.

- **Any call app**, and meetings in a room. Nothing joins the call.
- **On your Mac.** Audio is never saved, and there is no account.
- **Reports by Claude, if you like.** Only then do the transcript and the notes you typed leave your Mac.

## Install

You need Apple silicon, macOS 15 or later, and 3.9 GB for English (1.6 GB for other languages). 16 GB of memory is recommended.

```bash
git clone -b main https://github.com/ccomkhj/local-note-taker
cd local-note-taker
./install.sh
```

## Before you rely on it

- It has **not yet been tried in live calls**. Do a short one first, with headphones.
- It makes mistakes, mostly when people talk at once.
- **Tell people you're taking notes.** In many places recording or transcribing without consent is illegal.

## More

- [Guide](docs/guide.md): using it, in the office, reports, limits, models and their licences
- [Design](docs/design.md): how it works, building and testing
- [Voice model](docs/voice-model.md) and [experiments](experiments/README.md): how well it does

## Licence

The code is [MIT](LICENSE). The speech models it downloads have [licences of their own](docs/guide.md#models).
