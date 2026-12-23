# Training the voice model

You don't need any of this to use the app; `Resources/VoiceModel.bin` is the finished product.
What the model does, what it was trained on and how good it is: [docs/voice-model.md](../docs/voice-model.md).

```bash
pip install torch numpy scipy soundfile pyarrow
mkdir -p pack data && (cd data && curl -LO https://www.openslr.org/resources/28/rirs_noises.zip && unzip -q rirs_noises.zip)

HF=openslr/librispeech_asr/resolve/main/all
shards() { for i in $(seq 0 $(($2 - 1))); do printf "$1/%04d.parquet " $i; done; }
python fetch.py dev  $HF 200 480 validation.clean/0000.parquet
python fetch.py t100 $HF 150 400 $(shards train.clean.100 14)
python fetch.py t360 $HF 150 400 $(shards train.clean.360 48)
python fetch.py t500 $HF 150 400 $(shards train.other.500 64)

python train.py data=t100,t360,t500 mins=130 out=voice.pt
python export.py voice.pt ../Resources/VoiceModel.bin
```

About 30 GB of disk and two and a half hours on a 4-core CPU.
