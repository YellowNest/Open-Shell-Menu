import { analyzeWindowsEvents } from "./analyze.mjs";
function runTests(analyze) {
  let n=0; const check=(v,label)=>{if(!v)throw Error(label);n++};
  const base={eventId:1000,provider:"Application Error",timestamp:"2026-12-01T10:00:00Z",app:"C:\\Windows\\explorer.exe",module:"C:\\private\\KERNELBASE.dll",exceptionCode:"C0000005",recordId:"1"};
  const later={...base,recordId:"2",timestamp:"2026-12-01T10:01:00Z"};
  const hang={...base,eventId:1002,provider:"Application Hang",recordId:"3"};
  const r=analyze([later,base,hang,{...base,recordId:"01"}, {...base,app:"notepad.exe"}, {...base,provider:"wrong"},null]);
  check(r.counts.accepted===3,"accepted");
  check(r.counts.ignored===3,"ignored");
  check(r.counts.duplicates===1,"dedup normalized ID");
  check(r.counts.crashes===2 && r.counts.hangs===1,"kind counts");
  check(r.groups[0].count===2,"grouping");
  check(r.groups[0].reportedModule==="kernelbase.dll","basename normalization");
  check(r.groups[0].exceptionCode==="0xc0000005","exception normalization");
  check(r.groups[0].first==="2026-12-01T10:00:00.000Z" && r.groups[0].last==="2026-12-01T10:01:00.000Z","range");
  check(r.groups[1].reportedModule===null && r.groups[1].exceptionCode===null,"hang not attributed");
  check(!JSON.stringify(r).includes("private"),"no path leak");
  check(JSON.stringify(analyze([base,later,hang]))===JSON.stringify(analyze([hang,later,base])),"order independence");
  check(analyze([{...base,timestamp:"2026-02-30T00:00:00Z"}]).counts.ignored===1,"impossible date");
  check(analyze([{...base,module:"secret-token",exceptionCode:"secret-token"}]).events[0].reportedModule===null,"reject malformed module");
  check(analyze([{...base,module:"secret-token",exceptionCode:"secret-token"}]).events[0].exceptionCode===null,"reject malformed exception");
  check(analyze([]).counts.accepted===0,"empty");
  let collision=false;try{analyze([base,{...base,module:"other.dll"}])}catch{collision=true}check(collision,"conflict fails closed");
  let oversized=false;try{analyze(Array(10001).fill(base))}catch{oversized=true}check(oversized,"bounded input");
  let malformed=false;try{analyze({})}catch{malformed=true}check(malformed,"reject object input");
  return n;
}
console.log(`${runTests(analyzeWindowsEvents)} assertions passed`);
