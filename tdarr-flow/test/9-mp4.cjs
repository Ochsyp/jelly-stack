// Test 9: whatever comes in, the result is one MP4 with H.264, 8 bit, SDR and AAC, or a failure. Broken sources, tracks, subtitle files.   node 9-mp4.cjs [part of a name]
const fs=require('fs'),path=require('path');const{walk,probe,S,B,say}=require('./walk.cjs');const{execFileSync}=require('child_process');
const F=(...a)=>execFileSync(B+'ffmpeg',['-v','error','-y',...a],{maxBuffer:1e8});const root=S+'/n9',src=S+'/n9src/';fs.rmSync(root,{recursive:true,force:true});fs.mkdirSync(root);fs.mkdirSync(src,{recursive:true});
const MARK='converted by 2 - Convert, version 1';let k=0,bad=0,count=0;const only=process.argv[2];
// The sources. V seconds of picture, A of sound; the longer one goes on alone.
const pic=(d,s='640x360')=>['-f','lavfi','-i',`testsrc2=s=${s}:r=25:d=${d}`],snd=(d,f=440)=>['-f','lavfi','-i',`anoisesrc=c=pink:a=0.3:r=48000:d=${d}:seed=${f}`];
const make=(n,...a)=>{if(!fs.existsSync(src+n)){F(...a,src+'x-'+n);fs.renameSync(src+'x-'+n,src+n)}return n};
const x264=['-c:v','libx264','-preset','ultrafast','-pix_fmt','yuv420p','-g','50'],EN=['-metadata:s:a:0','language=eng'],PQ=['-color_primaries','bt2020','-color_trc','smpte2084','-colorspace','bt2020nc'];
const IN={
 'av1.mp4':[...pic(12),...snd(12),'-c:v','libsvtav1','-preset','10','-crf','50','-c:a','aac',...EN],'hevc.mp4':[...pic(12),...snd(12),'-c:v','libx265','-x265-params','log-level=error','-preset','ultrafast','-crf','34','-c:a','aac',...EN],
 'vp9.webm':[...pic(12),...snd(12),'-c:v','libvpx-vp9','-deadline','realtime','-cpu-used','8','-crf','50','-b:v','0','-c:a','libopus',...EN],'ten.mkv':[...pic(12),...snd(12),'-c:v','libx264','-preset','ultrafast','-crf','34','-pix_fmt','yuv420p10le','-c:a','aac',...EN],
 'hdr.mkv':[...pic(12),...snd(12),'-vf','format=yuv420p10le','-c:v','libx265','-x265-params','log-level=error:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc','-preset','ultrafast','-crf','34',...PQ,'-c:a','eac3',...EN],
 'plain.mkv':[...pic(12),...snd(12),...x264,'-crf','34','-c:a','ac3',...EN],'old.avi':[...pic(12),...snd(12),'-c:v','mpeg4','-q:v','20','-c:a','libmp3lame'],'vp8.webm':[...pic(12),...snd(12),'-c:v','libvpx','-deadline','realtime','-cpu-used','8','-b:v','200k','-c:a','libvorbis']};
for(const[n,a]of Object.entries(IN))make(n,...a);
make('good.mp4',...pic(12),...snd(12),...x264,'-af','volume=-1dB','-c:a','aac','-b:a','128k','-ac','2',...EN);
// What is wrong with a file under the rule. Written anew here, not taken from the flow.
const faults=(f)=>{const d=JSON.parse(execFileSync(B+'ffprobe',['-v','error','-show_streams','-show_format','-of','json',f]));const v=d.streams.filter(s=>s.codec_type==='video'&&!s.disposition.attached_pic),a=d.streams.filter(s=>s.codec_type==='audio');
 return[!/mp4/.test(d.format.format_name)&&'container',!f.endsWith('.mp4')&&'ending',fs.readFileSync(f).subarray(4,8).toString()!=='ftyp'&&'no MP4 inside',v.length!==1&&v.length+' pictures',v[0]&&(v[0].codec_name!=='h264'&&v[0].codec_name),v[0]&&v[0].pix_fmt!=='yuv420p'&&v[0].pix_fmt,
  v[0]&&(/2084|b67/.test(v[0].color_transfer)||v[0].color_primaries==='bt2020')&&'HDR',!a.length&&'no sound',a.some(s=>s.codec_name!=='aac')&&a.map(s=>s.codec_name).join(),(d.format.tags||{}).comment!==MARK&&'no mark'].filter(Boolean).join(', ')};
const todo=[];const test=(name,film,o,check)=>{if(!only||name.includes(only))todo.push(async()=>{const d=`${root}/${++k}`,a=d+'/lib/A/';fs.mkdirSync(a,{recursive:true});fs.mkdirSync(d+'/review');const f=a+'Film'+path.extname(film);fs.copyFileSync(film.startsWith('/')?film:src+film,f);if(o.before)o.before(a,f);
 const r=await walk(f,{library:d+'/lib',...o,set:{always_mp4:'on',review_folder:d+'/review',...o.set}});const now=()=>fs.readdirSync(a).filter(x=>!/\.srt$|\.sub$|\.idx$/.test(x)).join(),same=fs.existsSync(f)&&fs.readFileSync(f).equals(fs.readFileSync(film.startsWith('/')?film:src+film));
 const x={r,d,a,f,same,out:r.outcome,now:now(),rep:r.reports.join(' | ')+(r.error?' ERR '+r.error.message:''),L:r.logs.join('\n'),wait:r.visited.includes('wait'),enc:r.visited.filter(v=>v==='run').length,s:fs.existsSync(a+'Film.mp4')?probe(a+'Film.mp4').ffProbeData.streams.filter(s=>s.codec_type!=='data').map(s=>[s.codec_type[0],s.codec_name,s.tags&&s.tags.language||'und'].join(' ')).join():''};
 const res=check(x);count++;const no=res.filter(([ok])=>!ok);if(no.length){bad++;say('BAD '+name+'\n   >> '+no.map(([,t])=>t).join('\n   >> ').slice(0,900))}else say('ok  '+name)})};
const target=(x)=>[[x.out==='done'&&x.now==='Film.mp4',x.out+' '+x.now+' '+x.rep],[x.now==='Film.mp4'&&!faults(x.a+'Film.mp4'),'faults: '+(x.now==='Film.mp4'?faults(x.a+'Film.mp4'):'-')],[!x.wait,'it waits for you: '+x.rep]];
const failed=(x,t)=>[[x.out==='failed'&&x.same,x.out+' same '+x.same+' '+x.rep],[t.test(x.rep),x.rep],[!x.wait,'it waits']];
// 1 Every format, each once more with the size limit hit: the first try far too large, and a limit no new picture can keep.
const HIT={quality_processor_h264:'1',speed_processor_h264:'veryslow',max_rate_480p:'off',own_rate_factor:'off',live_size_wait:'0',live_size_limit:'101'};
for(const n of Object.keys(IN)){test('format '+n,n,{},target);
 for(const[t,more]of[['the limit is hit',{}],['the limit is hit, leave the original alone',{too_large:'leave the original alone'}],['the limit is hit, max_file_size',{live_size_limit:'off',max_file_size:'100'}]])test(`format ${n}, ${t}`,n,{set:{...HIT,picture:'always',...more}},(x)=>[...target(x),[n==='plain.mkv'||/larger than|once more/.test(x.rep),'no word about the size: '+x.rep]])}
// 2 No setting is above the rule
for(const set of[{codec:'hevc'},{codec:'av1'},{container:'mkv'},{container:'as the source'},{hdr:'keep HDR',codec:'hevc'},{hdr:'leave the picture alone'},{picture:'never'},{skip_picture:'hevc, mkv, av1'},{skip_film:'hevc, mkv, av1'},{sound_codec:'opus'},{sound_codec:'keep'},{convert_sound:'only lossless'},{convert_sound:'above the limit'},{aim:'fixed data rate',below_rate:'leave the picture alone'}])
 for(const n of['hdr.mkv','av1.mp4'])test(`setting ${JSON.stringify(set)} ${n}`,n,{set},(x)=>[...target(x),[/always_mp4/.test(x.L),'it does not say that the rule is above the setting']]);
test('the rule switched off','av1.mp4',{set:{always_mp4:'off',picture:'never'}},(x)=>[[x.out==='done'&&/^v av1/.test(x.s),x.out+x.s]]);
// 3 Files that look finished
make('marked-av1.mp4','-i',src+'av1.mp4','-c','copy','-metadata','comment='+MARK);make('marked-good.mp4','-i',src+'good.mp4','-c','copy','-metadata','comment='+MARK);make('marked-two.mp4','-i',src+'good.mp4','-map','0:v','-map','0:v','-map','0:a','-c','copy','-metadata','comment='+MARK);make('marked-ac3.mp4','-i',src+'plain.mkv','-c','copy','-metadata','comment='+MARK);make('marked-mute.mp4','-i',src+'good.mp4','-an','-c','copy','-metadata','comment='+MARK);
for(const n of['marked-av1.mp4','marked-two.mp4','marked-ac3.mp4'])test('has the mark but is not right, '+n,n,{},target);
test('has the mark and is right','marked-good.mp4',{},(x)=>[[x.out==='same'&&x.same,x.out+x.rep]]);test('has the mark and no sound','marked-mute.mp4',{},(x)=>failed(x,/BROKEN.*no sound/));
if(!fs.existsSync(src+'liar.mp4')){F('-i',src+'plain.mkv','-c:v','copy','-c:a','aac','-f','matroska',src+'liar.mp4')}test('an MKV that is called .mp4','liar.mp4',{},target);
// 4 The final check refuses everything else, and a failure never gets the mark
const swap=(...a)=>({after:(s,args,r)=>{if(s==='run'){const f=r.outputFileObj._id;F('-i',f,'-map','0',...a,'-metadata','comment='+MARK,f+'.x.mp4');fs.renameSync(f+'.x.mp4',f)}}});
test('refused: the sound became AC3','plain.mkv',swap('-c','copy','-c:a','ac3'),(x)=>failed(x,/ac3/));test('refused: the picture became HEVC','av1.mp4',swap('-c','copy','-c:v','libx265','-x265-params','log-level=error','-preset','ultrafast'),(x)=>failed(x,/hevc/));
test('refused: a second picture','av1.mp4',swap('-map','0:v','-c','copy'),(x)=>failed(x,/2 picture/));
const tool=(w)=>{const f=`${src}ff-${w}`;fs.writeFileSync(f+'.sh','');fs.mkdirSync(f,{recursive:true});fs.writeFileSync(f+'/ffmpeg',`#!/bin/bash\nif [[ " $* " == *comment=converted* && ${w==='aac'?'" $* " == *"-c:a:0 aac"*':'1 = 1'} ]]; then echo "[error] made to fail" >&2; exit 1; fi\nexec ${B}ffmpeg "$@"\n`,{mode:0o755});if(!fs.existsSync(f+'/ffprobe'))fs.symlinkSync(B+'ffprobe',f+'/ffprobe');return f+'/ffmpeg'};
test('the sound cannot be made: failed, not saved with AC3','plain.mkv',{ffmpeg:tool('aac')},(x)=>failed(x,/./));test('nothing can be made: failed','av1.mp4',{ffmpeg:tool('all')},(x)=>failed(x,/./));
if(!fs.existsSync(src+'damaged.mkv')){const b=fs.readFileSync(src+'plain.mkv');fs.writeFileSync(src+'damaged.mkv',b.subarray(0,2000))}test('a damaged file: failed','damaged.mkv',{},(x)=>failed(x,/./));
const half=(n,from)=>{if(!fs.existsSync(src+n)){const b=fs.readFileSync(src+from);fs.writeFileSync(src+n,b.subarray(0,Math.floor(b.length*0.5)))}return n};make('long.mkv',...pic(40),...snd(40),...x264,'-c:a','ac3',...EN);half('cut-off.mkv','long.mkv');
test('a download that was cut off','cut-off.mkv',{},(x)=>[...failed(x,/BROKEN.*says it is 40 seconds long, but its content is/),[x.enc===0,'it was encoded']]);
make('long-french.mkv',...pic(12),...snd(12),...snd(40,2),...x264,'-map','0','-map','1','-map','2','-c:a','ac3',...EN,'-metadata:s:a:1','language=fre');test('a longer track that is not wanted','long-french.mkv',{},(x)=>[...target(x),[x.s==='v h264 und,a aac eng',x.s]]);
// 5 Broken sources. A different length alone is no fault.
const cut=(d)=>['-af',`volume=0:enable='gt(t,${d})'`];
make('mute.mkv',...pic(12),...x264);make('silent.mkv',...pic(12),'-f','lavfi','-i','anullsrc=r=48000:cl=stereo:d=12',...x264,'-c:a','aac');
make('sound-on.mkv',...pic(12),...snd(30),...x264,'-c:a','aac',...EN);make('sound-on-6.mkv',...pic(12),...snd(18),...x264,'-c:a','aac',...EN);make('silence-on.mkv',...pic(12),...snd(40),...x264,...cut(11.5),'-c:a','aac',...EN);
make('bright-on.mkv',...pic(40),...snd(12),...x264,'-c:a','aac',...EN);make('dark-on.mkv',...pic(40),...snd(12),...x264,'-vf',"drawbox=c=black:t=fill:enable='gt(t,12)'",'-c:a','aac',...EN);
make('credits-on.mkv',...pic(40),...snd(12),...x264,'-vf',"drawbox=c=black:t=fill:enable='gt(t,12)',drawbox=x=200:y=100:w=240:h=30:c=white:t=fill:enable='gt(t,12)'",'-c:a','aac',...EN);
test('broken: no sound track','mute.mkv',{},(x)=>[...failed(x,/BROKEN.*no sound/),[x.enc===0,'it was encoded']]);test('broken: the sound is silent','silent.mkv',{},(x)=>[...failed(x,/BROKEN.*silent/),[x.enc===0,'it was encoded']]);
test('broken: sound one can hear goes on for 18 s','sound-on.mkv',{},(x)=>[...failed(x,/BROKEN.*18 seconds/),[x.enc===0,'it was encoded']]);
const list=(x)=>{const f=x.d+'/review/picture-without-sound.txt';return fs.existsSync(f)?fs.readFileSync(f,'utf8'):''};
for(const n of['sound-on-6.mkv','silence-on.mkv','dark-on.mkv','credits-on.mkv'])test('no fault: '+n,n,{},(x)=>[...target(x),[!list(x),'on the list: '+list(x)]]);
test('a bright picture goes on: converted, and on your list','bright-on.mkv',{},(x)=>[...target(x),[/A\/Film\.mp4.*28 seconds/.test(list(x)),'list: '+list(x)]]);
test('needs_sound switched off','mute.mkv',{set:{needs_sound:'off'}},(x)=>[[x.out==='done'&&/^v h264 und$/.test(x.s),x.out+x.s+x.rep]]);
for(const[n,w,film]of[['the picture',['-map','-0:a','-t','6'],'sound'],['the sound',['-map','-0:v','-t','6'],'picture']])test(`the encode itself lost the end of ${n}: refused`,'av1.mp4',{after:(s,args,r)=>{if(s!=='run')return;const f=r.outputFileObj._id;const[a,b]=n==='the picture'?['0:v','1:a']:['1:v','0:a'];F('-t','6','-i',f,'-i',f,'-map',a,'-map',b,'-c','copy','-metadata','comment='+MARK,f+'.x.mp4');fs.renameSync(f+'.x.mp4',f)}},(x)=>failed(x,/second/));
const gone=(x)=>{const f=x.d+'/review/broken-files.txt';return fs.existsSync(f)?fs.readFileSync(f,'utf8'):''};
test('broken: a video goes on the list','mute.mkv',{},(x)=>[...failed(x,/BROKEN/),[/^lib\/A\/Film\.mkv: the film has no sound\. It is a video, no app can search for a new one\n$/.test(gone(x)),'list: '+gone(x)]]);
test('broken: a test writes no list','mute.mkv',{set:{keep_original:'on'}},(x)=>[[!gone(x),'list: '+gone(x)]]);
// 5b Missing scenes: packets that are gone from the middle of the file, as after a damaged download. P and A: which seconds are gone from the picture and from the sound.
const lost=(n,from,P,A,...more)=>{if(fs.existsSync(src+n))return n;const f=(l,k)=>l.map(([a,b])=>`${k}(gte(t\\,${a})*lt(t\\,${b}))`).join('*')||'1';
 F('-i',src+from,'-map','0','-vf',`select='${f(P,"not")}'`,'-af',`aselect='${f(A,"not")}'`,'-fps_mode','passthrough',...x264,'-bf','2','-c:a',more[0]||'ac3',...EN,src+'x-'+n);fs.renameSync(src+'x-'+n,src+n);return n};
make('whole.mkv',...pic(60),...snd(60),...x264,'-c:a','ac3',...EN);make('whole-two.mkv',...pic(60),...snd(60),...snd(60,2),...x264,'-map','0','-map','1','-map','2','-c:a','ac3',...EN,'-metadata:s:a:1','language=ger');
lost('gone-12.mkv','whole.mkv',[[20,32]],[[20,32]]);lost('gone-12.mp4','whole.mkv',[[20,32]],[[20,32]],'aac');lost('gone-9.mkv','whole.mkv',[[20,29]],[[20,29]]);lost('gone-4x3.mkv','whole.mkv',[[5,8],[15,18],[25,28],[40,43]],[[5,8],[15,18],[25,28],[40,43]]);
lost('gone-picture.mkv','whole.mkv',[[20,35]],[]);lost('gone-sound.mkv','whole.mkv',[],[[20,35]]);lost('gone-apart.mkv','whole.mkv',[[10,25]],[[30,45]]);lost('gone-two.mkv','whole-two.mkv',[[20,32]],[[20,32]]);
// The real damage: whole pieces of the download are zeros. HOLE: from where to where, as parts of the file.
const zeros=(n,from,holes)=>{if(!fs.existsSync(src+n)){const b=fs.readFileSync(src+from);for(const[x,y]of holes)b.fill(0,Math.floor(b.length*x),Math.floor(b.length*y));fs.writeFileSync(src+n,b)}return n};
make('long2.mkv',...pic(120),...snd(120),...x264,'-c:a','ac3',...EN);make('long2.mp4',...pic(120),...snd(120),...x264,'-c:a','aac',...EN);
for(const e of['mkv','mp4']){zeros('zero-18.'+e,'long2.'+e,[[0.3,0.45]]);zeros('zero-2x9.'+e,'long2.'+e,[[0.2,0.275],[0.6,0.675]]);zeros('zero-4.'+e,'long2.'+e,[[0.4,0.433]]);
 for(const n of['zero-18.','zero-2x9.'])test('missing scenes: '+n+e,n+e,{},(x)=>[...failed(x,/BROKEN: (1[4-9]|2[0-3]) seconds of it are missing/),[x.enc===0,'it was encoded']]);
 test('no missing scenes: zero-4.'+e,'zero-4.'+e,{},(x)=>[[!/BROKEN/.test(x.rep),x.rep]])}
for(const[n,s]of[['gone-12.mkv',12],['gone-12.mp4',12],['gone-4x3.mkv',12],['gone-two.mkv',12]])test('missing scenes: '+n,n,{},(x)=>[...failed(x,new RegExp(`BROKEN: .*${s} seconds of it are missing`)),[x.enc===0,'it was encoded'],[/broken-files|Film/.test(gone(x)),'not on the list']]);
for(const n of['gone-9.mkv','gone-picture.mkv','gone-sound.mkv','gone-apart.mkv'])test('no missing scenes: '+n,n,{},(x)=>[[!/BROKEN/.test(x.rep),x.rep],[!gone(x),'on the list: '+gone(x)]]);
test('missing scenes: the limit is higher','gone-12.mkv',{set:{max_missing:'15'}},(x)=>[[!/BROKEN/.test(x.rep),x.rep]]);test('missing scenes: switched off','gone-12.mkv',{set:{max_missing:'off'}},(x)=>[[!/BROKEN/.test(x.rep),x.rep]]);
// 6 One picture, and one sound track for each language
const tracks=(n,langs,o=[],pictures=1)=>make(n,...pic(12),...pic(12,'320x180'),...langs.flatMap((l,i)=>snd(12,i+1)),...(pictures===2?['-map','1','-map','0']:['-map','0']),...langs.flatMap((l,i)=>['-map',String(i+2)]),...x264,'-c:a','ac3',...langs.flatMap((l,i)=>[`-metadata:s:a:${i}`,'language='+(l==='und'?'':l)]),...langs.flatMap((l,i)=>[`-disposition:a:${i}`,'0']),...o);
tracks('six.mkv',['eng','ger','eng','fre','spa','ger'],[],2);tracks('three-und.mkv',['und','und','und'],['-metadata:s:a:0','title=one','-metadata:s:a:1','title=two','-metadata:s:a:2','title=three']);tracks('eng-ger-und.mkv',['und','ger','eng']);tracks('eng-und.mkv',['und','eng']);tracks('foreign.mkv',['fre','ita','spa'],['-disposition:a:1','default']);
test('two pictures and six sound tracks','six.mkv',{},(x)=>[...target(x),[x.s==='v h264 und,a aac eng,a aac ger',x.s],[probe(x.a+'Film.mp4').ffProbeData.streams[0].width===640,'the small picture was kept']]);
for(const[n,s]of[['three-und.mkv','v h264 und,a aac und'],['eng-ger-und.mkv','v h264 und,a aac eng,a aac ger'],['eng-und.mkv','v h264 und,a aac eng,a aac und'],['foreign.mkv','v h264 und,a aac ita']])test('sound tracks '+n,n,{},(x)=>[...target(x),[x.s===s,x.s]]);
test('three without a mark: the first one','three-und.mkv',{},(x)=>[[/Track 1,/.test(x.L)&&!/Track [23],/.test(x.L),'not the first']]);
// 7 Subtitle files beside the film
const keep=['.en','.eng','.de','.deu','.ger','.en-US','.de_AT','.en.forced','.eng.sdh','.en.hi','.1.en','.EN','','.forced','.2','.German'],away=['.fr','.fre','.hi','.pt-BR','.zh','.1.zh','.spa.forced','.fil','.mk','.zh-Hans','.French'],other=['Film.No.2.srt','Film.No.2.fr.srt'];
const files=(d)=>fs.existsSync(d)?fs.readdirSync(d).filter(x=>/\.srt$/.test(x)).sort().join():'';const names=(l)=>l.map(x=>`Film${x}.srt`).sort().join();
const lay=(a)=>{for(const x of[...keep,...away])fs.writeFileSync(`${a}Film${x}.srt`,x);fs.writeFileSync(a+'Film 2.fr.srt','other film');fs.writeFileSync(a+'Film.No.2.mkv','another video');for(const x of other)fs.writeFileSync(a+x,'other film')};
make('marked-fine.mp4','-i',src+'good.mp4','-c','copy','-metadata','comment='+MARK);
const left=['Film 2.fr.srt',...other,...keep.map(y=>`Film${y}.srt`)].sort().join(),all=['Film 2.fr.srt',...other,...[...keep,...away].map(y=>`Film${y}.srt`)].sort().join();
for(const n of['plain.mkv','good.mp4','marked-fine.mp4'])test('subtitle files beside '+n,n,{before:lay},(x)=>[[files(x.a)===left,files(x.a)],[fs.readdirSync(x.d).sort().join().replace(',review','')==='lib','left over: '+fs.readdirSync(x.d)],[x.L.includes(away.length+' subtitle files in other languages are deleted'),x.L.slice(-300)]]);
for(const[t,n,o]of[['every language wanted','plain.mkv',{set:{subtitle_languages:'all'}}],['switched off','plain.mkv',{set:{other_subtitles:'keep'}}],['a broken film','mute.mkv',{}],['a film that cannot be made','av1.mp4',{ffmpeg:tool('all')}],['a damaged film','damaged.mkv',{}],['test mode','plain.mkv',{set:{keep_original:'on'}}],['test mode, fine already','good.mp4',{set:{keep_original:'on'}}],['test mode, made by this flow','marked-fine.mp4',{set:{keep_original:'on'}}]])test('subtitle files all stay: '+t,n,{before:lay,...o},(x)=>[[files(x.a)===all,files(x.a)]]);
test('subtitle files: a wrong value is refused','plain.mkv',{before:lay,set:{other_subtitles:'subtitles-other-languages'}},(x)=>[[x.out==='failed'&&files(x.a)===all,x.out+files(x.a)]]);
(async()=>{await Promise.all(Array.from({length:6},async()=>{while(todo.length)await todo.shift()()}));say(bad?`${bad} BAD of ${count}`:`ALL OK ${count}`)})();
