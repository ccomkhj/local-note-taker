"""Majority vote between recognizers, slot by slot along the first one (ROVER)."""
import json,sys,collections,jiwer
from whisper_normalizer.english import EnglishTextNormalizer
n=EnglishTextNormalizer()
def slots(base,other):
    """For each word of base what `other` has there, and what it has in the gaps before each word and at the end."""
    at=[""]*len(base); gap=[[] for _ in range(len(base)+1)]
    o=jiwer.process_words(" ".join(base) or "x"," ".join(other) or "x").alignments[0]
    for c in o:
        if c.type in("equal","substitute"):
            for i,j in zip(range(c.ref_start_idx,c.ref_end_idx),range(c.hyp_start_idx,c.hyp_end_idx)): at[i]=other[j]
        elif c.type=="insert": gap[c.ref_start_idx]+=other[c.hyp_start_idx:c.hyp_end_idx]
    return at,gap
def vote(H):
    b,*rest=[h.split() for h in H]
    if not b: return " ".join(rest[0]) if rest and rest[0]==rest[-1] else ""
    S=[slots(b,r) for r in rest]; out=[]
    for i in range(len(b)+1):
        g=[tuple(s[1][i]) for s in S]; c=collections.Counter(x for x in g if x)
        if c and c.most_common(1)[0][1]>len(H)/2: out+=c.most_common(1)[0][0]
        if i<len(b):
            c=collections.Counter([b[i]]+[s[0][i] for s in S]); w,k=c.most_common(1)[0]
            out.append(w if k>c[b[i]] else b[i])
    return " ".join(w for w in out if w)
if __name__=="__main__":
    s,*F=sys.argv[1:]
    ref={(d:=json.loads(l))["path"]:n(d["text"]) for l in open(f"data/{s}.jsonl")}
    D=[{(d:=json.loads(l))["path"]:n(d["text"]) for l in open(f)} for f in F]
    P=[p for p in ref if all(p in d for d in D)]; r=[ref[p] for p in P]
    for f,d in zip(F,D): print(f"{jiwer.wer(r,[d[p] for p in P]):.3%}",f)
    o=jiwer.process_words(r,[vote([d[p] for d in D]) for p in P])
    print(f"vote: {o.wer:.3%} -> {1-o.wer:.2%} right on {len(P)} clips (sub {o.substitutions} del {o.deletions} ins {o.insertions})")
