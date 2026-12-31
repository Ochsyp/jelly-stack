// Walks the two new flows with Tdarr's own block code and its own variable replacement, without Tdarr.
// walk(file, {set, global, gpu, onStep, breakAt, tools, wait, stale, library}) -> {outcome, end, error, logs, file, visited, names, runs, variables}
const fs=require('fs'),path=require('path'),{execFileSync}=require('child_process');
const say=(...a)=>process.stdout.write(a.join(' ')+'\n');for(const k of['log','info','dir','warn','error','debug'])console[k]=()=>{};
// WORK: a folder for the made-up films and all results. TDARR_NODE: the folder of an installed Tdarr node, for its blocks and its ffmpeg.
for(const k of['WORK','TDARR_NODE'])if(!process.env[k]){process.stderr.write(k+' is not set, see all.sh\n');process.exit(2)}
const S=path.resolve(process.env.WORK),R=path.dirname(__dirname),NODE=path.resolve(process.env.TDARR_NODE)+'/',P=NODE+'assets/app/plugins/',B=NODE+'assets/app/ffmpeg/linux_x64/';
const nm=(n)=>require(NODE+'node_modules/'+n),inject=require(NODE+'srcug/node/workers/variableInjector.js').default;
const flows=['1-settings','2-convert'].map(i=>JSON.parse(fs.readFileSync(`${R}/${i}.json`)));
const where={};for(const d of fs.readdirSync(P+'FlowPlugins/CommunityFlowPlugins'))for(const n of fs.readdirSync(`${P}FlowPlugins/CommunityFlowPlugins/${d}`))where[n]=`${P}FlowPlugins/CommunityFlowPlugins/${d}/${n}`;
const code=(n)=>n.sourceRepo==='Local'?`${R}/blocks/${n.pluginName}/${n.version}/index.js`:`${where[n.pluginName]}/${n.version}/index.js`;
const probe=(f)=>{const s=fs.statSync(f);let d={streams:[],format:{}};try{d=JSON.parse(execFileSync(B+'ffprobe',['-v','error','-show_streams','-show_format','-show_chapters','-of','json',f],{maxBuffer:1e8,stdio:['ignore','pipe','ignore']}))}catch(e){}
  return{_id:f,file:f,DB:'lib',footprintId:'x',container:path.extname(f).slice(1).toLowerCase(),fileMedium:'video',file_size:s.size/1048576,statSync:{mtimeMs:s.mtimeMs,size:s.size},meta:{},mediaInfo:{track:[]},ffProbeData:d}};
const {RULE}=require(R+'/src/settings.js');const tools=S+'/tools2';fs.mkdirSync(tools,{recursive:true});
if(!fs.existsSync(tools+'/mkvpropedit'))fs.writeFileSync(tools+'/mkvpropedit','#!/bin/bash\n[ -f "$2" ] && echo "$2" >> "'+tools+'/mkv.log"\n',{mode:0o755});
// Most tests want two languages and no files in others. {plain:true}: the values the forms come with.
const TWO={sound_languages:'eng, ger',subtitle_languages:'eng, ger, unmarked',other_subtitles:'delete'};
const json=(x)=>JSON.parse(JSON.stringify(x));
async function walk(src,o={}){
  const work=fs.mkdtempSync((o.work||S)+'/w-');const logs=[],visited=[],runs=[];const set={...(o.plain?{}:TWO),...o.set};
  // A test of another format, container or sound switches the rule off, unless it says something about the rule itself.
  if(!('always_mp4' in set)&&Object.entries(RULE).some(([n,v])=>n in set&&String(set[n])!==String(v)&&!(n==='picture'&&set[n]==='always')))set.always_mp4='off';
  let variables={automation:{}};const original=probe(src);let cur=original,flow=flows[0],error=null,end='';
  const base={originalLibraryFile:original,workDir:work,ffmpegPath:o.ffmpeg||B+'ffmpeg',handbrakePath:'x',mkvpropeditPath:o.mkv||tools+'/mkvpropedit',workerType:o.gpu?'transcodegpu':'transcodecpu',
    librarySettings:{_id:'lib',folder:o.library||path.dirname(src),cache:S,output:'',...o.libset},platform:'linux',arch:'x64',platform_arch_isdocker:'linux_x64_docker_false',nodeHardwareType:'-',config:{},
    waitForApp:o.wait,staleAfter:o.stale,job:{jobId:'j',footprintId:'x'},jobLog:(t)=>{logs.push(String(t));if(o.onLog)o.onLog(String(t))},updateWorker:()=>{},updateStat:async()=>{},logOutcome:()=>{},logFullCliOutput:false,
    installClassicPluginDeps:async()=>{},scanIndividualFile:async(f)=>probe(f._id),deps:{fsextra:nm('fs-extra'),parseArgsStringToArgv:nm('string-argv').default,upath:nm('upath'),ncp:nm('ncp').ncp,mvdir:async()=>{throw Error('no mvdir')},
      axiosMiddleware:async()=>({}),axios:async()=>({}),configVars:{config:{serverIP:'127.0.0.1',serverPort:'1'}},crudTransDBN:async()=>({})}};
  const go=async()=>{let id=flow.flowPlugins.find(p=>p.pluginName==='inputFile').id;let steps=0;
    while(id){if(++steps>400)throw Error('endless');
      const n=flow.flowPlugins.find(p=>p.id===id);if(!n)throw Error('no block '+id);const key=id.split('_').slice(1).join('_');visited.push(key);
      const args={...base,userVariables:json({library:{...set},global:o.global||{}}),inputFileObj:cur,inputs:json(n.inputsDB||{}),variables:json(variables)};inject(args); // Tdarr hands copies to each block too
      if(o.onStep)await o.onStep(key,args,src);
      let out,failed=null;
      try{if(o.breakAt===key&&(!o.breakOnce||!o.broke)){o.broke=true;throw Error('made to fail')}
        const own=o.own&&o.own[key];if(!own)delete require.cache[code(n)];const r=own?await own(args):await require(code(n)).plugin(args);out=String(r.outputNumber);variables=json(r.variables);
        if(o.after)await o.after(key,args,r);
        if(r.outputFileObj._id!==cur._id||n.pluginName==='jellyStackReplace')cur=probe(r.outputFileObj._id)}
      catch(e){failed=e;logs.push(`ERROR in "${n.name}": ${e.message}`);variables=json(args.variables);out='err1'}
      const e=flow.flowEdges.find(x=>x.source===id&&x.sourceHandle===out);
      if(n.pluginName==='goToFlow'){flow=flows.find(f=>f._id===args.inputs.flowId);id=args.inputs.pluginId;continue}
      if(failed&&!e){if(n.pluginName==='failFlow')end='fail';const h=variables.flowFailed?null:flow.flowPlugins.find(p=>p.pluginName==='onFlowError');error=n.pluginName==='failFlow'?new Error(args.inputs.reason):failed;if(!h){end='fail';return}variables.flowFailed=true;id=h.id;continue}
      if(n.pluginName==='resetFlowError'){variables.flowFailed=false}
      end=key;id=e&&e.target}};
  const t=Date.now();try{await go()}catch(e){error=e;end='crash';logs.push('WALK '+e.stack)}
  for(const l of logs){const m=/"spawnArgs":(\[.*\]),"outputFilePath"/.exec(l);if(m)runs.push(JSON.parse(m[1]))}
  if(end!=='fail'&&end!=='crash'&&cur._id.startsWith(work)){end='fail';error=Error('Final working file is still in the transcode cache')} // Tdarr's own rule
  const now=fs.existsSync(cur._id)?cur:fs.existsSync(src)?probe(src):original;
  const r={outcome:end==='fail'||end==='crash'?'failed':end,error,logs,file:now,visited,runs,variables,secs:(Date.now()-t)/1000,work,reports:[...new Set(logs.filter(l=>l.startsWith('REPORT: ')).map(l=>l.slice(8)))]};
  if(!o.keep)fs.rmSync(work,{recursive:true,force:true});return r}
module.exports={TWO,say,walk,probe,S,B,P,R,NODE,flows,tools};
if(require.main===module)(async()=>{const[,,f,set='{}',gpu]=process.argv;const d=S+'/one2';fs.rmSync(d,{recursive:true,force:true});fs.mkdirSync(d);const t=d+'/'+path.basename(f);fs.copyFileSync(f,t);
  const r=await walk(t,{set:JSON.parse(set),gpu:gpu==='gpu'});say(r.logs.filter(l=>!/^\s*$/.test(l)).join('\n').slice(0,9000));say('END',r.outcome,r.secs,r.visited.join(' '));say(fs.readdirSync(d));say(r.file.ffProbeData.streams.map(s=>[s.codec_type,s.codec_name,s.width||s.channels||'',s.tags&&s.tags.language,JSON.stringify(s.disposition.default)].join(' ')).join('\n'))})();
