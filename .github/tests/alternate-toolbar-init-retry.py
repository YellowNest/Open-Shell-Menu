#!/usr/bin/env python3
"""Exercise the actual initialization and timer branches with deterministic API failures.

This is an isolated control-flow test, not a Windows UI test. The VM matrix
separately verifies real Explorer behavior.
"""
import pathlib
import subprocess
import tempfile

PATH = "Src/ClassicExplorer/ExplorerBHO.cpp"
BASELINE = "d3f3915847876be79bca0e696ac58ad554d47714"


def extract(source):
    probe = source.split("void CExplorerBHO::ProbeAlternateBand(", 1)[1]
    probe = probe.split("\n}\n", 1)[0]
    start = probe[probe.index("\tm_bProbedAlternateBand=true;"):]
    timer = source.split("LRESULT CALLBACK CExplorerBHO::AlternateHostProc(", 1)[1]
    timer = timer.split("if (uMsg==WM_TIMER && wParam==uIdSubclass)", 1)[1]
    timer = timer[timer.index("if (!pThis->LayoutAlternateBand()"):timer.index("\n\t\treturn 0;")]
    return start, timer


HARNESS = r"""
#include <cstdint>
#include <iostream>
#include <string>
using UINT_PTR = std::uintptr_t;
using HWND = void*;
struct Probe {
    bool m_bProbedAlternateBand=false, m_AlternateBand=false;
    HWND m_AlternateHost=nullptr;
    int m_AlternateTicks=0, clearCalls=0, killCalls=0;
    bool subclassOK=true, timerOK=true, subclassed=false, timer=false;
    enum Mode { Waiting, LayoutReady, NativeHandoff } mode=Waiting;
    static constexpr int AlternateHostProc=0;
    bool SetWindowSubclass(HWND, int, UINT_PTR, int) {
        return subclassed=subclassOK;
    }
    bool SetTimer(HWND, UINT_PTR, int, void*) { return timer=timerOK; }
    void KillTimer(HWND, UINT_PTR) { ++killCalls; timer=false; }
    void ClearAlternateBand() {
        ++clearCalls;
        if (m_AlternateHost) KillTimer(m_AlternateHost, (UINT_PTR)this);
        subclassed=false; m_AlternateBand=false; m_AlternateHost=nullptr;
    }
    bool LayoutAlternateBand() {
        if (mode==NativeHandoff) { ClearAlternateBand(); return false; }
        if (mode==LayoutReady) { m_AlternateBand=true; return true; }
        return false;
    }
    void Start(HWND host) {
        if (m_bProbedAlternateBand) return;
        @START@
    }
    void Tick(HWND hWnd) {
        auto pThis=this;
        [[maybe_unused]] auto uIdSubclass=(UINT_PTR)this;
        @TIMER@
    }
};
int main() {
    int window=0;
    HWND host=&window;
    int failures=0;
    auto check=[&](const char* name, bool pass) {
        std::cout << name << "=" << (pass?"PASS":"FAIL") << "\n";
        if (!pass) ++failures;
    };
    {
        Probe p;
        p.subclassOK=false;
        p.Start(host);
        bool failedCleanly=!p.m_bProbedAlternateBand && !p.m_AlternateHost && !p.timer;
        p.subclassOK=true;
        p.Start(host);
        check("subclass_retry", failedCleanly && p.subclassed && p.timer);
    }
    {
        Probe p;
        p.timerOK=false;
        p.Start(host);
        bool failedCleanly=!p.m_bProbedAlternateBand && !p.m_AlternateHost && !p.subclassed;
        p.timerOK=true;
        p.Start(host);
        check("timer_retry", failedCleanly && p.subclassed && p.timer);
    }
    {
        Probe p;
        p.Start(host);
        for (int i=0;i<39;++i) p.Tick(host);
        bool stillWaiting=p.timer && p.m_bProbedAlternateBand && p.m_AlternateTicks==39;
        p.Tick(host);
        bool released=!p.timer && !p.m_bProbedAlternateBand &&
            !p.m_AlternateHost && !p.subclassed && p.clearCalls==1;
        p.Start(host);
        check("timeout_retry", stillWaiting && released && p.timer && p.m_AlternateTicks==0);
    }
    {
        Probe p;
        p.Start(host);
        p.m_AlternateTicks=39;
        p.mode=Probe::NativeHandoff;
        p.Tick(host);
        check("native_handoff", p.m_bProbedAlternateBand && !p.m_AlternateHost &&
            !p.timer && p.clearCalls==1 && p.killCalls==1 && p.m_AlternateTicks==39);
    }
    {
        Probe p;
        p.Start(host);
        p.m_AlternateTicks=39;
        p.mode=Probe::LayoutReady;
        p.Tick(host);
        check("successful_layout", p.m_bProbedAlternateBand && p.m_AlternateBand &&
            p.timer && p.clearCalls==0);
    }
    return failures?1:0;
}
"""


def run(source, folder, name):
    start, timer = extract(source)
    cpp = folder / (name + ".cpp")
    exe = folder / name
    cpp.write_text(HARNESS.replace("@START@", start).replace("@TIMER@", timer), encoding="utf-8")
    subprocess.run(["c++", "-std=c++17", "-Wall", "-Wextra", str(cpp), "-o", str(exe)], check=True)
    result = subprocess.run([str(exe)], capture_output=True, text=True)
    print(name + ":\n" + result.stdout, end="")
    if result.returncode not in (0, 1):
        raise SystemExit(f"{name} exited unexpectedly: {result.returncode}")
    return dict(line.split("=", 1) for line in result.stdout.splitlines()), result.returncode


def main():
    before = subprocess.check_output(["git", "show", f"{BASELINE}:{PATH}"], text=True)
    after = pathlib.Path(PATH).read_text(encoding="utf-8-sig")
    with tempfile.TemporaryDirectory() as temp:
        folder = pathlib.Path(temp)
        old, old_rc = run(before, folder, "baseline")
        new, new_rc = run(after, folder, "candidate")
    expected = {"subclass_retry", "timer_retry", "timeout_retry", "native_handoff", "successful_layout"}
    if set(old) != expected or set(new) != expected:
        raise SystemExit("Missing or unexpected test results")
    if old_rc != 1 or {k for k,v in old.items() if v=="FAIL"} != expected-{"successful_layout"}:
        raise SystemExit("Baseline did not reproduce the expected defects")
    if new_rc != 0 or any(v!="PASS" for v in new.values()):
        raise SystemExit("Candidate failed a control-flow check")


if __name__ == "__main__":
    main()
