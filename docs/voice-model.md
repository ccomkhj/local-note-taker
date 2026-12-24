# The voice model

> [!NOTE]
> Who speaks when is now decided by a larger model ([design.md](design.md#who-is-speaking)); this one recognizes people from one recording to the next, and stands in when there are no turns. The tables below were measured with this model alone and Apple's recognizer. Newer figures are in [experiments](../experiments/README.md).

`Resources/VoiceModel.bin` (4 MB) turns 1.5 seconds of speech into a *voice fingerprint*: 192 numbers that come out similar when the same person speaks and different when somebody else does. It knows nothing about words. macOS has no such thing for apps to use, so this one was trained for this app, from scratch, with the scripts in [`training/`](../training).

## How well it does

Share of speaking time given to the **wrong person**, on recordings that were used neither for training nor for choosing settings (they did serve to compare versions of the app):

| Recordings | Wrong person | Right number of people | Off by one at most |
|---|---|---|---|
| VoxConverse: debates, talk shows, news; 47 recordings with up to 8 people | 10.1 % | 51 % | 85 % |
| AMI: real meetings of 4 people, first 20 minutes; 10 meetings | 17.9 % | 70 % | 100 % |
| The same meetings heard by **one microphone on the table**; 8 meetings | 23.8 % | 38 % | 100 % |

The last line is what to expect in the office. More than half of it can't be helped: people talk at the same time, and every moment gets only one name. Even perfect samples would leave 13 % there. The closer the Mac is to everybody, the better.

These are harder than a call: everybody shares one track here, including people talking over each other. In a call you are on a track of your own, so only the others have to be told apart.

Together with Apple's speech recognition, on the first ten minutes of real meetings (`scripts/benchmark.py`):

| Meeting (AMI, 4 people) | People found | Words matched | Right person |
|---|---|---|---|
| ES2004a | 4 | 57 % | 97.2 % |
| IS1009a | 4 | 61 % | 96.0 % |
| EN2002a, lively, with people talking at once | 4 | 46 % | 95.2 % |
| TS3003a, one person says almost everything | 1 | 68 % | 98.8 % |
| **All four together** | | **56 %** | **97 %** |
| ES2004a, one microphone on the table | 4 | 25 % | 86.0 % |
| IS1009a, the same | 5 | 51 % | 93.7 % |
| EN2002a, the same | 6 | 37 % | 85.9 % |
| TS3003a, the same | 2 | 34 % | 98.0 % |
| **All four together** | | **37 %** | **91 %** |

"Words matched" compares with a transcript made by hand from a headset per person; the app hears one mixed track. ES2004a and IS1009a are from the half that the settings were chosen on.

"Right person" counts only words that were recognized correctly, which tend to be the clearly spoken ones. The words were recognized by Apple's *dictation* model, because the test machine doesn't offer the better one the app uses on a real Mac. With one microphone on the table that model misses most of what is said. How much better the newer one does isn't measured yet; `python3 scripts/benchmark.py --room` shows it on your Mac.

**Voices from earlier recordings.** Name everybody in one AMI meeting, and in the next meetings with the same people the app recognized 15 of the 31 voices it found, got 1 wrong and left 15 unnamed. After three meetings: 27 right, none wrong, 4 unnamed. (Two groups of four people that weren't used for training.) When in doubt the app leaves a speaker unnamed, because a wrong name is worse than none.

These were the same people in the same room with the same headsets; across different microphones it will do worse.

**Not tested:** live calls, children's voices and phone lines. The test recordings are in English; the training had 16 European languages, and nothing beyond those.

## What it is

A time-delay neural network with 2.2 million parameters: five residual convolutions over a 64-band log-mel spectrogram, then an attention-weighted mean and deviation over time. It runs on the CPU through Accelerate. `SpeakerSeparator` groups the fingerprints; the thresholds in `SpeakerSeparator.Tuning` were chosen on one half of the recordings and the table shows the other half.

## What it was trained on

| | | |
|---|---|---|
| [LibriSpeech](https://www.openslr.org/12) | people reading books aloud, English | CC BY 4.0 |
| [VoxPopuli](https://github.com/facebookresearch/voxpopuli) | speeches in the European Parliament, 16 languages | CC0 |
| [AMI](https://groups.inf.ed.ac.uk/ami/corpus/) | meetings | CC BY 4.0 |
| [RIRS_NOISES](https://www.openslr.org/28) | echo of rooms, background noise | Apache 2.0 |

LibriSpeech: 208 hours, 2,338 people. VoxPopuli: 30 hours, about 1,300 people. AMI: 17 hours, 151 people. First 130 minutes on the audiobooks alone, then 90 minutes on everything, on a 4-core CPU, with room echo, noise and telephone-like filtering added on the fly.

Tested on [VoxConverse](https://github.com/joonson/voxconverse) (CC BY 4.0) and AMI meetings. Nobody in the 10 AMI meetings of the table was in the training data.
