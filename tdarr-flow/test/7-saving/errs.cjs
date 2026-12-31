// every single fs call fails once (EIO/ENOSPC/EACCES), or everything in the library fails from there on (drive gone); then a next job on a healthy drive
const fs=require('fs'),path=require('path'),{spawnSync}=require('child_process');const V=__dirname;
const run=(o,j='job')=>{const r=spawnSync(process.execPath,[`${V}/${j}.cjs`,JSON.stringify(o)],{encoding:'utf8'});return r.stdout?JSON.parse(r.stdout):{outcome:'CRASH '+r.stderr.slice(-600)}};
const tree=(d)=>fs.readdirSync(d,{recursive:true}).filter(x=>!fs.lstatSync(d+'/'+x).isDirectory()).sort();let bad=0,all=0;
for(const mode of['once','gone'])for(const film of['A/Film.mkv','A/Film.mp4']){let n=0;for(;;){n++;const d=process.env.WORK+'/n7/e';fs.rmSync(d,{recursive:true,force:true});fs.mkdirSync(d+'/lib/A',{recursive:true});fs.mkdirSync(d+'/lib/B');fs.writeFileSync(d+'/lib/'+film,'ORIGINAL FILM');fs.writeFileSync(d+'/lib/B/B.mp4','B');fs.writeFileSync(d+'/lib/A/Film.en.srt','old en');fs.writeFileSync(d+'/lib/A/Film.de.srt','old de');
 const a=run({d,film,result:'Film.mp4',content:'RESULT',fresh:['Film.eng.srt'],hook:{mode,n}},'joberr');if(!fs.existsSync(d+'/at'))break;const at=fs.readFileSync(d+'/at','utf8');const mid=tree(d+'/lib').join(' ');const b=run({d,look:1,film:'B/B.mp4',stale:-1});all++;
 const con=tree(d+'/lib').map(x=>x+'='+fs.readFileSync(d+'/lib/'+x,'utf8'));const has=(t)=>con.some(x=>x.endsWith('='+t));const w=[];const saved=has('RESULT'),orig=has('ORIGINAL FILM');
 if(!saved&&!orig)w.push('FILM LOST');if(saved&&orig)w.push('both films');if(!has('old en')||!has('old de'))w.push('OLD SRT LOST');if(!orig&&!has('fresh Film.eng.srt'))w.push('FRESH LOST');if(con.some(x=>/tdarr|\.part/.test(x)))w.push('left');
 const says=(a.logs||[]).filter(x=>/^=====/.test(x)).join();if(saved&&!orig&&/original stays/.test(says))w.push('says "original stays"');if(/CRASH/.test(a.outcome))w.push(a.outcome);
 if(w.length){bad++;console.log(mode,film,n,at,'\n  ',w.join('; '),'\n   A:',a.outcome.slice(0,250),'| next:',b.outcome,(b.logs||[]).filter(x=>/REPORT/.test(x)).join('|').slice(0,250),'\n   end:',con.join(' | '))}
}console.log('case',mode,film,'calls',n)}console.log(bad,'bad of',all);
