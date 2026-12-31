// stop job A before every fs call, let something else happen completely, let A go on
const fs=require('fs'),path=require('path'),{spawnSync,spawn}=require('child_process');const V=__dirname;const only=process.argv[2];
const run=(o)=>{const r=spawnSync(process.execPath,[V+'/job.cjs',JSON.stringify(o)],{encoding:'utf8'});return r.stdout?JSON.parse(r.stdout):{outcome:'CRASH '+r.stderr.slice(-600)}};
const tree=(d)=>fs.readdirSync(d,{recursive:true}).filter(x=>!fs.lstatSync(d+'/'+x).isDirectory()).sort();const sleep=(ms)=>new Promise(r=>setTimeout(r,ms));
const state=(pid)=>{try{return fs.readFileSync(`/proc/${pid}/stat`,'utf8').split(') ')[1][0]}catch(e){return 'X'}};
const E={
 mov:{pre:(d)=>fs.writeFileSync(d+'/lib/A/Film.mov','ORIGINAL TWO'),do:(d)=>run({d,film:'A/Film.mov',result:'Film.mp4',content:'RESULT2',fresh:['Film.fre.srt']})},
 same:{do:(d,c)=>run({d,look:1,film:fs.existsSync(d+'/lib/'+c.film)?c.film:'A/Film.mp4'})},
 stale:{do:(d)=>run({d,look:1,film:'B/B.mp4',stale:-1})},
 samejob:{do:(d,c)=>fs.existsSync(d+'/lib/'+c.film)?run({d,film:c.film,result:'Film.mp4',content:'RESULT2',fresh:c.fresh}):{outcome:'-'}},
 bettermkv:{do:(d,c)=>{fs.writeFileSync(d+'/new','BETTER VERSION');fs.renameSync(d+'/new',d+'/lib/'+c.film);return{outcome:'x'}}},
 newmp4:{do:(d)=>{if(!fs.existsSync(d+'/lib/A/Film.mp4')||true){fs.writeFileSync(d+'/new','BETTER VERSION');fs.renameSync(d+'/new',d+'/lib/A/Film.mp4')}return{outcome:'x'}}},
 newsrt:{do:(d)=>{fs.writeFileSync(d+'/new','bazarr');fs.renameSync(d+'/new',d+'/lib/A/Film.en.srt');return{outcome:'x'}}},
};
(async()=>{let bad=0,all=0;for(const [name,e] of Object.entries(E)){if(only&&name!==only)continue;for(const film of['A/Film.mkv','A/Film.mp4']){if(name==='mov'&&film.endsWith('mp4'))continue;const c={film,fresh:['Film.eng.srt']};let n=0;for(;;){n++;
 const d=`${process.env.WORK}/n7/i${only||''}`;fs.rmSync(d,{recursive:true,force:true});fs.mkdirSync(d+'/lib/A',{recursive:true});fs.mkdirSync(d+'/lib/B');fs.writeFileSync(d+'/lib/'+film,'ORIGINAL FILM');fs.writeFileSync(d+'/lib/B/B.mp4','B');fs.writeFileSync(d+'/lib/A/Film.en.srt','old en');fs.writeFileSync(d+'/lib/A/Film.de.srt','old de');if(e.pre)e.pre(d);
 const A=spawn(process.execPath,[V+'/job.cjs',JSON.stringify({d,film,result:'Film.mp4',content:'RESULT',fresh:c.fresh,hook:{mode:'stop',n}})]);let out='';A.stdout.on('data',x=>out+=x);A.stderr.on('data',x=>out+=x);const done=new Promise(r=>A.on('close',r));
 while(!['T','X','Z'].includes(state(A.pid)))await sleep(3);if(state(A.pid)!=='T'){await done;break}
 const at=fs.readFileSync(d+'/at','utf8');const own=(name==='newsrt'&&fs.existsSync(d+'/lib/A/Film.en.srt'))||(name==='newmp4'&&film.endsWith('mkv')&&fs.existsSync(d+'/lib/A/Film.mp4')&&fs.readFileSync(d+'/lib/A/Film.mp4','utf8')==='RESULT'); /* the other program overwrites a finished file itself */ const b=e.do(d,c);const mid=tree(d+'/lib').join(' ');A.kill('SIGCONT');await done;const a=JSON.parse(out);const f=run({d,look:1,film:'B/B.mp4',stale:-1});all++;
 const l=tree(d+'/lib'),con=l.map(x=>{try{return x+'='+fs.readFileSync(d+'/lib/'+x,'utf8')}catch(q){return x}});const s=con.join('\n');const w=[];const has=(t)=>con.some(x=>x.endsWith('='+t));
 if(!has('ORIGINAL FILM')&&!has('RESULT')&&!(name==='samejob'&&has('RESULT2'))&&!(has('BETTER VERSION')))w.push('FILM LOST');if(name==='mov'&&!has('ORIGINAL TWO')&&!has('RESULT2'))w.push('SECOND FILM LOST');if(/^better|^newmp4/.test(name)&&!has('BETTER VERSION'))w.push('NEW VERSION LOST');
 if(name==='newmp4'&&film.endsWith('mkv')&&!has('ORIGINAL FILM')&&!has('RESULT'))w.push('OURS LOST');
 if(!has('old en')||!has('old de'))w.push('OLD SRT LOST');if(name==='newsrt'&&!has('bazarr'))w.push('NEW SRT LOST');if(!has('ORIGINAL FILM')&&!/samejob|better|newmp4/.test(name)&&!has('fresh Film.eng.srt'))w.push('FRESH SRT LOST');if(name==='mov'&&!has('ORIGINAL TWO')&&!has('fresh Film.fre.srt'))w.push('FRESH 2 LOST');
 if(l.some(x=>/tdarr|\.part/.test(x)))w.push('left: '+l.filter(x=>/tdarr|\.part/.test(x)));
 if(own)for(const x of['OLD SRT LOST','OURS LOST'])if(w.includes(x))w.splice(w.indexOf(x),1);
 if(w.join()==='NEW VERSION LOST'&&/^(unlinkSync \/lib\/A\/Film.mkv|renameSync \S+tmp -> \/lib\/A\/Film.mp4)/.test(at)){console.log('known: the one call between the last look and the last step,',name,film);continue}
 if(w.length){bad++;console.log(name,film,'A stopped at',n,at,'\n  ',w.join('; '),'\n   other:',b.outcome,'| A:',a.outcome,'\n   end:',con.join(' | '))}
}console.log('case',name,film,'calls',n)}}console.log(bad,'bad of',all)})();
