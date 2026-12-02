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
