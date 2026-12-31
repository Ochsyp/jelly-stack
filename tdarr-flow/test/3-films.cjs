// Test 3: every film through both flows, with two wanted languages, on the processor or the card. Every result is looked at from outside.
//   node 3-films.cjs cpu|gpu [part of a name] ['{"setting":"value"}']
const fs=require('fs'),path=require('path');const{walk,probe,S,B,say}=require('./walk.cjs');const{execFileSync,spawnSync}=require('child_process');
const gpu=process.argv[2]==='gpu',set=JSON.parse(process.argv[4]||'{}');const dir=S+'/n3'+(gpu?'g':'c');fs.rmSync(dir,{recursive:true,force:true});fs.mkdirSync(dir);
// a: sound, s: subtitles, why: reasons for encoding ('' = copied), rep: must be reported, none: the film stays untouched, wh: size, fps
const C={"It's a \"test\" [x], 100% & more.mkv":{a:'eng1,ger6',s:2,why:'format',ch:2},'twolang.mkv':{a:'eng2',s:0,why:''},
 'pgs.mkv':{a:'jpn1',s:0,why:'',rep:'no sound in eng or ger.*made of pictures'},'s71.mkv':{a:'eng6',why:''},'fits.mp4':{a:'eng2',why:'',none:1},'longgap.mp4':{a:'und2',why:'key frames'},
 'gaps.mkv':{a:'und2',why:'key frames',rep:'no language mark'},'silent.mkv':{set:{needs_sound:'off'},a:'eng2',why:'',rep:'silent'},'nosound.mkv':{set:{needs_sound:'off'},a:'',why:'',rep:'no sound'},
 'quiet.mkv':{a:'ger2',why:'',rep:'stays quiet'},'big.mkv':{a:'eng2',why:'data rate'},'old.mkv':{a:'ger2',why:'format, interlaced',fps:2},
 'pq8.mkv':{a:'und2',why:'HDR'},'wide.mkv':{a:'und2',why:'format, colour depth, wide colours'},'uhd.mkv':{a:'eng6',why:'level, size, data rate',wh:'1920x800'},
 'veryold.avi':{a:'und2',why:'format'},'vfr.mkv':{a:'eng2',why:''},'hdr10.mkv':{a:'eng6',why:'format, colour depth, HDR'},'hlg.mkv':{a:'eng6',why:'format, colour depth, HDR'},
 'goodmkv.mkv':{a:'eng2',why:'',rep:''},'interlaced.mkv':{a:'ger2',why:'interlaced, key frames',fps:2},'uhdihdr.mkv':{a:'eng6',why:'colour depth, profile, level, size, HDR, interlaced, data rate',wh:'1920x1080',fps:2},
 'odd.mkv':{a:'eng6,ger2',why:''},'nolang.mkv':{a:'und2',why:'',rep:'2 sound tracks have no language mark, only the first stays'},'allsubs.mkv':{a:'eng2',s:3,why:'',rep:'made of pictures'},'tv.ts':{a:'eng2',why:''},
 'n1440.mkv':{a:'eng2',why:'level, size, data rate',wh:'1920x1080'},'n4khdr.mkv':{a:'eng6',why:'format, colour depth, size, HDR',wh:'1920x1080'},'nav1.mkv':{a:'eng2',why:'format'},'nvp9.webm':{a:'eng2',why:'format'},
 'n8k.mkv':{a:'eng2',why:'level, size, data rate',set:{min_file_size:'0.5'},wh:'1920x1080'},'nodd.mkv':{a:'eng2',why:'colour depth, profile',wh:'1276x532'},'nupright.mkv':{a:'eng2',why:'',wh:'720x1280'},'ntwice.mkv':{a:'eng2',why:''},'ntwicesound.mkv':{a:'eng2',why:''},
 'ntitles.mkv':{a:'eng2',why:'',ch:2},'ncover.mkv':{a:'eng2',why:'',ch:2},'ncover.mp4':{a:'eng2',why:''},'nlang.mkv':{a:'fre2',why:''},'ncomment.mkv':{a:'eng2',why:'',rep:'only commentary or descriptions, left out: ger'},
 'nfonts.mkv':{a:'eng2',s:1,why:''},'nhidden.avi':{a:'und2',why:'format, interlaced',fps:2},'nold.wmv':{a:'und2',why:'format'},'n5m.mkv':{a:'eng2',why:''},'ndamaged.ts':{end:'failed',a:'eng2',why:'',rep:'BROKEN: it says it is 12 seconds long, but its content is 28'}};
C['nlang.mkv'].a='fre2';
const hash=(f)=>execFileSync(B+'ffmpeg',['-v','error','-i',f,'-map','0:v:0','-c','copy','-bsf:v','h264_mp4toannexb,filter_units=remove_types=6|9','-f','md5','-']).toString().trim();
const lufs=(f,i)=>Number((/I:\s+(-?[\d.]+) LUFS\s+Thr/.exec(spawnSync(B+'ffmpeg',['-hide_banner','-nostats','-i',f,'-map','0:a:'+i,'-af','ebur128=framelog=quiet','-f','null','-']).stderr.toString())||[])[1]);
(async()=>{const todo=Object.keys(C).filter(n=>!process.argv[3]||n.includes(process.argv[3]));let bad=0;const count=todo.length;
 const one=async(n)=>{const w=C[n],src=S+'/h/src/'+n;const d=dir+'/'+n.replace(/\W/g,'');fs.mkdirSync(d);const f=d+'/'+n;fs.copyFileSync(src,f);const DAY=new Date('2020-02-03T04:05:06Z');fs.utimesSync(f,DAY,DAY);
  const r=await walk(f,{gpu,set:{...set,...w.set}});const p=r.file.ffProbeData,v=p.streams.find(s=>s.codec_type==='video');const err=[];const L=r.logs.join('\n');
  const au=p.streams.filter(s=>s.codec_type==='audio'),a=au.map(s=>(s.tags.language)+s.channels).join(),su=p.streams.filter(s=>s.codec_type==='subtitle');
  const rep=r.reports.join(' ');const why=(/The picture is encoded, because of: (.*)/.exec(L)||['',''])[1];
  if(r.outcome!==(w.end||(w.none?'fine':'done')))err.push(r.outcome+' '+(r.error||{}).message+'\n'+r.logs.filter(l=>/^(ERROR|WALK|The trial|Something)/.test(l)).join('\n'));
  if(a!==w.a)err.push('sound '+a);if(su.length!==(w.s||0))err.push('subs '+su.length);if(w.why!=='?'&&why!==w.why)err.push('why '+why);
  if(w.rep!==undefined&&(w.rep?!new RegExp(w.rep,'s').test(rep):rep))err.push('report '+rep);
  if(v.codec_name!=='h264'||v.pix_fmt!=='yuv420p'||/2084|b67/.test(v.color_transfer)||!/progressive/.test(v.field_order||'progressive'))err.push('picture');
  if(Math.max(v.width,v.height)>1920||Math.min(v.width,v.height)>1088||(w.wh&&`${v.width}x${v.height}`!==w.wh))err.push('size '+v.width+'x'+v.height);if(w.fps&&Math.abs(eval(v.avg_frame_rate)/eval(probe(src).ffProbeData.streams[0].avg_frame_rate)-w.fps)>.05)err.push('fps '+v.avg_frame_rate);
  if(p.streams.length!==1+au.length+su.length+(p.streams.some(s=>s.codec_type==='data')?1:0))err.push('more tracks: '+p.streams.map(s=>s.codec_type));
  if(fs.readdirSync(d).length!==1||!r.file._id.endsWith(w.end?n:'.mp4'))err.push('left '+fs.readdirSync(d));
  if((p.chapters||[]).length!==(w.ch||0))err.push('chapters '+(p.chapters||[]).length);if((p.format.tags||{}).title||(v.tags||{}).title)err.push('title there');
  let more='';if(r.outcome==='done'){
   if(!why&&/\.(mkv|mp4)$/.test(n)){const x=hash(src),y=hash(r.file._id);more+=x===y?' picture identical':'';if(x!==y)err.push('the picture is not the same')}
   const off=(fs.statSync(r.file._id).mtimeMs-DAY)/1000;if(Math.abs(off)>3)err.push('date off by '+off);
   au.forEach((s,i)=>{const l=lufs(r.file._id,i);more+=` ${l}`;if(!/silent|stays quiet/.test(rep)&&Math.abs(l+16)>1.5)err.push('loudness '+l)});
   const z=await walk(r.file._id,{gpu,set:{...set,...w.set}});if(z.outcome!=='same')err.push('second run '+z.outcome)}
  bad+=err.length;say(`${err.length?'BAD':'ok '} ${n} ${r.secs.toFixed(0)}s ${v.width}x${v.height} ${v.avg_frame_rate} | ${a} | ${su.map(s=>s.tags.language+(s.disposition.forced?' forced':'')+(s.disposition.hearing_impaired?' sdh':'')+(s.disposition.default?' DEFAULT':'')).join('; ')} | ${why||'copied'} | encodes ${r.runs.filter(x=>x.join(' ').includes('-filter:v')).length} of ${r.runs.length} |${more} | ${rep}${err.length?'\n   >> '+err.join('; '):''}`)};
 await Promise.all(Array.from({length:gpu?3:5},async()=>{while(todo.length)await one(todo.shift())}));say(bad?bad+' BAD of '+count:'ALL OK '+count)})();
