import { normalizeDecodedTrace } from "./normalize-trace.mjs";
import { correlateTrace } from "./correlate-trace.mjs";
function testAdapter(normalize,correlate){
 let n=0;const check=(v,l)=>{if(!v)throw Error(l);n++};
 const e=(offsetUs,kind,fields={})=>({offsetUs,kind,targetPid:42,...fields});
 const start=e(10,"process-start",{processKey:"1",image:"explorer.exe"});
 const stop=e(100,"process-stop",{processKey:"1"});
 const load=e(20,"image-load",{module:"C:\\secret\\one.dll"});
 const mark=e(50,"crash",{processKey:"1"});
 const env=(records,fields={})=>({schemaVersion:1,durationUs:1000,lostEvents:0,truncated:false,records,...fields});
 const run=(records,fields)=>normalize(env(records,fields));
 let r=run([mark,stop,start,load]);
 check(r.trace.events.length===4,"all emitted");
 check(correlate(r.trace).incidents[0].priorLoads[0].module==="one.dll","adapter-to-correlation");
 check(!JSON.stringify(r).includes("secret"),"path excluded");
 check(JSON.stringify(r)===JSON.stringify(run([load,start,mark,stop])),"order independent");
 check(run([start,e(10,"image-load",{module:"a.dll"}),mark,stop]).adapter.counts.unmatchedLoad===1,"start tie");
 check(run([start,e(100,"image-load",{module:"a.dll"}),mark,stop]).adapter.counts.unmatchedLoad===1,"stop tie");
 check(run([load,mark]).trace.events.length===0,"missing start");
 check(run([start,load,mark],{lostEvents:1}).adapter.counts.lossBlockedLoad===1,"known loss");
 check(run([start,load,mark],{lostEvents:null}).adapter.counts.lossBlockedLoad===1,"unknown loss");
 check(run([start,load,mark],{truncated:true}).adapter.counts.lossBlockedLoad===1,"truncated");
 check(run([start,load,mark,e(-1,"process-stop",{processKey:"2"})]).adapter.counts.lossBlockedLoad===1,"invalid lifecycle time blocks all PID-only loads");
 check(run([start,load,mark,e(80,"process-stop",{processKey:"bad"})]).trace.events.length===0,"malformed key invalidates PID");
 check(run([start,load,mark,e(80,"process-start",{processKey:"2",image:"explorer.exe"})]).trace.events.length===0,"overlap");
 check(run([start,load,mark,e(80,"process-stop",{processKey:"2"})]).trace.events.length===0,"wrong stop");
 check(run([start,load,mark,e(80,"process-start",{targetPid:43,processKey:"1",image:"explorer.exe"})]).trace.events.length===0,"cross-PID key");
 check(run([start,e(20,"image-rundown",{module:"fake.dll"}),e(30,"image-unload",{module:"fake.dll"}),mark]).adapter.counts.excludedRundownOrUnload===2,"rundown and unload");
 check(run([start,load,e(50,"crash",{processKey:"2"})]).adapter.counts.unmatchedMarker===1,"marker key mismatch");
 check(run([start,load,e(50,"crash")]).adapter.counts.invalid===1,"no PID-only marker");
 check(run([e(0,"process-stop",{processKey:"9"}),start,load,mark,stop]).trace.events.length===4,"pre-capture stop");
 const second=e(120,"process-start",{processKey:"2",image:"other.exe"});
 const third=e(220,"process-start",{processKey:"3",image:"explorer.exe"});
 r=run([start,load,mark,stop,second,e(130,"image-load",{module:"other.dll"}),e(200,"process-stop",{processKey:"2"}),third,e(250,"crash",{processKey:"3"})]);
 check(correlate(r.trace).incidents.length===2,"PID reused with intervening non-explorer");
 check(correlate(r.trace).incidents[1].observedPriorLoadCount===0,"no leakage between instances");
 check(r.adapter.counts.ignoredNonExplorer===3,"non-explorer records counted");
 function conserved(r){const c=r.adapter.counts;return c.input===c.invalid+c.excludedRundownOrUnload+c.ambiguousLifecycle+c.unmatchedLoad+c.lossBlockedLoad+c.unmatchedMarker+c.ignoredNonExplorer+c.emitted;}
 check(conserved(r),"count conservation");
 check(conserved(run([start,load,mark,e(80,"process-stop",{processKey:"bad"})])),"malformed conservation");
 check(conserved(run([start,load,mark],{lostEvents:null})),"loss conservation");
 check(conserved(run([e(0,"process-stop",{processKey:"9"}),start,load,mark,stop])),"pre-capture conservation");
 let seed=0x6ab4e1;const rand=max=>{seed=(Math.imul(seed,1664525)+1013904223)>>>0;return Math.floor(seed/4294967296*max);};
 for(let trial=0;trial<1000;trial++){
   const data=[],expected=[];
   for(let j=0;j<4;j++){
     const t=j*200,key=String(j+1),explorer=rand(2)===0;
     data.push(e(t,"process-start",{processKey:key,image:explorer?"explorer.exe":"other.exe"}),e(t+150,"process-stop",{processKey:key}));
     for(let k=0;k<8;k++){
       const time=t+rand(200),module=`m${j}_${k}.dll`;
       data.push(e(time,"image-load",{module}));
       if(explorer&&time>t&&time<t+150)expected.push({offsetUs:time,module,processKey:key});
     }
     data.push(e(t+100,"hang",{processKey:key}));
   }
   for(let i=data.length-1;i>0;i--){const j=rand(i+1);[data[i],data[j]]=[data[j],data[i]];}
   const actual=run(data);
   const compact=actual.trace.events.filter(x=>x.kind==="module-load").map(({offsetUs,module,processKey})=>({offsetUs,module,processKey}));
   const order=(a,b)=>a.offsetUs-b.offsetUs||(a.module<b.module?-1:a.module>b.module?1:0);
   check(JSON.stringify(compact.sort(order))===JSON.stringify(expected.sort(order)),"random lifetime oracle");
   check(conserved(actual),"random conservation");
   check(JSON.stringify(actual)===JSON.stringify(run(data.slice().reverse())),"random ordering");
 }
 let failed=false;try{run(Array(10001).fill(start))}catch{failed=true}check(failed,"bounded records");
 return n;
}
console.log(`${testAdapter(normalizeDecodedTrace,correlateTrace)} trace adapter assertions passed`);
