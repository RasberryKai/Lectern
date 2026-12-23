// Runs only in the game view's isolated content world.
(() => {
'use strict';
const motion = matchMedia('(prefers-reduced-motion: reduce)');
const LECS=[
 {t:'Enzyme kinetics',m:'Biochemistry'},
 {t:'Fourier series',m:'Signals and Systems'},
 {t:'Market equilibrium',m:'Microeconomics'},
 {t:'Entropy and the second law',m:'Thermodynamics'}];
/* ---------- music + chart, all derived from one seed ---------- */
function hash(s){let h=2166136261;for(const c of s){h^=c.charCodeAt(0);h=Math.imul(h,16777619)}return h>>>0}
function rng(seed){let s=(seed%2147483646)+1;return()=>(s=s*16807%2147483647)/2147483647}
const BPM=122,SPB=60/BPM,STEP=SPB/4,BARS=44;
const SECS=[['Intro',0,4],['Groove',4,12],['Theme',12,20],['Break',20,24],['Drop',24,40],['Outro',40,44]];
const secOf=bar=>SECS.find(s=>bar>=s[1]&&bar<s[2])[0];
const ROOTS=[[45,'A minor'],[48,'C minor'],[41,'F minor'],[50,'D minor'],[43,'G minor'],[46,'B♭ minor']];
const SCALE=[0,2,3,5,7,8,10];
const PROGS=[[0,5,2,6],[0,3,5,4],[5,6,0,0],[0,6,5,6],[0,5,3,4]];
const RHY=[[0,3,6,8,10,12,14,16,19,22,24,28],[0,2,4,7,10,12,16,18,20,23,26,28,30],[0,3,6,10,12,16,19,22,26,28,30],[0,3,6,9,12,14,16,18,22,24,27,30]];
const HOLDS=[[11,0,12],[20,0,12],[22,0,8],[23,0,12],[31,8,6],[35,8,6],[42,0,12]];
const deg=(root,d,oct)=>root+SCALE[((d%7)+7)%7]+12*(Math.floor(d/7)+oct);

function buildSong(L){
  const r=rng(hash(L.t)),pick=a=>a[Math.floor(r()*a.length)];
  const root=pick(ROOTS),prog=pick(PROGS),rhy=pick(RHY);
  let c=2;const con=rhy.map(()=>c=Math.max(0,Math.min(5,c+pick([-2,-1,-1,0,1,1,2]))));
  const ev=[],src=[];
  const add=(s,k,o={})=>ev.push({s,k,...o}),cand=(s,type,p)=>src.push({s,type,p});
  for(let bar=0;bar<BARS;bar++){
    const sec=secOf(bar),d=prog[bar%4],s0=bar*16;
    const lad=[0,2,4,7,9,11].map(i=>deg(root[0],d+i,2));
    const padC=[0,2,4].map(i=>deg(root[0],d+i,1));
    let bm=deg(root[0],d,0);if(bm>root[0]+6)bm-=12;
    if(bar===BARS-1){add(s0,'kick');cand(s0,'slam');add(s0,'pad',{ms:[deg(root[0],0,1),deg(root[0],2,1),deg(root[0],4,1)],d:24});add(s0,'bass',{m:root[0],d:12});cand(s0,'end');break}
    if(sec!=='Break')for(let b=0;b<4;b++){add(s0+b*4,'kick');cand(s0+b*4,'kick')}
    if(['Groove','Theme','Drop'].includes(sec)||(sec==='Outro'&&bar<42)){add(s0+4,'clap');add(s0+12,'clap');cand(s0+4,'clap');cand(s0+12,'clap')}
    if(sec!=='Break'&&!(sec==='Intro'&&bar<2))for(const st of[2,6,10,14])add(s0+st,'hat');
    if(sec==='Drop')for(let st=1;st<16;st+=2)add(s0+st,'hat',{v:.4});
    add(s0,'pad',{ms:padC,d:16,v:sec==='Theme'||sec==='Drop'?.6:1});
    if(['Groove','Theme','Drop'].includes(sec)){
      const pat=sec==='Drop'?[[0,0],[2,0],[3,12],[6,0],[8,0],[10,0],[11,12],[14,0]]:[[2,0],[6,0],[10,0],[14,0]];
      for(const[st,o]of pat){add(s0+st,'bass',{m:bm+o,d:1.7});cand(s0+st,'bass',bm+o)}
    }
    if(['Theme','Break','Drop'].includes(sec)&&bar!==23){
      const half=bar%2,answer=bar%4>=2,fill=sec==='Drop'&&bar%4===3;
      rhy.forEach((o,i)=>{
        if((o>>4)!==half)return;const st=o&15;if(fill&&st>=8)return;
        const ci=Math.min(5,con[i]+(answer&&i>=rhy.length-3?1:0));
        const nx=i+1<rhy.length?rhy[i+1]:32,dur=Math.min(3,nx-o);
        add(s0+st,sec==='Break'?'soft':'lead',{m:lad[ci],d:sec==='Break'?dur+3:dur});cand(s0+st,'lead',lad[ci]);
      });
      if(fill)[1,2,3,4,3,4,5,5].forEach((ci,j)=>{add(s0+8+j,'lead',{m:lad[ci],d:1});cand(s0+8+j,'lead',lad[ci])});
    }
    if(bar===23){for(let st=0;st<16;st+=st<8?2:1){add(s0+st,'clap',{v:.25+st/22});cand(s0+st,'roll')}}
    if([4,12,24,28,32,36,40].includes(bar))cand(s0,'slam');
    for(const[hb,hs,hl]of HOLDS)if(hb===bar)cand(s0+hs,'hold',hl);
  }
  ev.sort((a,b)=>a.s-b.s);
  return{L,key:root[1],ev,src,endS:(BARS-1)*16};
}

function buildChart(song,diff){
  const r=rng(hash(song.L.t)+diff*977+1),gap=[4,2,1][diff];
  const keep=n=>{const bar=n.s>>4,st=n.s&15,sec=secOf(bar),T=n.type;
    if(T==='end')return true;
    if(T==='slam'||T==='hold')return false;
    if((st%4===0?0:st%2===0?1:2)>diff)return false;
    switch(sec){
      case'Intro':return T==='kick'&&(bar>=2||st%8===0);
      case'Groove':return diff===0?(T==='clap'||(T==='kick'&&st===0)):(T==='bass'||(T==='kick'&&(st===0||diff===2)));
      case'Theme':return T==='lead'||(T==='kick'&&st===0);
      case'Break':return bar===23?T==='roll':T==='lead';
      case'Drop':return T==='lead'||(T==='kick'&&(st===0||diff===0))||(diff===2&&T==='bass');
      default:return T==='kick'&&(diff>0||st%8===0);
    }};
  const by=new Map();
  for(const n of song.src)if(keep(n)){if(!by.has(n.s))by.set(n.s,[]);by.get(n.s).push(n)}
  const steps=[...by.keys()].sort((a,b)=>a-b),notes=[];
  let last=-99,pl=0,pp=null;
  for(const s of steps){
    const g=by.get(s),end=g.some(n=>n.type==='end');
    if(!end&&s-last<gap)continue;
    const bar=s>>4,st=s&15,sec=secOf(bar);
    const pitched=g.find(n=>n.type==='lead')||g.find(n=>n.type==='bass');
    let lane;
    if(pitched){
      lane=[0,2,3,1][((pitched.p%12)+12)%4];
      if(lane===pl&&pitched.p!==pp)lane=(lane+1+Math.floor(r()*3))%4;
      if(lane===pl&&s-last<=2&&diff<2)lane=(lane+2)%4;
      pp=pitched.p;
    }else{lane=(pl+1+Math.floor(r()*3))%4;pp=null}
    const sub=st%4===0?0:st%2===0?1:2,t=s*STEP;
    const jump=end||(sec==='Drop'&&st===0&&(diff===2||(diff===1&&bar%2===0)))||(diff===2&&sec==='Theme'&&st===0&&bar%4===0);
    if(end){notes.push({t,s,lane:0,sub:0,j:[0,0]},{t,s,lane:3,sub:0,j:[0,0]})}
    else{notes.push({t,s,lane,sub,j:[0,0]});if(jump)notes.push({t,s,lane:(lane+2)%4,sub,j:[0,0]})}
    last=s;pl=lane;
  }
  for(const n of song.src){if(n.type==='slam')notes.push({t:n.s*STEP,s:n.s,lane:4,sub:0,j:[0,0]});if(n.type==='hold')notes.push({t:n.s*STEP,s:n.s,lane:4,sub:0,j:[0,0],hold:1,te:(n.s+n.p)*STEP})}
  return notes.sort((a,b)=>a.t-b.t);
}

/* ---------- audio ---------- */
let AC=null,master=null,noiseBuf=null;
function ensureAudio(){
  if(AC)return;
  AC=new(window.AudioContext||window.webkitAudioContext)({latencyHint:'interactive'});
  const comp=AC.createDynamicsCompressor();comp.threshold.value=-16;comp.ratio.value=4;comp.attack.value=.003;comp.release.value=.18;
  master=AC.createGain();master.gain.value=.85;master.connect(comp);comp.connect(AC.destination);
  noiseBuf=AC.createBuffer(1,AC.sampleRate*2,AC.sampleRate);const d=noiseBuf.getChannelData(0);for(let i=0;i<d.length;i++)d[i]=Math.random()*2-1;
}
function newRun(){
  const bus=AC.createGain(),lp=AC.createBiquadFilter();lp.type='lowpass';lp.frequency.value=18000;bus.connect(lp);lp.connect(master);
  const pad=AC.createGain();pad.connect(bus);
  const dly=AC.createDelay(1);dly.delayTime.value=STEP*3;const fb=AC.createGain();fb.gain.value=.3;const wet=AC.createGain();wet.gain.value=.26;
  dly.connect(fb);fb.connect(dly);dly.connect(wet);wet.connect(bus);
  return{bus,lp,pad,dly};
}
const mtof=m=>440*2**((m-69)/12);
function env(g,t,a,peak,dec){g.gain.setValueAtTime(.0001,t);g.gain.exponentialRampToValueAtTime(peak,t+a);g.gain.exponentialRampToValueAtTime(.0001,t+a+dec)}
function osc(type,f,t,dur,dest,det=0){const o=AC.createOscillator();o.type=type;o.frequency.setValueAtTime(f,t);o.detune.value=det;o.connect(dest);o.start(t);o.stop(t+dur+.05);return o}
function noise(t,dur,dest){const s=AC.createBufferSource();s.buffer=noiseBuf;s.connect(dest);s.start(t,Math.random()*.3,dur+.05)}
function filt(type,f,q,dest){const n=AC.createBiquadFilter();n.type=type;n.frequency.value=f;if(q)n.Q.value=q;n.connect(dest);return n}
const INS={
  kick(R,t){const g=AC.createGain();g.connect(R.bus);env(g,t,.002,1,.42);const o=osc('sine',155,t,.45,g);o.frequency.exponentialRampToValueAtTime(46,t+.12);
    R.pad.gain.cancelScheduledValues(t);R.pad.gain.setValueAtTime(.28,t);R.pad.gain.linearRampToValueAtTime(1,t+.24)},
  clap(R,t,e){const g=AC.createGain();g.connect(R.bus);env(g,t,.003,.5*(e.v||1),.16);noise(t,.2,filt('bandpass',1700,.9,g))},
  hat(R,t,e){const g=AC.createGain();g.connect(R.bus);env(g,t,.001,.14*(e.v||1),.045);noise(t,.06,filt('highpass',7500,0,g))},
  bass(R,t,e){const d=e.d*STEP,g=AC.createGain();g.connect(R.bus);env(g,t,.004,.32,d);const f=filt('lowpass',1500,6,g);f.frequency.setValueAtTime(1500,t);f.frequency.exponentialRampToValueAtTime(200,t+d);osc('sawtooth',mtof(e.m),t,d,f);osc('sine',mtof(e.m-12),t,d,g)},
  lead(R,t,e){const d=e.d*STEP,g=AC.createGain();g.connect(R.bus);g.connect(R.dly);env(g,t,.004,.12,d+.06);const f=filt('lowpass',5000,0,g);f.frequency.setValueAtTime(5200,t);f.frequency.exponentialRampToValueAtTime(1300,t+d+.05);osc('square',mtof(e.m),t,d+.08,f,-7);osc('square',mtof(e.m),t,d+.08,f,7)},
  soft(R,t,e){const d=e.d*STEP,g=AC.createGain();g.connect(R.bus);g.connect(R.dly);env(g,t,.01,.2,d);osc('triangle',mtof(e.m),t,d,g);osc('sine',mtof(e.m+12),t,d,g)},
  pad(R,t,e){const d=e.d*STEP,v=.045*(e.v||1),g=AC.createGain();g.connect(R.pad);g.gain.setValueAtTime(.0001,t);g.gain.exponentialRampToValueAtTime(v,t+.3);g.gain.setValueAtTime(v,t+d-.15);g.gain.exponentialRampToValueAtTime(.0001,t+d+.35);const f=filt('lowpass',1100,0,g);for(const m of e.ms)for(const dt of[-10,10])osc('sawtooth',mtof(m),t,d+.4,f,dt)},
  riser(R,t,e){const d=e.d*STEP,g=AC.createGain();g.connect(R.bus);g.gain.setValueAtTime(.0001,t);g.gain.exponentialRampToValueAtTime(.2,t+d);g.gain.linearRampToValueAtTime(0,t+d+.02);const f=filt('bandpass',300,3,g);f.frequency.setValueAtTime(300,t);f.frequency.exponentialRampToValueAtTime(7000,t+d);noise(t,d,f)},
  crash(R,t){const g=AC.createGain();g.connect(R.bus);env(g,t,.002,.22,1.7);noise(t,1.8,filt('highpass',3800,0,g))},
  tick(R,t,e){const g=AC.createGain();g.connect(R.bus);env(g,t,.001,.25,.08);osc('sine',e.hi?1760:1320,t,.1,g)}
};

/* ---------- state ---------- */
const JW=[.045,.09,.135],PTS=[300,200,100];
const JN=['Perfect','Great','Good','Miss'];
const C={bg:'#121311',grid:'#1D1E1C',line:'#2E2F2C',line2:'#41423E',ink:'#ECECE8',quiet:'#A3A39C',green:'#8DB591',pri:'#4F7553',blue:'#8DB4DD',sand:'#D9B98A',red:'#E88E7D',lane:'rgba(26,27,25,.88)'};
const SUBC=[C.green,C.blue,C.sand],JC=[C.ink,C.green,C.blue,C.red];

const set = {diff:1, mode:0, spd:2.5, off:0};
let song=null,charts=[],notes=[],mode='setup',R=null,t0=0,timer=null,players=[],fx=[],flash=0,lastSec='',previewStart=0,attractLast=0,shakeT=-9;
const KEYS={KeyA:[0,0],KeyS:[0,1],KeyD:[0,2],KeyF:[0,3],ArrowLeft:[1,0],ArrowUp:[1,1],ArrowDown:[1,2],ArrowRight:[1,3],Space:[0,4],Enter:[1,4],NumpadEnter:[1,4]};
const mkP=i=>({i,score:0,combo:0,max:0,c:[0,0,0,0],head:0,jd:-1,jt:-9,cb:-9,press:[-9,-9,-9,-9,-9],held:[0,0,0,0,0],sl:0,st:0,sT:-999,hold:null,jtxt:'',jcol:''});
const fmtT=s=>Math.floor(s/60)+':'+String(Math.round(s%60)).padStart(2,'0');
const fmtN=n=>Math.round(n).toLocaleString('en-US').replace(/,/g,' ');

const tracks = LECS.map(lecture => {
  const song = buildSong(lecture);
  const charts = [0,1,2].map(d => buildChart(song,d));
  return {song, charts};
});
const catalog = tracks.map(({song, charts}) => ({
  name:song.L.t, subject:song.L.m, key:song.key, bpm:BPM,
  duration:fmtT(song.endS*STEP+1), counts:charts.map(chart => chart.length)
}));
/* ---------- canvas ---------- */
const cv=document.getElementById('cv'),g=cv.getContext('2d');let W=0,H=0,DPR=1;
const ro = new ResizeObserver(() => {
  DPR = Math.min(2,window.devicePixelRatio || 1);
  W = cv.clientWidth;
  H = cv.clientHeight;
  cv.width = W*DPR;
  cv.height = H*DPR;
  if (W && H && (mode === 'pause' || mode === 'results')) draw(songTime(),true);
});
ro.observe(cv);
const MARK=new Path2D('M50 32H94V146.4L184.5 94.2L206.5 132.3L50 222.6Z');
const ROT=[-Math.PI/2,0,Math.PI,Math.PI/2],ARW=[[0,-.34],[.32,-.02],[.13,-.02],[.13,.32],[-.13,.32],[-.13,-.02],[-.32,-.02]];
function rr(x,y,w,h,r){g.beginPath();if(g.roundRect)g.roundRect(x,y,w,h,r);else g.rect(x,y,w,h)}
function arrow(cx,cy,s,lane){g.save();g.translate(cx,cy);g.rotate(ROT[lane]);g.beginPath();ARW.forEach(([x,y],i)=>i?g.lineTo(x*s,y*s):g.moveTo(x*s,y*s));g.closePath();g.restore()}
function fields(){
  const duel=set.mode===1&&mode!=='setup';
  if(duel){const lw=Math.max(40,Math.min(92,(W/2-56)/4,H*.11));return[W*.27,W*.73].map(cx=>({x:cx-lw*2,lw}))}
  const lw=Math.max(44,Math.min(104,(W-32)/4,H*.12));
  const cx=W/2;return[{x:cx-lw*2,lw}];
}
const hitYf=()=>H*.8;

function songTime(){return AC.currentTime-t0-(AC.outputLatency||AC.baseLatency||0)-set.off/1000}
function inputTime(e){
  const fb=songTime();
  try{const ts=AC.getOutputTimestamp();if(ts&&ts.contextTime>0&&ts.performanceTime>0){const v=ts.contextTime+(e.timeStamp-ts.performanceTime)/1000-t0-set.off/1000;if(Math.abs(v-fb)<.08)return v}}catch(_){}
  return fb;
}

function burst(f,lane,col,k){
  if (motion.matches) return;
  const x=f.x+f.lw*(lane+.5),y=hitYf();
  fx.push({ring:1,x,y,s:f.lw*.8,col,t:performance.now()});
  const n=k===0?9:6;
  for(let i=0;i<n;i++){const a=Math.PI*2*i/n+Math.random()*.5,v=2+Math.random()*3.5;fx.push({x,y,vx:Math.cos(a)*v,vy:Math.sin(a)*v-1.5,s:3+Math.random()*5,col,rot:Math.random()*3,t:performance.now()})}
}
function slam(f,k,sound){
  for(let l=0;l<4;l++)burst(f,l,k===0?C.ink:JC[k],1);
  shakeT=performance.now();flash=Math.max(flash,.55);
  if(sound&&R)INS.crash(R,AC.currentTime,{});
}
function swell(dur){
  if(!R)return null;const t=AC.currentTime,g=AC.createGain();g.connect(R.bus);g.gain.setValueAtTime(.0001,t);g.gain.exponentialRampToValueAtTime(.24,t+Math.max(.1,dur));
  const f=filt('bandpass',300,3,g);f.frequency.setValueAtTime(300,t);f.frequency.exponentialRampToValueAtTime(7000,t+Math.max(.1,dur));
  const s=AC.createBufferSource();s.buffer=noiseBuf;s.loop=true;s.connect(f);s.start(t);return{g,s};
}
function holdEnd(p,ok){
  const h=p.hold;if(!h)return;p.hold=null;h.n.dn[p.i]=1;
  if(h.a){const t=AC.currentTime;h.a.g.gain.cancelScheduledValues(t);h.a.g.gain.setTargetAtTime(0,t,ok?.02:.05);h.a.s.stop(t+.4)}
  p.jt=performance.now();
  if(ok){p.c[0]++;p.combo++;p.max=Math.max(p.max,p.combo);p.score+=300*(1+Math.min(p.combo,50)/50);p.cb=p.jt;p.jtxt='Held';p.jcol=C.green;slam(fields()[p.i]||fields()[0],0,false)}
  else{p.c[3]++;p.combo=0;p.jtxt='Let go';p.jcol=C.red}
}
function release(pi){const p=players[pi];if(!p)return;p.held[4]=0;if(mode==='play'&&p.hold)holdEnd(p,songTime()>=p.hold.n.te-.15)}
function tag(f,w,y,lab,bg){
  g.font='700 13px Inter,sans-serif';const tw=g.measureText(lab).width+(bg?22:0);let px=f.x+w+16;
  if(px+tw>W-8)px=f.x-16-tw;if(px<8)return;
  g.textAlign='left';g.textBaseline='middle';
  if(bg){rr(px,y-13,tw,26,13);g.fillStyle=bg;g.fill();g.fillStyle=C.bg;g.fillText(lab,px+11,y+1)}
  else{g.fillStyle=C.green;g.fillText(lab,px,y)}
}
function judge(p,n,k,f){
  n.j[p.i]=k+1;p.c[k]++;p.jd=k;if(!(k<3&&performance.now()-p.sT<160)){p.jt=performance.now();p.jtxt=JN[k];p.jcol=JC[k]}
  if(k<3){p.combo++;p.max=Math.max(p.max,p.combo);p.score+=PTS[k]*(1+Math.min(p.combo,50)/50);p.cb=performance.now();if(n.lane===4){if(!n.hold)p.sl++;slam(f,k,!n.hold)}else burst(f,n.lane,k===0?SUBC[n.sub]:JC[k],k);
    if(p.combo%50===0)flash=Math.max(flash,.6)}
  else{p.combo=0;if(set.mode===0&&R){const now=AC.currentTime;R.lp.frequency.cancelScheduledValues(now);R.lp.frequency.setValueAtTime(650,now);R.lp.frequency.exponentialRampToValueAtTime(18000,now+.4)}}
}
function press(pi,lane,tm){
  const p=players[pi];if(!p)return;p.press[lane]=performance.now();p.held[lane]=1;
  if(mode!=='play'||tm<-.3)return;
  let best=null,bd=9;
  for(let i=p.head;i<notes.length;i++){const n=notes[i];if(n.t>tm+JW[2])break;if(n.j[pi]||n.lane!==lane)continue;const d=Math.abs(n.t-tm);if(d<=JW[2]&&d<bd){bd=d;best=n}}
  if(best){judge(p,best,bd<=JW[0]?0:bd<=JW[1]?1:2,fields()[pi]||fields()[0]);if(best.hold)p.hold={n:best,a:swell(best.te-tm)};return}
  if(tm<0)return;
  // stray: a key with no note coming in that lane breaks the combo (stops mashing all four)
  for(let i=p.head;i<notes.length;i++){const n=notes[i];if(n.t>tm+.25)break;if(!n.j[pi]&&n.lane===lane&&Math.abs(n.t-tm)<=.25)return}
  stray(p,lane,fields()[pi]||fields()[0]);
}
function stray(p,lane,f){
  p.st++;p.sT=performance.now();p.combo=0;p.score=Math.max(0,p.score-50);p.jt=performance.now();p.jtxt='Stray';p.jcol=C.red;
  if(lane<4)fx.push({ring:1,x:f.x+f.lw*(lane+.5),y:hitYf(),s:f.lw*.8,col:C.red,t:performance.now()});
  else fx.push({ring:1,x:f.x+f.lw*2,y:hitYf(),s:f.lw*3.6,col:C.red,t:performance.now()});
  if(set.mode===0&&R){const now=AC.currentTime;R.lp.frequency.cancelScheduledValues(now);R.lp.frequency.setValueAtTime(900,now);R.lp.frequency.exponentialRampToValueAtTime(18000,now+.3)}
}

function draw(t,live){
  g.setTransform(DPR,0,0,DPR,0,0);g.fillStyle=C.bg;g.fillRect(0,0,W,H);
  const sh=Math.max(0,1-(performance.now()-shakeT)/170);if(sh>0 && !motion.matches)g.translate((Math.random()-.5)*10*sh,(Math.random()-.5)*10*sh);
  const beat=t/SPB,fr=beat-Math.floor(beat),bar=Math.floor(t/(SPB*4)),sec=bar>=0&&bar<BARS?secOf(bar):'',drop=sec==='Drop';
  const pulse=!motion.matches&&t>=0&&sec&&sec!=='Break'?Math.max(0,1-fr*3.2):0;
  // grid scrolls one cell per beat
  const off=((fr+Math.floor(beat))%1)*40,gy=motion.matches?0:(beat*40)%40;
  g.beginPath();for(let x=-1;x<W;x+=40){g.moveTo(x+.5,0);g.lineTo(x+.5,H)}for(let y=gy-40;y<H;y+=40){g.moveTo(0,y+.5);g.lineTo(W,y+.5)}
  g.lineWidth=1;g.strokeStyle=C.grid;g.stroke();
  if(pulse>0){g.globalAlpha=pulse*(drop?.55:.3);g.strokeStyle=drop?C.pri:C.line2;g.stroke();g.globalAlpha=1}
  // big mark breathes on the kick
  const ms=Math.min(W,H)*.62*(1+pulse*.025);g.save();g.translate(W/2-ms/2,H/2-ms/2);g.scale(ms/256,ms/256);g.globalAlpha=.035+pulse*.03+(drop?.02:0);g.fillStyle=drop?C.green:C.ink;g.fill(MARK);g.restore();g.globalAlpha=1;
  if(sec!==lastSec){if(sec==='Drop'&&live)flash=1;lastSec=sec}
  const F=fields(),hy=hitYf(),now=performance.now();
  const pxs=hy/(2.4/set.spd);
  F.forEach((f,pi)=>{
    const p=players[pi]||players[0],w=f.lw*4;
    rr(f.x-8,-20,w+16,H+40,14);g.fillStyle=C.lane;g.fill();g.strokeStyle=C.line;g.stroke();
    for(let l=0;l<4;l+=2){g.fillStyle='rgba(255,255,255,.035)';g.fillRect(f.x+f.lw*l,0,f.lw,H)}
    for(let l=1;l<4;l++){g.fillStyle='rgba(255,255,255,.09)';g.fillRect(f.x+f.lw*l-1,0,2,H)}
    for(let l=0;l<4;l++){const a=p.held[l]?1:Math.max(0,1-(now-p.press[l])/180);if(a>0){const gr=g.createLinearGradient(0,hy,0,hy-f.lw*3.2);gr.addColorStop(0,'rgba(236,236,232,'+(.14*a)+')');gr.addColorStop(1,'rgba(236,236,232,0)');g.fillStyle=gr;g.fillRect(f.x+f.lw*l+2,hy-f.lw*3.2,f.lw-4,f.lw*3.2)}}
    {const a=p.held[4]?1:Math.max(0,1-(now-p.press[4])/220);if(a>0){g.fillStyle='rgba(236,236,232,'+(.09*a)+')';rr(f.x,hy-f.lw*.55,w,f.lw*1.1,12);g.fill()}}
    const drawNotes=bars=>{for(const n of notes){
      if((n.lane===4)!==bars)continue;
      let y=hy-(n.t-t)*pxs;if(y<-f.lw)break;
      const st=n.j[pi],act=n.hold&&st&&st<4&&!n.dn[pi];
      if(y>H+f.lw&&!act)continue;
      if(st&&st<4&&!act)continue;
      if(n.lane===4){const bh=f.lw*.34,key=F.length>1&&pi?'enter':'space';g.globalAlpha=st===4?.28:1;
        if(n.hold){const yT=hy-(n.te-t)*pxs,yH=act?hy:y;
          if(yT<yH){const hh=yH-yT;g.save();rr(f.x+12,yT,w-24,hh,10);g.clip();g.fillStyle=act?'rgba(141,181,145,.14)':'rgba(141,181,145,.06)';g.fillRect(f.x,yT,w,hh);
            g.strokeStyle=act?'rgba(141,181,145,.26)':'rgba(141,181,145,.12)';g.lineWidth=6;g.beginPath();const o=act?(now/10)%30:0;for(let k=-30;k<hh+w;k+=30){g.moveTo(f.x,yT+k+o);g.lineTo(f.x+w,yT+k+o-w)}g.stroke();g.restore();
            rr(f.x+12,yT,w-24,hh,10);g.lineWidth=1.5;g.strokeStyle=C.green;g.stroke();
            rr(f.x+4,yT-3,w-8,6,3);g.fillStyle=C.green;g.fill();tag(f,w,yT,'release',null)}
          y=yH}
        rr(f.x+4,y-bh/2,w-8,bh,bh/2);g.fillStyle=n.hold?C.green:C.ink;g.fill();
        g.fillStyle=C.bg;g.font='700 '+Math.round(bh*.46)+'px Inter,sans-serif';g.textAlign='center';g.textBaseline='middle';
        g.fillText((n.hold?(act?'holding ':'hold '):'tap ')+key,f.x+w/2,y+1);
        tag(f,w,y,(n.hold?(act?'holding ':'hold '):'tap ')+key,n.hold?C.green:C.ink);g.globalAlpha=1;continue}
      const s=f.lw*.8,cx=f.x+f.lw*(n.lane+.5);g.globalAlpha=st===4?.28:1;
      rr(cx-s/2,y-s/2,s,s,s*.22);g.fillStyle=SUBC[n.sub];g.fill();g.fillStyle=C.bg;g.font='800 '+Math.round(f.lw*.36)+'px "Inter Tight",Inter,sans-serif';g.textAlign='center';g.textBaseline='middle';g.fillText(F.length>1&&pi?'←↑↓→'[n.lane]:'ASDF'[n.lane],cx,y+1);g.globalAlpha=1;
    }};
    drawNotes(true);
    // receptors
    const hot=p.combo>=30;
    for(let l=0;l<4;l++){const cx=f.x+f.lw*(l+.5),s=f.lw*.8*(1+pulse*.06),dn=p.held[l];
      rr(cx-s/2,hy-s/2,s,s,s*.22);g.fillStyle=dn?'#2A2C28':'#171816';g.fill();g.lineWidth=2;g.strokeStyle=hot?C.pri:C.line2;g.stroke();
      g.font='600 '+Math.round(f.lw*.3)+'px Inter,sans-serif';g.textAlign='center';g.textBaseline='middle';g.fillStyle=dn?C.ink:C.quiet;g.fillText(F.length>1&&pi?'←↑↓→'[l]:'ASDF'[l],cx,hy+1)}
    drawNotes(false);
    if(!live)return;
    // judgement + combo
    const cx=f.x+w/2,ja=Math.max(0,1-(now-p.jt)/600);
    g.textAlign='center';g.textBaseline='middle';g.lineJoin='round';
    if(p.combo>=5){const bump=1+Math.max(0,1-(now-p.cb)/120)*.12;g.font='800 '+Math.round(f.lw*.9*bump)+'px "Inter Tight",Inter,sans-serif';g.fillStyle=hot?C.green:C.ink;g.globalAlpha=.92;g.fillText(p.combo,cx,H*.34);g.font='600 12px Inter,sans-serif';g.fillStyle=C.quiet;g.fillText('combo',cx,H*.34+f.lw*.55);g.globalAlpha=1}
    if(ja>0&&p.jd>=0){const sc=1+Math.max(0,1-(now-p.jt)/90)*.25;g.font='700 '+Math.round(f.lw*.36*sc)+'px "Inter Tight",Inter,sans-serif';g.globalAlpha=Math.min(1,ja*1.6);g.lineWidth=5;g.strokeStyle=C.bg;g.strokeText(p.jtxt,cx,H*.47);g.fillStyle=p.jcol;g.fillText(p.jtxt,cx,H*.47);g.globalAlpha=1}
    // score
    const sy=Math.min(H-24,hy+f.lw*.4+38);
    g.font='700 '+(F.length>1?22:26)+'px "Inter Tight",Inter,sans-serif';g.textAlign='right';g.fillStyle=C.ink;g.fillText(fmtN(p.score),f.x+w,sy);
    g.textAlign='left';g.font='600 12px Inter,sans-serif';g.fillStyle=C.quiet;g.fillText(F.length>1?(pi?'Player 2 · arrows':'Player 1 · ASDF'):'Score',f.x,sy);
    // count-in
    if(t<0){const c=Math.ceil(-t/SPB);g.textAlign='center';g.font='800 '+Math.round(f.lw*1.3)+'px "Inter Tight",Inter,sans-serif';g.fillStyle=C.ink;g.globalAlpha=.4+.6*(1-((-t/SPB)%1));g.fillText(c>3?'Ready':c,cx,H*.42);g.globalAlpha=1}
  });
  // fx
  fx=fx.filter(e=>{const a=(now-e.t)/(e.ring?260:520);if(a>=1)return false;
    if(e.ring){const s=e.s*(1+a*.7);g.globalAlpha=1-a;g.lineWidth=3;g.strokeStyle=e.col;rr(e.x-s/2,e.y-s/2,s,s,s*.24);g.stroke()}
    else{e.x+=e.vx;e.y+=e.vy;e.vy+=.12;g.save();g.translate(e.x,e.y);g.rotate(e.rot+a*4);g.globalAlpha=1-a;g.fillStyle=e.col;g.fillRect(-e.s/2,-e.s/2,e.s,e.s);g.restore()}
    g.globalAlpha=1;return true});
  // progress: one segment per section, like Lectern's check steps
  if(live){const pw=Math.min(360,W-48),px=(W-pw)/2,py=24,tot=song.endS*STEP;let x=px;
    g.textAlign='center';g.font='600 11px Inter,sans-serif';
    SECS.forEach(([n,a,b])=>{const sw=pw*((Math.min(b,BARS-1)-a)/(BARS-1))-4,s0=a*SPB*4,s1=Math.min(b,BARS-1)*SPB*4,fr2=Math.max(0,Math.min(1,(t-s0)/(s1-s0)));
      rr(x,py,sw,5,2.5);g.fillStyle='#262724';g.fill();if(fr2>0){rr(x,py,Math.max(5,sw*fr2),5,2.5);g.fillStyle=fr2>=1?C.pri:C.green;g.fill()}
      if(n===sec){g.fillStyle=C.quiet;g.fillText(n,x+sw/2,py+18)}x+=sw+4});
    if(t>tot)lastSec=''}
  if(flash>0 && !motion.matches){g.fillStyle='rgba(141,181,145,'+(flash*.14)+')';g.fillRect(0,0,W,H);flash=Math.max(0,flash-.03)}
}

function update(t){
  players.forEach((p,pi)=>{
    while(p.head<notes.length&&notes[p.head].j[pi])p.head++;
    for(let i=p.head;i<notes.length;i++){const n=notes[i];if(n.t>t-JW[2])break;if(!n.j[pi]){judge(p,n,3,fields()[pi]);if(n.hold){p.c[3]++;n.dn[pi]=1}}}
    if(p.hold&&t>=p.hold.n.te)holdEnd(p,true);
  });
  if(t>song.endS*STEP+1.8)finish();
}
function attract(){
  const len=song.endS*STEP,t=((performance.now()-previewStart)/1000)%len;
  if(t<attractLast){notes.forEach(n=>{n.j=[0,0];n.dn=[0,0]});players=[mkP(0)]}
  attractLast=t;
  const f=fields()[0];
  for(const n of notes){if(n.t>t)break;if(!n.j[0]){n.j[0]=1;players[0].press[n.lane]=performance.now();if(n.lane===4)slam(f,0,false);else burst(f,n.lane,SUBC[n.sub],0)}if(n.hold&&t>n.te)n.dn[0]=1}
  return t;
}
function frame(){
  requestAnimationFrame(frame);
  if(!W || !H || mode==='pause' || mode==='results')return;
  if(mode==='setup'){
    draw(motion.matches ? 4*SPB : attract(),false);
    return;
  }
  const t=songTime();
  if(mode==='play')update(t);
  draw(t,true);
}

function configure({track, difficulty, duel, speed, offset}) {
  stopRun();
  song = tracks[track].song;
  charts = tracks[track].charts;
  Object.assign(set, {diff:difficulty, mode:duel ? 1 : 0, spd:speed, off:offset});
  mode = 'setup';
  notes = charts[set.diff].map(n => ({...n, j:[0,0], dn:[0,0]}));
  players = [mkP(0)];
  previewStart = performance.now();
  attractLast = 0;
  fx = [];
  flash = 0;
  shakeT = -9;
}
// Preview and gameplay share the same chart events, instruments and master output.
function schedule(run, events, startTime, firstStep) {
  let index = 0;
  function pump() {
    const horizon = AC.currentTime + .2;
    while (index < events.length) {
      const event = events[index];
      const time = startTime + (event.s - firstStep)*STEP;
      if (time >= horizon) break;
      INS[event.k](run, Math.max(AC.currentTime, time), event);
      index++;
    }
  }
  pump();
  return setInterval(() => { if (mode !== 'pause') pump(); }, 25);
}

let stopClip = null;
function stopPreview() {
  if (stopClip) stopClip();
}
function playPreview({track}) {
  stopPreview();
  if (mode !== 'setup') return;
  ensureAudio();
  AC.resume();
  const run = newRun();
  const first = SECS.find(section => section[0] === 'Theme')[1]*16;
  const length = 4*16;
  const events = tracks[track].song.ev.filter(e => e.s >= first && e.s < first+length);
  const begin = AC.currentTime + .05, end = begin + length*STEP;
  run.bus.gain.setValueAtTime(1, end-.4);
  run.bus.gain.linearRampToValueAtTime(0, end);
  const interval = schedule(run, events, begin, first);
  return new Promise(resolve => {
    const timeout = setTimeout(stopPreview, (end-AC.currentTime)*1000);
    stopClip = () => {
      clearTimeout(timeout);
      clearInterval(interval);
      run.bus.disconnect();
      stopClip = null;
      resolve();
    };
  });
}
function stopRun(){
  clearInterval(timer);
  timer = null;
  if (R) R.bus.disconnect();
  R = null;
}
async function start(settings) {
  stopPreview();
  configure(settings);
  ensureAudio();
  const running = AC.resume();
  // Schedule against the audio clock immediately. If WebKit defers playback,
  // its clock stands still but Escape and the native pause control stay usable.
  mode = 'play';
  if (set.mode) players.push(mkP(1));
  lastSec = '';
  R = newRun();
  t0 = AC.currentTime + .3 + 4*SPB;
  for (let i = 0; i < 4; i++) INS.tick(R, t0 - (4-i)*SPB, {hi:i===0});
  timer = schedule(R, song.ev, t0, 0);
  await running;
}
function pause() {
  if (mode !== 'play') return;
  mode = 'pause';
  players.forEach(p => { holdEnd(p,true); p.held.fill(0); });
  AC.suspend();
  location.href = 'interlude:pause';
}
async function resume() {
  if (mode !== 'pause') return;
  mode = 'play';
  await AC.resume();
}
function grade(acc){return acc>=.95?'S':acc>=.88?'A':acc>=.78?'B':acc>=.65?'C':'D'}

let results;
function finish() {
  if (mode !== 'play') return;
  mode = 'results';
  stopRun();
  const total = notes.length + notes.filter(n => n.hold).length;
  const crashes = notes.filter(n => n.lane === 4 && !n.hold).length;
  results = players.map(p => {
    const accuracy = (p.c[0] + p.c[1]*.7 + p.c[2]*.4)/(total+p.st);
    return {accuracy, grade:grade(accuracy), score:Math.round(p.score), combo:p.max,
            hits:p.sl, crashes, judgments:[...p.c, p.st]};
  });
  location.href = 'interlude:results';
}
/* ---------- input ---------- */
document.addEventListener('keydown',e=>{
  if (e.metaKey || e.ctrlKey || e.altKey || mode !== 'play') return;
  const k=e.code;
  if(mode==='play'&&KEYS[k]){e.preventDefault();if(e.repeat)return;const[pl,lane]=KEYS[k];press(set.mode?pl:0,lane,inputTime(e));return}
  if(e.repeat)return;
  if(mode==='play'){if(k==='Escape'||k==='KeyP'){e.preventDefault();pause()}return}
});
document.addEventListener('keyup',e=>{const m=KEYS[e.code];if(!m)return;const pi=set.mode?m[0]:0;if(m[1]===4)release(pi);else if(players[pi])players[pi].held[m[1]]=0});
cv.addEventListener('pointerdown',e=>{if(mode!=='play')return;const F=fields();F.forEach((f,pi)=>{let l=Math.floor((e.clientX-f.x)/f.lw);if(l>=0&&l<4&&e.clientY>hitYf()+f.lw*.55)l=4;if(l>=0&&l<5){press(pi,l,songTime());cv.dataset['l'+e.pointerId]=pi+','+l}})});
cv.addEventListener('pointerup',e=>{const v=cv.dataset['l'+e.pointerId];if(!v)return;const[pi,l]=v.split(',').map(Number);if(l===4)release(pi);else if(players[pi])players[pi].held[l]=0;delete cv.dataset['l'+e.pointerId]});
window.addEventListener('pagehide',stopPreview);
window.addEventListener('blur',pause);
document.addEventListener('visibilitychange',()=>{if(document.hidden)pause()});

window.interlude = {catalog, configure, playPreview, stopPreview, start, pause, resume, get results() {return results;}};
configure({track:0, difficulty:1, duel:false, speed:2.5, offset:0});
requestAnimationFrame(frame);
})();
