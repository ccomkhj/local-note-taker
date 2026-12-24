# Trying another recognizer and diarizer

Goal: 99 % of dictated words right, and 95 % of words under the right person with three people in an office. **Nothing here is in the app yet.** These scripts measure what the app could reach with [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp) (MIT, runs on the Mac, has Swift bindings) in place of Apple's recognizer and our own voice model.

## Results so far (24 December 2026, M4 with 16 GB)

| | Goal | App today | Here |
|---|---|---|---|
| Dictation, one clear voice (LibriSpeech dev-clean, 54,597 words) | 99 % | not measured | **98.89 %**, three recognizers voting; the best alone 98.69 % |
| Right person, 3 people, one microphone on the table (AMI EN2002c, 50 minutes) | 95 % | not measured | **96.8 %** of the matched words |
| Right person, 4 people, same kind of recording (4 meetings, whole) | | 91 % (first 10 minutes) | 97.4 % |
| Words matched in those 4 rooms, first 10 minutes | | 37 % | 75 % |

"App today" is what CI measured, with Apple's older *dictation* model. How good the newer model of a real macOS 26 is hasn't been measured.

What to keep in mind:

- **"Right person" only counts words that were recognized.** In EN2002c that's 74 % of what was said. It also found a fourth person who wasn't there.
- **99 % isn't in sight for a whole meeting on one microphone.** 38 % of the words in EN2002c overlap with somebody else's. Of the words spoken by one person at a time 87 % were matched, of the overlapping ones 54 %.
- **The final dictation test hasn't been run.** 98.89 % is on the set used for choosing; LibriSpeech test-clean is kept for the end.
- The whole-sequence settings in `speakers.py` are first guesses. They weren't tuned on any of these meetings, but the method was chosen after seeing where EN2002c goes wrong.

## What helped

- **Voting** (`vote.py`): Cohere Transcribe 2.0, Parakeet RNNT 1.1B and Granite 5.0 TurboCTC get 1.42 %, 1.32 % and 1.88 % of the words wrong, together 1.11 %. Granite can only vote: it writes "the emperor is daughter" for "the emperor's daughter".
- **Deciding who speaks over the whole sequence** (`speakers.py`) instead of word by word: 94.7 → 96.8 % in EN2002c, better in all six meetings tried.

## Next

1. Get dictation past 99 % on dev-clean with a better third voter (Granite Speech 4.1 NAR and Cohere 03-2026 are candidates), then run test-clean once.
2. Tune `speakers.py` on AMI's validation meetings with `tune.py`, and get rid of the extra person.
3. Put the engine behind the app's `Recognizer` protocol. That ends "no third-party speech-to-text" in the README and adds a download of 1.5 to 3.3 GB, so it's a decision to take first. It may also let the app run on macOS before 26.

## Run it

```bash
mkdir -p build/trial && cd build/trial
python3 -m venv venv && venv/bin/pip install huggingface_hub pyarrow soundfile numpy scipy jiwer whisper-normalizer
venv/bin/python ../../experiments/fetch.py                       # about 9 GB

for m in cohere-transcribe-2.0-Q4_K_M parakeet-rnnt-1.1b-Q8_0 granite-speech-5.0-470m-turboctc-Q8_0; do
  venv/bin/python ../../experiments/run.py models/$m.gguf dev; done
venv/bin/python ../../experiments/vote.py dev out/dev-{cohere,granite,parakeet}*.jsonl

venv/bin/python ../../experiments/meet.py sdm EN2002c ES2004a IS1009a TS3003a EN2002a
venv/bin/python ../../experiments/speakers.py out/*-sdm.json     # the table
venv/bin/python ../../experiments/why.py out/*-sdm.json          # one voice or overlapping
```
