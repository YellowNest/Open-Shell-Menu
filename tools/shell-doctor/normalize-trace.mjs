// Adapter for already decoded, single-clock ETW-like records; not an ETW decoder.
export function normalizeDecodedTrace(input) {
  const validInt=(v,max)=>Number.isSafeInteger(v)&&v>=0&&v<=max;
  const validKey=k=>typeof k==="string"&&/^[1-9]\d{0,19}$/.test(k)&&BigInt(k)<=18446744073709551615n;
  const basename=v=>{
    if(typeof v!=="string"||v.length>1024)return null;
    const b=v.trim().split(/[\\/]/).pop().toLowerCase();
    return /^[a-z0-9][a-z0-9 ._+()-]{0,127}\.(exe|dll|ocx|cpl|drv)$/.test(b)?b:null;
  };
  if(!input||input.schemaVersion!==1||!validInt(input.durationUs,3600000000)||
    !(input.lostEvents===null||validInt(input.lostEvents,Number.MAX_SAFE_INTEGER))||
    typeof input.truncated!=="boolean"||!Array.isArray(input.records)||input.records.length>10000)
    throw new TypeError("Invalid decoded capture envelope");
  const groups=new Map(),keyOwners=new Map();
  const output=[], badPids=new Set();
  const counts={input:input.records.length,invalid:0,excludedRundownOrUnload:0,ambiguousLifecycle:0,unmatchedLoad:0,lossBlockedLoad:0,unmatchedMarker:0,ignoredNonExplorer:0,emitted:0};
  let lifecycleMalformed=false;
  for(const raw of input.records){
    const lifecycle=raw?.kind==="process-start"||raw?.kind==="process-stop";
    const pid=raw?.targetPid;
    if(!raw||!validInt(raw.offsetUs,input.durationUs)||!validInt(pid,4294967295)||pid===0){
      counts.invalid++;if(lifecycle)lifecycleMalformed=true;continue;
    }
    const kind=raw.kind;
    if(["image-rundown","image-unload","process-rundown"].includes(kind)){counts.excludedRundownOrUnload++;continue;}
    const ev={kind,pid,offsetUs:raw.offsetUs};
    if(lifecycle||kind==="crash"||kind==="hang"){
      if(!validKey(raw.processKey)){
        counts.invalid++;if(lifecycle)badPids.add(pid);continue;
      }
      ev.processKey=raw.processKey;
    }
    if(kind==="process-start"){
      // Non-Explorer starts still delimit PID lifetimes, even with an unrecognized image.
      ev.image=basename(raw.image);
      if(!ev.image){counts.invalid++;badPids.add(pid);continue;}
    } else if(kind==="image-load"){
      ev.module=basename(raw.module);
      if(!ev.module){counts.invalid++;continue;}
    } else if(kind!=="process-stop"&&kind!=="crash"&&kind!=="hang"){
      counts.invalid++;continue;
    }
    if(lifecycle){
      const owner=keyOwners.get(ev.processKey);
      if(owner!==undefined&&owner!==pid){badPids.add(owner);badPids.add(pid);}
      else keyOwners.set(ev.processKey,pid);
    }
    const group=groups.get(pid)??[];group.push(ev);groups.set(pid,group);
  }
  const reliable=!input.truncated&&input.lostEvents===0&&!lifecycleMalformed;
  for(const [pid,records] of groups){
    const edges=records.filter(e=>e.kind==="process-start"||e.kind==="process-stop")
      .sort((a,b)=>a.offsetUs-b.offsetUs);
    const instances=[], used=new Set();
    let active=null, invalid=badPids.has(pid), lastEdge=-1;
    for(const ev of edges){
      if(ev.offsetUs===lastEdge){invalid=true;break;}
      lastEdge=ev.offsetUs;
      if(ev.kind==="process-start"){
        if(active||used.has(ev.processKey)){invalid=true;break;}
        active={start:ev,stop:null};used.add(ev.processKey);instances.push(active);
      }else if(active&&active.start.processKey===ev.processKey){
        active.stop=ev;active=null;
      }else if(!active&&instances.length===0&&!used.has(ev.processKey)){
        // A pre-capture process may stop. No lifetime is inferred for it.
        used.add(ev.processKey);
      }else{invalid=true;break;}
    }
    if(invalid){counts.ambiguousLifecycle+=records.length;continue;}
    const findInstance=t=>{
      let lo=0,hi=instances.length;
      while(lo<hi){const mid=(lo+hi)>>>1;if(instances[mid].start.offsetUs<t)lo=mid+1;else hi=mid;}
      const item=instances[lo-1];
      return item&&(!item.stop||t<item.stop.offsetUs)?item:null;
    };
    for(const instance of instances){
      if(instance.start.image==="explorer.exe"){
        output.push(instance.start);
        if(instance.stop)output.push(instance.stop);
      }else counts.ignoredNonExplorer+=instance.stop?2:1;
    }
    // Count unmatched pre-capture stop observations separately from emitted records.
    counts.ambiguousLifecycle+=edges.length-instances.reduce((n,i)=>n+(i.stop?2:1),0);
    for(const ev of records){
      if(ev.kind==="process-start"||ev.kind==="process-stop")continue;
      const item=findInstance(ev.offsetUs);
      if(ev.kind==="image-load"){
        // Image events have target PID, not necessarily a verified instance key.
        if(!reliable){counts.lossBlockedLoad++;continue;}
        if(!item){counts.unmatchedLoad++;continue;}
        if(item.start.image!=="explorer.exe"){counts.ignoredNonExplorer++;continue;}
        output.push({kind:"module-load",pid,offsetUs:ev.offsetUs,processKey:item.start.processKey,module:ev.module});
      }else{
        // Markers must already carry an independently verified instance key.
        if(!item||ev.processKey!==item.start.processKey){counts.unmatchedMarker++;continue;}
        if(item.start.image!=="explorer.exe"){counts.ignoredNonExplorer++;continue;}
        output.push(ev);
      }
    }
  }
  const cmp=(a,b)=>a<b?-1:a>b?1:0;
  output.sort((a,b)=>a.offsetUs-b.offsetUs||a.pid-b.pid||cmp(JSON.stringify(a),JSON.stringify(b)));
  counts.emitted=output.length;
  return {trace:{schemaVersion:1,durationUs:input.durationUs,lostEvents:input.lostEvents,
    truncated:input.truncated,events:output},adapter:{counts,pidOnlyAttributionEnabled:reliable,
    interpretation:"Only decoded target PIDs are accepted. PID-only loads require complete reported capture and unambiguous observed lifetimes. Markers require an independently verified process key and occurrence time."}};
}
