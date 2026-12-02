// Internal bridge from decoded native lifecycle observations to the adapter.
// Never serialize raw kernel object addresses; they can be reused.
export function assignProcessKeys(input) {
  const uint=(x,max)=>Number.isSafeInteger(x)&&x>=0&&x<=max;
  const keyOk=x=>typeof x==="string"&&/^[1-9]\d{0,19}$/.test(x)&&BigInt(x)<=18446744073709551615n;
  if(!input||input.schemaVersion!==1||!uint(input.durationUs,3600000000)||
    !(input.lostEvents===null||uint(input.lostEvents,Number.MAX_SAFE_INTEGER))||
    typeof input.truncated!=="boolean"||!Array.isArray(input.records)||input.records.length>10000)
    throw new TypeError("Invalid native capture envelope");
  const edges=[], images=[];
  for(const raw of input.records){
    if(!raw||!uint(raw.offsetUs,input.durationUs)||!uint(raw.targetPid,4294967295)||!raw.targetPid)
      throw new TypeError("Invalid native observation");
    const {kind,targetPid,offsetUs}=raw;
    if(kind==="image-load"){
      if(typeof raw.module!=="string"||raw.module.length>128||
        !/^[a-zA-Z0-9][a-zA-Z0-9 ._+()-]{0,127}$/.test(raw.module))
        throw new TypeError("Invalid native module basename");
      images.push({kind,targetPid,offsetUs,module:raw.module.toLowerCase()});
    }else if(kind==="process-start"||kind==="process-stop"){
      if(!keyOk(raw.objectKey)||(kind==="process-start"&&typeof raw.explorerBasename!=="boolean"))
        throw new TypeError("Invalid native lifecycle identity");
      edges.push({kind,targetPid,offsetUs,objectKey:raw.objectKey,explorerBasename:raw.explorerBasename});
    }else throw new TypeError("Unsupported native observation");
  }
  edges.sort((a,b)=>a.offsetUs-b.offsetUs||a.targetPid-b.targetPid);
  const byPid=new Map(),byObject=new Map(),lastPid=new Map(),lastObject=new Map();
  let next=0,preCaptureStops=0;
  const output=[];
  for(const e of edges){
    const {kind,targetPid,offsetUs,objectKey}=e;
    if(lastPid.get(targetPid)===offsetUs||lastObject.get(objectKey)===offsetUs)
      throw new TypeError("Ambiguous native lifecycle boundary");
    const pidOwner=byPid.get(targetPid),objectOwner=byObject.get(objectKey);
    if(kind==="process-start"){
      if(pidOwner||objectOwner)throw new TypeError("Overlapping native lifetimes");
      const owner={processKey:String(++next),targetPid,objectKey};
      byPid.set(targetPid,owner);byObject.set(objectKey,owner);
      output.push({kind,targetPid,offsetUs,processKey:owner.processKey,image:e.explorerBasename?"explorer.exe":"other.exe"});
    }else if(pidOwner&&pidOwner===objectOwner){
      output.push({kind,targetPid,offsetUs,processKey:pidOwner.processKey});
      byPid.delete(targetPid);byObject.delete(objectKey);
    }else if(!pidOwner&&!objectOwner&&!lastPid.has(targetPid)&&!lastObject.has(objectKey)){
      // No observed start; never infer a lifetime.
      preCaptureStops++;
    }else throw new TypeError("Unmatched native process stop");
    lastPid.set(targetPid,offsetUs);lastObject.set(objectKey,offsetUs);
  }
  const cmp=(a,b)=>a<b?-1:a>b?1:0;
  output.push(...images);
  output.sort((a,b)=>a.offsetUs-b.offsetUs||a.targetPid-b.targetPid||cmp(JSON.stringify(a),JSON.stringify(b)));
  return {capture:{schemaVersion:1,durationUs:input.durationUs,lostEvents:input.lostEvents,truncated:input.truncated,records:output},preCaptureStops};
}
