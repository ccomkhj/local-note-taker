import json,sys,jiwer
from whisper_normalizer.english import EnglishTextNormalizer
n=EnglishTextNormalizer()
ref={(d:=json.loads(l))["path"]:d for s in ("clean","dev") for l in open(f"data/{s}.jsonl")}
for f in sys.argv[1:]:
    h=[json.loads(l) for l in open(f)]
    r=[n(ref[x["path"]]["text"]) for x in h]; y=[n(x["text"]) for x in h]
    o=jiwer.process_words(r,y); N=sum(len(a.split()) for a in r)
    print(f"{f}: {len(h)} clips, {N} words, WER {o.wer:.3%} -> {1-o.wer:.2%} right (sub {o.substitutions} del {o.deletions} ins {o.insertions}); {sum(ref[x['path']]['dur'] for x in h)/sum(x['seconds'] for x in h):.0f}x real time")
