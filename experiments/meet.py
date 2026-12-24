# meet.py <meeting> <sdm|ihm>: words by Cohere, speakers by Nemotron; cached in out/
import sys,os,json,time
os.environ["TRANSCRIBE_LIBRARY"]="engine/transcribe-native-macos-arm64-metal/libtranscribe.dylib"
sys.path.insert(0,"transcribe.cpp/bindings/python/src")
import transcribe_cpp as t, soundfile as sf
for m in sys.argv[2:]:
    k=sys.argv[1]; x,_=sf.read(f"data/ami/{m}-{k}.wav",dtype="float32"); out=f"out/{m}-{k}.json"
    if os.path.exists(out): continue
    a=time.time()
    with t.Model("models/Nemotron-3-Diarization-Q8_0.gguf") as M, M.diarize_session() as d: seg=[(s.t0_ms/1000,s.t1_ms/1000,s.speaker_id) for s in d.run(x)]
    b=time.time()
    with t.Model("models/cohere-transcribe-2.0-Q4_K_M.gguf") as M, M.session() as s:
        r=s.run(x,language="en",timestamps="word"); W=[(w.t0_ms/1000,w.t1_ms/1000,w.text) for w in r.words]
    json.dump(dict(seg=seg,words=W,dur=len(x)/16000,t_dia=b-a,t_asr=time.time()-b),open(out,"w")); print(m,k,len(x)/16000,"s; diarized in",b-a,"transcribed in",time.time()-b,flush=True)
