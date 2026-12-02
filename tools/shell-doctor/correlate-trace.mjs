// Pure normalized trace correlation; no Windows access or fault attribution.
export function correlateTrace(input) {
  const maxEvents = 10000, maxDurationUs = 3600000000, lookbackUs = 30000000, maxLoads = 32;
  const cmp = (a,b) => a<b?-1:a>b?1:0;
  const uint = (x,max) => Number.isSafeInteger(x) && x>=0 && x<=max;
  if (!input || input.schemaVersion!==1 || !uint(input.durationUs,maxDurationUs) ||
      !(input.lostEvents===null || uint(input.lostEvents,Number.MAX_SAFE_INTEGER)) ||
      typeof input.truncated!=="boolean" || !Array.isArray(input.events) || input.events.length>maxEvents) {
    throw new TypeError("Invalid or oversized normalized single-boot trace");
  }
  const moduleName = x => {
    if(typeof x!=="string"||x.length>1024)return null;
    const b=x.trim().split(/[\\/]/).pop().toLowerCase();
    return /^[a-z0-9][a-z0-9 ._+()-]{0,127}\.(exe|dll|ocx|cpl|drv)$/.test(b)?b:null;
  };
  const groups=new Map();
  let rejected=0,unattributed=0;
  for(const raw of input.events) {
    if(!raw||!uint(raw.offsetUs,input.durationUs)||!uint(raw.pid,4294967295)||raw.pid===0||
        typeof raw.processKey!=="string"||!/^[1-9]\d{0,19}$/.test(raw.processKey)||
        BigInt(raw.processKey)>18446744073709551615n||
        !["process-start","process-stop","module-load","crash","hang"].includes(raw.kind)){
      rejected++;continue;
    }
    const event={offsetUs:raw.offsetUs,pid:raw.pid,kind:raw.kind};
    if(raw.kind==="process-start"){
      event.image=moduleName(raw.image);
      if(!event.image){rejected++;continue;}
    }
    if(raw.kind==="module-load"){
      event.module=moduleName(raw.module);
      if(!event.module){rejected++;continue;}
    }
    const group=groups.get(raw.processKey)??[];
    group.push(event);groups.set(raw.processKey,group);
  }
  const incidents=[];
  let observedExplorerInstances=0,ambiguousInstances=0,ignoredOtherProcesses=0;
  function lowerBound(array, time) {
    let lo=0,hi=array.length;
    while(lo<hi){const mid=(lo+hi)>>>1;if(array[mid].offsetUs<time)lo=mid+1;else hi=mid;}
    return lo;
  }
  // Do not assume callers used the decoded-record adapter. Distinct keys
  // cannot establish simultaneous lifetimes for a single PID.
  const lifetimes=new Map(), byPid=new Map(), ambiguousPids=new Set();
  for(const group of groups.values()){
    const starts=group.filter(e=>e.kind==="process-start"), stops=group.filter(e=>e.kind==="process-stop");
    if(starts.length!==1||stops.length>1||group.some(e=>e.pid!==starts[0]?.pid)||
       (stops.length===1&&stops[0].offsetUs<=starts[0].offsetUs)){
      // Malformed lifecycle evidence can invalidate other keys of these PIDs.
      // An orphan marker/load alone is not a lifecycle observation.
      if(starts.length||stops.length) for(const e of group) ambiguousPids.add(e.pid);
      continue;
    }
    const start=starts[0],end=stops.length?stops[0].offsetUs:Infinity;
    const lifetime={start,end};
    lifetimes.set(group,lifetime);
    const list=byPid.get(start.pid)??[];
    list.push(lifetime);byPid.set(start.pid,list);
  }
  for(const [pid,list] of byPid){
    list.sort((a,b)=>a.start.offsetUs-b.start.offsetUs);
    let previousEnd=-1;
    for(const {start,end} of list){
      // A shared microsecond boundary has no reliable ordering.
      if(start.offsetUs<=previousEnd){ambiguousPids.add(pid);break;}
      previousEnd=end;
    }
  }
  for(const group of groups.values()){
    const lifetime=lifetimes.get(group);
    if(!lifetime||ambiguousPids.has(lifetime.start.pid)){
      ambiguousInstances++;unattributed+=group.length;continue;
    }
    const {start,end}=lifetime,stops=group.filter(e=>e.kind==="process-stop");
    if(start.image!=="explorer.exe"){ignoredOtherProcesses+=group.length;continue;}
    observedExplorerInstances++;
    const active=group.filter(e=>e.offsetUs>=start.offsetUs&&e.offsetUs<end);
    // The stop event itself is expected at the exclusive end; other events there are ambiguous.
    unattributed+=group.length-active.length-stops.length;
    const loads=active.filter(e=>e.kind==="module-load").sort((a,b)=>a.offsetUs-b.offsetUs||cmp(a.module,b.module));
    for(const incident of active.filter(e=>e.kind==="crash"||e.kind==="hang")){
      const low=lowerBound(loads,Math.max(0,incident.offsetUs-lookbackUs)),high=lowerBound(loads,incident.offsetUs);
      const visible=loads.slice(Math.max(low,high-maxLoads),high).map(e=>({module:e.module,ageUs:incident.offsetUs-e.offsetUs}));
      incidents.push({kind:incident.kind,offsetUs:incident.offsetUs,pid:start.pid,processStartOffsetUs:start.offsetUs,
        observedPriorLoadCount:high-low,omittedPriorLoadCount:Math.max(0,high-low-maxLoads),priorLoads:visible,
        lookbackLimitedByObservedStart:incident.offsetUs-start.offsetUs<lookbackUs});
    }
  }
  incidents.sort((a,b)=>a.offsetUs-b.offsetUs||a.pid-b.pid||a.processStartOffsetUs-b.processStartOffsetUs||cmp(JSON.stringify(a),JSON.stringify(b)));
  return {schemaVersion:1,scope:"Normalized single-boot trace; process-start observations required",
    interpretation:"Observed prior loads are temporal evidence only, not fault attribution. Same-timestamp and later loads are excluded; no observation is not evidence of absence.",
    capture:{durationUs:input.durationUs,lostEvents:input.lostEvents,truncated:input.truncated,
      reportedLossOrTruncation:input.truncated||input.lostEvents>0?"yes":(input.lostEvents===null?"unknown":"none-reported")},
    lookbackUs,maxLoadsPerIncident:maxLoads,counts:{input:input.events.length,rejected,unattributed,ignoredOtherProcesses,observedExplorerInstances,ambiguousInstances,incidents:incidents.length},incidents};
}
