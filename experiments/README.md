# Trying another recognizer and diarizer

Goal: 99 % of dictated words right, and 95 % of words under the right person with three people in an office. What worked is **in the app since 1.1**. The figures come from these scripts, not from the app itself, which cuts the sound a little differently.

## Results (24 December 2026, M4 with 16 GB)

| | Goal | Before 1.1 | Here |
|---|---|---|---|
| Dictation, one clear voice (LibriSpeech dev-clean, 54,597 words) | 99 % | not measured | **98.88 %** (1.12 % word error rate); 99.01 % of the words matched, not counting words added |
| Right person, 3 people, one microphone on the table (AMI EN2002c, 50 minutes) | 95 % | not measured | **97.05 %** of the matched words |
| Right person, that meeting and 4 with four people, whole | | 91 % (four people, first 10 minutes) | 97.5 % |
| Words matched in the 4 rooms, first 10 minutes | | 37 % | 75 % (first recognizer alone) |

"Before 1.1" is what CI measured, with Apple's older *dictation* model. How good the newer model of macOS 26 is was never measured.

What to keep in mind:

- **"Right person" only counts words that were recognized.** In EN2002c that's 74 % of what was said. It also found a fourth person who wasn't there.
- **99 % isn't in sight for a whole meeting on one microphone.** 38 % of the words in EN2002c overlap with somebody else's. Of the words spoken by one person at a time 87 % were matched, of the overlapping ones 54 %.
- **The final dictation test hasn't been run.** 98.88 % is on the set used for choosing, and with a larger version of Parakeet (Q8) than the app downloads (Q4). LibriSpeech test-clean is still unused.
- **Voting helps clear speech, not lively talk.** On 400 seconds of headset meetings the first recognizer alone matched 80.9 % of the words, a plain majority 78.9 %, and the rule in the app 80.8 %.
- The settings for who speaks were chosen on seven AMI validation meetings and checked on the five above.

## What helped

- **Voting** (`vote.py`, a plain majority): Cohere Transcribe 2.0, Cohere 03-2026 and Parakeet RNNT 1.1B get 1.42 %, 1.13 % and 1.32 % of the words wrong, together 1.09 %. The app never lets the others remove a word and ignores those that left out a tenth: 1.12 %, but it doesn't lose words in conversation.
- **Deciding who speaks over the whole sequence** (`speakers.py`) instead of word by word: 94.7 → 97.05 % in EN2002c.

## Next

1. Run test-clean once, through the app: `LocalNoteTaker --dictate en-US < files.txt`.
2. Get rid of the fourth person in EN2002c.

## Run it

```bash
mkdir -p build/trial && cd build/trial
python3 -m venv venv && venv/bin/pip install huggingface_hub pyarrow soundfile numpy scipy jiwer whisper-normalizer
venv/bin/python ../../experiments/fetch.py                       # about 9 GB

for m in cohere-transcribe-2.0-Q4_K_M parakeet-rnnt-1.1b-Q8_0 cohere-transcribe-03-2026-Q4_K_M; do
  venv/bin/python ../../experiments/run.py models/$m.gguf dev; done
venv/bin/python ../../experiments/vote.py dev out/dev-*.jsonl

venv/bin/python ../../experiments/meet.py sdm EN2002c ES2004a IS1009a TS3003a EN2002a
venv/bin/python ../../experiments/speakers.py out/*-sdm.json     # the table
venv/bin/python ../../experiments/why.py out/*-sdm.json          # one voice or overlapping
```
