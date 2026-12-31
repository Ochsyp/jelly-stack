// Test 4: the new tries, the cures, "too large", the trial and your own blocks.   node 4-again.cjs [part of a name]
// ffmpeg fails on purpose where a case says so.
const fs=require('fs'),path=require('path');const{walk,S,B,say,R,probe}=require('./walk.cjs');const{execFileSync}=require('child_process');const F=B+'ffmpeg';
const {planPicture}=require(R+'/src/picture.js');const {readAll}=require(R+'/src/settings.js');
const dir=S+'/n4';fs.rmSync(dir,{recursive:true,force:true});fs.mkdirSync(dir);let n=0;
// when: a bash test on $A, all arguments in one line. ENC is the long encode, TRY the trial.
const fake=(when)=>{const d=`${dir}/f${n++}`;fs.mkdirSync(d);fs.writeFileSync(d+'/ffmpeg',`#!/bin/bash\nA=" $* "; ENC=0; TRY=0\ncase "$A" in *comment=converted*) if [[ "$A" == */convert/trial/* ]]; then TRY=1; else ENC=1; fi;; esac\nif ${when}; then echo "[error] made to fail" >&2; exit 1; fi\nexec ${F} "$@"\n`,{mode:0o755});fs.symlinkSync(B+'ffprobe',d+'/ffprobe');return d+'/ffmpeg'};
const sum=(p)=>p.streams.filter(s=>s.codec_type!=='data').map(s=>[s.codec_type[0],s.codec_name,s.tags&&s.tags.language||'und',s.channels||''].filter(Boolean).join(' ')).join(',');
const hash=(f)=>execFileSync(F,['-v','error','-i',f,'-map','0:v:0','-c','copy','-f','md5','-']).toString().trim();
const change=(f,...a)=>{const t=f.replace(/(\.\w+)$/,'.x$1');execFileSync(F,['-v','error','-y','-i',f,...a,t]);fs.renameSync(t,f)};
const C=[];const add=(name,film,set,o,check)=>C.push({name,film,set,o,check});
// 1 New tries
const card='[[ "$A" == *nvenc* && $ENC = 1 ]]';
add('tries: the card fails in the encode, so the processor does it','fits.mp4',{picture:'always'},{gpu:1,when:card},o=>[[o.enc===2&&/libx264/.test(o.last)&&o.out==='done',o.enc+o.out],[/more than one try: processor/.test(o.rep),o.rep]]);
add('tries: the card fails in the trial, no long encode is lost','fits.mp4',{picture:'always'},{gpu:1,when:'[[ "$A" == *nvenc* && $TRY = 1 ]]'},o=>[[o.enc===1&&/libx264/.test(o.last)&&o.out==='done',o.enc+o.out]]);
add('tries: no card works at all','fits.mp4',{picture:'always'},{gpu:1,when:'[[ "$A" == *nvenc* ]]'},o=>[[o.enc===1&&o.out==='done'&&!/more than one try/.test(o.rep),o.enc+o.rep]]);
const stamps='[[ $ENC = 1 && "$A" != */repaired/* ]]';
add('tries: new time stamps, waits for you in the review folder','allsubs.mkv',{review_folder:'DIR/review'},{when:stamps},o=>[[o.enc===2&&/repaired\/allsubs.mkv/.test(o.last)&&/-video_track_timescale 90000/.test(o.last),o.last],[o.v.includes('wait')&&o.out==='done',o.out+o.v],[o.sum==='v h264 und,a aac eng 2,s mov_text eng,s mov_text ger,s mov_text ger',o.sum],[/look at this film yourself: made with the new try "new time stamps"/.test(o.rep),o.rep]]);
add('tries: new time stamps without a review folder','allsubs.mkv',{},{when:stamps},o=>[[o.out==='failed'&&o.same&&/"review_folder" is empty/.test(o.rep),o.out+o.rep]]);
add('tries: review_tries none','allsubs.mkv',{review_tries:'none'},{when:stamps},o=>[[o.out==='done'&&!o.v.includes('wait'),o.out]]);
add('tries: review_tries all','fits.mp4',{review_tries:'all',review_folder:'DIR/review',picture:'always'},{gpu:1,when:card},o=>[[o.out==='done'&&o.v.includes('wait'),o.out]]);
const subs='[[ $ENC = 1 && "$A" == *-c:s:* ]]';
add('tries: no subtitles, text ones become files','allsubs.mkv',{},{when:subs},o=>[[o.out==='done'&&o.enc===3,o.out+o.enc],[o.files==='allsubs.eng.sdh.srt,allsubs.ger.forced.srt,allsubs.ger.srt,allsubs.mp4',o.files],[/saved without its subtitles/.test(o.rep),o.rep],[!/repaired/.test(o.last),'still the repaired film']]);
add('tries: sound as it is','allsubs.mkv',{subtitles:'remove',always_mp4:'off'},{when:'[[ $ENC = 1 && "$A" == *"-c:a:0 aac"* ]]'},o=>[[o.out==='done'&&/a ac3 eng 2/.test(o.sum)&&/sound stays as it was/.test(o.rep),o.out+o.sum+o.rep]]);
add('tries: sound guilty in the trial, that try comes first','allsubs.mkv',{always_mp4:'off'},{when:'[[ $TRY = 1 && "$A" == *"-c:a:0 aac"* ]]'},o=>[[o.out==='done'&&o.enc===1&&/more than one try: sound as it is/.test(o.rep),o.enc+o.rep],[/s mov_text eng/.test(o.sum),o.sum]]);
add('tries: all fail','allsubs.mkv',{picture:'always'},{gpu:1,when:'[[ $ENC = 1 ]]'},o=>[[o.out==='failed'&&o.enc===4&&o.same&&o.files==='allsubs.mkv',o.out+o.enc+o.files],[/all new tries failed: processor, new time stamps, no subtitles$/.test(o.rep),o.rep],[/made to fail|failed/i.test(o.r.error.message),o.r.error.message]]);
add('tries: all fail, the rule switched off','allsubs.mkv',{picture:'always',always_mp4:'off'},{gpu:1,when:'[[ $ENC = 1 ]]'},o=>[[o.out==='failed'&&o.enc===5&&o.same&&o.files==='allsubs.mkv',o.out+o.enc+o.files],[/all new tries failed: processor, new time stamps, no subtitles, sound as it is/.test(o.rep),o.rep],[/made to fail|failed/i.test(o.r.error.message),o.r.error.message]]);
for(const t of [0,1,2])add('tries: '+t+' allowed','allsubs.mkv',{tries:t},{when:'[[ $ENC = 1 ]]'},o=>[[o.out==='failed'&&o.enc===t+1&&o.same,o.out+o.enc]]);
add('tries: meaningless ones are left out','silent.mkv',{needs_sound:'off'},{when:'[[ $ENC = 1 ]]'},o=>[[o.enc===2&&/all new tries failed: new time stamps/.test(o.rep),o.enc+o.rep]]);
// 2 Refused results start no new encode
const swap=(...a)=>(k,args,r)=>{if(k==='run')change(r.outputFileObj._id,...a)};
add('refused: wrong size','fits.mp4',{picture:'always'},{after:swap('-map','0','-c:a','copy','-vf','scale=640:360','-preset','ultrafast')},o=>[[o.out==='failed'&&o.enc===1&&o.same&&/640x360 instead of 1280x720/.test(o.rep),o.out+o.enc+o.rep]]);
add('refused: too short','fits.mp4',{picture:'always'},{after:swap('-map','0','-c','copy','-t','10')},o=>[[o.out==='failed'&&o.enc===1&&o.same&&/seconds long instead of 20/.test(o.rep),o.out+o.rep]]);
add('refused: key frames too far apart','fits.mp4',{picture:'always'},{after:swap('-map','0','-c:a','copy','-g','9999','-x264-params','scenecut=0','-preset','ultrafast','-metadata','comment=converted by 2 - Convert, version 1')},o=>[[o.out==='failed'&&o.enc===1&&/seconds between two key frames/.test(o.rep),o.out+o.rep]]);
add('refused: the picture is damaged','fits.mp4',{picture:'always'},{after:(k,args,r)=>{if(k==='run'){const f=r.outputFileObj._id;const h=fs.openSync(f,'r+');const z=fs.statSync(f).size;fs.writeSync(h,Buffer.alloc(60000,0xa5),0,60000,Math.floor(z/2));fs.closeSync(h)}}},o=>[[o.out==='failed'&&o.enc===1&&o.same&&/cannot be read/.test(o.rep),o.out+o.rep]]);
// 3 The four cures. The picture must stay the same bit for bit.
let first='';const once=(...a)=>{let done=0;return(k,args,r)=>{if(k==='run'&&!done++){o_first.set(args.originalLibraryFile._id,hash(r.outputFileObj._id));change(r.outputFileObj._id,...a)}}};const o_first=new Map();
const always=(...a)=>(k,args,r)=>{if(k==='run')change(r.outputFileObj._id,...a)};
const cured=(o)=>[o.out==='done'&&o.runs.filter(x=>/libx264/.test(x)).length===1&&o.enc===2,`${o.out} encodes ${o.runs.filter(x=>/libx264/.test(x)).length} of ${o.enc} ${o.rep}`];
const samePicture=(o)=>[hash(o.f)===o_first.get(o.t),'the picture is another one'];
const P={picture:'always'};const M='comment=converted by 2 - Convert, version 1';
add('cure: a subtitle is missing','allsubs.mkv',P,{after:once('-map','0','-map','-0:s:1','-c','copy','-metadata',M)},o=>[cured(o),samePicture(o),[(o.sum.match(/s mov_text/g)||[]).length===3,o.sum]]);
add('cure: subtitles stay missing','allsubs.mkv',P,{after:always('-map','0','-map','-0:s:1','-c','copy','-metadata',M)},o=>[[o.out==='failed'&&o.same&&o.enc===2,o.out+o.enc]]);
add('cure: the loudness is wrong','allsubs.mkv',P,{after:once('-map','0','-c','copy','-c:a','aac','-af','volume=-14dB','-metadata',M)},o=>[cured(o),samePicture(o),[Math.abs(Number((/Sound track 1: (-[\d.]+) LUFS(?![\s\S]*Sound track 1)/.exec(o.L)||[])[1])+16)<1.5,'loudness']]);
add('cure: a sound track is missing','nolang.mkv',{...P,sound_tracks:'all',always_mp4:'off'},{after:once('-map','0','-map','-0:a:1','-c','copy','-metadata',M)},o=>[cured(o),samePicture(o),[/a ac3 und 2,a ac3 und 2/.test(o.sum)&&/sound stays as it was/.test(o.rep),o.sum+o.rep]]);
add('cure: languages and marks are missing','allsubs.mkv',P,{after:once('-map','0','-c','copy','-map_metadata','-1','-map_metadata:s:a','-1','-metadata:s:a:0','language=','-disposition:s','0')},o=>[cured(o),samePicture(o),[/a aac eng 2,s mov_text eng,s mov_text ger,s mov_text ger/.test(o.sum),o.sum]]);
// 4 Too large
const LIVE={picture:'always',own_rate_factor:'off',max_rate_720p:'off',max_rate_1080p:'off',quality_processor_h264:1,speed_processor_h264:'veryslow',live_size_limit:'120',live_size_wait:'1'};
add('too large, seen live: the old picture stays','hdr10.mkv',{...LIVE,always_mp4:'off'},{},o=>[[o.out==='done'&&o.enc===2&&/^v hevc und,a aac eng 6/.test(o.sum),o.out+o.enc+o.sum],[/got too large, so the old picture was kept/.test(o.rep),o.rep],[o.f.endsWith('.mp4'),o.f]]);
add('too large: leave the original alone','hdr10.mkv',{...LIVE,too_large:'leave the original alone'},{},o=>[[o.out==='big'&&o.enc===1&&o.same,o.out+o.enc]]);
add('too large: MP4 cannot hold the old picture','nold.wmv',{...LIVE,always_mp4:'off',quality_processor_h264:1},{},o=>[[o.out==='done'&&/^v wmv2/.test(o.sum)&&o.f.endsWith('.wmv'),o.out+o.sum+o.f+o.rep]]);
add('not smaller than before','big.mkv',{own_rate_factor:'off',max_rate_1080p:'19500k',quality_processor_h264:1,speed_processor_h264:'ultrafast'},{after:(k,args,r)=>{if(k==='run'&&/libx264/.test(JSON.stringify(args.variables.ffmpegCommand)))change(r.outputFileObj._id,'-map','0','-c:a','copy','-c:v','libx264','-qp','8','-g','50','-preset','ultrafast','-pix_fmt','yuv420p','-metadata',M)}},o=>[[o.out==='done'&&o.enc===2&&/got too large/.test(o.rep),o.out+o.enc+o.rep]]);
// Another format may not stay as it is, so it gets a second try with a data rate that fits. LIVE without the low limit.
const BIG={quality_processor_h264:1,max_rate_720p:'off',live_size_limit:'500',live_size_wait:'1'};
const rates=(x)=>[/-b:v:0 (\d+)k/,/-maxrate:v:0 (\d+)k/].map(r=>Number((r.exec(x)||[])[1])||0);
const size=(o)=>100*o.r.file.statSync.size/fs.statSync(S+'/h/src/'+path.basename(o.t)).size;
const oldRate=(o)=>Number((/data rate of the picture: (\d+)/.exec(o.L)||[])[1]);
add('too large: AV1 with 60 pictures gets a second try with fewer bits','nav60sound.mkv',{...BIG,review_folder:'DIR/review'},{},o=>[[o.out==='done'&&o.enc===2&&/^v h264 und,a aac eng 2/.test(o.sum),o.out+o.enc+o.sum],[!/-b:v:0/.test(o.runs[0])&&rates(o.last)[0]>oldRate(o)&&rates(o.last)[1]>rates(o.last)[0],o.last],[size(o)<500,'size '+size(o)],[!/old picture was kept/.test(o.rep)&&/got too large, so the picture was encoded once more/.test(o.rep),o.rep],[!o.v.includes('wait'),'waits for the user']]);
add('too large: the same without sound, as number 19','nav60.mkv',{...BIG,needs_sound:'off',review_folder:'DIR/review'},{},o=>[[o.out==='done'&&o.enc===2&&o.sum==='v h264 und',o.out+o.enc+o.sum],[size(o)<500,'size '+size(o)],[!o.v.includes('wait')&&!/old picture was kept/.test(o.rep),o.rep]]);
const twice={onStep:(k,args)=>{if(k==='command'&&args.variables.jelly.plan.picture.mode.kind==='rate')args.variables.jelly.plan.picture.mode={kind:'quality',most:null}}};
add('too large twice: the old picture, and you look at it','nav60sound.mkv',{...BIG,always_mp4:'off',review_folder:'DIR/review'},twice,o=>[[o.out==='done'&&o.enc===3&&/^v av1 und/.test(o.sum),o.out+o.enc+o.sum],[o.v.includes('wait')&&/look at this film yourself: the picture is still av1/.test(o.rep),o.rep]]);
add('too large twice, no review folder: only a line','nav60sound.mkv',{...BIG,always_mp4:'off'},twice,o=>[[o.out==='done'&&!o.v.includes('wait')&&/^v av1 und/.test(o.sum)&&/old picture was kept/.test(o.rep),o.out+o.sum+o.rep]]);
add('too large twice, and the original shall stay then','nav60sound.mkv',{...BIG,too_large:'leave the original alone'},twice,o=>[[o.out==='big'&&o.enc===2&&o.same,o.out+o.enc]]);
add('too large: no second try that would have fewer bits than the old picture','nav60sound.mkv',{...BIG,always_mp4:'off',live_size_limit:'90',review_folder:'DIR/review'},{},o=>[[o.out==='done'&&o.enc===2&&/^v av1/.test(o.sum)&&o.v.includes('wait'),o.out+o.enc+o.sum]]);
add('too large: H.264 keeps its old picture as before','longgap.mp4',{...LIVE,picture:'when needed',max_key_gap:'1',review_folder:'DIR/review'},{},o=>[[o.out==='done'&&o.enc===2&&!o.v.includes('wait')&&/old picture was kept/.test(o.rep),o.out+o.enc+o.v+o.rep]]);
add('too large: a new try after the second one keeps the fewer bits','nav60sound.mkv',{...BIG,review_tries:'none'},{when:'[[ $ENC = 1 && "$A" == *"-b:v:0"* && "$A" != */repaired/* ]]'},o=>[[o.out==='done'&&o.enc===3&&/repaired/.test(o.last)&&rates(o.last)[0]>0&&/^v h264/.test(o.sum),o.out+o.enc+o.last]]);
// A picture that is shorter than the sound
add('short picture: as short as in the source, nobody has to look','nshort.mkv',{picture:'always',review_folder:'DIR/review'},{},o=>[[o.out==='done'&&o.enc===1&&!o.v.includes('wait')&&/^v h264/.test(o.sum),o.out+o.enc+o.rep]]);
add('short picture: shorter than in the source, refused','nshort.mkv',{picture:'always',review_folder:'DIR/review'},{after:swap('-map','0','-c:a','copy','-vf','trim=end=6','-c:v','libx264','-g','50','-preset','ultrafast','-metadata',M)},o=>[[o.out==='failed'&&o.same&&!o.v.includes('wait')&&/the picture lasts 6\.\d seconds instead of 10\.\d/.test(o.rep),o.v+o.rep]]);
// 5 The trial
add('trial: a bad title','ntitles.mkv',{clean_titles:'off'},{when:'[[ "$A" == *title=A.Film* ]]'},o=>[[o.out==='done'&&o.enc===1&&/a title breaks the film/.test(o.rep),o.out+o.rep]]);
add('trial: one bad subtitle, only that one goes','allsubs.mkv',{},{when:'[[ "$A" == *comment=converted* && ( "$A" == *"-map 1:5"* || "$A" == *"-map 0:5"* ) ]]'},o=>[[o.out==='done'&&o.enc===1&&o.sum.endsWith('s mov_text eng,s mov_text ger')&&/subtitle 5, ger, breaks the film/.test(o.rep),o.sum+o.rep]]);
add('trial: a subtitle that cannot even be read','allsubs.mkv',{},{when:'[[ "$A" == *framecrc* && "$A" == *"-map 0:5"* ]]'},o=>[[o.out==='done'&&o.sum.endsWith('s mov_text eng,s mov_text ger')&&/subtitle 5.*cannot be read/.test(o.rep),o.sum+o.rep]]);
// 6 Your own blocks
const mine=(...a)=>async(args)=>{const f=args.workDir+'/mine/'+path.basename(args.inputFileObj._id);fs.mkdirSync(path.dirname(f),{recursive:true});execFileSync(F,['-v','error','-y','-i',args.inputFileObj._id,...a,f]);return{outputFileObj:{_id:f},outputNumber:1,variables:args.variables}};
add('own block at place 1','twolang.mkv',{},{own:{own1:mine('-map','0','-c','copy','-t','12')}},o=>[[o.out==='done'&&Math.abs(o.r.file.ffProbeData.format.duration-12)<0.5&&o.files==='twolang.mp4',o.out+o.rep+o.files]]);
add('own block at place 1, still there after a new try','twolang.mkv',P,{gpu:1,when:card,own:{own1:mine('-map','0','-c','copy','-t','12')}},o=>[[o.out==='done'&&o.enc===2&&/\/mine\/twolang.mkv/.test(o.last)&&Math.abs(o.r.file.ffProbeData.format.duration-12)<0.5,o.out+o.last]]);
add('own block at place 2','goodmkv.mkv',{},{own:{own2:mine('-map','0','-c','copy','-metadata:s:v:0','x=y','-metadata',M)}},o=>[[o.out==='done'&&o.enc===1,o.out+o.rep]]);
add('own block at place 2 takes a track away','goodmkv.mkv',{},{own:{own2:mine('-map','0:v','-c','copy','-metadata',M)}},o=>[[o.out==='failed'&&o.same,o.out]]);
add('own block at place 2 fails','goodmkv.mkv',P,{own:{own2:async()=>{throw new Error('my own fault')}}},o=>[[o.out==='failed'&&o.enc===1&&o.same&&/your own/.test(o.rep),o.out+o.enc+o.rep]]);
let calls=0;add('own ffmpeg block before the trial, also in a new try','fits.mp4',P,{gpu:1,when:card,onStep:(k,args)=>{if(k==='try')args.variables.ffmpegCommand.overallOuputArguments.push('-metadata','copyright=me')}},o=>[[o.out==='done'&&/copyright=me/.test(o.last)&&o.r.file.ffProbeData.format.tags.copyright==='me',o.out]]);
// 7 Errors in other places
for(const k of ['look','tracks','measure','sound','subtitles','picture','encoder','command','check'])add('error in '+k,'allsubs.mkv',P,{breakAt:k},o=>[[o.out==='failed'&&o.same&&o.files==='allsubs.mkv'&&o.enc===(k==='check'?1:0),o.out+o.enc+o.files]]);
for(const k of ['aside','replace','back'])add('error in '+k+', the .srt files come back','goodmkv.mkv',{},{breakAt:k,before:(t)=>fs.writeFileSync(t.replace('.mkv','.en.srt'),'mine')},o=>[[o.out==='failed'&&o.files===(k==='back'?'goodmkv.en.srt,goodmkv.mp4':'goodmkv.en.srt,goodmkv.mkv'),o.out+o.files],[k==='back'||o.same,'touched']]);
add('error in again itself, no circle','allsubs.mkv',{},{breakAt:'look',onStep:(k,args)=>{if(k==='again')args.variables.jelly=5}},o=>[[o.out==='failed'&&o.v.length<25,o.out+o.v.length]]);

(async()=>{let bad=0;const todo=C.filter(c=>(!process.argv[2]||c.name.includes(process.argv[2]))&&!(process.env.NO_CARD&&c.o.gpu));if(process.env.NO_CARD)say('left out, they need the card: '+C.filter(c=>c.o.gpu).length);const count=todo.length;
 {const v={index:0,codec_name:'mpeg2video',width:1920,height:1080,pix_fmt:'yuv420p',avg_frame_rate:'25/1'};const p=planPicture(v,'a.mkv',{gap:1,rate:0,bytes:0,field:'progressive'},readAll({aim:'fixed data rate'}),()=>{},()=>{});if(p.mode.kind!=='quality'){bad++;say('BAD no data rate known: quality')}else say('ok  no data rate known: quality')}
 const one=async(c)=>{const d=`${dir}/${n++}`;fs.mkdirSync(d+'/lib/A Film',{recursive:true});const t=`${d}/lib/A Film/${c.film}`;fs.copyFileSync(S+'/h/src/'+c.film,t);if(c.o.before)c.o.before(t);const st=fs.statSync(t);
  if(JSON.stringify(c.set).includes('DIR/review'))fs.mkdirSync(d+'/review');const set=Object.fromEntries(Object.entries(c.set).map(([k,v])=>[k,String(v).replace('DIR',d)]));let e;
  try{const r=await walk(t,{gpu:c.o.gpu,set,library:d+'/lib',ffmpeg:c.o.when&&fake(c.o.when),after:c.o.after,onStep:c.o.onStep,own:c.o.own,breakAt:c.o.breakAt});
   const runs=r.runs.map(x=>x.join(' '));const o={r,t,f:r.file._id,out:r.outcome,enc:runs.length,runs,last:runs[runs.length-1]||'',rep:r.reports.join(' | '),v:r.visited,L:r.logs.join('\n'),sum:sum(r.file.ffProbeData),files:fs.readdirSync(d+'/lib/A Film').sort().join(),same:fs.existsSync(t)&&fs.statSync(t).mtimeMs===st.mtimeMs&&fs.statSync(t).size===st.size};
   e=c.check(o).filter(([g])=>!g).map(([,w])=>w);if(r.outcome==='failed'&&r.error&&r.logs.some(l=>l.startsWith('WALK')))e.push(r.logs.find(l=>l.startsWith('WALK')).slice(0,500));if(e.length)e.push(r.logs.filter(l=>l.startsWith('ERROR')).slice(0,4).join('\n      '))}catch(x){e=[x.stack]}
  bad+=e.length?1:0;say(`${e.length?'BAD':'ok '} ${c.name}${e.length?'\n   >> '+e.map(x=>String(x).slice(0,900)).join('\n   >> '):''}`)};
 await Promise.all(Array.from({length:5},async()=>{while(todo.length)await one(todo.shift())}));say(bad?`${bad} BAD of ${count}`:'ALL OK '+count)})();
