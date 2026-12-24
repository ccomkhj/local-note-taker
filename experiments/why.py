import json,sys,difflib,collections
from ami import ref,hyp,best_map
from speakers import by_sequence
def analyse(p):
    m=p.split("/")[-1].split("-")[0]; d=json.load(open(p)); R=ref(m); H=hyp(by_sequence(d["words"],d["seg"]))
    alone=[]
    for i,r in enumerate(R):
        ov=any(R[j][3]!=r[3] and R[j][0]<r[1]+.1 and R[j][1]>r[0]-.1 for j in range(max(0,i-25),min(len(R),i+25)))
        alone.append(not ov)
    b=difflib.SequenceMatcher(None,[r[2] for r in R],[h[2] for h in H],autojunk=False).get_matching_blocks()
    P=[(x.a+i,x.b+i) for x in b for i in range(x.size) if abs(R[x.a+i][0]-H[x.b+i][0])<2]
    mp,_=best_map(collections.Counter((R[i][3],H[j][3]) for i,j in P))
    out={}
    for k in (True,False):
        n=sum(a==k for a in alone); q=[(i,j) for i,j in P if alone[i]==k]; g=sum(mp.get(H[j][3])==R[i][3] for i,j in q)
        out[k]=(n,len(q),g)
    return m,out
T=collections.Counter()
for p in sys.argv[1:]:
    m,o=analyse(p)
    print(m,"; ".join(f"{'one voice' if k else 'overlap'}: {n} words, {q/n:.1%} matched, {g/q:.2%} right person" for k,(n,q,g) in o.items()))
