// Evidence-only analysis of a single Windows Application log snapshot.
export function analyzeWindowsEvents(records) {
  if (!Array.isArray(records) || records.length > 10000) throw new TypeError("Expected an array of at most 10000 events");
  const groups = new Map(), seen = new Map();
  const events = [];
  let ignored = 0, duplicates = 0;
  const basename = value => {
    if (typeof value !== "string" || value.length > 1024) return null;
    const name = value.trim().split(/[\\/]/).pop().toLowerCase();
    return /^[a-z0-9][a-z0-9 ._+()-]{0,127}\.(exe|dll|ocx|cpl|drv)$/.test(name) ? name : null;
  };
  for (const raw of records) {
    if (!raw || typeof raw !== "object") { ignored++; continue; }
    const kind = raw.eventId === 1000 && raw.provider === "Application Error" ? "crash" :
      raw.eventId === 1002 && raw.provider === "Application Hang" ? "hang" : null;
    if (!kind || basename(raw.app) !== "explorer.exe" ||
        typeof raw.timestamp !== "string" ||
        !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,3})?Z$/.test(raw.timestamp) ||
        !Number.isFinite(Date.parse(raw.timestamp))) { ignored++; continue; }
    const timestamp = new Date(raw.timestamp).toISOString();
    if (timestamp.slice(0,19) !== raw.timestamp.slice(0,19)) { ignored++; continue; }
    const module = kind === "crash" ? basename(raw.module) : null;
    const exception = kind === "crash" && typeof raw.exceptionCode === "string" &&
      /^(?:0x)?[0-9a-f]{8}$/i.test(raw.exceptionCode) ? "0x" + raw.exceptionCode.replace(/^0x/i,"").toLowerCase() : null;
    const event = {timestamp, kind, reportedModule: module, exceptionCode: exception};
    if (typeof raw.recordId === "string" && /^\d{1,20}$/.test(raw.recordId)) {
      const key = raw.recordId.replace(/^0+(?=\d)/,"");
      const signature = JSON.stringify(event);
      if (seen.has(key)) {
        if (seen.get(key) !== signature) throw new Error("Conflicting records in a single log snapshot");
        duplicates++; continue;
      }
      seen.set(key, signature);
    }
    events.push(event);
    const key = JSON.stringify([kind,module,exception]);
    const g = groups.get(key) ?? {kind,reportedModule:module,exceptionCode:exception,count:0,first:timestamp,last:timestamp};
    g.count++;
    if (timestamp < g.first) g.first = timestamp;
    if (timestamp > g.last) g.last = timestamp;
    groups.set(key,g);
  }
  const compare = (a,b) => a < b ? -1 : a > b ? 1 : 0;
  events.sort((a,b) => compare(a.timestamp,b.timestamp) || compare(JSON.stringify(a),JSON.stringify(b)));
  return {schemaVersion:1,scope:"One Windows Application event log snapshot",interpretation:"Reported fault modules are observations, not proof of root cause.",
    counts:{accepted:events.length,ignored,duplicates,crashes:events.filter(e=>e.kind==="crash").length,hangs:events.filter(e=>e.kind==="hang").length},
    groups:[...groups.values()].sort((a,b)=>b.count-a.count || compare(JSON.stringify([a.kind,a.reportedModule,a.exceptionCode]),JSON.stringify([b.kind,b.reportedModule,b.exceptionCode]))),events};
}
