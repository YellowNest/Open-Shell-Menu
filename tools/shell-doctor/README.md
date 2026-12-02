# Windows Shell Doctor — research prototype

Evidence-first offline analysis of Explorer application crashes and hangs. This is an independent research experiment, not an Open-Shell feature or a released product.

## Run

On Windows PowerShell, collect locally from the Application log (read-only):

```powershell
.\collect.ps1 -Days 7 -OutputPath .\events.json
```

With Node.js 20+ (Windows or Linux):

```sh
node cli.mjs events.json
node test.mjs
node test-properties.mjs
```

Input must be one Windows Application log snapshot. The analyzer accepts only Explorer events 1000 (Application Error) and 1002 (Application Hang); it groups reported fault modules and exception codes without assigning blame. No registry changes, extension disabling, networking or telemetry. The collector does not export event messages, user names or full paths. Module names and timestamps may still be sensitive; inspect before sharing. Named event fields and two strictly recognized classic positional layouts are supported; unknown or mixed layouts are ignored; event cap can truncate the snapshot. No ETW, live monitoring, visual UI or root-cause attribution yet. The collector requires validation against actual Windows logs and event schema variants. Deterministic property tests exercise count conservation, sorting, duplicate handling, permutation invariance, privacy and the input limit. Windows schema fixtures can be run with `./test-event-data.ps1` in PowerShell; they are synthetic, based on publicly documented examples of modern and classic Application log schemas. Windows CI additionally attempts real local log collection, but fixture success alone cannot establish real Windows coverage.

Schema references: [modern crash event](https://learn.microsoft.com/en-gb/answers/questions/3840211/windows-11-explorer-exe-crash-just-after-opens-err), [classic crash event](https://learn.microsoft.com/en-us/answers/questions/3771798/file-windows-explorer-crashes), [classic hang event](https://learn.microsoft.com/en-us/answers/questions/3263388/event-1002-application-hang).

## Explorer module snapshots (experimental)

```powershell
.\collect-modules.ps1
.\test-module-inventory.ps1
```

The snapshot enumerates loaded module basenames of local Explorer processes without modifying the registry, starting a process, attaching a debugger, reading module contents or sending data over a network. Process/session IDs and timestamps remain in the report; module names may be sensitive. Unknown or inaccessible processes are explicitly reported rather than classified as healthy. Reports bound processing to 32 Explorer processes and 4,096 names per process. Names are deduplicated and paths omitted. The snapshot is non-atomic and cannot establish historical module activity, publisher identity or root cause. Windows CI additionally attempts real enumeration of the test PowerShell process, so a runner with no interactive Explorer instance still exercises the underlying read-only module API. This does not substitute for validation on a physical Explorer session.

## Normalized trace correlation (research)

`correlate-trace.mjs` accepts a single-boot, single-clock normalized capture (schemaVersion 1). The envelope requires durationUs (0–3,600,000,000), lostEvents (nonnegative integer or null for unknown), truncated (boolean), and up to 10,000 events. Each event requires a relative integer offsetUs, positive uint32 pid, and a canonical decimal uint64 processKey identifying the **target process instance**. Supported kinds are process-start (image), process-stop, module-load (module), crash and hang. Crash/hang markers must have a verified process instance and occurrence time; delayed event-log publication timestamps must not be substituted without evidence. Only instances with a unique observed Explorer start and consistent PID/lifetime are correlated. The correlator independently rejects overlapping or equal-boundary lifetimes for one PID, including conflicting non-Explorer lifetimes, rather than relying solely on adapter validation. No prior activity is inferred for processes already running before capture. The 30-second lookback includes observations strictly before the marker and returns at most 32 load records, plus total and omitted counts. Results never include raw process keys or full paths. Loss and truncation are surfaced, not silently interpreted as healthy. The output cannot attribute causation, publisher trust or faults to loaded modules.

Run `node test-correlation.mjs` for deterministic fixtures and 500 randomized oracle comparisons. The decoded-record adapter below is implemented, but actual ETW collection and native event decoding are **not implemented yet**; the existing Application-log and module-snapshot collectors do not supply this format. Future adapter must verify the target process identity rather than blindly copy event-header PID or process-start key, distinguish image load from rundown/unload, preserve a common clock, capture loss statistics and stop only its own session. Relevant Windows API documentation: [Image_Load](https://learn.microsoft.com/en-us/windows/win32/etw/image-load), [Process_V2](https://learn.microsoft.com/en-us/windows/win32/etw/process-v2), [ENABLE_TRACE_PARAMETERS](https://learn.microsoft.com/en-us/windows/win32/api/evntrace/ns-evntrace-enable_trace_parameters), [EVENT_TRACE_PROPERTIES](https://learn.microsoft.com/en-us/windows/win32/api/evntrace/ns-evntrace-event_trace_properties).

### Decoded-record adapter

`normalize-trace.mjs` takes the same capture duration/loss/truncation envelope with a `records` array instead of `events`. Input records must come from a trusted decoder using the documented payload target PID (`targetPid`), not the event header PID. Each record requires a relative integer `offsetUs` and a supported kind. Process starts and stops require a canonical decimal uint64 `processKey`; starts also require `image`. Image-load records require `module`. Rundown and unload records are excluded. Crash/hang markers require an independently verified process key and occurrence time, not merely a PID or publication timestamp. Input is limited to 10,000 records and one hour. All records must use a single clock and boot.

The adapter preserves non-Explorer lifetimes internally to detect PID reuse, rejects overlapping/ambiguous lifetimes and conflicting keys, excludes timestamps exactly on process boundaries, and refuses PID-only module attribution when loss is nonzero/unknown, capture is truncated, or lifecycle metadata is globally malformed. It emits only observed Explorer instances with sanitized basenames. A zero reported loss count is not proof that the decoder classified every event correctly. Counters distinguish rejected, excluded, ambiguous, unmatched and emitted records. The intermediate trace contains local process keys; it is not intended for public sharing. The correlation report strips those keys. Native capture and decoder validation remain necessary. Run `node test-normalize-trace.mjs` (1,000 deterministic randomized lifecycle scenarios plus focused fixtures).

## Native ETW session ownership (research)

The native C++17 harness exercises a small, noncopyable session owner and, on Windows, the actual StartTraceW and ControlTraceW APIs. The Windows test creates an independently named real-time session, enables no providers, queries its state, attempts a duplicate-name start, verifies the original session remains active, stops the owned session, and verifies cleanup after scope exit. It writes no ETL file and captures no event payloads. Requested buffer counts are not guaranteed effective bounds because ETW may adjust them. The test needs Windows trace-control permissions; access denial is a visible failure rather than a silent pass. The destructor provides best-effort cleanup; forced termination, OS errors and failed stops can still leave a session active. This harness does not implement a production capture controller or an ETW consumer.

```sh
cmake -S native -B build/native -DCMAKE_BUILD_TYPE=Release
cmake --build build/native --config Release
ctest --test-dir build/native -C Release --verbose --timeout 30
```

The portable mock tests cover failed starts, ownership, explicit stop, idempotency, retry, terminal status codes and exception unwinding. Native Windows integration is separately tested in CI. References: [StartTraceW](https://learn.microsoft.com/en-us/windows/win32/api/evntrace/nf-evntrace-starttracew), [ControlTraceW](https://learn.microsoft.com/en-us/windows/win32/api/evntrace/nf-evntrace-controltracew), [EVENT_TRACE_PROPERTIES](https://learn.microsoft.com/en-us/windows/win32/etw/event-trace-properties).

### Native callback buffer and QPC clock conversion

The portable native trace buffer preallocates storage for up to 10,000 records, performs no allocation in append, and counts dropped records on overflow. It has a strict single-writer contract: the capture callback thread owns it and reports must be read only after that thread joins. It is not a concurrent queue. QPC conversion requires one known capture clock and frequency, uses checked integer arithmetic, rejects pre-origin and out-of-window timestamps (including fractional ticks beyond the requested duration), and preserves the output on failure. Frequencies above 1 GHz are conservatively rejected. Conversion floors to microseconds; the downstream adapter excludes ambiguous equal-time boundaries rather than inventing event order. The buffer's loss counter must be incorporated into truncation metadata by the future collector. No live ETW events are collected by these portable components. The native tests run on Windows and Linux; Linux also runs Clang AddressSanitizer and UndefinedBehaviorSanitizer in CI.

### Isolated ETW transport smoke test

The Windows-only native delivery test creates an independently named ETW session and a random, per-test synthetic provider. It enables only that provider, sends eight integer payloads, consumes them using OpenTraceW and ProcessTrace, and checks delivery, payload identity, raw QPC conversion, loss counters, and cleanup. Callback storage is bounded and owned until the reader thread joins. The test stops its own session before joining, uses CloseTrace on stop failure, and has an outer CTest timeout. It does not collect Explorer or system-wide events and does not prove that the production provider schemas are supported. ETW permissions and Windows CI execution remain prerequisites.

Research CI publishes a separate commit status `shell-doctor/research-ci` linking to the run. Only the two reporting jobs in this fork's research branch receive status-write permission; the actual test jobs keep read-only permissions. The final status reflects both test matrices. A missing or pending status is not a successful test result. The linked jobs remain the authoritative evidence.

### Classic image payload decoder (research)

The portable decoder handles only the documented [Image_Load](https://learn.microsoft.com/en-us/windows/win32/etw/image-load) payload layout after a caller verifies the event schema and pointer width. It extracts the payload target PID and a bounded ASCII basename, discards addresses and paths, and excludes unload/rundown. Synthetic 32/64-bit fixtures exercise truncation and invalid input. It is not yet wired to ETW; provider/version verification, actual Windows payload comparison, process lifecycle decoding and capture-local identity assignment remain required. The documented Process_V2 UniqueProcessKey is a kernel object address, not a guaranteed never-reused identifier; do not export it or assume uniqueness across lifetimes.

The schema gate accepts only the documented [Image version 2 GUID](https://learn.microsoft.com/en-us/windows/win32/etw/image) with a classic header and exactly one explicit 32/64-bit width flag. String-only and WPP records are rejected. Header mapping is still synthetic; real EVENT_RECORD integration and TDH comparison remain pending.

The Windows-only EVENT_RECORD adapter maps the SDK header fields and borrows the payload only during decoding. Its synthetic SDK-structure tests verify that the payload PID, not the header PID, is used and that unsupported flags, versions and malformed buffers preserve the output. Live kernel provider delivery and independent TDH comparison remain unverified.
