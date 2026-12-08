// Disposable VM experiment only. Never load this DLL into a production shell.
#include "modern-titlebar-visibility.h"
#include <ocidl.h>
#include <wrl.h>
#include <atomic>
#include <memory>
#include <new>
#include <cstdio>

using Microsoft::WRL::ClassicCom;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Make;
using Microsoft::WRL::RuntimeClass;
using Microsoft::WRL::RuntimeClassFlags;
using ModernTitleBar::VisibilityTransaction;

// {A41E42D8-8E08-46D4-92C6-6C288887E55A}
static constexpr CLSID ProbeClsid={0xa41e42d8,0x8e08,0x46d4,{0x92,0xc6,0x6c,0x28,0x88,0x87,0xe5,0x5a}};
static constexpr wchar_t WindowClass[]=L"OpenShellTitleBarPrototype.A41E42D8";
static constexpr UINT ReadyMessage=WM_APP+1, FinishedMessage=WM_APP+2;

static void Log(const char* stage,HRESULT hr=S_OK)
{
    wchar_t path[MAX_PATH];
    DWORD length=GetTempPathW(MAX_PATH,path);
    if (!length || length>=MAX_PATH) return;
    if (wcscat_s(path,L"OpenShellTitleBarPrototype.log")) return;
    HANDLE file=CreateFileW(path,FILE_APPEND_DATA,FILE_SHARE_READ|FILE_SHARE_WRITE,
        nullptr,OPEN_ALWAYS,FILE_ATTRIBUTE_NORMAL,nullptr);
    if (file==INVALID_HANDLE_VALUE) return;
    char line[128];
    int count=sprintf_s(line,"%s 0x%08lX\r\n",stage,static_cast<unsigned long>(hr));
    DWORD written=0;
    if (count>0) WriteFile(file,line,static_cast<DWORD>(count),&written,nullptr);
    CloseHandle(file);
}

class Tap final : public RuntimeClass<RuntimeClassFlags<ClassicCom>,
    IObjectWithSite,IVisualTreeServiceCallback>
{
    ComPtr<IUnknown> site;
    ComPtr<IVisualTreeService> service;
    IStream* workerStream=nullptr; // transferred to worker after successful thread creation
    std::unique_ptr<VisibilityTransaction> transaction;
    std::atomic<bool> foreignThread{false};
    std::atomic<unsigned> namedAdds{0}, matchingAdds{0}, foreignAdds{0};
    DWORD owner=0;
    HWND window=nullptr;
    HANDLE stop=nullptr;
    InstanceHandle candidate=0;
    bool started=false, ambiguous=false, removed=false;
    enum class Phase { Waiting, Ready, Hidden, Restored, Failed };
    Phase phase=Phase::Waiting;

    static LRESULT CALLBACK WindowProc(HWND hwnd,UINT msg,WPARAM wp,LPARAM lp)
    {
        if (msg==WM_NCCREATE)
        {
            auto* self=static_cast<Tap*>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams);
            self->AddRef();
            SetWindowLongPtrW(hwnd,GWLP_USERDATA,reinterpret_cast<LONG_PTR>(self));
            return TRUE;
        }
        auto* self=reinterpret_cast<Tap*>(GetWindowLongPtrW(hwnd,GWLP_USERDATA));
        if (!self) return DefWindowProcW(hwnd,msg,wp,lp);
        if (msg==WM_NCDESTROY)
        {
            SetWindowLongPtrW(hwnd,GWLP_USERDATA,0);
            self->Release();
            return DefWindowProcW(hwnd,msg,wp,lp);
        }
        if (msg==ReadyMessage) { self->OnReady(static_cast<HRESULT>(wp)); return 0; }
        if (msg==FinishedMessage) { self->OnFinished(static_cast<HRESULT>(wp)); return 0; }
        if (msg==WM_TIMER && wp==1) { self->OnTimer(); return 0; }
        return DefWindowProcW(hwnd,msg,wp,lp);
    }

    static DWORD WINAPI Worker(void* context)
    {
        ComPtr<Tap> self;
        self.Attach(static_cast<Tap*>(context)); // reference transferred by SetSite
        const HRESULT init=CoInitializeEx(nullptr,COINIT_MULTITHREADED);
        HRESULT hr=init;
        ComPtr<IVisualTreeService> workerService;
        if (SUCCEEDED(init))
        {
            IStream* stream=self->workerStream;
            self->workerStream=nullptr;
            hr=CoGetInterfaceAndReleaseStream(stream,IID_PPV_ARGS(workerService.GetAddressOf()));
            Log("WORKER_UNMARSHAL",hr);
            if (SUCCEEDED(hr))
                hr=workerService->AdviseVisualTreeChange(self.Get());
        }
        if (!PostMessageW(self->window,ReadyMessage,static_cast<WPARAM>(hr),0))
        {
            Log("READY_POST_FAILED",HRESULT_FROM_WIN32(GetLastError()));
            SetEvent(self->stop);
        }
        if (SUCCEEDED(hr))
        {
            if (WaitForSingleObject(self->stop,45000)!=WAIT_OBJECT_0)
            {
                Log("WORKER_TIMEOUT",HRESULT_FROM_WIN32(ERROR_TIMEOUT));
                hr=HRESULT_FROM_WIN32(ERROR_TIMEOUT);
            }
            const HRESULT unadvise=workerService->UnadviseVisualTreeChange(self.Get());
            if (FAILED(unadvise) || SUCCEEDED(hr)) hr=unadvise;
        }
        workerService.Reset();
        if (!PostMessageW(self->window,FinishedMessage,static_cast<WPARAM>(hr),0))
            Log("FINISHED_POST_FAILED",HRESULT_FROM_WIN32(GetLastError()));
        if (SUCCEEDED(init)) CoUninitialize();
        return 0;
    }

    void Fail(const char* stage,HRESULT hr)
    {
        KillTimer(window,1);
        phase=Phase::Failed;
        Log(stage,hr);
        if (transaction && transaction->Active())
            Log("FAILURE_ROLLBACK",transaction->Restore(service.Get()));
        SetEvent(stop);
    }

    void OnReady(HRESULT hr)
    {
        if (phase!=Phase::Waiting) return;
        Log("ADVISE",hr);
        if (FAILED(hr)) { Fail("ADVISE_FAILED",hr); return; }
        phase=Phase::Ready;
        if (!SetTimer(window,1,1000,nullptr))
            Fail("READY_TIMER_FAILED",HRESULT_FROM_WIN32(GetLastError()));
    }

    void OnTimer()
    {
        KillTimer(window,1);
        if (phase==Phase::Ready)
        {
            if (!candidate || ambiguous || foreignThread.load() || removed)
            {
                Log("OWNER_THREAD",static_cast<HRESULT>(owner));
                Log("NAMED_ADDS",static_cast<HRESULT>(namedAdds.load()));
                Log("MATCHING_ADDS",static_cast<HRESULT>(matchingAdds.load()));
                Log("FOREIGN_ADDS",static_cast<HRESULT>(foreignAdds.load()));
                Log("CANDIDATE_PRESENT",candidate?S_OK:S_FALSE);
                Log("CANDIDATE_AMBIGUOUS",ambiguous?S_FALSE:S_OK);
                Log("CANDIDATE_REMOVED",removed?S_FALSE:S_OK);
                Fail("TARGET_NOT_UNIQUE_ON_OWNER",E_UNEXPECTED); return;
            }
            Log("READ_ONLY_OWNER_CANDIDATE",S_OK);
            Fail("READ_ONLY_PROBE_COMPLETE",E_ABORT); return;
            // Arm the recovery timer before making any change.
            if (!SetTimer(window,1,15000,nullptr))
            { Fail("RESTORE_TIMER_FAILED",E_FAIL); return; }

            VisualElement element={};
            element.Handle=candidate;
            element.Name=SysAllocString(L"FileExplorerSearchBox");
            element.Type=SysAllocString(L"Microsoft.UI.Xaml.Controls.AutoSuggestBox");
            HRESULT hr=E_OUTOFMEMORY;
            if (element.Name && element.Type)
                hr=transaction->Hide(service.Get(),element,Log);
            SysFreeString(element.Name); SysFreeString(element.Type);
            if (FAILED(hr) || !transaction->Active() || removed)
            { Fail("HIDE_FAILED",FAILED(hr)?hr:E_UNEXPECTED); return; }
            phase=Phase::Hidden;
            Log("HIDDEN");
        }
        else if (phase==Phase::Hidden)
        {
            if (!transaction->Active() || removed || ambiguous || foreignThread.load())
            { Fail("TARGET_CHANGED",E_UNEXPECTED); return; }
            HRESULT hr=transaction->Restore(service.Get());
            if (FAILED(hr)) { Fail("RESTORE_FAILED",hr); return; }
            phase=Phase::Restored;
            Log("RESTORED");
            SetEvent(stop);
        }
    }

    void OnFinished(HRESULT hr)
    {
        KillTimer(window,1);
        if (transaction && transaction->Active())
        {
            Log("FINAL_ROLLBACK",transaction->Restore(service.Get()));
            phase=Phase::Failed;
        }
        Log(phase==Phase::Restored && SUCCEEDED(hr) ? "DONE" : "FAILED",
            FAILED(hr)?hr:(phase==Phase::Restored?S_OK:E_FAIL));
        // If COM initialization failed, the owner must release the marshal packet.
        if (workerStream)
        {
            Log("MARSHAL_CLEANUP",CoReleaseMarshalData(workerStream));
            workerStream->Release(); workerStream=nullptr;
        }
        // Worker is done using the service. Keep the module loaded for this
        // disposable process; XAML diagnostics has no session teardown API.
        if (SUCCEEDED(hr)) { service.Reset(); site.Reset(); }
        HWND hwnd=window;
        window=nullptr;
        DestroyWindow(hwnd);
    }

public:
    ~Tap() { if (stop) CloseHandle(stop); }

    HRESULT STDMETHODCALLTYPE SetSite(IUnknown* siteObject) override
    {
        if (!siteObject)
        {
            if (owner==GetCurrentThreadId() && window && stop)
                Fail("SITE_DETACHED",E_ABORT);
            return S_OK;
        }
        if (started) return E_UNEXPECTED;
        started=true;
        owner=GetCurrentThreadId();
        site=siteObject;
        HRESULT hr=site.As(&service);
        if (FAILED(hr)) { Log("SERVICE_QI_FAILED",hr); return hr; }
        transaction.reset(new(std::nothrow) VisibilityTransaction);
        if (!transaction) return E_OUTOFMEMORY;
        stop=CreateEventW(nullptr,TRUE,FALSE,nullptr);
        if (!stop) return HRESULT_FROM_WIN32(GetLastError());
        HMODULE module=nullptr;
        if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS|GET_MODULE_HANDLE_EX_FLAG_PIN,
            reinterpret_cast<LPCWSTR>(&WindowProc),&module))
            return HRESULT_FROM_WIN32(GetLastError());
        WNDCLASSW cls={};
        cls.hInstance=module; cls.lpfnWndProc=WindowProc; cls.lpszClassName=WindowClass;
        if (!RegisterClassW(&cls)) return HRESULT_FROM_WIN32(GetLastError());
        window=CreateWindowExW(0,WindowClass,L"",0,0,0,0,0,HWND_MESSAGE,nullptr,module,this);
        if (!window) return HRESULT_FROM_WIN32(GetLastError());
        hr=CoMarshalInterThreadInterfaceInStream(__uuidof(IVisualTreeService),service.Get(),&workerStream);
        Log("OWNER_MARSHAL",hr);
        if (FAILED(hr)) { DestroyWindow(window); window=nullptr; return hr; }
        AddRef();
        HANDLE thread=CreateThread(nullptr,0,Worker,this,0,nullptr);
        if (!thread)
        {
            hr=HRESULT_FROM_WIN32(GetLastError());
            Log("MARSHAL_CLEANUP",CoReleaseMarshalData(workerStream));
            workerStream->Release(); workerStream=nullptr;
            Release(); DestroyWindow(window); window=nullptr;
            return hr;
        }
        CloseHandle(thread);
        Log("OWNER_THREAD",static_cast<HRESULT>(owner));
        Log("SITE_READY");
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE GetSite(REFIID iid,void** out) override
    {
        if (!out) return E_POINTER;
        *out=nullptr;
        return site ? site.CopyTo(iid,out) : E_FAIL;
    }

    HRESULT STDMETHODCALLTYPE OnVisualTreeChange(ParentChildRelation,VisualElement element,
        VisualMutationType mutation) override
    {
        if (mutation==Add && ModernTitleBar::Equals(element.Name,L"FileExplorerSearchBox"))
        {
            ++namedAdds;
            Log("NAMED_ADD_THREAD",static_cast<HRESULT>(GetCurrentThreadId()));
            if (ModernTitleBar::IsSearchBox(element)) ++matchingAdds;
            else Log("NAMED_ADD_TYPE_MISMATCH",E_UNEXPECTED);
        }
        if (GetCurrentThreadId()!=owner)
        {
            if (ModernTitleBar::IsSearchBox(element))
            {
                foreignThread.store(true);
                if (mutation==Add) ++foreignAdds;
            }
            return S_OK;
        }
        if (mutation==Remove)
        {
            if (candidate && candidate==element.Handle)
            {
                candidate=0;
                if (transaction->Active()) { removed=true; transaction->OnRemoved(element.Handle); }
            }
            return S_OK;
        }
        if (mutation!=Add || !ModernTitleBar::Equals(element.Name,L"FileExplorerSearchBox"))
            return S_OK;
        if (!ModernTitleBar::IsSearchBox(element))
        { ambiguous=true; Log("TARGET_TYPE_MISMATCH",E_UNEXPECTED); return S_OK; }
        if (candidate && candidate!=element.Handle)
        { ambiguous=true; Log("MULTIPLE_OWNER_CANDIDATES",E_UNEXPECTED); }
        candidate=element.Handle;
        return S_OK;
    }
};

class Factory final : public RuntimeClass<RuntimeClassFlags<ClassicCom>,IClassFactory>
{
public:
    HRESULT STDMETHODCALLTYPE CreateInstance(IUnknown* outer,REFIID iid,void** out) override
    {
        if (!out) return E_POINTER;
        *out=nullptr;
        if (outer) return CLASS_E_NOAGGREGATION;
        auto tap=Make<Tap>();
        return tap ? tap.CopyTo(iid,out) : E_OUTOFMEMORY;
    }
    HRESULT STDMETHODCALLTYPE LockServer(BOOL) override { return S_OK; }
};

// x64 export aliases avoid redeclaring SDK COM entry points with different linkage.
#pragma comment(linker, "/EXPORT:DllGetClassObject=ProbeGetClassObject")
#pragma comment(linker, "/EXPORT:DllCanUnloadNow=ProbeCanUnloadNow")
extern "C" HRESULT WINAPI ProbeGetClassObject(REFCLSID clsid,REFIID iid,void** out)
{
    if (!out) return E_POINTER;
    *out=nullptr;
    if (!IsEqualCLSID(clsid,ProbeClsid)) return CLASS_E_CLASSNOTAVAILABLE;
    auto factory=Make<Factory>();
    return factory ? factory.CopyTo(iid,out) : E_OUTOFMEMORY;
}
extern "C" HRESULT WINAPI ProbeCanUnloadNow() { return S_FALSE; }
