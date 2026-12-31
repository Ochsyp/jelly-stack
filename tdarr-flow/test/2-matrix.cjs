// Test 2: every maker and format that this computer has, with real conversions.   node 2-matrix.cjs [part of a name]
const fs=require('fs'),path=require('path');const{walk,S,say}=require('./walk.cjs');const dir=S+'/n2';fs.rmSync(dir,{recursive:true,force:true});fs.mkdirSync(dir);let n=0;
const C=[];const H={codec:'hevc',picture:'always'},A={codec:'av1',picture:'always'},K={hdr:'keep HDR',max_size:'off'},FIX={aim:'fixed data rate',max_size:'off',picture:'always',rate_480p:'300k',rate_576p:'400k',rate_720p:'500k',rate_1080p:'900k',rate_1440p:'1500k',rate_4k:'4000k',rate_4k_hdr:'4000k',rate_8k:'9000k',min_file_size:'off'};
for(const gpu of [0,1]){const w=gpu?'nvidia':'processor';
 for(const f of ['fits.mp4','big.mkv','interlaced.mkv','nupright.mkv','nodd.mkv'])C.push([w+' HEVC',f,H,gpu,'hevc']);
 for(const f of ['hdr10.mkv','hlg.mkv','n4khdr.mkv','uhdihdr.mkv'])C.push([w+' HEVC, HDR kept',f,{...H,...K},gpu,'hevc',1]);
 for(const f of gpu?['n1440.mkv','uhd.mkv','n5m.mkv']:['n1440.mkv','big.mkv','n8k.mkv'])C.push([w+' fixed rate',f,{...FIX,above_4k:'keep the size',...(f==='n5m.mkv'?{rate_1080p:'3000k'}:{})},gpu,'h264']);}
for(const f of ['veryold.avi','old.mkv','tv.ts','uhd.mkv','nupright.mkv'])C.push(['processor fixed rate',f,FIX,0,'h264']);
C.push(['processor HEVC fixed rate','big.mkv',{...FIX,codec:'hevc'},0,'hevc'],['nvidia HEVC fixed rate','big.mkv',{...FIX,codec:'hevc'},1,'hevc'],['processor AV1 fixed rate','big.mkv',{...FIX,codec:'av1'},0,'av1']);
for(const f of ['fits.mp4','big.mkv','interlaced.mkv','nodd.mkv'])C.push(['processor AV1',f,A,0,'av1']);
for(const f of ['hdr10.mkv','hlg.mkv'])C.push(['processor AV1, HDR kept',f,{...A,...K},0,'av1',1]);
C.push(['nvidia has no AV1, so the processor does it','fits.mp4',A,1,'av1'],['processor HEVC in MKV','allsubs.mkv',{...H,container:'mkv'},0,'hevc'],['processor AV1 in MKV','allsubs.mkv',{...A,container:'mkv'},0,'av1'],['a highest rate that bites, processor','big.mkv',{...H,max_rate_1080p:'2000k',own_rate_factor:'off'},0,'hevc'],['a highest rate that bites, nvidia','big.mkv',{...H,max_rate_1080p:'2000k',own_rate_factor:'off'},1,'hevc'],['a highest rate that bites, AV1','big.mkv',{...A,max_rate_1080p:'2000k',own_rate_factor:'off'},0,'av1']);
(async()=>{let bad=0;const todo=C.filter(c=>(!process.argv[2]||c[0].includes(process.argv[2]))&&!(process.env.NO_CARD&&c[3]));if(process.env.NO_CARD)say('left out, they need the card: '+C.filter(c=>c[3]).length);const count=todo.length;
 const one=async([name,f,set,gpu,codec,hdr])=>{const d=`${dir}/${n++}`;fs.mkdirSync(d);const t=d+'/'+f;fs.copyFileSync(S+'/h/src/'+f,t);const r=await walk(t,{gpu,set:Object.fromEntries(Object.entries(set).map(([a,b])=>[a,String(b)]))});const p=r.file.ffProbeData,v=p.streams.find(s=>s.codec_type==='video'),L=r.logs.join('\n');const run=(r.runs.pop()||[]).join(' ');const e=[];
  if(r.outcome!=='done')e.push(r.outcome+' '+(r.error||{}).message);if(v.codec_name!==codec)e.push(v.codec_name);if(hdr&&!(/2084|b67/.test(v.color_transfer)&&/10/.test(v.pix_fmt)&&v.color_primaries==='bt2020'))e.push('HDR '+v.color_transfer+v.pix_fmt);
  if(gpu&&codec!=='av1'&&!/nvenc/.test(run))e.push('not the card');if(r.reports.some(x=>/more than one/.test(x)))e.push('needed another try');
  const [,rate,gap]=/Data rate of the picture: (\d+) kbit\/s, at most ([\d.]+) s/.exec(L)||[];const [,to]=/-b:v:0 (\d+)k/.exec(run)||[];const [,most]=/-maxrate:v:0 (\d+)k/.exec(run)||[];
  if(Number(gap)>2.25)e.push('gap '+gap);if(set.aim&&rate>to*1.35)e.push(`rate ${rate} instead of ${to}`);if(/bites/.test(name)&&rate>2000*1.15)e.push(`rate ${rate} over 2000`);
  const side=(v.side_data_list||[]).map(x=>x.side_data_type).filter(x=>/Master|light/i.test(x)).length;
  bad+=e.length?1:0;say(`${e.length?'BAD':'ok '} ${name}: ${f} ${r.secs.toFixed(0)}s ${v.codec_name} ${v.width}x${v.height} ${v.pix_fmt} ${v.color_transfer||''} light values ${side} | ${rate} kbit/s (wanted ${to||'-'}, most ${most||'-'}), key frames ${gap} s | ${r.reports.join(' | ')}${e.length?'\n   >> '+e.join('; '):''}`)};
 await Promise.all(Array.from({length:4},async()=>{while(todo.length)await one(todo.shift())}));say(bad?bad+' BAD of '+count:'ALL OK '+count)})();
