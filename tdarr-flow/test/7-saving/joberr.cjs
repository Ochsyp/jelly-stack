// one saving job, without ffmpeg. argv: JSON {d, film, result, fresh, app, global, hook:{mode,n}, look, stale, folder, review, set}
const fs=require('fs'),path=require('path');const o=JSON.parse(process.argv[2]);const real={...fs},rp={...fs.promises};
const steps=require('../../src/steps.js');
if(process.env.NOLINK)real.linkSync=()=>{throw Object.assign(new Error('no links'),{code:'EPERM'})};let n=0;const lib=o.d+'/lib';
const hit=(name,a)=>{if(!o.hook||!on)return;const p=a.filter(x=>typeof x==='string').join(' -> ');if(!p.includes(o.d)&&typeof a[0]!=='number')return;n+=1;if(n===o.hook.n){real.writeFileSync(o.d+'/at',`${name} ${p.split(o.d).join('')}`);}if((o.hook.mode==='once'&&n===o.hook.n)||(o.hook.mode==='gone'&&n>=o.hook.n&&(typeof a[0]==='number'||p.includes(o.d+'/lib'))))throw Object.assign(new Error('EIO: made to fail, '+name),{code:o.hook.code||'EIO'})};
let on=false;
for(const k of ['renameSync','linkSync','rmSync','rmdirSync','unlinkSync','writeFileSync','copyFileSync','openSync','closeSync','fsyncSync','mkdirSync','statSync','lstatSync','readdirSync','readFileSync','existsSync','utimesSync'])fs[k]=(...a)=>{if(k==='existsSync'){try{hit(k,a)}catch(e){return false}}else hit(k,a);return real[k](...a)};
fs.promises.open=async(...a)=>{hit('open',a);const h=await rp.open(...a);const w=h.write.bind(h);h.write=(...x)=>{hit('write',[a[0]]);return w(...x)};return h};
const film=lib+'/'+o.film,folder=path.dirname(film),logs=[];
const args={originalLibraryFile:{_id:film},inputFileObj:{_id:film},librarySettings:{folder:lib},userVariables:{global:o.global||{}},variables:{user:{...o.set,app:o.app||'none'}},jobLog:(t)=>logs.push(String(t)),updateWorker:()=>{},staleAfter:o.stale,waitForApp:o.wait,ffmpegPath:__dirname+'/fake/ffmpeg',workDir:o.d+'/work'};
(async()=>{let outcome='done';on=true;
 if(o.look){try{const r=await steps.look(args);outcome='look '+r.outputNumber}catch(e){outcome='look failed: '+e.message}}
 else{const w=o.d+'/work'+process.pid;on=false;real.mkdirSync(w,{recursive:true});const file=w+'/'+o.result;real.writeFileSync(file,o.content);const s=real.statSync(film);
  args.variables.jelly={layout:2,reports:[],used:[],source:`${s.size} ${s.mtimeMs}`,date:s.mtimeMs,size:o.content.length,way:{},film:{path:film},
   files:(o.fresh||[]).map((x,i)=>{real.writeFileSync(w+'/s'+i,'fresh '+x);return{from:w+'/s'+i,name:x}})};args.inputFileObj={_id:file};on=true;
  try{for(const k of ['aside','replace','back']){if(o.pauseBefore===k)await o.wait;const r=await steps[k](args);args.inputFileObj=r.outputFileObj}}catch(e){outcome='failed: '+e.message;args.inputFileObj={_id:film};const r=await steps.again(args);outcome+=' / '+r.outputFileObj._id.split('/').pop()}}
 on=false;process.stdout.write(JSON.stringify({outcome,n,logs}))})();
