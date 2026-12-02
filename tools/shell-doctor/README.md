# Windows Shell Doctor — research prototype

Evidence-first offline analysis of Explorer application crashes and hangs. This is an independent research experiment, not an Open-Shell feature or a released product.

## Run

On Windows PowerShell, collect locally from the Application log (read-only):

```powershell
.\collect.ps1 -Days 7 -OutputPath .\events.json
````

With Node.js 20+ (Windows or Linux):

```sh
node cli.mjs events.json
node test.mjs
```

Input must be one Windows Application log snapshot. The analyzer accepts only Explorer events 1000 (Application Error) and 1002 (Application Hang); it groups reported fault modules and exception codes without assigning blame. No registry changes, extension disabling, networking or telemetry. The collector does not export event messages, user names or full paths. Module names and timestamps may still be sensitive; inspect before sharing. Missing named event fields are not guessed; event cap can truncate the snapshot. No ETW, live monitoring, visual UI or root-cause attribution yet. The collector requires validation against actual Windows logs and event schema variants. Synthetic tests cover analyzer behavior only.
