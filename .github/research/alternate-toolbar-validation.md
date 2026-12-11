# Optional toolbar positioning — review evidence

Snapshot: 2026-12-11. This document is kept outside the production PR branch.

## Scope and provenance

- Base: Open-Shell/Open-Shell-Menu#2606, `7f3bea27eb782e8f81d5768ebc47eef2db66f354`.
- Clean positioning candidate: `97a41249629e0d4880b07f069d58526d920bb1ca`. One commit; four Classic Explorer files; 248 additions and one deletion.
- Standalone positioning installer: [run 48683105536](https://github.com/YellowNest/Open-Shell-Menu/actions/runs/48683105536), source `8fafc35b0596c1e63da68a4e95e2e193068fc8d5`.
- Combined installer: [run 48786491210](https://github.com/YellowNest/Open-Shell-Menu/actions/runs/48786491210), source `b3745170b662261f885eba1fab42a530cdea9175`, [artifact 16524525897](https://github.com/YellowNest/Open-Shell-Menu/actions/runs/48786491210/artifacts/16524525897), artifact SHA-256 `3a4d397585152d33b625982576762f53ff0406a4522b8e826acfd513748102a7`.
- Comparison of clean candidate and combined source shows only the four StartMenu source/project files from #2608 changed under Src/. The Classic Explorer implementation is identical.
- The combined installer is for user testing, not the scope of the positioning PR. The positioning change depends on #2606, not #2608.

## Selected test evidence

| Run | Scope | Passed | Failed | Running |
|---|---|---:|---:|---:|
| [48683105536](https://github.com/YellowNest/Open-Shell-Menu/actions/runs/48683105536) | Standalone positioning build and Windows checks | 7 | 0 | 0 |
| [48786491210](https://github.com/YellowNest/Open-Shell-Menu/actions/runs/48786491210) | Combined x86/x64, build and actual Recent Documents menu | 4 | 0 | 0 |
| [48788822851](https://github.com/YellowNest/Open-Shell-Menu/actions/runs/48788822851) | Combined native positioning | 3 | 0 | 0 |
| [48789012594](https://github.com/YellowNest/Open-Shell-Menu/actions/runs/48789012594) | OldExplorer/ExplorerPatcher dark theme | 1 | 0 | 0 |
| [48795262763](https://github.com/YellowNest/Open-Shell-Menu/actions/runs/48795262763) | OldExplorer/ExplorerPatcher light theme | 1 | 0 | 0 |
| [48795162144](https://github.com/YellowNest/Open-Shell-Menu/actions/runs/48795162144) | Combined 25H2 positioning | 6 | 2 | 0 |
| [48795198929](https://github.com/YellowNest/Open-Shell-Menu/actions/runs/48795198929) | Combined native KB5135566 | 4 | 0 | 1 |
| [48795524445](https://github.com/YellowNest/Open-Shell-Menu/actions/runs/48795524445) | Recent Documents on 25H2 | 1 | 0 | 0 |
| [48795524448](https://github.com/YellowNest/Open-Shell-Menu/actions/runs/48795524448) | Recent Documents on KB5135566 | 1 | 0 | 0 |
| [48797455726](https://github.com/YellowNest/Open-Shell-Menu/actions/runs/48797455726) | Additional combined DPI combinations | 3 | 0 | 0 |
| [48799643317](https://github.com/YellowNest/Open-Shell-Menu/actions/runs/48799643317) | Fixed/movable mode transitions and persisted position | 8 | 0 | 0 |
| [48803919107](https://github.com/YellowNest/Open-Shell-Menu/actions/runs/48803919107) | Same-guest normal/high-contrast/normal activation | 14 | 0 | 1 |
| [48800543937](https://github.com/YellowNest/Open-Shell-Menu/actions/runs/48800543937) | 25H2 contrast comparison | 3 | 1 | 1 |
| [48816010271](https://github.com/YellowNest/Open-Shell-Menu/actions/runs/48816010271) | Custom button layout geometry and navigation | 0 | 0 | 16 |

These are job counts, not counts of unique users or independent physical computers. Same-guest contrast transitions verify separate toolbar activation in each state; full mouse interaction checks in that workflow occur after returning to normal contrast.

## Independent confirmation

- [Shemp3, combined installer](https://github.com/Open-Shell/Open-Shell-Menu/issues/2365#issuecomment-7623414406): OldExplorer and ExplorerPatcher, movable toolbar, saved position restored when re-enabled, correct Recent Documents location.
- [User feedback thread](https://github.com/Open-Shell/Open-Shell-Menu/issues/2365): keep the user-facing experimental build distinct from the upstream change.

## Remaining limitations / review gates

- The older 25H2 revision 26200.6584 has not been conclusively validated for the independent toolbar row. The latest successful same-guest 25H2 contrast cases were 26200.8037.
- Incorrect guest OS version, foreground ownership failures, and guest restart timeouts are failed/inconclusive tests, not passing tests. Do not silently drop them.
- Customized toolbar test matrix is running. It verifies layout geometry and the standard navigation actions; do not infer exhaustive dropdown behavior from that result.
- Native rebar positioning and RTL layouts are intentionally unchanged. Per-monitor DPI transitions and all custom toolbar configurations are not exhaustively established.
- #2606 and #2608 are open, mergeable without conflicts, but GitHub reports blocked merge state. Do not claim maintainer approval.
- Keep the production PR limited to the four Classic Explorer files. Do not include experimental test harnesses or combined StartMenu changes.
