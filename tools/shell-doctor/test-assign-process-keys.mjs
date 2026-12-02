import { assignProcessKeys } from "./assign-process-keys.mjs";
import { normalizeDecodedTrace } from "./normalize-trace.mjs";
import { correlateTrace } from "./correlate-trace.mjs";
let n=0;
const check=(v,msg)=>{if(!v)throw Error(msg);n++};
const start=(t,pid,key,explorer=true)=>({kind:"process-start",targetPid:pid,offsetUs:t,objectKey:key,explorerBasename:explorer});
const stop=(t,pid,key)=>({kind:"process-stop",targetPid:pid,offsetUs:t,objectKey:key});
const image=(t,pid,module)=>({kind:"image-load",targetPid:pid,offsetUs:t,module});
const env=(records,fields={})=>({schemaVersion:1,durationUs:100000,lostEvents:0,truncated:false,records,...fields});
const run=(records,fields)=>assignProcessKeys(env(records,fields));
const reject=(records,msg)=>{let failed=false;try{run(records)}catch(e){if(!(e instanceof TypeError))throw e;failed=true}check(failed,msg)};
const raw=[start(1,42,"18446744073709551615"),image(2,42,"ONE.DLL"),stop(3,42,"18446744073709551615"),start(4,42,"18446744073709551615"),image(5,42,"TWO.DLL")];
let r=run(raw);
check(r.capture.records.filter(x=>x.kind==="process-start").map(x=>x.processKey).join(",")==="1,2","object and PID reuse generates new keys");
check(!JSON.stringify(r).includes("18446744073709551615")&&!JSON.stringify(r).includes("objectKey"),"no kernel addresses exported");
check(JSON.stringify(r)===JSON.stringify(run(raw.slice().reverse())),"permutation invariant");
let adapted=normalizeDecodedTrace(r.capture).trace;
check(adapted.events.filter(x=>x.kind==="module-load").map(x=>x.processKey).join(",")==="1,2","adapter separates reused identities");
check(correlateTrace(adapted).counts.observedExplorerInstances===2,"correlator accepts distinct lifetimes");
check(normalizeDecodedTrace(run(raw,{lostEvents:null}).capture).adapter.counts.lossBlockedLoad===2,"unknown loss preserved");
check(normalizeDecodedTrace(run(raw,{truncated:true}).capture).adapter.counts.lossBlockedLoad===2,"truncation preserved");
check(run([stop(0,42,"9"),start(1,42,"9")]).preCaptureStops===1,"pre-capture stop ignored");
check(run([start(1,42,"9",false)]).capture.records[0].image==="other.exe","non-explorer delimiter preserved");
reject([start(1,42,"9"),start(2,42,"8")],"PID overlap");
reject([start(1,42,"9"),start(2,43,"9")],"object overlap");
reject([start(1,42,"9"),stop(2,42,"8")],"wrong object stop");
reject([start(1,42,"9"),stop(2,43,"9")],"wrong PID stop");
reject([start(1,42,"9"),stop(2,42,"9"),start(2,43,"9")],"equal object boundary");
reject([start(1,42,"9"),stop(2,42,"9"),start(2,42,"8")],"equal PID boundary");
reject([stop(1,42,"9"),stop(2,42,"9")],"duplicate orphan stop");
reject([start(1,42,"01")],"noncanonical key");
reject([start(1,42,"18446744073709551616")],"out of range key");
reject([image(1,42,"C:/private/file.dll")],"path rejected");
reject([{...start(1,42,"9"),explorerBasename:undefined}],"unknown process classification");
reject(Array(10001).fill(image(1,42,"a.dll")),"bounded capture");
for(let trial=0;trial<500;trial++){
  const records=[],expected=[];
  for(let i=0;i<8;i++){
    const t=i*10+1,pid=42+i%2,key=String(100+i%3);
    records.push(start(t,pid,key),image(t+1,pid,"m"+i+".dll"),stop(t+2,pid,key));
    expected.push(String(i+1));
  }
  // Deterministic varied arrival order.
  for(let i=records.length-1;i>0;i--){const j=((trial+1)*(i+13)*7919)%(i+1);[records[i],records[j]]=[records[j],records[i]];}
  const actual=run(records);
  check(normalizeDecodedTrace(actual.capture).trace.events.filter(e=>e.kind==="module-load").map(e=>e.processKey).join(",")===expected.join(","),"lifetime reuse oracle");
  check(!JSON.stringify(actual).includes("objectKey"),"privacy oracle");
}
console.log(n+" process identity bridge assertions passed");
