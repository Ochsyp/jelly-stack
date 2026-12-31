// Test 0: everything that needs neither ffmpeg nor Tdarr, so GitHub runs it with Node alone.   node 0-rules.cjs
const fs=require('fs'),path=require('path'),os=require('os'),{execFileSync}=require('child_process');const R=path.dirname(__dirname);
const {readAll,collect,SETTINGS,TUNING,FORMS}=require('../src/settings.js');const {languageCode}=require('../src/languages.js');const {choose}=require('../src/tracks.js');
const {misses,isOther,dropped}=require('../src/rule.js');const {planPicture,classOf}=require('../src/picture.js');const {planSound}=require('../src/sound.js');const {encoderArgs}=require('../src/encoders.js');const {MARK}=require('../src/film.js');
let all=0,bad=0;const is=(name,seen,want)=>{all++;const [a,b]=[JSON.stringify(seen),JSON.stringify(want)];if(a!==b){bad++;console.log(`BAD ${name}\n   >> ${a}\n   >> wanted ${b}`)}else console.log('ok  '+name)};
const error=(f)=>{try{f();return''}catch(e){return e.message}};const no=()=>{};
// Settings
is('every setting stands in one form, once',SETTINGS.map(s=>s.name).filter((n,i,l)=>l.indexOf(n)!==i||!FORMS[SETTINGS[i].form]),[]);
is('every default is allowed',error(()=>readAll({})),'');
const d=readAll({});is('harmless defaults',[d.sound_languages,d.subtitle_languages,d.other_subtitles,d.app,d.review_folder,d.result_folder,d.keep_original,d.redo],[['eng'],['eng','und'],'keep','none','','',false,false]);
for(const[n,v]of[['codec','h266'],['max_size','900p'],['max_key_gap','0'],['max_rate_1080p','8'],['sound_languages','klingonisch'],['sound_languages',','],['review_folder','Review'],['tries','2.5'],['check','fast'],['keep_original','perhaps'],['skip_film','docx'],['channel_order','6.1'],['review_tries','magic'],['app','plex'],['loudness','3']])
 is(`wrong value: ${n} = ${v}`,new RegExp(`Setting "${n}"`).test(error(()=>readAll({[n]:v}))),true);
is('two wrong values are named together',/"codec".*"tries"/.test(error(()=>readAll({codec:'x',tries:'9'}))),true);
is('an app needs its address and key',/"radarr_url" and "radarr_api_key" must be set/.test(error(()=>readAll({app:'radarr'}))),true);
is('an app with its address and key',error(()=>readAll({app:'radarr'},{radarr_url:'http://radarr:7878',radarr_api_key:'made-up'})),'');
is('spellings of a language',['en','ENG','English','de','ger','deu','German','fr','fre','fra'].map(languageCode).join(),'eng,eng,eng,ger,ger,ger,ger,fre,fre,fre');
const said=[];const args={inputs:{sound_languages:'fr'},userVariables:{library:{sound_languages:'de',loudness:' '},global:{sound_languages:'it',sound_codec:'opus'}},variables:{},jobLog:t=>said.push(t)};collect('setSound',args);
is('library before global before form',[args.variables.user.sound_languages,args.variables.user.sound_codec,args.variables.user.loudness],['de','opus','-16']);is('and the report says where from',said.filter(t=>/^sound_/.test(t)),['sound_languages = de, from the library variable','sound_codec = opus, from the global variable']);
for(const[from,text]of[[{userVariables:{library:{test_mode:'false'}}},/library variable "test_mode" has the name "keep_original" now/],[{userVariables:{global:{test_folder:'/x'}}},/global variable "test_folder" has the name "result_folder" now/]])is(`a name from before: ${JSON.stringify(from)}`,text.test(error(()=>collect('setSaving',{variables:{},jobLog:no,...from}))),true);
// Tracks
const a=(index,codec_name,channels,language,more={})=>({index,codec_type:'audio',codec_name,channels,sample_rate:'48000',disposition:{},...more,tags:{...(language?{language}:{}),...more.tags}});
const v={index:0,codec_type:'video',codec_name:'h264',profile:'High',level:40,width:1920,height:1080,pix_fmt:'yuv420p',avg_frame_rate:'25/1',field_order:'progressive',disposition:{},tags:{}};
const t=(index,codec_name,language,more={})=>({index,codec_type:'subtitle',codec_name,disposition:{},tags:{...(language?{language}:{}),...more}});
const pick=(set,...s)=>{const r=[];const c=choose([v,...s],readAll(set),no,x=>r.push(x));return[c.sound,c.subtitles,r]};const two={sound_languages:'eng, ger',subtitle_languages:'eng, ger, unmarked'};
is('one track for each language, most channels first',pick(two,a(1,'ac3',2,'ger'),a(2,'ac3',6,'ger'),a(3,'eac3',6,'eng'),a(4,'ac3',6,'fre'))[0],[3,2]);
is('the same channels: what loses nothing first',['flac','truehd','pcm_s24le','dts','eac3','opus','ac3'].map((c,i,l)=>pick({},...l.slice(i).reverse().map((x,k)=>a(k+1,x,6,'eng')))[0][0]),[7,6,5,4,3,2,1]);
is('commentary goes',pick({},a(1,'ac3',2,'eng',{tags:{title:'Commentary by the director'}}),a(2,'aac',2,'eng'))[0],[2]);
is('commentary alone stays',pick({},a(1,'ac3',2,'eng',{tags:{title:'Commentary by the director'}}))[0],[1]);
is('no wanted language: the first choice of the film stays, and it is said',(([s,,r])=>[s,/no sound in eng/.test(r.join())])(pick({},a(1,'ac3',2,'fre'),a(2,'ac3',2,'ita',{disposition:{default:1}}))),[[2],true]);
is('an unmarked track stays, and it is said',(([s,,r])=>[s,/no language mark/.test(r.join())])(pick({},a(1,'aac',2))),[[1],true]);
is('subtitles: wanted languages and unmarked ones',pick({},t(1,'subrip','eng'),t(2,'subrip','ger'),t(3,'subrip'),t(4,'subrip','fre'))[1],[1,3]);
is('files beside the film',['Film.fr.srt','Film.1.spa.forced.srt','Film.en.srt','Film.en.hi.srt','Film.hi.srt','Film.srt','Film.pt-BR.srt'].filter(n=>isOther(n,'Film',['eng','und'])),['Film.fr.srt','Film.1.spa.forced.srt','Film.hi.srt','Film.pt-BR.srt']);
is('only the last words name a language',['Film.No.Way.srt','Film.Is.It.You.srt','Film.The.Italian.Job.srt','Film.Italian.Job.2.srt','Film.Part.Two.srt','Film.Long.Version.fr.srt','Film.fr.2.srt','Film.fr.sdh.1.srt','Film.French (Canadian).srt','Film.No.en.srt'].filter(n=>isOther(n,'Film',['eng','und'])),['Film.Long.Version.fr.srt','Film.fr.2.srt','Film.fr.sdh.1.srt','Film.French (Canadian).srt']);
const go=(film,names)=>dropped(film,names,['eng','ger','und']);
is('another video with a longer name keeps its files',[
 go('Film.mp4',['Film.mp4','Film.No.2.mkv','Film.No.2.srt','Film.No.2.fr.srt','Film.no.srt','Film.no.2.srt','Film.fr.srt','Film.en.srt']),
 go('Film.No.2.mkv',['Film.mp4','Film.No.2.mkv','Film.No.2.srt','Film.No.2.fr.srt','Film.no.srt','Film.fr.srt']),
 go('Film.mp4',['Film.mp4','FILM.NO.2.MKV','Film.no.2.srt','Film.no.srt']),
 go('Film.mp4',['Film.mp4','Film.1.mkv','Film.2.mkv','Film.1.fr.srt','Film.2.fr.srt','Film.3.fr.srt']),
 go('Film.mp4',['Film.mp4','Film.2.ts','Film.2.fr.srt','Film.2.fr.sub','Film.10.fr.srt'])],
 [['Film.no.srt','Film.fr.srt'],['Film.No.2.fr.srt'],['Film.no.srt'],['Film.3.fr.srt'],['Film.10.fr.srt']]);
is('whatever ending the other video has',['mkv','MP4','rmvb','evo','wtv','m2v','f4v','mxf','rm','strm'].filter(e=>go('Film.mp4',['Film.mp4','Film.No.2.'+e,'Film.No.2.srt']).length),[]);
is('the film itself under its old ending is no other video',go('Film.mp4',['Film.mkv','Film.mp4','Film.fr.srt','Film.nfo','Film.fr.nfo']),['Film.fr.srt']);
// The rule, and what is fine already
const file=(p,s,f='mov,mp4,m4a,3gp,3g2,mj2')=>({path:p,format:{format_name:f},streams:s});const good=file('/a.mp4',[v,a(1,'aac',2,'eng')]);
is('fine already',misses(good,d),[]);is('no MP4',misses(file('/a.mkv',good.streams,'matroska,webm'),d),['it is no MP4']);is('no sound',misses(file('/a.mp4',[v]),d),['it has no sound']);
is('HEVC with HDR and AC3',misses(file('/a.mp4',[{...v,codec_name:'hevc',pix_fmt:'yuv420p10le',color_transfer:'smpte2084'},a(1,'ac3',6,'eng')]),d),['the picture is hevc','the picture has the pixels yuv420p10le','the colours are HDR','sound track 1 is ac3']);
is('the rule stands above the other settings',(s=>[s.codec,s.container,s.sound_codec,s.overruled.length])(readAll({codec:'hevc',container:'mkv',sound_codec:'keep'})),['h264','mp4','aac',3]);
// Picture
const plan=(x,m={},set={})=>{const p=planPicture({...v,...x},'/a.mkv',{gap:2,rate:4000,bytes:1,field:'progressive',...m},readAll(set),no,no);return[p.encode,p.reasons.join(),p.width,p.height]};
is('picture: copied',plan({}),[false,'',1920,1080]);is('picture: format',plan({codec_name:'hevc'}),[true,'format',1920,1080]);is('picture: 4K gets smaller',plan({width:3840,height:1600}),[true,'size',1920,800]);
is('picture: a long gap between key frames',plan({},{gap:12.1}),[true,'key frames',1920,1080]);is('picture: 12 seconds are allowed',plan({},{gap:12}),[false,'',1920,1080]);is('picture: too high a data rate',plan({},{rate:8001}),[true,'data rate',1920,1080]);
is('picture: interlaced, although the film says it is not',plan({},{field:'tt'}),[true,'interlaced',1920,1080]);is('picture: sizes',[[720,404],[720,576],[1280,534],[1920,1088],[2560,1080],[3840,1600],[7680,4320]].map(([w,h])=>classOf(w,h)).join(),'480p,576p,720p,1080p,1440p,4k,8k');
// Sound
const tone=(s,level,set={})=>{const[p]=planSound([s],[1],{1:{level}},readAll(set),'mp4',no,no);return[p.copy,p.channels,p.rate,p.filter.includes('volume=')?/volume=([-\d.]+)dB/.exec(p.filter)[1]:'']};
const aac=(n)=>a(1,'aac',n,'eng',{profile:'LC',bit_rate:'128000'});
is('sound: right already',tone(aac(2),-16.4),[true,2,0,'']);is('sound: too quiet',tone(aac(2),-24),[false,2,240,'8.00']);is('sound: 7.1 becomes 5.1',tone(a(1,'truehd',8,'eng'),-16),[false,6,576,'']);is('sound: raised by 20 dB at most',tone(aac(2),-50),[false,2,240,'20.00']);is('sound: silence is not raised',tone(aac(2),-91),[true,2,0,'']);
// Encoders: options that belong to one maker only
const line=(maker,codec)=>encoderArgs({maker},{codec,mode:{kind:'quality',most:8000},ten:false,fps:25,colours:{}},readAll({})).join(' ');
// Rockchip's quality mode knows no highest rate.
is('every maker and format has a command with a quality and a limit',Object.entries(TUNING).flatMap(([m,f])=>Object.keys(f).filter(c=>!/8000k/.test(line(m,c))||/undefined|null|NaN/.test(line(m,c))).map(c=>m+' '+c)),['rockchip h264','rockchip hevc']);
is('NVIDIA: look-ahead and B-frames fit together',(l=>Number(/-rc-lookahead (\d+)/.exec(l)[1])+Number(/-bf (\d+)/.exec(l)[1])<=31&&!/temporal/.test(l))(line('nvidia','h264')),true);
// What is built
const dir=fs.mkdtempSync(path.join(os.tmpdir(),'tdarr-flow-'));try{execFileSync(process.execPath,[R+'/build.mjs',dir]);const list=(x)=>fs.readdirSync(x,{recursive:true}).filter(f=>fs.statSync(path.join(x,f)).isFile()).sort();
 const here=[...list(R+'/blocks').map(f=>'blocks/'+f),'1-settings.json','2-convert.json'];is('the same files as src/ makes',here.sort(),list(dir));is('and the same content',here.filter(f=>!fs.readFileSync(path.join(R,f)).equals(fs.readFileSync(path.join(dir,f)))),[]);
 is('every block loads and describes itself',list(R+'/blocks').filter(f=>{const b=require(path.join(R,'blocks',f));const x=b.details();return!(x.name&&x.outputs.length&&typeof b.plugin==='function')}),[]);
}finally{fs.rmSync(dir,{recursive:true})}
is('the mark in a finished film',MARK,'converted by 2 - Convert, version 1');
console.log(bad?`${bad} BAD of ${all}`:'ALL OK '+all);process.exit(bad?1:0);
