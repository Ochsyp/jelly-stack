// kill the saving job before every single fs call, then run the next job (another film, or the same one); optionally kill that one too
const fs=require('fs'),path=require('path'),{spawnSync}=require('child_process');const V=__dirname;
const run=(o)=>{const r=spawnSync(process.execPath,[V+'/job.cjs',JSON.stringify(o)],{encoding:'utf8'});return r.signal?{killed:1}:r.stdout?JSON.parse(r.stdout):{outcome:'CRASH '+r.stderr.slice(-600)}};
const tree=(d)=>fs.readdirSync(d,{recursive:true}).filter(x=>!fs.lstatSync(d+'/'+x).isDirectory()).sort();
let bad=0,all=0;
const cases=[];for(const film of['A/Film.mkv','A/Film.mp4'])for(const fresh of[[],['Film.eng.srt','Film.ger.forced.srt']])for(const next of['other','same','result'])cases.push({film,fresh,next});
for(const c of cases.filter((x,i)=>i%6===Number(process.argv[2]))){let n=0;for(;;){n++;for(const m of [0,6,14,22,30]){
 const d=`${process.env.WORK}/n7/k${process.argv[2]}`;fs.rmSync(d,{recursive:true,force:true});fs.mkdirSync(d+'/lib/A',{recursive:true});fs.mkdirSync(d+'/lib/B');fs.writeFileSync(d+'/lib/'+c.film,'ORIGINAL FILM');fs.writeFileSync(d+'/lib/B/B.mp4','B');fs.writeFileSync(d+'/lib/A/Film.en.srt','old en');fs.writeFileSync(d+'/lib/A/Film.de.srt','old de');
 const a=run({d,film:c.film,result:'Film.mp4',content:'RESULT',fresh:c.fresh,hook:{mode:'kill',n}});if(!a.killed){var end=true;break}end=false;
 const at=fs.readFileSync(d+'/at','utf8');const pick=()=>c.next==='other'?'B/B.mp4':c.next==='result'||!fs.existsSync(d+'/lib/'+c.film)?(fs.existsSync(d+'/lib/A/Film.mp4')?'A/Film.mp4':c.film):c.film;
 let k2='';if(m){const r=run({d,look:1,film:pick(),stale:-1,hook:{mode:'kill',n:m}});if(!r.killed)break;k2=' then '+fs.readFileSync(d+'/at','utf8')}
 const b=run({d,look:1,film:pick(),stale:-1});all++;
 const l=tree(d+'/lib'),rd=(x)=>{try{return fs.readFileSync(d+'/lib/A/'+x,'utf8')}catch(e){return null}};const o=rd(path.basename(c.film)),r=rd('Film.mp4');const saved=r==='RESULT';const w=[];
 if(!saved&&o!=='ORIGINAL FILM')w.push('FILM LOST');if(saved&&c.film.endsWith('mkv')&&o!==null)w.push('both films');if(rd('Film.en.srt')!=='old en'||rd('Film.de.srt')!=='old de')w.push('OLD SRT');for(const f of c.fresh)if((rd(f)==='fresh '+f)!==saved)w.push('FRESH SRT '+f+' saved='+saved);
 const want=['A/Film.en.srt','A/Film.de.srt','B/B.mp4',saved?'A/Film.mp4':c.film,...(saved?c.fresh.map(x=>'A/'+x):[])].sort().join();if(l.join()!==want)w.push('files '+l);
 if(w.length){bad++;if(bad<25)console.log(JSON.stringify(c),'killed at',n,at+k2,'\n  ',w.join('; '),'\n  ',b.outcome,(b.logs||[]).filter(x=>/REPORT/.test(x)).join(' | '))}
 }if(end)break}console.log('case',JSON.stringify(c),'calls',n)}
console.log(bad,'bad of',all);
