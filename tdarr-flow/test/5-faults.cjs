// Test 5: faults on purpose. The original must survive all of them, and no subtitle file may get lost.
const fs=require('fs'),path=require('path');const{walk,S,say}=require('./walk.cjs');const dir=S+'/n5';fs.rmSync(dir,{recursive:true,force:true});fs.mkdirSync(dir);
const T="It's a \"test\" [x], 100% & more.mkv",U="Grüße – Ärger's \"Öl\" $HOME `x` #1; & (2020) {{{a}}}.mkv";const cmd=(f)=>(k,args)=>{if(k==='run')f(args.variables.ffmpegCommand)};
const drop=(type)=>cmd(c=>{const i=c.streams.findLastIndex(s=>s.codec_type===type);c.streams.splice(i,1)});const add=(...a)=>cmd(c=>c.overallOuputArguments.push(...a));
const C=[
 ['result damaged',T,/refused/,{onStep:(k,args)=>{if(k==='check'){const f=args.inputFileObj._id,b=fs.readFileSync(f);for(const p of[.4,.5,.6])b.fill(0x55,Math.floor(b.length*p),Math.floor(b.length*p)+3000);fs.writeFileSync(f,b)}}}],
 ['a sound track missing every time',T,/1 sound tracks instead of 2/,{onStep:drop('audio')}],
 ['a subtitle track missing every time',T,/1 subtitles instead of 2/,{onStep:drop('subtitle')}],
 ['the picture track missing',T,/no picture|cannot be read|picture/,{onStep:cmd(c=>c.streams.shift())}],
 ['key frames far apart',T,/seconds between two key frames/,{onStep:add('-force_key_frames','expr:0','-g','9999','-x264-params','keyint=9999:min-keyint=9999:scenecut=0')}],
 ['HDR kept by mistake','hdr10.mkv',/still marked as HDR/,{onStep:cmd(c=>{const a=c.streams[0].outputArgs;a[a.indexOf('-filter:v:{outputTypeIndex}')+1]='format=yuv420p'})}],
 ['too short',T,/seconds long instead of/,{onStep:add('-t','12')}],
 ['sound much too loud every time','twolang.mkv',/has -?[\d.]+ LUFS/,{onStep:cmd(c=>c.streams.forEach(s=>{s.outputArgs=s.outputArgs.map(a=>a.replace(/volume=[-\d.]+dB/,'volume=24dB'))}))}],
 ['original replaced meanwhile',T,/original changed or went/,{onStep:(k,args,f)=>{if(k==='aside')fs.copyFileSync(S+'/h/src/twolang.mkv',f)},newSource:'twolang.mkv'}],
 ['original gone meanwhile',T,/original changed or went/,{onStep:(k,args,f)=>{if(k==='aside')fs.unlinkSync(f)},gone:1}],
 ['name taken',T,/is there already/,{taken:1}],
 ['name taken only at the end',T,/is there already/,{onStep:(k,args,f)=>{if(k==='aside')fs.writeFileSync(f.replace('.mkv','.mp4'),'another film')},taken:1}],
 ['replacement fails',T,/made to fail|saving failed/,{breakAt:'replace'}],
 ['replacement does nothing',T,/could not be replaced/,{own:{replace:async(args)=>({outputFileObj:args.inputFileObj,outputNumber:1,variables:args.variables})}}],
 ['app without address',T,/"sonarr_url" and "sonarr_api_key" must be set/,{set:{app:'sonarr'}}],
 ['app does not exist',T,/It may be: none, sonarr, radarr/,{set:{app:'plex'}}],
 ['a value without sense',T,/Setting "sound_rate" is "much"/,{set:{sound_rate:'much'}}],
 ['two wrong values, both named',T,/"tries" is "9".*"hdr" is "keep HDR"/,{set:{tries:9,hdr:'keep HDR'}}],
 ['first encode fails, then works','allsubs.mkv',null,{set:{review_tries:'none'},onStep:(()=>{let n=0;return cmd(c=>{if(!n++)c.overallOuputArguments.push('-c:v','nonsense')})})()}],
 ['every encode fails',T,/all new tries failed/,{onStep:add('-c:v','nonsense')}],
 ['umlauts, quotes and signs in the name',U,null,{}],
 ['the same with subtitle files and HEVC',U,null,{set:{subtitles:'files beside the film',codec:'hevc',quality_processor_hevc:35},more:2}]];
(async()=>{let bad=0;const only=process.argv[2];const one=async([name,n,want,o],i)=>{const d=`${dir}/${i}`;fs.mkdirSync(d);const f=d+'/'+n,stem=path.parse(n).name,src=S+'/h/src/'+(n===U?T:n);fs.copyFileSync(src,f);
  fs.writeFileSync(`${d}/${stem}.en.srt`,'english');fs.writeFileSync(`${d}/${stem}.de.srt`,'german');if(o.taken&&!o.onStep)fs.writeFileSync(`${d}/${stem}.mp4`,'another film');
  const step=o.onStep;const r=await walk(f,{...o,onStep:step&&((k,a)=>step(k,a,f))});const err=[];const E=r.logs.filter(l=>/^ERROR/.test(l)).join('\n')+(r.error?r.error.message:'');const ls=fs.readdirSync(d);
  if(want?r.outcome!=='failed'||!want.test(E):r.outcome!=='done')err.push(r.outcome+' '+E.slice(0,700));
  if(want&&!want.test(r.reports.join(' ')))err.push('not in a REPORT line: '+r.reports.join(' | '));if(r.logs.some(l=>l.startsWith('WALK')))err.push('walker '+r.logs.find(l=>l.startsWith('WALK')));
  if(!ls.includes(stem+'.en.srt')||!ls.includes(stem+'.de.srt')||fs.readFileSync(`${d}/${stem}.en.srt`,'utf8')!=='english')err.push('subtitle files: '+ls);if(ls.some(x=>x.startsWith('.')||/partial|tmp/.test(x)))err.push('left: '+ls);
  if(ls.length!==3+(o.taken?1:0)+(o.more||0)-(o.gone?1:0))err.push('files: '+ls);
  if(want&&!o.gone&&fs.existsSync(f)){const x=fs.readFileSync(f),y=fs.readFileSync(o.newSource?S+'/h/src/'+o.newSource:src);if(!x.equals(y))err.push('ORIGINAL CHANGED')}
  if(want&&!o.gone&&!fs.existsSync(f))err.push('ORIGINAL GONE');if(o.taken&&fs.readFileSync(`${d}/${stem}.mp4`,'utf8')!=='another film')err.push('the other film is gone');
  bad+=err.length;say(`${err.length?'BAD':'ok '} ${name} | ${r.secs.toFixed(0)}s | encodes ${r.runs.length} | ${want?(r.reports.find(l=>want.test(l))||'').slice(0,230):r.outcome+', '+ls.join(' ')} ${err.length?'\n  >> '+err.join('; '):''}`)};
 const todo=C.map((c,i)=>[c,i]).filter(([c])=>!only||c[0].includes(only));await Promise.all(Array.from({length:5},async()=>{while(todo.length)await one(...todo.shift())}));say(bad?bad+' BAD':'ALL OK '+C.length)})();
