# The films' own soundtracks, made from scratch (no samples, nothing to license): python3 sound.py <out dir> [film]
import sys,numpy as np,wave
SR=44100; rng=np.random.default_rng(7)
def T(d): return np.arange(int(d*SR))/SR
def env(n,a,r): e=np.ones(n); a=max(1,int(a*SR)); r=max(1,int(r*SR)); e[:a]=np.linspace(0,1,a)**1.5; e[-r:]*=np.linspace(1,0,r)**2; return e
def lp(x,fc,q=0):
    X=np.fft.rfft(x); f=np.fft.rfftfreq(len(x),1/SR); return np.fft.irfft(X/(1+(f/fc)**4)**.5,len(x))
def hp(x,fc):
    X=np.fft.rfft(x); f=np.fft.rfftfreq(len(x),1/SR); return np.fft.irfft(X*((f/fc)**4/(1+(f/fc)**4))**.5,len(x))
def noise(d): return rng.standard_normal(int(d*SR))
class Mix:
    def __init__(s,d): s.d=d; s.n=int((d+4)*SR); s.b=np.zeros((2,s.n)); s.w=np.zeros((2,s.n))
    def add(s,t,x,g=1,pan=0,wet=.2):
        i=int(t*SR)
        if i<0: x=x[-i:]; i=0
        x=x[:max(0,s.n-i)]; l,r=np.cos((pan+1)*np.pi/4),np.sin((pan+1)*np.pi/4)
        for c,k in((0,l),(1,r)): s.b[c,i:i+len(x)]+=x*g*k*1.3; s.w[c,i:i+len(x)]+=x*g*k*1.3*wet
    def save(s,path,rt=2.6):
        n=int(rt*SR); t=np.arange(n)/SR
        for c in(0,1):
            ir=rng.standard_normal(n)*np.exp(-t*5.2/rt); ir=lp(ir,5200)/np.sqrt(np.sum(ir**2)); N=s.n+n
            s.b[c]+=np.fft.irfft(np.fft.rfft(s.w[c],N)*np.fft.rfft(ir,N),N)[:s.n]*1.1
        x=s.b[:,:int(s.d*SR)]; x=x/np.percentile(np.abs(x),99.7)*.62; x=np.tanh(x*1.25)*.86; f=int(.9*SR); x[:,-f:]*=np.linspace(1,0,f)**1.4
        w=wave.open(path,'wb'); w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR); w.writeframes((x.T*32767).astype('<i2').tobytes()); w.close(); print(path,round(s.d,1),'s')
N=lambda m:440*2**((m-69)/12)
def pluck(m,d=.7,b=1.): t=T(d); f=N(m); return (np.sin(2*np.pi*f*t)*np.exp(-t*5)+.45*b*np.sin(4*np.pi*f*t)*np.exp(-t*9)+.22*b*np.sin(2*np.pi*f*3.99*t)*np.exp(-t*22))*env(len(t),.003,.08)
def piano(m,d=2.6): t=T(d); f=N(m); return sum(np.sin(2*np.pi*f*k*(1+.0004*k*k)*t)*np.exp(-t*(1.1+k*.75))/k**1.5 for k in range(1,8))*env(len(t),.004,.3)*.8
def pad(ms,d,br=900,a=1.2,r=1.4):
    t=T(d); x=np.zeros(len(t))
    for m in ms:
        for det in(-.08,.0,.07):
            f=N(m+det); p=rng.random()*6; x+=sum(np.sin(2*np.pi*f*k*t+p*k)/k for k in range(1,9))
    return lp(x,br)*env(len(t),a,r)/len(ms)*.4
def bass(m,d): t=T(d); f=N(m); return np.tanh(1.6*(np.sin(2*np.pi*f*t)+.3*np.sin(4*np.pi*f*t)))*env(len(t),.008,.12)
def boom(d=3.2,f0=95,f1=30): t=T(d); f=f1+(f0-f1)*np.exp(-t*9); return (np.sin(2*np.pi*np.cumsum(f)/SR)*np.exp(-t*1.9)+lp(noise(d),420)*np.exp(-t*7)*1.6)*env(len(t),.002,.4)
def kick(): t=T(.4); f=46+110*np.exp(-t*34); return np.sin(2*np.pi*np.cumsum(f)/SR)*np.exp(-t*9)
def tom(m=43): t=T(.8); f=N(m)*(1+.5*np.exp(-t*22)); return (np.sin(2*np.pi*np.cumsum(f)/SR)*np.exp(-t*6)+lp(noise(.8),900)*np.exp(-t*30)*.8)
def clap(): t=T(.3); return hp(lp(noise(.3),7000),900)*(np.exp(-t*26)+.7*np.exp(-np.abs(t-.012)*300))
def hat(d=.06): t=T(d); return hp(noise(d),7500)*np.exp(-t*70)
def tick(): t=T(.05); return np.sin(2*np.pi*2300*t)*np.exp(-t*130)
def whoosh(d=1.,up=True):
    n=noise(d); t=T(d)/d; o=np.zeros(len(n)); K=14
    for k in range(K):
        c=k/(K-1); fc=250*2**(c*4.6); w=np.exp(-(((t if up else 1-t)-c)/.16)**2); o+=hp(lp(n,fc*1.5),fc*.7)*w
    return o*np.sin(np.pi*t)**1.3
def riser(d): t=T(d)/d; return (hp(lp(noise(d),6000),700)*t**2.6*.8+np.sin(2*np.pi*np.cumsum(180*2**(t*2.2))/SR)*t**3*.25)
def wind(d,g=1): t=T(d); return lp(hp(noise(d),160),650)*(.55+.3*np.sin(t*.9)+.15*np.sin(t*2.3+1))*env(len(t),.8,1.)*g
def drop(): t=T(.5); f=520*np.exp(-t*4.4)+70; return np.sin(2*np.pi*np.cumsum(f)/SR)*np.exp(-t*7)
def kea():
    o=np.zeros(int(.75*SR)); t=T(.55); f=1350+950*np.sin(np.pi*np.clip(t/.42,0,1))**.8-700*np.clip((t-.36)/.19,0,1); ph=2*np.pi*np.cumsum(f*(1+.018*np.sin(2*np.pi*43*t)))/SR; x=(np.sin(ph)+.55*np.sin(2*ph)+.3*np.sin(3*ph)); o[:len(x)]=x*env(len(x),.03,.16); return o
def flap(): t=T(.16); return lp(noise(.16),900)*np.sin(np.pi*t/.16)**2
def line(M,D=28.):
    # One note, then one more on top of it each time the line turns into something new.
    b=.5; ch=[[50,57,62],[46,53,62],[53,60,65],[48,55,64]]; ar=[62,69,74,77,74,69,65,69]
    M.add(0,wind(4),.18); M.add(.2,whoosh(1.7),.35,-.3)
    for k,m in enumerate([62,65,69,74]): M.add(.3+k*.42,piano(m),.6,-.3+k*.2,.5)
    for i in range(int((24.6-2.5)/2)):
        t=2.5+i*2; c=ch[i%4]; low=17<t<20.6
        M.add(t,pad(c,2.9,520 if low else 1000+i*90),.62 if not low else .8,0,.35)
        if not low:
            for j in range(8): M.add(t+j*b/2,pluck(ar[(j+i)%8]+(12 if i>7 and j%4==2 else 0),.6),.30+.012*i,.5*np.sin(j*1.7+i),.35)
        if t>=4 and not low:
            for j in range(4): M.add(t+j*b,kick(),.75 if t>8 else .5,0,.04); M.add(t+j*b+b/2,hat(),.16,.3)
            M.add(t,bass(c[0]-12,1.9),.34)
        if t>=8.5 and not low: [M.add(t+b*(1+2*j),clap(),.26,0,.25) for j in(0,1)]
    for t,g in((2.5,.5),(9.1,.55),(12.6,.55),(16.9,.45),(21.0,.6),(24.4,.6)): M.add(t-.15,whoosh(1.),g,.2)
    for k in range(4): M.add(10.75+k*.16,pluck(74+[0,3,7,12][k],.9),.6,-.4+k*.25,.4)
    for k in range(18): M.add(13.6+k*.077,tick(),.16,-.2)
    M.add(16.1,pluck(81,1),.5); M.add(16.22,pluck(86,1.2),.5)
    for k in range(5): M.add(17.6+k*.72,pluck(50,1.2,.3),.55,0,.5)
    M.add(19.4,riser(1.6),.32); M.add(21.0,boom(),.7,0,.3); M.add(25.1,boom(3),.65,0,.35)
    for k,m in enumerate([50,57,62,66,69,74]): M.add(25.1+k*.045,piano(m,3),.62,-.3+k*.12,.55)
def bars(M,D=27.5):
    # Each lost bar takes an instrument with it. Then nothing. Then everything.
    b=60/132; lo=[38,38,41,36]
    def groove(t0,t1,k=1,c=1,h=1,bs=1,g=1.):
        i=0
        while t0+i*b/2<t1-.02:
            t=t0+i*b/2; s=i%8
            if k and s in(0,3,4): M.add(t,kick(),.95*g,0,.03)
            if c and s in(2,6): M.add(t,clap(),.5*g,0,.16)
            if h: M.add(t,hat(.05 if s%2 else .09),.2*g,.35)
            if bs and s in(0,3,5): M.add(t,bass(lo[(i//8)%4],b*.5),.55*g)
            i+=1
    groove(.05,1.65,1,1,1,1,.9); groove(1.65,3.1,1,0,1,1,.8); groove(3.1,4.6,1,0,1,0,.7); groove(4.6,6.1,0,0,1,0,.6)
    for t in(1.65,3.1,4.6,6.1): M.add(t,drop(),.8,0,.25); M.add(t,boom(1.4,120,40),.5)
    M.add(5.6,wind(3.2),.75); M.add(6.75,tick(),.5,0,.6); M.add(7.45,tick(),.4,0,.6)
    M.add(8.02,boom(3.4),1.25,0,.3); M.add(8.1,whoosh(.9,False),.6)
    groove(8.1,23.9,1,1,1,1,1.); rf=[62,65,67,62,69,67,65,60]
    for i in range(int((23.9-8.1)/(b*4))):
        t=8.1+i*b*4; M.add(t,pad([[50,57,62],[50,57,65],[53,60,65],[48,55,64]][i%4],b*4+.6,1700,.05,.5),.5,0,.2)
        for j,m in enumerate(rf): M.add(t+j*b/2,pluck(m+12,.4,1.6),.26,.4*(-1)**j,.25)
    for t in(10.6,13.2,16.,19.,21.1): M.add(t-.3,whoosh(.7),.42,.3); M.add(t+.05,tom(45),.5)
    M.add(22.7,riser(1.5),.5); M.add(24.2,boom(3.2),1.1,0,.35)
    for k,m in enumerate([50,57,62,69]): M.add(24.25+k*.03,piano(m,3),.7,0,.5)
def unfold(M,D=28.5):
    # Low strings and drums under a rising mountain.
    M.add(0,wind(6),.32); M.add(0,pad([38,45],4.6,300,1.5,1.5),.8); [M.add(t,piano(m,3.2),.55,p,.6) for t,m,p in((.3,69,-.3),(1.3,65,.3),(2.3,64,0))]
    M.add(2.2,riser(1.6),.35); M.add(3.7,boom(3.6),1.0,0,.4); M.add(3.5,whoosh(2.6),.6)
    pr=[([38,50,57,62,65],4.),([34,50,58,62,65],4.),([41,53,57,60,69],4.),([36,52,55,60,67],4.)]
    t=3.8; i=0
    while t<20: c,d=pr[i%4]; M.add(t,pad(c,d+1.4,700+i*330,.9,1.3),1.0,0,.45); [M.add(t+j*.5,piano(c[1+j%4]+12,1.6),.24+.03*i,.5*np.sin(j*2.1),.5) for j in range(8)]; t+=d; i+=1
    for k in range(27):
        t=6.8+k*.5
        if t<20.2: M.add(t,tom([38,38,45,38,41,38,45,48][k%8]),.34+.018*k,(-1)**k*.25,.35)
    for t in(6.6,8.0,12.4,16.4,18.4): M.add(t,boom(2.8),.75,0,.35); M.add(t-.5,whoosh(.9),.4,-.2)
    M.add(20.4,whoosh(1.1,False),.5); M.add(20.4,pad([38,45,50],4.6,360,1.,1.2),.9,0,.5); M.add(20.4,wind(4.6),.45)
    for k in range(5): M.add(21.1+k*.75,pluck(74 if k%2 else 69,1.3,.3),.5,.2,.7)
    M.add(23.2,riser(1.8),.5); M.add(25.0,boom(3.4),1.1,0,.4); M.add(24.8,pad([38,50,57,62,66,69],3.7,2600,.25,1.),1.2,0,.5); [M.add(25.+k*.05,piano(m,3.4),.6,0,.6) for k,m in enumerate([50,57,62,66,74])]
def keaf(M,D=28.):
    # Plucked, light on its feet, and up to something.
    b=60/112; bl=[43,50,48,50]; mel=[67,71,74,71,72,69,66,69,67,71,74,79,78,74,72,69]
    for k in range(3): M.add(.2+k*.27,pluck(55+k*4,.5,.4),.6,0,.2)
    M.add(.95,kea(),.32,.3,.4); M.add(1.42,pluck(86,.3),.8,.3,.2); [M.add(.95+k*.22,flap(),.8,.2) for k in range(5)]
    M.add(1.7,riser(.9),.32); M.add(2.55,boom(2.4),.75,0,.35); M.add(2.35,whoosh(1.2),.7); M.add(2.75,kea(),.3,-.3,.6)
    def gr(t0,t1,g=1.):
        i=0
        while t0+i*b/2<t1-.05:
            t=t0+i*b/2
            if i%4==0: M.add(t,bass(bl[(i//4)%4]-12,b*.8),.42*g); M.add(t,kick(),.55*g,0,.05)
            if i%4==2: [M.add(t,pluck(m,.28,.5),.24*g,p,.2) for m,p in((59,-.4),(62,0),(67,.4))]; M.add(t,clap(),.17*g,0,.2)
            M.add(t,hat(),.11*g,.4)
            if i%3!=2: M.add(t,pluck(mel[i%16],.5,.8),.36*g,.35*np.sin(i),.28)
            i+=1
    gr(2.65,19.7); M.add(2.6,pad([43,50,59,62],6.4,1500,.6,1.),.55,0,.4); M.add(9.,pad([48,55,60,64],10.6,1100,.8,1.),.42,0,.4)
    for t in(5.4,9.2,12.8,16.1): M.add(t-.35,whoosh(.8),.42,-.2)
    for k in range(4): M.add(13.4+k*.5,pluck([79,83,86,91][k],.9),.75,-.4+k*.26,.35)
    M.add(8.0,kea(),.22,.5,.7); M.add(15.3,kea(),.2,.6,.6); M.add(16.3,whoosh(2.4),.35)
    M.add(19.75,pluck(67,.5),.6); M.add(20.95,drop(),.8,.3,.3); M.add(20.9,kea(),.32,.5,.5); [M.add(20.95+k*.07,pluck(86-k*5,.3),.5,.2) for k in range(4)]
    M.add(21.2,wind(3.6),.5); M.add(21.6,pad([43,50,55],3.2,420,.6,1.),.8,0,.5); [M.add(22.1+k*.72,pluck(74,1.2,.3),.5,0,.7) for k in range(3)]
    M.add(24.1,whoosh(1.3),.55); [M.add(24.4+k*.2,flap(),.6,-.3+k*.1) for k in range(5)]
    M.add(25.38,boom(2.6),.75,0,.35); [M.add(25.4+k*.05,piano(m,2.6),.62,0,.5) for k,m in enumerate([43,55,62,67,71,79])]; M.add(26.3,kea(),.16,.4,.8)
def flight(M,D=34.):
    # One long breath in: warm chords that gather a pulse on the way up, open at the summit, and let go over the whole country.
    b=60/104; pr=[[50,57,61,66,69],[47,54,62,66,71],[43,50,59,62,69],[45,52,61,64,69]]
    M.add(0,wind(6),.4); M.add(0,pad([50,57,62],4.6,520,1.4,1.4),.8,0,.5); [M.add(.5+k*.7,piano(m,3),.6,(-1)**k*.3,.6) for k,m in enumerate([66,69,73,74])]
    t=3.7; i=0
    while t<31:
        c=pr[i%4]; hi=t>20; M.add(t,pad(c,b*4+1.3,650+i*130,.7,1.2),.75,0,.42); M.add(t,bass(c[0]-12,b*3.7),.26 if t<9.5 else .4,0,.05)
        for j in range(8):
            if t>7.5: M.add(t+j*b/2,pluck(c[1+(j*3+i)%4]+12,.6,.7),.22+.012*i,.5*np.sin(j*2.4+i),.4)
            else: M.add(t+j*b/2,piano(c[1+j%4],1.2),.2,.4*np.sin(j*2.4),.45)
        if t>9.5:
            for j in range(4): M.add(t+j*b,kick(),.62,0,.04); M.add(t+(j+.5)*b,hat(),.14,.3)
        if t>13: [M.add(t+b*j,clap(),.2,0,.3) for j in(1,3)]
        t+=b*4; i+=1
    for k,x in enumerate((4.75,5.6,6.45,7.3)): M.add(x,pluck([74,78,81,86][k],.8),.7,-.3+k*.2,.4); M.add(x,tick(),.4)
    for x in(3.6,9.8,13.,16.8,20.3): M.add(x-.2,whoosh(1.2),.45,.2)
    for x,m in((13.75,69),(17.15,74),(21.15,81)): M.add(x,pluck(m,1.1),.75,0,.4); M.add(x,tom(50),.35)
    M.add(20.9,boom(2.6),.6,0,.35); M.add(25.35,whoosh(.8),.55,-.3); M.add(27.1,whoosh(.8,False),.5,.3)
    M.add(27.6,riser(2.1),.42); M.add(27.7,whoosh(3.2,False),.6); [M.add(29.0+k*.11,pluck(74+[0,4,7,11,12,16][k%6]+(12 if k>8 else 0),.7,.6),.24,np.sin(k*1.9)*.7,.5) for k in range(18)]
    M.add(31.15,boom(3.2),.85,0,.4); [M.add(31.2+k*.05,piano(m,3),.62,0,.6) for k,m in enumerate([50,57,62,66,69,74])]; M.add(31.1,pad([50,57,62,66],3.,1500,.3,1.),.7,0,.5)
if __name__=='__main__':
    for n,f,d in(('line',line,28.),('bars',bars,27.5),('unfold',unfold,28.5),('kea',keaf,28.),('flight',flight,34.)):
        if len(sys.argv)<3 or n in sys.argv[2:]: M=Mix(d); f(M); M.save(f'{sys.argv[1]}/{n}.wav')
