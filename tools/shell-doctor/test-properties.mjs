import {analyzeWindowsEvents} from "./analyze.mjs";
function propertyTests(analyze) {
  let seed=0x5e11d0c, count=0;
  function rand(n) { seed=(Math.imul(seed,1664525)+1013904223)>>>0;return Math.floor((seed/4294967296)*n); }
  function check(condition,label) {if(!condition)throw Error(label);count++;}
  function shuffle(a) { const result=a.slice();for(let i=result.length-1;i>0;i--){const j=rand(i+1);[result[i],result[j]]=[result[j],result[i]];}return result; }
  for(let trial=0;trial<1000;trial++){
    const events=[];let crashes=0,hangs=0,ignored=0,duplicates=0;
    const length=1+rand(40);
    for(let i=0;i<length;i++){
      const kind=rand(5), module=["ntdll.dll","C:\\private\\example.dll","unrecognized","shell32.dll"][rand(4)];
      const raw={eventId:kind===1?1002:1000,provider:kind===1?"Application Hang":"Application Error",app:kind===2?"other.exe":"explorer.exe",module,exceptionCode:"C0000005",timestamp:new Date(Date.UTC(2026,0,1,0,0,rand(60))).toISOString(),recordId:String(i+1)};
      events.push(raw);
      if(kind===2){ignored++;continue;}
      if(kind===1)hangs++;else crashes++;
      if(rand(4)===0){events.push({...raw,recordId:"0"+raw.recordId});duplicates++;}
    }
    const result=analyze(events);
    check(result.counts.accepted===crashes+hangs && result.counts.crashes===crashes && result.counts.hangs===hangs && result.counts.ignored===ignored && result.counts.duplicates===duplicates,"counter invariants");
    check(result.groups.reduce((n,g)=>n+g.count,0)===result.events.length,"group conservation");
    check(result.events.every((e,i)=>i===0||result.events[i-1].timestamp<=e.timestamp),"timeline sort");
    check(JSON.stringify(result)===JSON.stringify(analyze(shuffle(events))),"permutation invariance");
    check(!JSON.stringify(result).includes("private"),"path privacy");
  }
  const large=Array.from({length:10000},(_,i)=>({eventId:1000,provider:"Application Error",app:"explorer.exe",module:"example.dll",exceptionCode:"C0000005",timestamp:"2026-01-01T00:00:00Z",recordId:String(i+1)}));
  check(analyze(large).counts.accepted===10000,"maximum valid input");
  return count;
}
console.log(`${propertyTests(analyzeWindowsEvents)} deterministic property assertions passed`);
