import json,sys,collections,difflib,itertools,random
from ami import ref,hyp,best_map
from speakers import by_overlap,by_sequence,D
def prep(p):
    m=p.split("/")[-1].split("-")[0]; d=json.load(open(p)); R=ref(m); W=[(a,b,w) for a,b,w in d["words"]]
    H=[(k,x) for k,(a,b,w,s) in enumerate(hyp([(a,b,w,i) for i,(a,b,w) in enumerate(W)])) for x in [(a,b,w,s)]]
    b=difflib.SequenceMatcher(None,[r[2] for r in R],[h[1][2] for h in H],autojunk=False).get_matching_blocks()
    P=[(R[x.a+i][3],H[x.b+i][1][3]) for x in b for i in range(x.size) if abs(R[x.a+i][0]-H[x.b+i][1][0])<2]
    return m,W,d["seg"],P
def ev(pr,f):
    lab=[x[3] for x in f(pr[1],pr[2])]; c=collections.Counter((r,lab[i]) for r,i in pr[3]); _,g=best_map(c); return int(g),len(pr[3])
if __name__=="__main__":
    S=[prep(p) for p in sys.argv[1:]]
    def tot(f): x=[ev(s,f) for s in S]; return sum(a for a,_ in x)/sum(b for _,b in x)
    print("now",f"{tot(by_overlap):.3%}","; viterbi",f"{tot(by_sequence):.3%}",flush=True)
    best=dict(D);sc=tot(lambda w,s:by_sequence(w,s,**best))
    grid=dict(mid=[1,2,3,4,6],pause=[.3,.7,1.5,2.5],end=[.0,.3,.7,1.2,2],off=[2,4,6,9],floor=[0,.3,.6,1,1.5,2.5],span=[1.5,3,5,8],near=[0,.3,.5,.8],gap=[.3,.6,1])
    for _ in range(2):
        for k,v in grid.items():
            for x in v:
                t={**best,k:x}; s=tot(lambda w,g:by_sequence(w,g,**t))
                if s>sc+1e-6: best,sc=t,s
            print(k,best[k],f"{sc:.3%}",flush=True)
    print(best)
