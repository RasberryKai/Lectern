/* One renderer for the clickable board and for every still. */
const KNOW=(()=>{
const S='Module instructions',Y='You, in Ask AI';
// p paragraph, a before, k highlighted short version, z after, n the full notes behind it
const LAW=[
{id:'book',p:0,a:'Your exam is ',k:'closed book',z:', so everything has to be in your head. ',n:['Specifically for the exam that’s coming up it’s important that I really understand these topics, as it’s closed book.','I can’t take any help with me, so everything needs to be in my head, paragraphs are not important, as we don’t need to cite them in this exam.']},
{id:'form',p:0,a:'The exam has ',k:'50 multiple-choice questions and 3 cases',z:'. ',n:['Target exam format: 50 multiple-choice questions and 3 case questions.']},
{id:'para',p:0,a:'',k:'Paragraph numbers don’t matter',z:', you don’t have to cite them.',n:['do not require memorizing or citing statute numbers.']},
{id:'s13',p:1,a:'',k:'Sessions 1 to 3 come as multiple choice and cases',z:': Commercial Law and Corporate Law. ',n:['Sessions 1–3 (Commercial Law and Corporate Law): practise both multiple-choice questions and cases.']},
{id:'s45',p:1,a:'',k:'Sessions 4 and 5 are only multiple choice',z:': M&A, Compliance and Venture Capital, including investment agreements and shareholders’ agreements.',n:['Sessions 4–5 (Mergers & Acquisitions; Compliance & Venture Capital): multiple choice only for these topics, including investment agreements and shareholders’ agreements.']},
{id:'und',p:2,a:'For your cards, ',k:'understanding comes first',z:': what a law says and the idea behind it. ',n:['I first need to understand the law before I’ll do anything else. That’s priority for the flashcards.','Again here it’s important to know what the cnotent and thoughts of this are, not the paragraphs themselves.']},
{id:'app',p:2,a:'In practice, ',k:'apply the law',z:' instead of reciting it. ',n:['Practise for a closed-book exam: prioritize understanding and applying the law;']},
{id:'time',p:2,a:'Plan ',k:'15 to 20 minutes per case',z:'.',n:['Aim for 15–20 minutes per case.']}];
const F=(p,s,id)=>{const m=s.match(/^(.*?)\[(.*?)\](.*)$/);return{id,p,a:m[1],k:m[2],z:m[3],n:['']}};
const FIN=[[0,'The exam takes [120 minutes] and '],[0,'is [half multiple choice, half calculations]. '],[0,'[A wrong tick costs a point], '],[0,'and [a calculator is allowed], but no notes. '],[0,'Calculations [start with a short case and one table of numbers].'],[1,'[Adjusting entries bring the most points], says Lea, who took it last year. '],[1,'Your professor [stressed the cash flow statement] in the last lecture. '],[1,'You need [only FIFO and weighted average], never LIFO, '],[1,'and [no tax questions] come up.'],[2,'Your cards are [short, with one idea each]. '],[2,'Every card [asks why something happens], not for definitions, '],[2,'[leaves out years and names] '],[2,'and [uses euros]. '],[2,'[Answers are one sentence].'],[3,'Practice tasks look [like the old exams], '],[3,'[show the full solution] afterwards '],[3,'and [get harder step by step]. '],[3,'You [still mix up accruals and deferrals], so those come up more often. '],[3,'You learn [best in the morning, 30 minutes at a time].']].map(([p,s],i)=>F(p,s,'f'+i));
const FEW=[F(0,'The exam takes [about 90 minutes]. ','w0'),F(0,'Your cards are [short, with one idea each], ','w1'),F(0,'and they [ask why something happens], not for definitions.','w2')];
FIN[13].n=['Answers in one sentence.'];FIN[13].src=['From your corrections on cards 12 and 31'];FIN[13].ev=['Card 12: “too long, one sentence is enough”','Card 31: “shorter, just one sentence”'];
const SETS={law:LAW,fin:FIN,few:FEW,none:[]};
const e=s=>String(s).replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
const cp=o=>JSON.parse(JSON.stringify(o));
const TOLD='Prof said today each case should take 25 minutes, not 15 to 20.';
const SEND='<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 19V5M6 11l6-6 6 6"></path></svg>',STOP='<svg width="10" height="10" viewBox="0 0 10 10" aria-hidden="true"><rect width="10" height="10" rx="2" fill="currentColor"></rect></svg>';
const ART='<div class="art3 ab" aria-hidden="true"><i></i>'+[0,2,4].map(i=>`<p><b></b><u style="--i:${i}"></u><u style="--i:${i+1}"></u></p>`).join('')+'</div>';
function mount(root,P,o){
 let s=Object.assign({cl:cp(SETS[o.set||'law']),open:null,ed:null,st:{},chat:false,log:[],busy:false,und:null,view:'text',draft:''},o.s||{}),T=[],popEl=null;
 if(o.drop)s.cl=s.cl.filter(c=>c.id!==o.drop);if(o.t25){const c=s.cl.find(c=>c.id==='time');c.k='25 minutes per case';c.n=[TOLD];c.src=[Y]}
 const later=(f,ms)=>{const t=setTimeout(f,ms);T.push(t);return t};
 const words=(t,i)=>t.split(/(?<= )/).map(w=>`<span class="w" style="--i:${i.v++}">${e(w)}</span>`).join('');
 function clause(c,i){const x=s.st[c.id]||'',W=x==='in'||x==='first',f=t=>W?words(t,i):e(t);
  return `<span class="c ${W?'in':x} ${s.open===c.id||o.hover===c.id?'cur':''}" data-c="${c.id}">${f(c.a)}<span role="button" tabindex="0" class="n ${s.open===c.id?'on':''} ${o.hover===c.id?'hv':''} ${x==='in'||x==='new'?'new':''}" data-n="${c.id}" aria-haspopup="dialog" aria-expanded="${s.open===c.id}">${f(c.k)}</span>${f(c.z)}</span>`}
 function text(){
  if(s.view==='write')return `<div class="tx" aria-label="Writing the summary">${[[96,88,41],[92,97,63],[94,38]].map(p=>`<div>${p.map(w=>`<i class="sk" style="width:${w}%"></i>`).join('')}</div>`).join('')}</div>`;
  if(s.view==='plain')return `<div class="fl"><span><b>Couldn’t write the summary.</b> These are your notes as they are.</span><button type="button" class="btn s">Try again</button></div><div class="tx" style="max-width:none;padding-block:14px"><ul class="pl">${s.cl.flatMap(c=>c.n).map(n=>`<li>${e(n)}</li>`).join('')}</ul></div>`;
  if(!s.cl.length)return `<div class="tx"><p class="t">Nothing yet. Add your files and tell Lectern what you’ve heard about the exam. It writes down what matters here.</p></div>`;
  const i={v:0},ps=[...new Set(s.cl.map(c=>c.p))].sort();
  return `<div class="tx ${s.open||o.hover?'dim':''}">${ps.map(p=>`<p class="t">${s.cl.filter(c=>c.p===p).map(c=>clause(c,i)).join('')}</p>`).join('')}</div>`}
 function foot(){return `<div class="kft"><button type="button" class="btn s" data-a="edit">Edit</button><span class="sp"></span>${s.und&&s.und.t?`<span class="und">${e(s.und.t)}<button type="button" class="btn qt" data-a="undo">Undo</button></span>`:''}</div>`}
 function pop(){const c=s.cl.find(c=>c.id===s.open);if(!c)return'';
  return `<div class="kpop" role="dialog" aria-label="Full note">${c.n.map((n,i)=>s.ed===i?`<div class="r ed">${o.still?`<div class="tax">${e(o.typed||n)}<span class="car"></span></div>`:`<textarea rows="1" aria-label="Note">${e(n)}</textarea>`}<footer><span class="sp"></span><button type="button" class="btn qt" data-a="cancel">Cancel</button><button type="button" class="btn s pri" data-a="save">Save</button></footer></div>`:`<div class="r"><p>${e(n)}</p><footer>${c.ev?`<button type="button" class="lnk src">${e(c.src[i])}</button>`:e(c.src&&c.src[i]||S)}<span class="sp"></span><button type="button" class="btn qt" data-a="change" data-i="${i}">Change</button><button type="button" class="btn qt" data-a="remove" data-i="${i}">Remove</button></footer>${c.ev&&o.ev?`<ul class="ev">${c.ev.map(x=>`<li>${e(x)}</li>`).join('')}</ul>`:''}</div>`).join('')}</div>`}
 function chat(){if(!s.chat)return'';
  const L=s.log.map((m,i)=>m.me?`<div class="mq"><div class="me">${e(m.me)}</div></div>`:m.run?`<div class="blk run"><div class="rb">${ART}<div><b>Noting this down</b><span>Reading your message</span><u class="pr3"><i></i></u></div></div><footer>Stop with ${STOP} below or <span class="ky">⌘.</span></footer></div>`:`<div class="rcp"${m.fresh?' data-fresh':''}><b class="chh">${m.off?'Undone':'Noted'}</b><dl><div class="nl"><div><p${m.off?' style="text-decoration:line-through;color:var(--quiet)"':''}>${e(m.note)}</p>${m.was?`<span>You, before: “${e(m.was)}”</span>`:''}</div></div></dl>${m.off||!s.und||s.und.id!==m.id?'':`<footer><span></span><button type="button" class="btn qt" data-a="undo-chat" data-i="${i}">Undo</button></footer>`}</div>`).join('');
  return P.chead.replace('class="chat"','class="chat kchat"')+`<div class="log">${L||`<div class="kintro"><i><svg width="22" height="22" viewBox="0 0 256 256" aria-hidden="true"><path d="M50 32h44v114.4l90.5-52.2 22 38.1L50 222.6z" fill="currentColor"></path></svg></i><p class="eyebrow">Module · Business &amp; Trade Law</p><b>Tell or ask anything</b><span>Heard something new about the exam? Just write it here.</span></div>`}</div><div class="comp"><div class="crow">${o.still?`<div class="ta msg1 ${s.draft?'':'ph1'}">${e(s.draft||(s.log.length?'Ask a follow-up':'Tell or ask anything · @ adds files and sources'))}</div>`:`<textarea rows="1" aria-label="Message" placeholder="${s.log.length?'Ask a follow-up':'Tell or ask anything · @ adds files and sources'}">${e(s.draft)}</textarea>`}<button type="button" class="send" data-a="send" aria-label="${s.busy?'Stop':'Send'}">${s.busy?STOP:SEND}</button></div></div></aside>`}
 function place(){const p=root.querySelector('.kpop'),n=root.querySelector(`[data-n="${s.open}"]`);if(!p||!n)return;const h=root.querySelector('.kn'),lh=parseFloat(getComputedStyle(n.closest('.t')).lineHeight),two=n.offsetHeight>lh*1.4;
  p.style.left=Math.max(20,Math.min(two?30:n.offsetLeft-14,h.clientWidth-480))+'px';p.style.top=n.offsetTop+n.offsetHeight+7+'px'}
 let shell='';
 function draw(part){
  if(!shell){shell=1;root.innerHTML=`<div class="lx ${o.dark?'dark':''} ${o.still?'still':''}" style="height:${o.h}px"><div class="app bare"><main class="main"><div class="k"><header class="mhd"><div><div class="cr">${P.back}${o.set==='law'||!o.set?P.law:P.fin}<p class="eyebrow">${o.set==='law'||!o.set?'Business &amp; Trade Law':'Financial Accounting'}</p></div><h1>What Lectern knows</h1></div><span data-ask></span></header><p class="ld2">Every card, answer and practice question in this module follows this.</p><section class="kn ${o.set==='fin'?'many':''}">${o.tip?`<div class="tip kt" role="dialog" aria-label="How it works"><b>${o.tip[0]}</b><p>${o.tip[1]}</p><footer><span>${o.tip[2]} of 3</span><button type="button">${o.tip[3]}</button></footer></div>`:''}<div data-t></div><div data-f></div><div data-p></div></section></div></main><div data-chat style="display:contents"></div></div></div>`}
  const q=x=>root.querySelector(x);
  q('.app').className='app bare '+(s.chat?'with':'solo');q('.k').className='k'+(s.chat?' nar':'');
  q('[data-ask]').innerHTML=s.chat?P.ask:P.ask.replace(' act','').replace('aria-pressed="true"','aria-pressed="false"');
  if(!part||part.includes('t'))q('[data-t]').innerHTML=text();
  if(!part||part.includes('f'))q('[data-f]').innerHTML=foot();
  if(!part||part.includes('p')){q('[data-p]').innerHTML=pop();place();const a=q('.kpop textarea');if(a){a.focus({preventScroll:true});a.setSelectionRange(a.value.length,a.value.length)}}
  if(!part||part.includes('c')){const old=q('.kchat');q('[data-chat]').innerHTML=chat();if(old&&q('.kchat'))q('.kchat').style.animation='none';const a=q('.kchat textarea');if(a&&!o.still)a.focus({preventScroll:true})}
 }
 const mark=()=>{root.querySelectorAll('.n').forEach(n=>{const on=n.dataset.n===s.open;n.classList.toggle('on',on);n.setAttribute('aria-expanded',on);n.closest('.c').classList.toggle('cur',on)});const t=root.querySelector('.tx');t&&t.classList.toggle('dim',!!s.open)};
 function close(focus){if(!s.open)return;const id=s.open,p=root.querySelector('.kpop');s.open=null;s.ed=null;mark();if(p){p.classList.add('bye');later(()=>{if(!s.open)draw('p')},120)}if(focus){const n=root.querySelector(`[data-n="${id}"]`);n&&n.focus({preventScroll:true})}}
 function open(id){if(s.st[id]==='rw'||s.st[id]==='out')return;s.open=id;s.ed=null;mark();draw('p')}
 // only the sentence that changes is written again
 function rewrite(id,fn,done){s.st[id]='rw';draw('t');later(()=>{fn();s.st[id]='in';draw('tf');done&&done();later(()=>{s.st[id]='new';draw('t')},900);later(()=>{const n=root.querySelector(`[data-n="${id}"]`);n&&n.classList.remove('new');later(()=>{delete s.st[id]},900)},4200)},1100)}
 const snap=()=>cp(s.cl);
 const short=t=>{t=t.trim().replace(/[.;]+$/,'');return t.length>64?t.slice(0,60).replace(/\s+\S*$/,'')+' …':t};
 function apply(c,i,v){const m=v.match(/(\d+)(?:\s*(?:–|-|to)\s*(\d+))?\s*min/i);c.n[i]=v;c.src=c.src||[];if(c.id==='time'&&m)c.k=(m[2]?m[1]+' to '+m[2]:m[1])+' minutes per case';else if(v.length<=64){c.a=c.a&&/^(In practice|For your cards)/.test(c.a)?c.a:'';c.k=short(v);c.z=c.z.endsWith(' ')?'. ':'.'}}
 function undo(){const u=s.und;if(!u)return;s.cl=u.cl;s.und=null;s.st={};s.log.forEach(m=>{if(m.id===u.id)m.off=true});draw('tfc')}
 function send(){const a=root.querySelector('.kchat textarea'),v=a.value.trim();if(s.busy){T.forEach(clearTimeout);T=[];s.busy=false;s.log=s.log.filter(m=>!m.run);s.st={};draw('tc');return}if(!v)return;
  s.draft='';s.busy=true;s.log.push({me:v},{run:1});draw('c');
  later(()=>{const m=v.match(/(\d+)\s*min/i),t=s.cl.find(c=>c.id==='time'),old=snap(),id=Date.now(),fin=(note,was)=>{s.busy=false;s.log=s.log.filter(m=>!m.run);s.log.push({note,was,id,fresh:1});s.und={cl:old,t:'',id};draw('c');s.log.forEach(m=>delete m.fresh)};
   if(m&&t){const was=t.n[0];rewrite('time',()=>{t.k=m[1]+' minutes per case';t.n=[v];t.src=[Y];},()=>{fin(m[1]+' minutes per case.',was)})}
   else{const c={id:'x'+id,p:s.cl.length?Math.max(...s.cl.map(c=>c.p)):0,a:s.cl.length?' ':'',k:short(v),z:'.',n:[v],src:[Y]};s.cl.push(c);s.st[c.id]='rw';rewrite(c.id,()=>{},()=>fin(v))}},1300)}
 root.onclick=ev=>{if(o.still)return;const n=ev.target.closest('.n'),b=ev.target.closest('[data-a]'),c=s.cl.find(c=>c.id===s.open);
  if(n){s.open===n.dataset.n?close():open(n.dataset.n);return}
  if(ev.target.closest('.askb')){s.chat=!s.chat;s.open=null;draw();return}
  if(!b){if(!ev.target.closest('.kpop'))close();return}
  const a=b.dataset.a,i=+b.dataset.i;
  if(a==='edit'){close();if(!s.chat){s.chat=true;s.draft=s.log.length?'':(o.draft||'')}later(()=>{s.chat&&draw(root.querySelector('.kchat')?'p':undefined);const t=root.querySelector('.kchat textarea');t&&t.focus({preventScroll:true})},root.querySelector('.kpop')?120:0)}
  if(a==='change'){s.ed=i;draw('p');root.querySelector('.kpop').style.animation='none'}
  if(a==='cancel'){s.ed=null;draw('p');root.querySelector('.kpop').style.animation='none'}
  if(a==='save'){const v=root.querySelector('.kpop textarea').value.trim(),j=s.ed;if(!v||v===c.n[j]){s.ed=null;draw('p');return}const old=snap();close();later(()=>rewrite(c.id,()=>{apply(c,j,v);s.und={cl:old,t:'Note changed.'}}),130)}
  if(a==='remove'){const old=snap();close();if(c.n.length>1){c.n.splice(i,1);c.src&&c.src.splice(i,1);s.und={cl:old,t:'Note removed.'};later(()=>draw('f'),130)}else{s.st[c.id]='out';root.querySelector(`[data-c="${c.id}"]`).classList.add('out');later(()=>{s.cl=s.cl.filter(x=>x!==c);delete s.st[c.id];s.und={cl:old,t:'Note removed.'};draw('tf')},200)}}
  if(a==='undo'||a==='undo-chat'){if(a==='undo-chat'&&(!s.und||s.und.id!==s.log[i].id))return;undo()}
  if(a==='send')send()};
 root.onkeydown=ev=>{if((ev.key==='Enter'||ev.key===' ')&&ev.target.classList.contains('n')){ev.preventDefault();ev.target.click();return}
  if(ev.key==='Escape'){if(s.ed!==null){s.ed=null;draw('p')}else close(true);ev.stopPropagation()}
  if(ev.key==='Enter'&&!ev.shiftKey&&ev.target.tagName==='TEXTAREA'){ev.preventDefault();(ev.target.closest('.kpop')?root.querySelector('[data-a=save]'):root.querySelector('[data-a=send]')).click()}};
 draw();{const t=root.querySelector('.kt'),n=t&&root.querySelector('.n');if(t&&n){t.style.left=n.offsetLeft-10+'px';t.style.top=n.offsetTop+n.offsetHeight+14+'px'}}if(document.fonts)document.fonts.ready.then(place);
 return{stop(){T.forEach(clearTimeout)}}
}
return{mount,TOLD}})();
