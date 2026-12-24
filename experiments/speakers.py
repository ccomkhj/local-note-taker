"""Who said each word, from the words' times and the diarizer's turns."""
import bisect,json,math,sys
from ami import score
def by_overlap(words,seg,slack=1.0):
    """Each word on its own: whoever was speaking for most of it."""
    out=[];last=None
    for a,b,w in words:
        ov={}
        for s,e,k in seg:
            o=min(b,e)-max(a,s)
            if o>0: ov[k]=ov.get(k,0)+o
        if not ov:
            near=[(max(s-b,a-e),k) for s,e,k in seg if max(s-b,a-e)<slack]
            k=min(near)[1] if near else last
        else: k=max(ov,key=lambda k:(ov[k],k==last))
        out.append((a,b,w,k)); last=k
    return out
D=dict(mid=3.0,pause=1.5,end=0.7,gap=0.6,off=4.0,floor=0.6,span=3.0,near=0.5)
def by_sequence(words,seg,**k):
    """All words together (Viterbi): a word fits a person as far as they were speaking then, those who hold the floor longer
    are likelier than somebody throwing in a "yeah", and people rarely change in mid-sentence."""
    c={**D,**k}; ids=sorted({s[2] for s in seg}); by={i:sorted((s,e) for s,e,x in seg if x==i) for i in ids}
    if not ids: return [(a,b,w,0) for a,b,w in words]
    starts={i:[s for s,_ in by[i]] for i in ids}
    def active(i,a,b):
        t=0; j=max(0,bisect.bisect_right(starts[i],a)-1)
        for s,e in by[i][j:]:
            if s>=b: break
            t+=max(0,min(b,e)-max(a,s))
        return t/max(1e-6,b-a)
    prev=None; back=[]; pw=None
    for a,b,w in words:
        b=max(b,a+.05); E={}
        for i in ids:
            x=max(active(i,a,b),c["near"]*active(i,a-.4,b+.4))
            f=active(i,a-c["span"],b+c["span"])
            E[i]=-c["off"]*(1-x)+c["floor"]*math.log(.05+f)
        if prev is None: prev=E; back.append({i:i for i in ids})
        else:
            sw=c["end"] if pw[2].rstrip()[-1:] in ".?!" else c["pause"] if a-pw[1]>c["gap"] else c["mid"]
            m=max(prev,key=prev.get); cur={}; bk={}
            for i in ids:
                if prev[i]>=prev[m]-sw: cur[i]=prev[i]+E[i]; bk[i]=i
                else: cur[i]=prev[m]-sw+E[i]; bk[i]=m
            prev=cur; back.append(bk)
        pw=(a,b,w)
    if not words: return []
    i=max(prev,key=prev.get); lab=[]
    for bk in reversed(back): lab.append(i); i=bk[i]
    lab.reverse()
    return [(a,b,w,l) for (a,b,w),l in zip(words,lab)]
if __name__=="__main__":
    T={f:[0,0,0] for f in (by_overlap,by_sequence)}
    for p in sys.argv[1:]:
        d=json.load(open(p)); m=p.split("/")[-1].split("-")[0]
        for f,t in T.items():
            s=score(m,f(d["words"],d["seg"]))
            for i,k in enumerate(("spoken","matched","right")): t[i]+=s[k]
            print(f"{m} {f.__name__}: {s['people']} people, found {s['found']}; {s['matched']/s['spoken']:.1%} of {s['spoken']} words matched; right person {s['right']/s['matched']:.2%}")
    for f,t in T.items(): print(f"all {f.__name__}: {t[1]/t[0]:.1%} matched, {t[2]/t[1]:.2%} right person")
