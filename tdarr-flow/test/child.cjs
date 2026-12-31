const{walk}=require('./walk.cjs');const[,,file,o,at]=process.argv;const opt=JSON.parse(o);const die=()=>process.kill(process.pid,'SIGKILL');
// fs:name|part of a path|before or after: dies exactly at this call.
if(at&&at.startsWith('fs:renameSync|.tmp'))require('fs').linkSync=()=>{throw Object.assign(new Error('a drive without links'),{code:'EPERM'})};
if(at&&at.startsWith('fs:')){const fs=require('fs'),[fn,part,when]=at.slice(3).split('|'),real=fs[fn];fs[fn]=(...a)=>{const hit=a.some(x=>String(x).includes(part));if(hit&&when==='before')die();const r=real(...a);if(hit)die();return r}}
else if(at&&at.startsWith('step:'))opt.onStep=(id)=>{if(id===at.slice(5))die()};else if(at)opt.onLog=(t)=>{if(t.includes(at.split('|')[0]))setTimeout(die,Number(at.split('|')[1]||0))};
walk(file,opt).then(r=>{process.stdout.write(JSON.stringify({outcome:r.outcome,error:r.error&&r.error.message,logs:r.logs}))});
