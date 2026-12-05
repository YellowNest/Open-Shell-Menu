// Isolated tests for the visibility transaction. No Explorer process is loaded.
#include "modern-titlebar-visibility.h"
#include <wrl.h>
#include <cstdio>
#include <thread>

using namespace ModernTitleBar;
using namespace Microsoft::WRL;

static unsigned int failures=0;
#define CHECK(expr) do { if (!(expr)) { std::printf("FAIL line %d: %s\n",__LINE__,#expr); ++failures; } } while (0)

class MockService final : public RuntimeClass<RuntimeClassFlags<ClassicCom>, IVisualTreeService>
{
public:
    enum class State { Default, Collapsed, ExternalLocal, Styled, Unknown, Ambiguous, InvalidIndex };
    State state=State::Default;
    unsigned int setCalls=0, clearCalls=0, createCalls=0, readCalls=0;
    bool failSet=false, changeOnFailedSet=false, failClear=false, ignoreSet=false, ignoreClear=false;
    bool failRead=false, failReadAfterSet=false, failCreate=false, badType=false;

    HRESULT STDMETHODCALLTYPE AdviseVisualTreeChange(IVisualTreeServiceCallback*) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE UnadviseVisualTreeChange(IVisualTreeServiceCallback*) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetEnums(unsigned int*,EnumType**) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE CreateInstance(BSTR type,BSTR value,InstanceHandle* result) override
    {
        ++createCalls;
        if (failCreate) return E_FAIL;
        if (!Equals(type,L"Microsoft.UI.Xaml.Visibility") || !Equals(value,L"Collapsed")) return E_INVALIDARG;
        *result=200;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPropertyValuesChain(InstanceHandle element,unsigned int* sc,
        PropertyChainSource** sources,unsigned int* vc,PropertyChainValue** values) override
    {
        ++readCalls;
        if (failRead || (failReadAfterSet && setCalls)) return E_FAIL;
        if (element!=100) return E_INVALIDARG;
        *sc=1;
        *vc=state==State::Ambiguous?2:1;
        *sources=static_cast<PropertyChainSource*>(CoTaskMemAlloc(sizeof(PropertyChainSource)*(*sc)));
        *values=static_cast<PropertyChainValue*>(CoTaskMemAlloc(sizeof(PropertyChainValue)*(*vc)));
        if (*sources) ZeroMemory(*sources,sizeof(PropertyChainSource)*(*sc));
        if (*values) ZeroMemory(*values,sizeof(PropertyChainValue)*(*vc));
        if (!*sources || !*values) return E_OUTOFMEMORY;
        auto& source=(*sources)[0];
        source.Source=(state==State::Collapsed || state==State::ExternalLocal)?BaseValueSourceLocal:
            state==State::Styled?BaseValueSourceStyle:
            state==State::Unknown?BaseValueSourceUnknown:BaseValueSourceDefault;
        for (unsigned int i=0;i<*vc;++i)
        {
            auto& v=(*values)[i];
            v.Index=17+i;
            v.Type=SysAllocString(badType?L"System.String":L"Microsoft.UI.Xaml.Visibility");
            v.PropertyName=SysAllocString(L"Visibility");
            v.Value=SysAllocString(state==State::Collapsed?L"Collapsed":L"Visible");
            v.PropertyChainIndex=state==State::InvalidIndex?1:0;
            if (!v.Type || !v.PropertyName || !v.Value) return E_OUTOFMEMORY;
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE SetProperty(InstanceHandle element,InstanceHandle value,unsigned int index) override
    {
        ++setCalls;
        if (element!=100 || value!=200 || index!=17) return E_INVALIDARG;
        if (failSet)
        {
            if (changeOnFailedSet) state=State::Collapsed;
            return E_FAIL;
        }
        if (!ignoreSet) state=State::Collapsed;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE ClearProperty(InstanceHandle element,unsigned int index) override
    {
        ++clearCalls;
        if (element!=100 || index!=17) return E_INVALIDARG;
        if (failClear) return E_FAIL;
        if (!ignoreClear) state=State::Default;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetCollectionCount(InstanceHandle,unsigned int*) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetCollectionElements(InstanceHandle,unsigned int,unsigned int*,CollectionElementValue**) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE AddChild(InstanceHandle,InstanceHandle,unsigned int) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE RemoveChild(InstanceHandle,unsigned int) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE ClearChildren(InstanceHandle) override { return E_NOTIMPL; }
};

struct Element
{
    VisualElement value={};
    Element()
    {
        value.Handle=100;
        value.Name=SysAllocString(L"FileExplorerSearchBox");
        value.Type=SysAllocString(L"Microsoft.UI.Xaml.Controls.AutoSuggestBox");
    }
    ~Element() { SysFreeString(value.Name); SysFreeString(value.Type); }
    Element(const Element&)=delete;
    Element& operator=(const Element&)=delete;
};

int main()
{
    using State=MockService::State;
    Element target;
    {
        auto m=Make<MockService>();
        VisibilityTransaction tx;
        CHECK(tx.Restore(m.Get())==S_FALSE);
        CHECK(tx.Hide(m.Get(),target.value)==S_OK);
        CHECK(tx.Active() && tx.Element()==100 && m->state==State::Collapsed);
        CHECK(FAILED(tx.Hide(m.Get(),target.value)) && m->setCalls==1);
        CHECK(tx.Restore(m.Get())==S_OK);
        CHECK(!tx.Active() && m->state==State::Default && m->clearCalls==1);
        CHECK(tx.Restore(m.Get())==S_FALSE && m->clearCalls==1);
    }
    for (State state : {State::Collapsed,State::ExternalLocal,State::Styled,State::Unknown,State::Ambiguous,State::InvalidIndex})
    {
        auto m=Make<MockService>(); m->state=state;
        VisibilityTransaction tx;
        CHECK(FAILED(tx.Hide(m.Get(),target.value)));
        CHECK(!tx.Active() && m->setCalls==0 && m->createCalls==0);
    }
    {
        auto m=Make<MockService>(); m->badType=true;
        VisibilityTransaction tx;
        CHECK(FAILED(tx.Hide(m.Get(),target.value)) && m->setCalls==0);
    }
    {
        auto m=Make<MockService>();
        VisibilityTransaction tx;
        VisualElement wrong=target.value; wrong.Handle=0;
        CHECK(FAILED(tx.Hide(m.Get(),wrong)) && m->readCalls==0);
        wrong=target.value; wrong.Name=nullptr;
        CHECK(FAILED(tx.Hide(m.Get(),wrong)) && m->readCalls==0);
    }
    {
        auto m=Make<MockService>(); m->failCreate=true;
        VisibilityTransaction tx;
        CHECK(FAILED(tx.Hide(m.Get(),target.value)) && !tx.Active() && m->setCalls==0);
    }
    for (bool changed : {false,true})
    {
        auto m=Make<MockService>(); m->failSet=true; m->changeOnFailedSet=changed;
        VisibilityTransaction tx;
        CHECK(FAILED(tx.Hide(m.Get(),target.value)) && tx.Active());
        CHECK(tx.Restore(m.Get())==S_OK && !tx.Active());
        CHECK(m->clearCalls==(changed?1u:0u) && m->state==State::Default);
    }
    {
        auto m=Make<MockService>(); m->ignoreSet=true;
        VisibilityTransaction tx;
        CHECK(FAILED(tx.Hide(m.Get(),target.value)) && tx.Active());
        CHECK(tx.Restore(m.Get())==S_OK && !tx.Active() && m->clearCalls==0);
    }
    {
        auto m=Make<MockService>(); m->failReadAfterSet=true;
        VisibilityTransaction tx;
        CHECK(FAILED(tx.Hide(m.Get(),target.value)) && tx.Active());
        m->failReadAfterSet=false;
        CHECK(tx.Restore(m.Get())==S_OK && !tx.Active());
    }
    {
        auto m=Make<MockService>();
        VisibilityTransaction tx;
        CHECK(tx.Hide(m.Get(),target.value)==S_OK);
        m->state=State::ExternalLocal;
        CHECK(FAILED(tx.Restore(m.Get())) && tx.Active() && m->clearCalls==0);
        tx.OnRemoved(100);
        CHECK(!tx.Active());
    }
    {
        auto m=Make<MockService>();
        VisibilityTransaction tx;
        CHECK(tx.Hide(m.Get(),target.value)==S_OK);
        m->failClear=true;
        CHECK(FAILED(tx.Restore(m.Get())) && tx.Active());
        m->failClear=false; m->ignoreClear=true;
        CHECK(FAILED(tx.Restore(m.Get())) && tx.Active());
        m->ignoreClear=false;
        CHECK(tx.Restore(m.Get())==S_OK && !tx.Active());
    }
    {
        auto m=Make<MockService>();
        VisibilityTransaction tx;
        HRESULT foreign=S_OK;
        std::thread t([&] { foreign=tx.Hide(m.Get(),target.value); });
        t.join();
        CHECK(foreign==RPC_E_WRONG_THREAD && m->readCalls==0);
        CHECK(tx.Hide(m.Get(),target.value)==S_OK);
        tx.OnRemoved(101); CHECK(tx.Active());
        std::thread u([&] { tx.OnRemoved(100); foreign=tx.Restore(m.Get()); });
        u.join();
        CHECK(foreign==RPC_E_WRONG_THREAD && tx.Active() && m->clearCalls==0);
        tx.OnRemoved(100); CHECK(!tx.Active() && tx.Restore(m.Get())==S_FALSE);
    }
    std::printf("Visibility transaction failures: %u\n",failures);
    return failures?1:0;
}
