# Training the voice model

You don't need any of this to use the app; `Resources/VoiceModel.bin` is the finished product.
What the model does, what it was trained on and how good it is: [docs/voice-model.md](../docs/voice-model.md).

```bash
pip install torch numpy scipy soundfile pyarrow
mkdir -p pack data && (cd data && curl -LO https://www.openslr.org/resources/28/rirs_noises.zip && unzip -q rirs_noises.zip)
for c in dev libri voxpopuli ami; do python fetch.py $c; done

python train.py data=libri mins=130 out=read.pt
python train.py data=libri,voxpopuli,ami mins=100 lr=1.5e-3 init=read.pt out=voice.pt
python export.py voice.pt ../Resources/VoiceModel.bin
```

About 35 GB of disk and four hours on a 4-core CPU, no graphics card needed.

A new model makes different fingerprints: voices remembered with the old one no longer match. After replacing it, delete `~/Library/Application Support/Local Note Taker/voices.json`, and update the test's reference values with `python reference.py voice.pt`.
