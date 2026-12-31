// Test 1: one setting after the other on real conversions.   node 1-settings.cjs [part of a film's name or of a setting]
const fs=require('fs'),path=require('path');const{walk,S,B,say,R}=require('./walk.cjs');const{spawnSync,execFileSync}=require('child_process');
const {SETTINGS,TUNING,readAll}=require(R+'/src/settings.js');const E=require(R+'/src/encoders.js');const {isLossless}=require(R+'/src/sound.js');const {languageCode}=require(R+'/src/languages.js');const {classOf}=require(R+'/src/picture.js');
const only=process.argv[2];const dir=S+'/n1';fs.rmSync(dir,{recursive:true,force:true});fs.mkdirSync(dir);
const sum=(p)=>p.streams.map(s=>[s.codec_type[0],s.codec_name,s.tags&&s.tags.language||'und',s.channels||'',Object.keys(s.disposition||{}).filter(k=>s.disposition[k]&&['default','forced','hearing_impaired','comment'].includes(k)).join('+')].filter(Boolean).join(' '));
let n=0;const T=[];const has=(l,x)=>l.join(' | ').includes(x);
// add(film, settings, (o)=>[[good, text]], options)
const add=(film,set,check,o={})=>T.push({film,set,check,o});
const film=async({film:f,set,check,o})=>{const d=`${dir}/${n++}`;fs.mkdirSync(d+'/lib/A Film',{recursive:true});for(const k of['review','test','subs'])if(JSON.stringify(set).includes('DIR/'+k))fs.mkdirSync(d+'/'+k);const t=d+'/lib/A Film/'+(o.name||f);fs.copyFileSync(S+'/h/src/'+f,t);if(o.before)o.before(t,d);
  const st=fs.statSync(t);const real=Object.fromEntries(Object.entries(set).map(([k,v])=>[k,String(v).replace('DIR',d)]));
  const r=await walk(t,{gpu:o.gpu,set:real,library:d+'/lib',ffmpeg:o.ffmpeg,global:o.global,onStep:o.onStep,after:o.after,mkv:o.mkv,breakAt:o.breakAt});
  const p=r.file.ffProbeData;const run=r.runs[r.runs.length-1]||[];const L=r.logs.join('\n');
  const list=(x)=>fs.existsSync(x)?fs.readdirSync(x,{recursive:true}).filter(y=>fs.statSync(x+'/'+y).isFile()).sort():[];
  const same=fs.existsSync(t)&&fs.statSync(t).mtimeMs===st.mtimeMs&&fs.statSync(t).size===st.size;
  const x={r,p,v:p.streams.find(s=>s.codec_type==='video')||{},a:p.streams.filter(s=>s.codec_type==='audio'),s:p.streams.filter(s=>s.codec_type==='subtitle'),list:sum(p),snd:sum(p).filter(s=>s[0]==='a').map(s=>s.slice(2)),sub:sum(p).filter(s=>s[0]==='s').map(s=>s.slice(2)),
    run:run.join(' '),runs:r.runs.map(q=>q.join(' ')),L,rep:r.reports.join(' | '),out:r.outcome,files:list(path.dirname(t)),other:(k)=>list(d+'/'+k),same,d,t,why:(/The picture is encoded, because of: (.*)/.exec(L)||['',''])[1]};
  return[...check(x),...(o.out===null?[]:[[x.out===(o.out||'done'),`ended ${x.out}: ${(r.error||{}).message||''}`]])].filter(([g])=>!g).map(([,w])=>w)};
const v=(o)=>`${o.v.codec_name} ${o.v.width}x${o.v.height} ${o.v.avg_frame_rate}`;
const fps=(o)=>eval(o.v.avg_frame_rate);

// 1 - Input
add('fits.mp4',{},o=>[[/fits.mp4 cannot be read: Permission denied/.test(o.rep),o.rep]],{out:'failed',before:(t)=>fs.chmodSync(t,0)});
add('fits.mp4',{},o=>[[o.r.visited.join()==='in,bad',o.r.visited.join()]],{out:'failed',breakAt:'in'});
add('n8k.mkv',{},o=>[[o.rep.includes('refused')&&/only [\d.]+ percent/.test(o.L),'text'],[o.same,'original touched']],{out:'failed'});
add('n8k.mkv',{min_file_size:'off'},o=>[[o.v.height===1080,v(o)]]);
add('n1440.mkv',{max_file_size:'5',always_mp4:'off'},o=>[[/has \d+ percent of the original's size/.test(o.L),'text'],[o.same,'touched']],{out:'failed'});
add('ndamaged.ts',{max_length:'off'},o=>[[o.files.join()==='ndamaged.mp4','files']]);
add('interlaced.mkv',{deinterlace:'same frame rate'},o=>[[fps(o)===12.5&&o.v.field_order==='progressive'&&o.run.includes('send_frame'),v(o)]]);
add('interlaced.mkv',{deinterlace:'off',max_key_gap:'off'},o=>[[!o.why&&o.v.field_order==='tt',o.why+o.v.field_order]]);
add('tv.ts',{extra_input:'-probesize 1000000 -analyzeduration 5000000',extra_output:'-max_muxing_queue_size 999 -metadata "x=a b"'},o=>[[/-fflags \+genpts -probesize 1000000 -analyzeduration 5000000 -i /.test(o.run),'before the film'],[/-max_muxing_queue_size 999 -metadata x=a b \S*$/.test(o.run)||/-metadata x=a b/.test(o.run),'behind it']]);
add('goodmkv.mkv',{},o=>[[o.run.includes('-max_muxing_queue_size 9999'),'default']]);
add('big.mkv',{live_size_limit:'321',live_size_wait:'7',quality_processor_h264:30},o=>[[(/"?thresholdPerc"?:? ?321/.test(o.L)||o.d.w==='321 7'),JSON.stringify(o.d.w)]],{onStep:(k,args)=>{if(k==='watch')args.jobLog('thresholdPerc: '+args.inputs.thresholdPerc+' '+args.inputs.checkDelaySeconds)}});
add('nmany.mkv',{},o=>[[o.snd.join()==='aac eng 6 default,aac ger 6',o.snd.join()]]);
add('nmany.mkv',{sound_languages:'zh, spanish, de',sound_unmarked:'remove'},o=>[[o.snd.join()==='aac chi 2 default,aac spa 2,aac ger 6',o.snd.join()]]);
add('nmany.mkv',{channel_order:'fewest first',sound_unmarked:'remove'},o=>[[o.snd.join()==='aac eng 2 default,aac ger 2',o.snd.join()],[/Track 3, eng sound, flac/.test(o.L),'codec order']]);
add('nmany.mkv',{channel_order:'stereo, 5.1',codec_order:'ac3, flac',sound_tracks:'only the best one'},o=>[[o.snd.join()==='aac eng 2 default',o.snd.join()]]);
add('fits.mp4',{picture:'always'},o=>[[/-preset:v:0 p7 -rc vbr -cq:v:0 25/.test(o.run)||/-rc vbr/.test(o.run),'rate'],...['-bf:v:0 4','-spatial-aq 1','-rc-lookahead 27','-forced-idr 1','-g:v:0 50'].map(x=>[o.run.includes(x),x+' missing'])],{gpu:true});
add('fits.mp4',{picture:'always',own_rate_factor:'off'},o=>[[/libx264 .*-preset:v:0 medium -crf:v:0 20 -maxrate:v:0 8000k -bufsize:v:0 16000k -x264-params rc-lookahead=32/.test(o.run),o.run.slice(0,400)]]);
add('hdr10.mkv',{},o=>[[o.why.includes('HDR')&&o.v.color_transfer!=='smpte2084','HDR in an MKV not seen']]);

// 2 - Prep
const mk=[];
add('goodmkv.mkv',{container:'mkv',loudness:'-20'},o=>[[/Track statistics written/.test(o.L),'not written'],[o.files.join()==='goodmkv.mkv','files']]);
add('goodmkv.mkv',{container:'mkv',mkv_statistics:'off',loudness:'-20'},o=>[[!/Track statistics/.test(o.L),'written']]);
add('goodmkv.mkv',{container:'mkv',loudness:'-20'},o=>[[/statistics could not be written/.test(o.rep),'not said']],{mkv:'/none/mkvpropedit'});
add('ntwice.mkv',{},o=>[[o.list.filter(x=>x[0]==='v').length===1,'pictures']]);
add('ntwice.mkv',{remove_duplicates:'off'},o=>[[o.list.filter(x=>x[0]==='v').length===1,o.list.join()],[/2 pictures. Only the largest stays/.test(o.rep),o.rep]]);
add('ntwicesound.mkv',{sound_tracks:'all'},o=>[[o.a.length===1,'sound']]);
add('ntwicesound.mkv',{sound_tracks:'all',remove_duplicates:'off'},o=>[[o.a.length===2,'sound']]);
add('allsubs.mkv',{subtitles:'files beside the film',picture_subtitles:'file beside the film'},o=>[[o.files.join()==='allsubs.eng.sdh.srt,allsubs.eng.sup,allsubs.ger.forced.srt,allsubs.ger.srt,allsubs.mp4',o.files.join()],[!o.s.length,'still inside'],[fs.existsSync(o.d+'/lib/A Film/allsubs.ger.srt')&&!/[{\\]|Dialogue/.test(fs.readFileSync(o.d+'/lib/A Film/allsubs.ger.srt','utf8')),'styled text']]);
add('allsubs.mkv',{subtitles:'files beside the film',subtitle_folder:'DIR/subs'},o=>[[o.other('subs').join()==='A Film/allsubs.eng.sdh.srt,A Film/allsubs.ger.forced.srt,A Film/allsubs.ger.srt',o.other('subs').join()],[o.files.join()==='allsubs.mp4',o.files.join()],[/made of pictures/.test(o.rep),'not reported']]);
add('allsubs.mkv',{subtitle_languages:'ger'},o=>[[o.sub.join()==='mov_text ger,mov_text ger forced',o.sub.join()]]);
add('allsubs.mkv',{subtitle_sdh:'remove'},o=>[[o.sub.length===2,o.sub.join()]]);
add('nlang.mkv',{subtitle_languages:'all'},o=>[[o.sub.join()==='mov_text fre'||o.sub.join()==='mov_text fra',o.sub.join()]]);
add('ncover.mkv',{},o=>[[!o.list.some(x=>x.includes('mjpeg')),'cover there']]);
add('ncover.mkv',{remove_covers:'off'},o=>[[o.p.streams.some(s=>s.codec_name==='mjpeg'&&s.disposition.attached_pic),'cover gone']]);
add('ncover.mp4',{remove_covers:'off',container:'mkv'},o=>[[o.p.streams.some(s=>s.codec_name==='mjpeg'&&s.disposition.attached_pic),'cover gone '+o.list]]);
add('ntitles.mkv',{},o=>[[!(o.p.format.tags.title)&&!(o.v.tags||{}).title&&!/A\.Film/.test(JSON.stringify(o.p.streams)),'titles']]);
add('ntitles.mkv',{clean_titles:'off',container:'mkv'},o=>[[/A\.Film/.test(o.p.format.tags.title)&&/Release/.test(o.v.tags.title)&&/A\.Film/.test(o.a[0].tags.title),'titles gone']]);
add('nolang.mkv',{},o=>[[/Erste/.test(JSON.stringify(o.a[0].tags))&&o.a.length===1,'short titles must stay']]);
add('nfonts.mkv',{container:'mkv'},o=>[[o.p.streams.some(s=>s.codec_type==='attachment')&&o.sub[0]==='ass eng',o.list.join()]]);
add('nfonts.mkv',{container:'mkv',keep_fonts:'off'},o=>[[!o.p.streams.some(s=>s.codec_type==='attachment'),o.list.join()]]);
add('veryold.avi',{skip_film:'hevc, avi'},o=>[[o.same&&/skip_film has avi/.test(o.L),'touched']],{out:'same'});
add('twolang.mkv',{skip_film:'hevc, avi'},o=>[[o.files.join()==='twolang.mp4','files']]);
add('allsubs.mkv',{subtitles:'remove'},o=>[[!o.s.length&&o.files.length===1,o.list.join()]]);
add('ncover.mkv',{remove_covers:'off'},o=>[[/cover breaks the film/.test(o.rep),o.rep],[o.p.streams.filter(s=>s.codec_type!=='data').length===2,o.list.join()],[o.out==='done','not saved']],{ffmpeg:'badcover'});

// 3 - Audio
add('nmany.mkv',{sound_tracks:'all'},o=>[[o.a.length===7,o.snd.join()]]);
add('nmany.mkv',{sound_tracks:'all',sound_commentary:'keep'},o=>[[o.a.length===8&&/comment/.test(o.snd[7]),o.snd.join()]]);
add('nmany.mkv',{sound_tracks:'all with the most channels'},o=>[[o.snd.join()==='aac eng 6 default,aac ger 6',o.snd.join()]]);
add('nmany.mkv',{sound_codec:'keep'},o=>[[o.snd.join()==='ac3 eng 6 default,ac3 ger 6',o.snd.join()],[!/-c:a:\d (aac|ac3)/.test(o.run),'converted']]);
add('s71.mkv',{sound_channels:'7.1'},o=>[[o.snd[0]==='aac eng 8 default'&&/-b:a:0 768k/.test(o.run),o.snd.join()+o.run]]);
add('s71.mkv',{},o=>[[o.snd[0]==='aac eng 6 default'&&/-b:a:0 576k/.test(o.run),o.snd.join()]]);
add('pgs.mkv',{},o=>[[/-b:a:0 240k/.test(o.run)&&o.a[0].channels===1,'mono']]);
add('nmany.mkv',{sound_rate:'64k',sound_channels:'stereo'},o=>[[/-b:a:0 128k/.test(o.run)&&o.a.every(s=>s.channels===2),o.run]]);
add('nmany.mkv',{convert_sound:'only lossless',channel_order:'fewest first',sound_unmarked:'remove'},o=>[[o.snd.join()==='aac eng 2 default,ac3 ger 2',o.snd.join()]]);
add('nmany.mkv',{convert_sound:'above the limit',sound_limit:'80k',sound_unmarked:'remove',channel_order:'stereo, 5.1',codec_order:'ac3'},o=>[[o.snd.join()==='aac eng 2 default,aac ger 2',o.snd.join()]]);
add('nmany.mkv',{convert_sound:'above the limit',sound_limit:'100k',sound_unmarked:'remove',channel_order:'stereo, 5.1',codec_order:'ac3'},o=>[[o.snd.join()==='aac eng 2 default,ac3 ger 2',o.snd.join()]]);
add('goodmkv.mkv',{loudness:'off'},o=>[[/-c:a:0 copy/.test(o.run),o.run]]);
for(const [c,x] of [['opus','libopus'],['ac3','ac3'],['eac3','eac3']])add('s71.mkv',{sound_codec:c,sound_channels:'7.1'},o=>[[o.a[0].codec_name===c&&o.a[0].channels===(c==='opus'?8:6),o.snd.join()],[c!=='opus'||/-mapping_family:a:0 1/.test(o.run),'mapping']]);
add('twolang.mkv',{loudness_mode:'each scene',loudness_range:'9'},o=>[[/loudnorm=I=-16:TP=-1.5:LRA=9/.test(o.run),o.run]]);
add('nosound.mkv',{review_folder:'DIR/review',needs_sound:'off'},o=>[[/no sound that can be heard/.test(o.rep),o.rep],[!o.r.visited.includes('wait'),'waiting']]);
add('silent.mkv',{needs_sound:'off'},o=>[[/no sound that can be heard/.test(o.rep),o.rep]]);
add('quiet.mkv',{max_boost:'60',loudness_peak:'-3'},o=>[[!/stays quiet:/.test(o.rep)&&/limit=0.7079/.test(o.run),o.rep]]);

// 4 - Video
add('old.mkv',{picture:'never',container:'mkv'},o=>[[o.v.codec_name==='mpeg2video'&&o.a[0].codec_name==='aac',v(o)]]);
add('nvp9.webm',{picture:'never'},o=>[[o.v.codec_name==='vp9'&&o.files.join()==='nvp9.mp4',v(o)]]);
add('hdr10.mkv',{skip_picture:'hevc'},o=>[[o.v.codec_name==='hevc'&&o.a[0].codec_name==='aac'&&o.v.codec_tag_string==='hvc1',v(o)+o.v.codec_tag_string]]);
add('veryold.avi',{skip_picture:'avi'},o=>[[o.v.codec_name==='mpeg4',v(o)]]);
add('fits.mp4',{codec:'hevc',quality_processor_hevc:35},o=>[[o.v.codec_name==='hevc'&&o.why==='format',o.why]]);
add('gaps.mkv',{max_key_gap:'off'},o=>[[!o.why,o.why]]);
add('fits.mp4',{max_key_gap:'1',key_frame_every:'0.5'},o=>[[o.why==='key frames'&&/-g:v:0 13|-g:v:0 12/.test(o.run)&&/at most 0\.[5-9] s between/.test(o.L),o.why+o.L.match(/at most .*frames/)]]);
add('big.mkv',{aim:'fixed data rate',rate_1080p:'3000k'},o=>[[/-b:v:0 3000k -maxrate:v:0 6000k -bufsize:v:0 12000k/.test(o.run),o.run]]);
add('n4khdr.mkv',{aim:'fixed data rate',max_size:'off',codec:'hevc',hdr:'keep HDR',rate_4k_hdr:'9000k',peak_factor:'1.5',buffer_factor:'3'},o=>[[/-b:v:0 9000k -maxrate:v:0 13500k -bufsize:v:0 27000k/.test(o.run),o.run],[o.v.width===3840&&o.v.color_transfer==='smpte2084'&&/10/.test(o.v.pix_fmt),v(o)]]);
add('n1440.mkv',{max_size:'4k',own_rate_factor:'off'},o=>[[o.v.height===1440&&/-maxrate:v:0 9000k/.test(o.run),v(o)+o.run]]);
add('big.mkv',{max_size:'720p'},o=>[[o.v.height===720,v(o)]]);
add('old.mkv',{aim:'fixed data rate',rate_576p:'9000k'},o=>[[/-crf/.test(o.run),o.run]]);
add('old.mkv',{aim:'fixed data rate',rate_576p:'9000k',below_rate:'leave the picture alone'},o=>[[o.v.codec_name==='mpeg2video'&&o.out==='done',v(o)]]);
add('n5m.mkv',{aim:'fixed data rate',rate_1080p:'3000k',rate_limit:'300'},o=>[[!o.why,o.why]]);
add('n5m.mkv',{aim:'fixed data rate',rate_1080p:'3000k',rate_limit:'115'},o=>[[o.why==='data rate',o.why]]);
add('fits.mp4',{picture:'always',encoder:'nvidia',encoder_fallback:'error'},o=>[[/needs a GPU worker/.test(o.L)&&o.same,'text']],{out:'failed'});
add('fits.mp4',{picture:'always',encoder:'intel'},o=>[[/encoder intel does not work here, the processor was used/.test(o.rep),o.rep]],{gpu:true});
add('fits.mp4',{picture:'always',encoder:'processor'},o=>[[/libx264/.test(o.run),o.run]],{gpu:true});
add('hdr10.mkv',{hdr:'leave the picture alone'},o=>[[o.v.codec_name==='hevc'&&o.v.color_transfer==='smpte2084',v(o)]]);
add('hdr10.mkv',{codec:'hevc',hdr:'keep HDR',picture:'always'},o=>[[/10/.test(o.v.pix_fmt)&&o.v.color_transfer==='smpte2084'&&o.v.color_primaries==='bt2020',v(o)+o.v.color_transfer]]);
add('nvp9.webm',{container:'as the source'},o=>[[o.files.join()==='nvp9.mkv',o.files.join()]]);
add('tv.ts',{container:'as the source'},o=>[[o.files.join()==='tv.mkv',o.files.join()]]);
add('n8k.mkv',{above_4k:'keep the size',min_file_size:'off'},o=>[[o.v.width===7680&&/-maxrate:v:0 60000k/.test(o.run),v(o)+o.run]]);
add('uhdihdr.mkv',{},o=>[[(o.run.match(/-filter:v/g)||[]).length===1&&/bwdif.*scale.*tonemapx/.test(o.run),o.run]]);
add('fits.mp4',{picture:'always',extra_filter:'hflip'},o=>[[/hflip,format=yuv420p/.test(o.run),o.run]]);
add('n5m.mkv',{hardware_decoding:'on',picture:'always'},o=>[[/-hwaccel cuda/.test(o.run),o.run]],{gpu:true});
add('n5m.mkv',{picture:'always',own_rate_factor:'1.1'},o=>{const b=Number((/-b:v:0 (\d+)k/.exec(o.run)||[])[1]),m=Number((/data rate of the picture: (\d+)/.exec(o.L)||[])[1]);return[[Math.abs(b-m*1.1)<2,b+' '+m]]});

// 5 - Save
add('ndamaged.ts',{review_folder:'DIR/review'},o=>[[!o.r.visited.includes('wait'),'waiting'],[/BROKEN: it says it is 12 seconds long, but its content is 28/.test(o.rep),o.rep],[o.files.join()==='ndamaged.ts',o.files.join()]],{out:'failed'});
add('n8k.mkv',{review_folder:'DIR/review'},o=>[[/MOVED .*review\/A Film\/n8k\/n8k.mp4/.test(o.L),'place']],{after:(k,args,r)=>{if(k==='move')args.jobLog('MOVED '+r.outputFileObj._id)}});
add('allsubs.mkv',{review_folder:'DIR/review',subtitles:'files beside the film',min_file_size:'99.9',container:'mkv',loudness:'off',sound_rate:'32k'},o=>[[o.other('review').length===0,'left in review '+o.other('review')],[o.files.length===4,o.files.join()]]);
add('goodmkv.mkv',{check:'quick'},o=>[[/three places/.test(o.L),'quick']]);
add('goodmkv.mkv',{keep_date:'off'},o=>[[Date.now()-fs.statSync(o.d+'/lib/A Film/goodmkv.mp4').mtimeMs<120000,'old date']],{before:(t)=>fs.utimesSync(t,1e9,1e9)});
add('goodmkv.mkv',{},o=>[[Math.abs(fs.statSync(o.d+'/lib/A Film/goodmkv.mp4').mtimeMs/1000-1e9)<3,'date']],{before:(t)=>fs.utimesSync(t,1e9,1e9)});
add('allsubs.mkv',{keep_original:'on',subtitles:'files beside the film'},o=>[[o.same&&o.files.join()==='allsubs.mkv',o.files.join()]],{out:'hand'});
add('allsubs.mkv',{keep_original:'on',result_folder:'DIR/test',subtitles:'files beside the film'},o=>[[o.same&&o.files.join()==='allsubs.mkv',o.files.join()],[o.other('test').join()==='A Film/allsubs/allsubs.eng.sdh.srt,A Film/allsubs/allsubs.ger.forced.srt,A Film/allsubs/allsubs.ger.srt,A Film/allsubs/allsubs.mp4',o.other('test').join()]],{out:'hand'});
add('goodmkv.mkv',{},o=>[[o.same,'touched'],[/GIVEN UP/.test(o.L),'no end']],{out:'failed',breakAt:'replace'});

add('goodmkv.mkv',{},o=>[[o.files.join()==='goodmkv.de.srt,goodmkv.en.srt,goodmkv.mp4',o.files.join()],[fs.readFileSync(o.d+'/lib/A Film/goodmkv.en.srt','utf8')==='mine','content']],{before:(t)=>{fs.writeFileSync(t.replace('.mkv','.en.srt'),'mine');fs.writeFileSync(t.replace('.mkv','.de.srt'),'meins')}});
add('goodmkv.mkv',{},o=>[[o.same,'touched'],[/is there already, beside/.test(o.L),'text']],{out:'failed',before:(t)=>fs.writeFileSync(t.replace('.mkv','.mp4'),'x')});
add('goodmkv.mkv',{redo:'on',picture:'always'},o=>[[o.why==='set to always',o.why]]);
add('goodmkv.mkv',{codec:'h265',crf:3,max_size:'big'},o=>[[/Setting "codec" is "h265". It may be: h264, hevc, av1/.test(o.L)&&/Setting "max_size"/.test(o.L),'text'],[o.same,'touched']],{out:'failed'});
add('allsubs.mkv',{container:'mkv'},o=>[[o.sub.join()==='subrip eng hearing_impaired,ass ger,hdmv_pgs_subtitle eng,subrip ger forced',o.sub.join()]]);
add('ntitles.mkv',{},o=>[[o.p.chapters.length===2,'chapters']]);
add('ncover.mkv',{remove_covers:'off',container:'mkv'},o=>[[o.p.streams.some(s=>s.codec_name==='mjpeg'&&s.disposition.attached_pic),'cover gone '+o.list]]);
add('goodmkv.mkv',{},o=>[[/-c:v:0 copy/.test(o.run),o.run]]);
add('wide.mkv',{},o=>[[/wide colours/.test(o.why)&&o.v.color_primaries!=='bt2020',o.why]]);

// What needs no film
const F=B+'ffmpeg';
const unit=[['every maker and format: ffmpeg knows each option',()=>{const bad=[];
  for(const [m,fs_] of Object.entries(TUNING))for(const f of Object.keys(fs_))for(const mode of [{kind:'quality',most:8000},{kind:'quality',most:null},{kind:'rate',rate:3000,peak:6000,buffer:12000}])for(const keepHdr of f==='h264'?[false]:[false,true]){
   const set=readAll({});const plan={codec:f,mode,ten:keepHdr,keepHdr,fps:25,width:1280,height:720,colours:{}};const a=E.encoderArgs({maker:m},plan,set);
   if(['apple','rockchip'].includes(m)){if(!a.includes('-c')&&!a[0].endsWith(m==='apple'?'videotoolbox':'rkmpp'))bad.push(m);continue}
   const r=spawnSync(F,['-hide_banner','-loglevel','level+info','-f','lavfi','-i','testsrc2=s=1280x720:r=25:d=1','-vf',E.lastFilters(m,keepHdr).filter(x=>x!=='hwupload').join(','),'-c:v',...a,'-f','null','-']);const t=r.stderr.toString();
   if(r.status===0)continue;const known=/Unrecognized option|Option not found|Error setting option|Error parsing|Invalid value|Unable to parse|not been used|matches no|Undefined constant/.exec(t);if(known||['nvidia','processor'].includes(m)&&!(m==='nvidia'&&f==='av1'))bad.push(`${m} ${f}: ${t.split('\n').filter(l=>/error|fatal/.test(l)).slice(0,2).join(' ')}`)}
  return bad}],
 ['spellings of languages',()=>Object.entries({en:'eng',eng:'eng',English:'eng','en-US':'eng',de:'ger',deu:'ger',ger:'ger',German:'ger',fr:'fre',fre:'fre',fra:'fre',zh:'chi',chi:'chi',zho:'chi',nl:'dut',dut:'dut',nld:'dut',un:'und',und:'und','':'und'}).filter(([a,b])=>languageCode(a)!==b).map(([a])=>a+' -> '+languageCode(a))],
 ['lossless formats',()=>[...['flac','truehd','pcm_s16le','pcm_s24le','alac','mlp','wavpack','ape','tta','wmalossless'].filter(c=>!isLossless({codec_name:c})),...['aac','ac3','eac3','wmav1','wmav2','pcm_alaw','pcm_mulaw','dts','opus'].filter(c=>isLossless({codec_name:c})),...(isLossless({codec_name:'dts',profile:'DTS-HD MA'})?[]:['dts ma'])]],
 ['classes of sizes',()=>Object.entries({'1920x800':'1080p','854x480':'480p','720x576':'576p','1280x720':'720p','1920x1088':'1080p','2560x1440':'1440p','3840x1600':'4k','4096x2160':'4k','7680x4320':'8k','720x1280':'720p','640x360':'480p'}).filter(([s,c])=>classOf(...s.split('x').map(Number))!==c).map(([s,c])=>`${s}: ${classOf(...s.split('x').map(Number))} not ${c}`)],
 ['every setting has one place, a label and a default that is allowed',()=>{const d=SETTINGS.map(s=>s.name);readAll({});return d.filter((x,i)=>d.indexOf(x)!==i).concat(SETTINGS.filter(s=>!s.label||!s.form).map(s=>s.name))}]];
(async()=>{let bad=0;
 // An ffmpeg that cannot write covers, as with a damaged one.
 const fake=S+'/fake-n1';fs.mkdirSync(fake,{recursive:true});fs.writeFileSync(fake+'/ffmpeg',`#!/bin/bash\ncase " $* " in *attached_pic*) echo "[error] Could not write header: bad cover" >&2; exit 1;; esac\nexec ${F} "$@"\n`,{mode:0o755});fs.rmSync(fake+'/ffprobe',{force:true});fs.symlinkSync(B+'ffprobe',fake+'/ffprobe');
 for(const [name,f] of unit.filter(u=>!only||u[0].includes(only))){let e;try{e=f()}catch(x){e=[x.stack]}bad+=e.length;say(`${e.length?'BAD':'ok '} ${name}${e.length?'\n   >> '+e.join('\n   >> '):''}`)}
 const todo=T.filter(t=>(!only||t.film.includes(only)||JSON.stringify(t.set).includes(only))&&!(process.env.NO_CARD&&t.o.gpu));if(process.env.NO_CARD)say('left out, they need the card: '+T.filter(t=>t.o.gpu).length);const count=todo.length;
 const w=async()=>{while(todo.length){const t=todo.shift();if(t.o.ffmpeg==='badcover')t.o.ffmpeg=fake+'/ffmpeg';let e;try{e=await film(t)}catch(x){e=[x.stack]}bad+=e.length;say(`${e.length?'BAD':'ok '} ${t.film} ${JSON.stringify(t.set)}${e.length?'\n   >> '+e.map(x=>String(x).slice(0,700)).join('\n   >> '):''}`)}};
 await Promise.all(Array.from({length:6},w));
 say(bad?bad+' BAD':'ALL OK '+count)})();
