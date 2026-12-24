"""Reference words of an AMI meeting: (start, end, word, person); and scoring."""
import glob,itertools,collections,difflib,json,sys
import xml.etree.ElementTree as ET
from whisper_normalizer.english import EnglishTextNormalizer
N=EnglishTextNormalizer()
def ref(m,t0=0,t1=1e9):
    W=[]
    for f in sorted(glob.glob(f"data/ann/words/{m}.*.words.xml")):
        who=f.split(".")[-3]
        for e in ET.parse(f).getroot():
            if e.tag=="w" and e.get("starttime") and e.get("endtime") and not e.get("punc"):
                a,b=float(e.get("starttime")),float(e.get("endtime"))
                if t0<=a<t1:
                    for w in N(e.text or "").split(): W.append((a,b,w,who))
    return sorted(W)
def hyp(words):   # [(start,end,text,speaker)] in order
    return [(a,b,w,s) for a,b,x,s in words for w in N(x).split()]
def best_map(pairs):
    R=sorted({r for r,_ in pairs}); H=sorted({h for _,h in pairs},key=str)
    import numpy as np; from scipy.optimize import linear_sum_assignment as lsa
    M=np.array([[pairs[(r,h)] for h in H] for r in R]) if pairs else np.zeros((1,1))
    i,j=lsa(-M); return {H[b]:R[a] for a,b in zip(i,j)} if pairs else {}, M[i,j].sum()
def score(m,H,t0=0,t1=1e9):
    R=ref(m,t0,t1); H=hyp(H)
    b=difflib.SequenceMatcher(None,[r[2] for r in R],[h[2] for h in H],autojunk=False).get_matching_blocks()
    P=[(R[x.a+i],H[x.b+i]) for x in b for i in range(x.size)]
    P=[(r,h) for r,h in P if abs((r[0]+r[1])/2-(h[0]+h[1])/2)<2]
    c=collections.Counter((r[3],h[3]) for r,h in P); mp,right=best_map(c)
    return dict(meeting=m,people=len({r[3] for r in R}),found=len({h[3] for h in H}),spoken=len(R),written=len(H),matched=len(P),right=int(right))
