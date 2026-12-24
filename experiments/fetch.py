"""Downloads the engine, the models and the test recordings into the current directory (about 9 GB)."""
import io,json,os,subprocess,zipfile,urllib.request
from huggingface_hub import hf_hub_download as get
import pyarrow.parquet as pq,soundfile as sf
V="v0.6.0"; REPO="https://github.com/handy-computer/transcribe.cpp"
for d in ("engine","models","data/ami","out"): os.makedirs(d,exist_ok=True)
if not os.path.isdir("transcribe.cpp"): subprocess.run(["git","clone","-q","--depth","1","--branch",V,REPO],check=True)
urllib.request.urlretrieve(f"{REPO}/releases/download/{V}/transcribe-native-{V[1:]}-macos-arm64-metal.tar.gz","engine.tar.gz")
subprocess.run(["tar","xzf","engine.tar.gz","-C","engine"],check=True); os.remove("engine.tar.gz")
for r,f in (("cohere-transcribe-2.0","Q4_K_M"),("granite-speech-5.0-470m-turboctc","Q8_0"),("parakeet-rnnt-1.1b","Q8_0"),("Nemotron-3-Diarization","Q8_0")):
    get(f"handy-computer/{r}-gguf",f"{r}-{f}.gguf",local_dir="models")
for name,split in (("dev","validation.clean"),("clean","test.clean")):   # LibriSpeech, CC BY 4.0
    os.makedirs(f"data/{name}",exist_ok=True)
    with open(f"data/{name}.jsonl","w") as m:
        for r in pq.read_table(get("openslr/librispeech_asr",f"all/{split}/0000.parquet",repo_type="dataset")).to_pylist():
            x,sr=sf.read(io.BytesIO(r["audio"]["bytes"])); f=os.path.abspath(f"data/{name}/{r['id']}.wav"); sf.write(f,x,sr,subtype="PCM_16")
            m.write(json.dumps(dict(path=f,text=r["text"],dur=len(x)/sr))+"\n")
for split in ("test","validation"):   # AMI, one microphone on the table, CC BY 4.0
    for i in range(3):
        for r in pq.read_table(get("diarizers-community/ami",f"sdm/{split}-{i:05d}-of-00003.parquet",repo_type="dataset"),columns=["audio"])["audio"].to_pylist():
            with open(f"data/ami/{r['path'].split('.')[0]}-sdm.wav","wb") as f: f.write(r["bytes"])
urllib.request.urlretrieve("https://groups.inf.ed.ac.uk/ami/AMICorpusAnnotations/ami_public_manual_1.6.2.zip","ann.zip")
zipfile.ZipFile("ann.zip").extractall("data/ann"); os.remove("ann.zip")
