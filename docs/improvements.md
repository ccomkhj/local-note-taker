# What to improve next

**First make sure that no end of a conversation gets lost; new features can wait.** The app has not passed its own live test since 1.1, and in the last two runs the saved note was missing its last sentence. Two more ways to lose something are in the code; a third (item 2) is fixed. These matter more than a better model or the features of [other apps](#what-other-apps-do) (items 11 to 14).

As of 29 December 2026, commit `835f55c`; line numbers refer to it. *Defect*: seen in a test or traced in the code. *Risk*: follows from the code or the documentation, but nobody has seen it happen. *Feature*: an idea.

| | Improvement | Kind | Why it matters | Effort | Evidence |
|---|---|---|---|---|---|
| 1 | [Get the live test to pass](#1-get-the-live-test-to-pass) | defect, cause unknown | The test closest to a real call loses the end of it | M | [CI run](https://github.com/ccomkhj/local-note-taker/actions/runs/51982862240) |
| 2 | [Save while the last words are being recognized](#2-save-while-the-last-words-are-being-recognized) | defect, **fixed** | Quitting or a hang after Stop loses the end, on a slow Mac perhaps everything | S | `Recorder.swift:295`, `AppDelegate.swift:144` |
| 3 | [Say so when saving fails](#3-say-so-when-saving-fails) | defect | If neither folder can be written, the app says "The note is safe" when it isn't | S | `AppModel.swift:98`, `NoteStore.swift:152` |
| 4 | [Keep your own Claude Code setup out of reports](#4-keep-your-own-claude-code-setup-out-of-reports) | risk | Your hooks and `CLAUDE.md` load with every report; a coming default would break the login | S | `Report.swift:8`, [Claude Code docs](https://code.claude.com/docs/en/headless) |
| 5 | [Try it in real calls, with a checklist](#5-try-it-in-real-calls-with-a-checklist) | risk | No test covers a real call app, AirPods or an hour of talk | M | [README](../README.md#before-you-rely-on-it) |
| 6 | [Don't overwrite a transcript edited elsewhere](#6-dont-overwrite-a-transcript-edited-elsewhere) | defect | Naming a speaker wipes what you added to the Markdown file | S | `NoteStore.swift:41` |
| 7 | [Make the notes folder private](#7-make-the-notes-folder-private) | risk | Other accounts on the Mac may be able to read the notes | S | `NoteStore.swift:35` |
| 8 | [Publish a signed version](#8-publish-a-signed-version) | feature | Today everybody has to build the app and allow it again after each update | M | `scripts/release.sh`, [release 1.1](https://github.com/ccomkhj/local-note-taker/releases/tag/v1.1) |
| 9 | [Tests that pass on a Mac, and on macOS 15](#9-tests-that-pass-on-a-mac-and-on-macos-15) | defect | `swift test` fails on an M4; CI never runs the oldest macOS the app supports | S | `SeparatorTests.swift:69`, `ci.yml:21` |
| 10 | [Names and jargon in seven more languages](#10-names-and-jargon-in-seven-more-languages) | feature | They help recognize English only | M | [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp/blob/v0.6.0/docs/prompting.md) |
| 11 | [Read the calendar](#11-read-the-calendar) | feature | Notes are called "Zoom with Speaker 2" although the Mac knows the meeting | M | [Overheard](https://github.com/anonbeat1/overheard), [Biscotti](https://github.com/scosman/Biscotti) |
| 12 | [Mark doubtful words](#12-mark-doubtful-words) | feature | Without the sound, nobody can check a name that looks wrong | M | `WordVote.swift` |
| 13 | [Import a recording](#13-import-a-recording) | feature | Works in the Terminal only | S–M | `DevTools.swift`, `FilePlayer.swift` |
| 14 | [A brief before the call](#14-a-brief-before-the-call) | feature | Notes are most useful just before the next meeting | S | `skills/meeting-notes/SKILL.md` |

## 1. Get the live test to pass

**Today.** The last part of `scripts/ci-speech-test.sh` plays a call aloud, lets the real app take a note and looks for its sentences. Of the runs since 1.1, 16 got that far. All 16 failed:

| Runs | What was wrong |
|---|---|
| 1 ([v1.1](https://github.com/ccomkhj/local-note-taker/actions/runs/51657605671)) | The note was complete, but stopping took too long |
| 11 | No note yet when the script looked; "recognizer hangs" in the log |
| 4, among them both since the latest fix ([1](https://github.com/ccomkhj/local-note-taker/actions/runs/51982862240), [2](https://github.com/ccomkhj/local-note-taker/actions/runs/51982655503)) | The note was saved without its end: "I will send you the." |

So waiting for slow recognition (`835f55c`) helped: the note is there now. The missing end is something else. The app's log says "sound until 40.7, words until 31.9, speech after that 0", so it didn't find any speech in the sound it had for those seconds. That's why hearing the end again (`TrackPipe.swift:315`) didn't step in. The same call read from files comes out complete in the same run.

**Not known:** whether the capture dropped sound, or the overloaded test machine stopped playing it. The app can't tell either. It fills holes with silence and doesn't log it (`TrackPipe.swift:233`).

**Change.**

- Log how much silence was filled in and the longest hole, for each track. If it's more than a few seconds, say so in the live transcript.
- In CI only, record what is played and what the app receives, and compare. Also try it without the screenshot, which is taken at about that moment (`ci-speech-test.sh:84`).
- Until it passes, change "is tested automatically" in the [guide](guide.md#good-to-know).

**Check.** The step passes several times in a row, and a hole made on purpose shows up in the log.

## 2. Save while the last words are being recognized

**Fixed** after `835f55c`. With a call of four minutes, killed 14 seconds after Stop, there was nothing on disk before and everything recognized until then after. What follows describes the state before.

**Before.** The note is saved every ten seconds while recording (`Recorder.swift:315`). Pressing Stop ends that (`:375`). Words that arrive afterwards are kept in memory only (`:295`), and nothing is written until all of it is done (`:410`). In between:

- **Quitting** waits 20 seconds at most, then ends the app (`AppDelegate.swift:144-155`): `stop()` returns at once if the app is already finishing (`Recorder.swift:372`). The next launch only finds what was saved before Stop. If no words were finished by then, that's nothing. `install.sh:22-29` also waits 20 seconds, then replaces the app.
- **A hang** in the speech library leaves the app finishing forever. Recognition gives up after a minute, but the wait for the speakers right after it has no limit (`TrackPipe.swift:308`, `Engine.swift:170`) and needs the same blocked queue. The comment at `Recorder.swift:413` promises otherwise. This and the quitting were traced in the code, not run. Whether the library ever hangs like that isn't known.

It takes a slow Mac or a long backlog for this to matter. The latest fix makes such waits longer on purpose.

**Change.** Save once at Stop, and again whenever words arrive while finishing. Give the wait for the speakers the same limit as recognition and go on with the voice fingerprints. When somebody quits, wait as long as recognition gets on, and offer *Quit Anyway*. A limit is needed even if the abort callback is used: the library can't stop in the middle of its encoder (`transcribe.h`, "Cancellation").

**Check.** In `ci-e2e.sh`, make the scripted recognizer slow, stop, kill the app and start it again: the note has to have its last words. A second scripted recognizer that never answers has to end in a saved note.

## 3. Say so when saving fails

**Today.** The first, third and fourth were tried with throwaway tests against `NoteStore`; the second and the messages were read in the code:

| What goes wrong | What happens |
|---|---|
| Neither the app's folder nor the notes folder can be written (tried without permission to write; a full disk should do the same) | Both attempts fail, the second one unnoticed. The app says "The note is safe in the app" (`AppModel.swift:98-104`). It's only in memory |
| Saving while recording fails | Nothing is said, and it isn't tried again until something new is heard (`Recorder.swift:315`) |
| `voices.json` can't be read | It counts as empty, and the next save overwrites it: all remembered voices are gone (`NoteStore.swift:152-158`) |
| A transcript can't be read | It's missing from the list without a word (`NoteStore.swift:21-26`) |

Files are written in one go, so damaged ones should be rare. A full disk isn't: the models alone take 3.9 GB.

**Change.** Mark a note as saved only once it is. Show a notice in the live transcript when it isn't, and keep trying. Say "safe" only if one copy was written; else offer to copy the text. Move an unreadable `voices.json` aside instead of overwriting it, and say how many notes couldn't be read.

**Check.** Unit tests with folders that can't be written and damaged files; one recording onto a small, full disk image.

## 4. Keep your own Claude Code setup out of reports

**Today.** The standard command is `claude -p --tools "" --strict-mcp-config --no-session-persistence` (`Report.swift:8`). It turns off tools, connectors and the stored session. It doesn't turn off the rest: without `--bare`, `claude -p` [loads what an interactive session would](https://code.claude.com/docs/en/headless#start-faster-with-bare-mode), including hooks and `CLAUDE.md` from `~/.claude`. So

- personal rules such as "answer in three bullets" compete with the report template;
- hooks run with every report. They're your own programs, but one that keeps a log may store what the app takes care [not to store twice](design.md#reports).

The same page says that `--bare` "will become the default for `-p` in a future release", and that bare mode doesn't use your claude.ai login. If it comes like that, reports stop working for everybody without an API key.

**Change.** Add `--safe-mode`. It [turns off](https://code.claude.com/docs/en/debug-your-config#test-against-a-clean-configuration) `CLAUDE.md`, skills, plugins, hooks and memory; login and choice of model work as usual. Put the present command into `formerCommands` (`Report.swift:10`), so that everybody who never changed it moves on, and update the stand-in in `ci-speech-test.sh:75`. Versions of Claude Code before [2.1.169](https://code.claude.com/docs/en/changelog) don't know the option: `explain` (`AppModel.swift:243`) should then say "update Claude Code".

**Check.** Put a line such as "end every answer with BANANA" into `~/.claude/CLAUDE.md` and write a report with both commands. Before a release, try the command with the current Claude Code. Not tried here, and the documentation doesn't say whether `--safe-mode` will keep the login once `--bare` is the default.

## 5. Try it in real calls, with a checklist

**Today.** CI plays synthetic voices, pretends that a call app is running (`CallApps.swift:44`) and presses the shortcut. Its microphone is silent. What only a real call shows: whether each call app is noticed and let go of, echo from real loudspeakers, a change of headset, an hour of heat and memory next to a video call.

**Change.** Take notes in a handful of calls with people who agreed, and write the results into a table in the guide:

- Zoom, Teams, Slack, and Meet in a browser: is it offered, does it stop by itself, are both sides there?
- Headphones, then loudspeakers; AirPods connected in mid-call; muted for a while
- One call of more than an hour: memory, how far the text lags behind, how long finishing takes
- One meeting at a table; the lid closed at the end
- The smallest Mac you can borrow

**Check.** Each line has a date, an app version and a result. Then the warning in the README can say what works. Do items 1 to 3 first, or you'll lose the calls that show the most.

## 6. Don't overwrite a transcript edited elsewhere

**Today.** The guide offers the Markdown files as a way to get the text out, and they sit in a folder of your choice. Every change in the app, such as naming a speaker, writes the whole transcript file anew (`NoteStore.swift:41`). In a test, a remark added to the file with another program was gone after renaming a speaker. The app is careful with *reports*, which "you may go on editing" ([design](design.md#reports)). Nothing says that transcripts are different.

**Change.** Remember what the app last wrote. If the file is different now, keep it as "… (edited).md" and say so. The smallest step is a sentence in the guide: change transcripts in the app, reports anywhere.

**Check.** A test like `reportFileFollowsTheNote` with a change made in between.

## 7. Make the notes folder private

**Today.** The app's own copy is in a folder only you can open (`NoteStore.swift:14-16`), because it "holds conversations and voice fingerprints". The same conversations are written to `~/Meeting Notes` without any such setting (`:35`, `:41`). With the usual defaults that gives a folder and files every account may read (755 and 644, measured). Whether another account gets that far depends on the permissions of your home folder. Not tried with a second account.

**Change.** Create the standard folder with 700 and write the files with 600. Leave a folder somebody chose alone: it may be shared on purpose.

**Check.** A test that reads the permissions; `ls` from a second account.

## 8. Publish a signed version

**Today.** `scripts/release.sh` and its workflow are finished but have never run: the only release, 1.1, has no download, and the repository has none of the five secrets. So everybody needs Apple's developer tools, and without a certificate every update costs the permissions. The guide says to "run `./install.sh` again to update", but that builds the same version again: the script doesn't fetch the new one.

**Change.** Now: write `git pull && ./install.sh` in the guide. Then join the Apple Developer Program, set the secrets and tag 1.2 once items 1 to 3 are in. The cask is ready; `depends_on macos: :sequoia` [means "or later"](https://docs.brew.sh/Cask-Cookbook), as it should. `brew upgrade` then takes care of updates.

**Check.** On a Mac without developer tools: download, open without a warning, update to a second version, and the permissions are still there.

## 9. Tests that pass on a Mac, and on macOS 15

**Today.** `swift test` ran 132 tests on an M4 with macOS 15.6 and Swift 6.1. One failed: `veryLongMeetingsFinishQuickly` took 169 seconds, twice, and may take 60. It's only the debug build: with optimization it takes 1.4. On Linux in CI it took 56.6, so it can fail there any day.

CI runs on macOS 26 only (`ci.yml:21`), but the app promises 15. [GitHub has macOS 15 machines](https://github.com/actions/runner-images), also with Apple silicon.

**Change.** Test that function in a release build, or with a shorter meeting. Add `macos-15` for building, capturing and using the app. Leave out the speech test there, which is the slow part.

**Check.** `swift test` passes on your Mac, and CI has a green macOS 15 job.

## 10. Names and jargon in seven more languages

**Today.** English has three recognizers, and one is enough for a name you listed. Other languages have the first one only (`ModelStore.swift:46`), and it [can't be given words](https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf). None of the project's own measurements covers another language.

**Change.** Try [Parakeet Ultra](https://huggingface.co/handy-computer/parakeet-ultra-gguf) as a second opinion for German, French, Spanish, Italian, Portuguese, Dutch and Polish: 486 MB, CC BY 4.0. Parakeet models of its kind [take a list of words](https://github.com/handy-computer/transcribe.cpp/blob/v0.6.0/docs/prompting.md) in the version of transcribe.cpp the app already uses. `WordVote` needs no change: a single second opinion can only put in listed terms, never outvote the first recognizer (`WordVote.swift:14-18`). Leave out Greek, where it gets 32 % of the words wrong.

**Check.** First measure German through the app, with and without a list of names: how many names are right, and does anything else change? Stop there if the gain is small.

## 11. Read the calendar

**Today.** The title is made of the call app and the speakers (`Transcript.swift:230`). Names have to be typed by hand, after the call and in Settings.

**Change.** With permission, look up the event that's on when a note starts, in the calendars macOS already has (EventKit): no account, nothing goes online. Use its title for the note, offer the names of those invited when a speaker is clicked, and add them to the words the recognizers expect (`Recorder.swift:201`). That needs a usage text in `Info.plist` and an entitlement. Do item 8 first, or every update asks for one more permission.

**Careful.** Whoever is invited may not have come. So a name is a suggestion, never a label, and doesn't go into a report: the same rule as for [saved voices](design.md#reports).

**Check.** Two events at the same time, an all-day event, a call without an event, and no permission. Each has to give a sensible title.

## 12. Mark doubtful words

**Today.** In English three recognizers listen to everything. Where they disagree, `WordVote.decide` keeps the first one's word and forgets that there was a doubt. Other apps let you play the sound again; this one can't, on purpose.

**Change.** Keep the doubt with the word and underline it in the note, with what the others heard on click. Names and numbers first: "20" stays today even if both others say "30". Leave the Markdown file as it is, but tell the report which words are doubtful, so that it can write "(unclear)".

**Check.** First measure on the recorded meetings, before building anything to look at: how many of the marked words are wrong, and how many of the wrong ones are marked? If most marks are on correct words, stop there.

## 13. Import a recording

**Today.** `--transcribe` turns sound files into a note, but only prints it. The app itself has no way in, so a meeting recorded on a phone stays outside.

**Change.** A menu item, and dropping a file on the notes window. Take the date from the file, treat it as a meeting in a room, and don't copy the sound. `FilePlayer.swift` uses the first channel only; mix them, or half of a stereo call is missing.

**Check.** A voice memo, a stereo file with one person on each side, one of two hours, and one that isn't sound.

## 14. A brief before the call

**Today.** The skill `meeting-notes` answers questions about past meetings. Nobody thinks of asking just before a call.

**Change.** Begin with the skill, without any code: "prepare me for the call with Anna" gives what was decided last time, what's still open and who owes what, each with its meeting. If that turns out to be useful, the app can offer it when an event from item 11 is about to begin.

**Check.** Use it before ten real calls. Was there something in it you had forgotten?

## What other apps do

From their own pages in December 2026; none of them was tried.

| | On your Mac | Keeps the sound | Calendar | Import | Other AI apps can read notes (MCP) | Signed download |
|---|---|---|---|---|---|---|
| This app | yes | **no** | no | Terminal only | no, a skill for Claude Code | no |
| [Overheard](https://github.com/anonbeat1/overheard), MIT | yes | yes | yes | yes | yes | yes |
| [Biscotti](https://github.com/scosman/Biscotti) | yes | yes | yes | yes | yes | download; signing not stated |
| [Daisy](https://github.com/addicted-studio/daisy-app), AGPL | yes | yes | Google | voice memos | yes | yes |
| [Talat](https://talat.app/), paid | yes | yes | yes | yes | yes | download; signing not stated |
| [Meetily](https://github.com/Zackriya-Solutions/meetily), MIT and paid | yes | yes | announced | beta | paid version | download; signing not stated |
| [Granola](https://www.granola.ai/blog/local-first-ai-notetaker-vs-cloud), paid | no, in the cloud | no | Google, Outlook | not stated | yes | download; signing not stated |

None of the others both works on your Mac and never saves the sound. That's worth keeping, and it's why item 12 is here and playback isn't.

## Considered and not recommended

- **Apple's recognizer again.** [SpeechTranscriber](https://developer.apple.com/documentation/speech/speechtranscriber) needs macOS 26, and Apple's documentation lists no module that tells speakers apart. The project left it for these reasons and because its older model matched far fewer words. How good the newer one is was never measured.
- **Removing echo and noise, matching a close microphone, short pieces, recognizing twice.** Tried on real meetings, with hardly any difference ([design](design.md#in-the-office)).
- **Apple's echo cancellation.** It turns down the call ([design](design.md#echo)).
- **Keeping the sound on disk** to repair notes later. It would solve much of items 1 and 2, but breaks the promise in the README. The same goes for playing a line again, which most [other apps](#what-other-apps-do) that keep the sound could offer.
- **MCP, for now.** The skill already serves Claude Code. Worth it once somebody wants their notes in another AI app.
- **Help during the call and a chat in the app.** Much work, and Claude Code does the second one already.
- **A model for overlapping speech.** This is the largest known weakness: 54 % of overlapping words matched, 87 % of the others ([experiments](../experiments/README.md)). [Multitalker Parakeet](https://huggingface.co/nvidia/multitalker-parakeet-streaming-0.6b-v1) is made for it, but it's English only and runs once per speaker. Its published result on meetings uses headset microphones and another measure, so it can't be compared. Worth an experiment after items 1 to 5, not a place in the app yet.
- **Parakeet Ultra for English.** On clear speech it makes more mistakes than the Parakeet in use: [1.82 %](https://huggingface.co/handy-computer/parakeet-ultra-gguf) against [1.41 %](https://huggingface.co/handy-computer/parakeet-rnnt-1.1b-gguf).
- **`--bare` for reports.** It needs an API key, and "no key" is part of the design.
- **An updater inside the app.** It would be a second reason to go online. Homebrew does the job once item 8 is done.

## Questions for you

1. Is the paid Apple Developer Program worth it to you? Item 8 depends on it.
2. Are transcripts yours to edit in other programs, as reports are? That decides between the two versions of item 6.
3. Should reports follow your personal `CLAUDE.md`? If so, item 4 needs a switch.
4. What is the slowest Mac the app should work on? "16 GB recommended" doesn't say what happens below that.
5. Which languages do you use in calls besides English? Item 10 is only worth it for those.
