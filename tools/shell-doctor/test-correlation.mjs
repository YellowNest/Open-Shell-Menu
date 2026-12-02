import { correlateTrace } from "./correlate-trace.mjs";
function testCorrelation(run){
  let n=0;const check=(v,label)=>{if(!v)throw Error(label);n++};
  const make=(offsetUs,kind,fields={})=>({offsetUs,kind,pid:123,processKey:"1",...fields});
  const start=make(0,"process-start",{image:"C:\\Windows\\EXPLORER.EXE"});
  const load=make(1000000,"module-load",{module:"C:\\secret\\one.dll"});
  const crash=make(2000000,"crash");
  const stop=make(3000000,"process-stop");
  const envelope=(events,fields={})=>({schemaVersion:1,durationUs:120000000,lostEvents:0,truncated:false,events,...fields});
  let r=run(envelope([crash,stop,start,load]));
  check(r.counts.incidents===1,"one incident");
  check(r.incidents[0].priorLoads[0].module==="one.dll","normalized module");
  check(r.incidents[0].priorLoads[0].ageUs===1000000,"relative age");
  check(r.incidents[0].lookbackLimitedByObservedStart,"start boundary");
  check(!JSON.stringify(r).includes("secret")&&!JSON.stringify(r).includes("processKey"),"no path or raw process key");
  check(JSON.stringify(r)===JSON.stringify(run(envelope([load,start,crash,stop]))),"permutation");
  check(run(envelope([start,make(2000000,"module-load",{module:"tie.dll"}),crash])).incidents[0].observedPriorLoadCount===0,"same time excluded");
  check(run(envelope([start,load,stop,make(3000000,"hang")])).counts.incidents===0,"stop boundary");
  check(run(envelope([start,load,stop,make(4000000,"crash")])).counts.unattributed===1,"post-stop unattributed");
  check(run(envelope([load,crash])).counts.incidents===0,"missing start");
  check(run(envelope([start,start,load,crash])).counts.ambiguousInstances===1,"duplicate start fail closed");
  check(run(envelope([start,stop,stop,crash])).counts.incidents===0,"duplicate stop fail closed");
  check(run(envelope([start,make(1000000,"module-load",{pid:999,module:"wrong.dll"}),crash])).counts.incidents===0,"inconsistent PID fail closed");
  const reuseStart=make(4000000,"process-start",{processKey:"2",image:"explorer.exe"});
  const reuseCrash=make(5000000,"crash",{processKey:"2"});
  r=run(envelope([start,load,stop,reuseStart,reuseCrash]));
  check(r.incidents[0].observedPriorLoadCount===0&&r.counts.observedExplorerInstances===2,"PID reuse separated");
  check(run(envelope([make(0,"process-start",{image:"other.exe"}),load,crash])).counts.ignoredOtherProcesses===3,"other process ignored");
  check(run(envelope([start,make(1000000,"module-load",{module:"secret"}),crash])).counts.rejected===1,"invalid module");
  check(run(envelope([start,make(1000000,"module-load",{module:"x.dll",processKey:"18446744073709551616"}),crash])).counts.rejected===1,"invalid uint64 key");
  check(run(envelope([start,make(1000000,"module-load",{module:"x.dll",processKey:"01"}),crash])).counts.rejected===1,"canonical key");
  check(run(envelope([start,make(-1,"hang"),crash])).counts.rejected===1,"negative time");
  check(run(envelope([start,make(120000001,"hang"),crash])).counts.rejected===1,"outside capture");
  check(run(envelope([start,make(0,"module-load",{module:"boundary.dll"}),make(30000000,"hang")])).incidents[0].observedPriorLoadCount===1,"inclusive lower bound");
  check(run(envelope([start,make(0,"module-load",{module:"old.dll"}),make(30000001,"hang")])).incidents[0].observedPriorLoadCount===0,"outside window");
  const many=Array.from({length:100},(_,i)=>make(i+1,"module-load",{module:`m${i}.dll`}));
  r=run(envelope([start,...many,crash]));
  check(r.incidents[0].observedPriorLoadCount===100,"full count");
  check(r.incidents[0].priorLoads.length===32&&r.incidents[0].omittedPriorLoadCount===68,"bounded output");
  check(r.incidents[0].priorLoads[0].module==="m68.dll"&&r.incidents[0].priorLoads[31].module==="m99.dll","most recent load evidence");
  check(run(envelope([start,crash],{lostEvents:3})).capture.reportedLossOrTruncation==="yes","loss recorded");
  check(run(envelope([start,crash],{lostEvents:null})).capture.reportedLossOrTruncation==="unknown","unknown loss recorded");
  check(run(envelope([start,crash],{truncated:true})).capture.reportedLossOrTruncation==="yes","truncation recorded");
  check(run(envelope([])).counts.incidents===0,"empty trace");
  let rejected=false;try{run(envelope(Array(10001).fill(start)))}catch{rejected=true}check(rejected,"input bound");
  rejected=false;try{run(envelope([],{durationUs:3600000001}))}catch{rejected=true}check(rejected,"duration bound");
  let seed=0x284616;
  function rand(max){seed=(Math.imul(seed,1664525)+1013904223)>>>0;return Math.floor(seed/4294967296*max);}
  for(let trial=0;trial<500;trial++){
    const modules=Array.from({length:rand(80)},(_,i)=>make(rand(60000000),"module-load",{module:`m${i}.dll`}));
    const offset=rand(60000000),mark=make(offset,"hang");
    const ref=modules.filter(e=>e.offsetUs>=offset-30000000&&e.offsetUs<offset).sort((a,b)=>a.offsetUs-b.offsetUs||(a.module<b.module?-1:a.module>b.module?1:0));
    const data=[start,...modules,mark];
    const actual=run(envelope(data)).incidents[0];
    check(actual.observedPriorLoadCount===ref.length,"random count oracle");
    check(JSON.stringify(actual.priorLoads)===JSON.stringify(ref.slice(-32).map(e=>({module:e.module,ageUs:offset-e.offsetUs}))),"random window oracle");
    for(let i=data.length-1;i>0;i--){const j=rand(i+1);[data[i],data[j]]=[data[j],data[i]];}
    check(JSON.stringify(actual)===JSON.stringify(run(envelope(data)).incidents[0]),"random ordering");
  }
  return n;
}
console.log(`${testCorrelation(correlateTrace)} trace correlation assertions passed`);
