# run.py <model.gguf> <set> [limit]: transcribe every clip of data/<set>.jsonl
import sys,os,json,time
os.environ["TRANSCRIBE_LIBRARY"]="engine/transcribe-native-macos-arm64-metal/libtranscribe.dylib"
sys.path.insert(0,"transcribe.cpp/bindings/python/src")
import transcribe_cpp as t, soundfile as sf
g,s=sys.argv[1:3]; lim=int(sys.argv[3]) if len(sys.argv)>3 else None
out=f"out/{s}-{os.path.basename(g)[:-5]}.jsonl"
done={json.loads(l)["path"] for l in open(out)} if os.path.exists(out) else set()
L=[json.loads(l) for l in open(f"data/{s}.jsonl")][:lim]; L=sorted([x for x in L if x["path"] not in done],key=lambda x:x["dur"])
t0=time.time()
with t.Model(g) as m, m.session() as se, open(out,"a") as f:
    kw={"language":"en"} if "cohere" in g else {}
    for i in range(0,len(L),4):
        b=L[i:i+4]; a=time.time()
        R=se.run_batch([sf.read(x["path"],dtype="float32")[0] for x in b],**kw)
        for x,r in zip(b,R):
            r=getattr(r,"transcript",None) or getattr(r,"result",None) or r
            f.write(json.dumps(dict(path=x["path"],text=r.text,seconds=(time.time()-a)/len(b)))+"\n")
print(out,len(L),"clips",round(sum(x["dur"] for x in L)/(time.time()-t0)),"x real time")
