# How it works

```
microphone ──► 16 kHz ──► speech recognition ──────► words ─┐
                     └──► voice fingerprints                  ├─► echo removed ─► turns ─► note
Mac's sound ─► 16 kHz ──► speech recognition ──────► words ─┘
                     └──► voice fingerprints ─► who said it
```

## Two tracks

Your microphone and the Mac's sound output are captured and transcribed separately. That alone settles the most important question, you or somebody else, without guessing. It also makes the app independent of the call software: a Core Audio *process tap* hears whatever the Mac plays, whether it comes from Zoom, a Slack huddle or a browser tab. No virtual audio driver, no bot in the meeting, no screen recording permission.

Some apps, Firefox for one, have macOS clean up your voice in a call. As long as they do, the Mac's own microphone gives every other app its bare signal, which is far too quiet. The app notices and brings it back to the usual level (`BareMicrophone`). No other microphone is touched.

The tap also hears music, videos and notification sounds. Speech in those ends up in the note.

## Speech recognition

Open models, run on the Mac's graphics chip by [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp). `ModelStore.swift` lists them, downloads each once at a fixed version and checks it. A download that breaks off is tried again and goes on where it stopped, also after quitting the app (`Download.swift`); a file gets its real name only once all of it has been checked. Only `Engine.swift` knows the library, so it can be exchanged.

The sound is cut in pauses into pieces of up to half a minute (`Chunker.swift`). In English three recognizers write down each piece and decide together (`WordVote.swift`): two that agree can correct the first, but not remove its words, because in lively talk the others skip more than the first one makes up. Words you expect, such as names, count as soon as one recognizer hears them. A name of several words has to be heard as a whole: "Kim" alone doesn't turn anything into "Huijo Kim". Other languages have the first recognizer only, and that one isn't given those words.

Apple's recognizer was used before. It needed macOS 26, and on the test machine it matched far fewer words of a meeting; see [experiments](../experiments/README.md).

If you use several languages, a small model listens to the first eight seconds and says which of them it is. If it isn't your usual one, the beginning is done over.

## Who is speaking

A diarization model (Nemotron 3 Diarization) listens to the whole track and says who speaks when, also when several do at once. `SpeakerTurns.swift` then gives all words to people together: a change of speaker in mid-sentence is unlikely, after a sentence it's free. The app's own voice fingerprints say what each person sounds like, so they're recognized in the next recording.

If there are no such turns, the fingerprints do it alone, in `Sources/NotesCore/SpeakerSeparator.swift`:

1. Each finished phrase is cut into 1.5-second windows, and a small neural network turns each into a *voice fingerprint*, 192 numbers. The network knows nothing about words. See [voice-model.md](voice-model.md).
2. While recording, each window goes to the closest voice so far or starts a new one. That's the provisional name in the live transcript. Every half minute, later less often, everything so far is grouped again, so early mistakes correct themselves.
3. At the end all fingerprints are grouped once more with hindsight. Each is linked to those most like it, and people show up as parts of that network with many links inside and few between (*spectral clustering*, `Spectral.swift`); that also tells how many there are. Below about a minute of talk, and for deciding whether there's more than one person at all, a plain similarity threshold helps out. Then groups that sound alike are joined, implausibly small ones dissolved, and changes of speaker moved to the nearest pause or sentence end.
4. Groups similar to a voice you named before get that name. Unsure means "Speaker 2", not a guess.

In a call your side is one person: you. When the Mac plays nothing, the app assumes everybody is in the room and separates the microphone track instead.

Both can be true at once: a meeting room with somebody on video. Then the microphone track has a second voice that says a good deal (12 seconds and 5 % of the talk) and is clearly unlike the main one. On test recordings that rule took one person for several in 1 % of cases and noticed 90 % of groups; with the microphone far away, it split one person in 10 % of cases. Nobody in the room is assumed to be you until your voice is known, and no voice is learned as yours from such a recording.

## In the office

One microphone for a whole table hears most people from far away. Without a call, or as soon as several people turn out to share the microphone:

- **Quiet voices are made louder** before they're recognized, up to 80 times (`Leveler.swift`). In a call taken alone it's 4 times at most, or the next desk would end up in your notes.
- **The Mac's own microphone is used, not the headset's**, which is built to hear only the person wearing it. That's undone when a call starts. A microphone you chose in the settings always wins.
- **All speech counts for telling voices apart**, not only where words were recognized (`SpeechFinder.swift`).

Tried on recordings of real meetings and left out, because it made no or hardly any difference: removing echo and noise, matching the sound of a close microphone, recognizing in short pieces, recognizing twice and combining the results.

## Echo

With loudspeakers, the microphone hears the others as well. `EchoFilter` compares the two word streams and drops microphone phrases that mostly repeat what the other track said at the same moment, including misheard repetitions.

This works on text, not sound. Apple's own echo cancellation was left out on purpose: switching it on turns down the volume of other apps, which means your call.

## What you type

A jotting is kept apart from the lines, because nobody said it: speakers, turns, echo removal and voices never see it, and making the lines anew, after every word and once more at the end, doesn't touch it. It gets its place by the time typing began.

The live transcript floats over the call, and most of what's clicked there must not take the keyboard away from it. So its window refuses the keyboard, except after a click into the text field (`LiveWindow`).

In the Markdown file jottings are quoted. A line that happens to begin with `>` is escaped there, so nothing that was said can look typed.

## Staying alive

- Capture starts the moment you press the shortcut. If the recognizer needs a few seconds, the audio waits for it.
- If recognition breaks off in the middle, a new recognizer continues after the last finished word; the audio since then is still in memory.
- A slow Mac may need a while for the last words. The app waits as long as recognition gets on, and starts over only after a minute without any sign of it. The same limit goes for telling speakers and languages apart (`Engine.unlessStuck`), so if the speech library hangs, the note is finished with what there is.
- If there was speech after the last recognized word, the end is recognized once more before the note is saved.
- If the app on a call plays but only digital silence arrives here, capture is opened again. If that doesn't help, the live transcript says so once and the menu bar icon turns orange until there's sound (`SilenceWatch`). It's a careful notice: with everybody muted it looks just the same.
- When a device disappears or the default changes (AirPods!), capture reopens on the new one, and the hole is filled with silence so both tracks stay aligned.
- The note is saved every ten seconds while recording, when you stop, and from then on with every phrase that still comes in. After a crash it's there at the next launch.
- Quitting waits until the note is finished. If that takes more than a moment, a small window says so and offers **Quit Anyway**, which costs only the words that aren't recognized yet.

## Knowing when it's on

You forgot to start, and an app known for calls holds the microphone and plays sound at the same time: then the app offers to take notes (`CallOffer`). A voice message only does one of the two. Browsers do both in different processes, so it's the app that counts.

## Knowing when it's over

- After a call: the call app lets go of the microphone and stops playing, and there are 40 seconds without words from the others. If people were talking in the room anyway, their words count as well. Letting go alone isn't enough, because some apps do that whenever you mute yourself.
- Some apps go on playing silence after a call. Then it takes 20 minutes without words from the others.
- Without a call: 20 minutes without words.
- When the Mac goes to sleep. What's said after waking up belongs to something else.

`StopRule` in `CallWatch.swift` decides this. Before it stops, a countdown lets you go on. It's in the live transcript, or in a small window of its own if that's hidden.

## Reports

`Report.swift` puts the template, the names and jargon from the settings, the jottings and the transcript together and hands them to a command, normally `claude -p`, on its standard input. Whatever comes back on the standard output is the report. That's the whole interface: no API, no key, and any other program that works like this will do.

- An app started from the Dock doesn't have the `PATH` of your Terminal, so `Shell.environment` asks your shell for its variables first.
- A transcript is other people's words, and some of them may sound like instructions. The standard command therefore gives Claude no tools and no connectors.
- Jottings stand outside the transcript in what Claude gets. They're from the person who wants the report, so they may guide it; nothing inside the transcript may.
- Claude Code normally keeps every conversation on disk. The standard command turns that off, so the transcript isn't stored a second time.
- Names of voices you saved are not sent along: they belong to people who may not have been in this conversation.
- The report is a file you may go on editing. The app shows the file as it is, moves it when the note gets a new name, fills in names given later, and ticks off tasks. It writes it anew only when you ask. The list of open tasks is read from these files; there's no other copy of it.

## What is stored

| | |
|---|---|
| `~/Meeting Notes/*.md` | the notes and reports, for you |
| `~/Library/Application Support/Local Note Taker/Transcripts` | the same notes with speakers and times, for the app |
| `~/Library/Application Support/Local Note Taker/voices.json` | fingerprints of the voices you named, and your own |

Reports written with version 1.1 or older also left a copy of the transcript with Claude Code; [the guide](guide.md#reports-by-claude) says where.

Audio is held in memory for a minute and a half, longer only while a language is still being downloaded, and never written to disk. The app itself goes online only to download the speech models from Hugging Face. Claude Code sends the transcript, your jottings and your names and jargon to Anthropic if you ask for a report, and the notes it reads if you use the skill in `skills/meeting-notes`.

## Building and testing

```bash
swift test              # the logic; also runs on Linux
scripts/build-app.sh    # builds build/Local Note Taker.app
"build/Local Note Taker.app/Contents/MacOS/LocalNoteTaker" --transcribe me.wav others.wav en-US
```

## Releasing

Pushing a version tag runs `scripts/release.sh` on GitHub (`.github/workflows/release.yml`). It builds the app, signs it, has Apple check it (*notarize*, so macOS opens it without a warning) and puts a disk image with its checksum on the release page. If a secret is missing it stops before building, and an unsigned build is never published.

**Once**, to set it up:

1. Join the [Apple Developer Program](https://developer.apple.com/programs/enroll/) (paid, yearly). Wait until Apple confirms it.
2. Make the certificate: in Xcode, **Settings > Accounts**, add your Apple account, then **Manage Certificates > + > Developer ID Application**.
3. Export it: in Keychain Access under **My Certificates**, right-click *Developer ID Application: …* and choose **Export**. Save it as `certificate.p12` with a password of your choice.
4. Make a key for the checks: in [App Store Connect](https://appstoreconnect.apple.com/access/integrations/api) under **Users and Access > Integrations > Team Keys**, add one with the role *Developer*. Download the `.p8` file (that works only once), and note the key ID and the issuer ID above the list.
5. Give all five to GitHub, in the folder of this repository. The last three ask for the value:

   ```bash
   base64 -i certificate.p12 | gh secret set DEVELOPER_ID_CERTIFICATE
   base64 -i AuthKey_XXXXXXXXXX.p8 | gh secret set NOTARY_KEY
   gh secret set DEVELOPER_ID_PASSWORD
   gh secret set NOTARY_KEY_ID
   gh secret set NOTARY_ISSUER
   ```

6. Keep both files somewhere safe, such as a password manager, and delete them from the disk.
7. For Homebrew, make a public repository `homebrew-tap` with a folder `Casks`.

**For each version:**

1. Raise `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist` and commit.
2. `git tag v1.2 && git push origin v1.2`, with the same number.
3. Copy the cask that the *Build, sign, notarize and pack* step printed to `Casks/local-note-taker.rb` in the tap. Then `brew install --cask ccomkhj/tap/local-note-taker` works.

By hand it's the same script: put the five values in the environment, run `scripts/release.sh`, then `scripts/release.sh publish`. `scripts/release.sh try` needs no Apple account and shows what the disk image will look like.
