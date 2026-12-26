# Guide

## Installing and updating

The first time, a window walks you through the two permissions (microphone and system audio), your languages and the shortcut. Run `./install.sh` again to update.

> [!NOTE]
> Without an Apple developer certificate on your Mac, macOS treats every new build as a new app and asks for the permissions again after an update.

## Use

The app lives in the menu bar and shows a small live transcript that leaves the keyboard to your call. Your side is always you; the voices on the other side are told apart, and once you name a speaker they can be recognized in later calls.

| | |
|---|---|
| Start and stop | **⌃⌥K T** (hold Control and Option, press K, then T), or the menu bar icon. Change it in Settings, to a single key if you like. |
| Jot something down | Click the field at the bottom of the live transcript and type. Return keeps it; Return and Escape both give the keyboard back to your call. See [below](#your-own-notes). |
| Name a speaker | Click their name at the top of the note. Two speakers who are the same person? Give them the same name. |
| Get a report | **Write Report** (⌘R) in the note. See [below](#reports-by-claude). |
| Hide the live transcript | The crossed-out eye, for example while you share your screen. The menu bar icon brings it back. |
| Fix a line | Right-click it: change who said it, or edit the text. Notes you typed can be edited and deleted the same way. |
| Get the text out | ⇧⌘C copies the whole transcript. Each note is also a Markdown file in `~/Meeting Notes`. |
| Speak several languages | Tick them in Settings. The app finds out which one a call is in; the button in the live transcript changes it by hand. |
| Leave yourself out for a moment | Click **You** in the live transcript. Muting yourself in the call app doesn't mute the notes. |

If you forget to start, a small window offers it soon after a call has begun and there's sound from the others. If you forget to stop, it stops by itself shortly after the call is over and the others have gone quiet. A countdown tells you before, also while the live transcript is hidden; **Keep going** calls it off. Muting yourself doesn't end the notes. A few apps never quite let go of the sound after a call; with those it takes 20 minutes.

### Your own notes

A transcript can't know what mattered to you. Type it into the field at the bottom of the live transcript: a few words, a name spelled right, a heading. It stands in the note at the time you began typing, marked as typed, and the search finds it. What's still in the field when the recording stops is kept too.

If you get a report, it gives these points weight, takes the spelling from them and keeps your headings.

Only a click into that field takes the keyboard from your call, nothing else in the window does.

### In the office

Put the Mac on the table and press the same shortcut; no call is needed. The voices in the room are told apart, and people who join by video get their own names next to them. You start out as one of the speakers: click yours and choose **This is me**, and the app will try to recognize you next time.

Put it in the middle of the table if you can: the closer the voices, the better the notes. If you wear AirPods, the app uses the Mac's own microphone anyway, because theirs would only pick up you. Expect more mistakes than in a call, both in the words and in who said them.

The note ends when you press the shortcut, close the lid, or nobody has talked for 20 minutes. The display may go dark in between.

### Reports by Claude

With [Claude Code](https://claude.com/claude-code) on your Mac (run `claude` once in the Terminal to log in), the app can hand a transcript over and keep the answer: a title, decisions, tasks with names, open questions and what was discussed. It appears in the note and as a second Markdown file next to it. Turn on **Write one after every recording** in Settings and you don't even have to click. Name the speakers whenever you like: the names are filled in afterwards.

What the report looks like is up to the template, a page of plain instructions: **Settings > Reports by Claude > Template**.

There is no API key and nothing to set up: the app runs `claude -p` with the template, the **Names and jargon** from Settings, the notes you typed and the transcript on its standard input. The names and jargon help it spell what was misheard. You can change that command, for example to let Claude use a tool, or to call another program. The standard one gives Claude no tools, so nothing said in a meeting can make it do anything but write.

**The transcript, the notes you typed and your names and jargon leave your Mac for this**, to Anthropic and under your account. Without reports, and without [asking Claude about past meetings](#past-meetings), nothing does.

> [!IMPORTANT]
> Up to version 1.1, Claude Code also kept a copy of every transcript it wrote a report about. The standard command now tells it not to. Older copies are still on your Mac, in the folder inside `~/.claude/projects` that's named after your notes folder, normally one ending in `-Meeting-Notes`. Delete them there if you don't want them. If you changed the command yourself, it stays as you wrote it: add `--no-session-persistence` to it.

#### With an AI on your own Mac

Any program that reads text on its standard input and writes its answer to the standard output can take Claude's place, so the transcript stays on your Mac. With [Ollama](https://ollama.com), for example: install it, run `ollama pull gemma4` once in the Terminal, and put this into **Settings > Reports by Claude > Command**:

```
ollama run gemma4 --hidethinking
```

- **Raise the context length first**, with the slider in the Ollama app's settings. On most Macs it starts at about 4,000 tokens. That's too short for a long meeting, and Ollama cuts off what doesn't fit without telling you. A longer one needs more memory; `ollama ps` shows what's in use. See [Ollama's page about it](https://docs.ollama.com/context-length).
- **Don't pick a model with `cloud` in its name.** Those run on Ollama's computers, not on yours.
- **We haven't tested how good such reports are.** Compare a few with the transcript before you rely on them. An answer has to come within ten minutes.

To go back to Claude, empty the command and press Return.

### Past meetings

The search field in the notes window looks through titles, names, transcripts, the notes you typed and reports.

**Open tasks**, above the notes, collects what's still to do from all reports, the latest meeting first. Click a task to open its meeting. Tick it off and the app ticks it off in the report's Markdown file. If you wrote your own template, have it write tasks as `- [ ] **Who**: what`.

**Ask Claude about them.** The skill in `skills/meeting-notes` shows Claude Code how to find, search and read your notes. Install it once, from the folder of this project:

```bash
mkdir -p ~/.claude/skills
ln -s "$PWD/skills/meeting-notes" ~/.claude/skills/
```

If you'd rather have a copy than a link, use `cp -R` instead of `ln -s`. Then run `claude` and ask:

```
/meeting-notes What did we decide about the budget, and what is still open?
```

The answer names the meetings it comes from. The skill is made for reading only: while it answers, Claude's own tools for editing files and going online and your connectors are switched off, and in its normal mode Claude Code asks you before it runs a command that changes something. If you chose another folder for your notes, it also asks before it reads there.

**What Claude reads for an answer leaves your Mac**, to Anthropic and under your account. That can be reports and whole transcripts with the notes you typed. Claude Code also keeps the conversation, with what it read, in `~/.claude/projects`.

## Good to know

- **Headphones give the best result.** With loudspeakers, your microphone hears the others too. The app removes those doubled words, but it can't undo two people talking at once.
- **An orange exclamation mark in the menu bar** means that nothing has been heard from the others for a while. Maybe they're just muted. If they are talking, switch **System Audio Recording** off and on for the app in System Settings, under Privacy & Security.
- **Speaker separation makes mistakes**, mostly with short interjections, people talking over each other and very similar voices. [How well it does](voice-model.md).
- **Not yet tried in live calls.** The whole path from live sound to the saved note is tested automatically, with synthetic voices played aloud and with recorded meetings. Do a short trial call before you rely on it.
- **One language per call**, out of 14: Arabic, Chinese, Dutch, English, French, German, Greek, Italian, Japanese, Korean, Polish, Portuguese, Spanish and Vietnamese.
- **Tell people you're taking notes.** In many places recording or transcribing a conversation without consent is illegal.
- **Names and jargon help recognize English only.** In other languages the words you list in Settings don't change the transcript; they only help a report with the spelling.

## Models

Downloaded from [Hugging Face](https://huggingface.co/handy-computer) and run by [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp) (MIT). If the connection breaks, the download goes on where it stopped. They come with licences of their own:

| | For | Licence |
|---|---|---|
| Cohere Transcribe 2.0 and 03-2026 | words | Apache 2.0 |
| Parakeet RNNT 1.1B, by NVIDIA | words (English) | CC BY 4.0 |
| Nemotron 3 Diarization, by NVIDIA | who speaks when | [OpenMDW 1.1](https://openmdw.ai/license/1-1/) |
| VoxLingua107 ECAPA | which language it is | Apache 2.0 |
