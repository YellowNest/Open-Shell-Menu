import { readFileSync, statSync } from "node:fs";
import { analyzeWindowsEvents } from "./analyze.mjs";
try {
  if (process.argv.length !== 3) throw new Error("Usage: node cli.mjs events.json");
  const file=process.argv[2];
  const stat=statSync(file);
  if (!stat.isFile() || stat.size > 16*1024*1024) throw new Error("Expected a regular file of at most 16 MiB");
  const records=JSON.parse(readFileSync(file,"utf8").replace(/^\uFEFF/,""));
  console.log(JSON.stringify(analyzeWindowsEvents(records),null,2));
} catch(e) { console.error("Analysis failed: " + e.message); process.exitCode=1; }
