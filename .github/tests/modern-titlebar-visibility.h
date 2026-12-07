// Experimental XAML visibility transaction. Not linked into Classic Explorer.
// Requires an existing diagnostic session and execution on its owning UI thread.
#pragma once
#include <windows.h>
#include <oleauto.h>
#include <xamlom.h>
#include <cwchar>

namespace ModernTitleBar
{
inline bool Equals(BSTR value, const wchar_t* expected)
{
    return value && SysStringLen(value)==wcslen(expected) && wcscmp(value,expected)==0;
}

struct PropertyChain
{
    unsigned int sourceCount=0, valueCount=0;
    PropertyChainSource* sources=nullptr;
    PropertyChainValue* values=nullptr;
    PropertyChain()=default;
    PropertyChain(const PropertyChain&)=delete;
    PropertyChain& operator=(const PropertyChain&)=delete;
    ~PropertyChain()
    {
        if (values)
            for (unsigned int i=0;i<valueCount;++i)
            {
                auto& v=values[i];
                SysFreeString(v.Type); SysFreeString(v.DeclaringType);
                SysFreeString(v.ValueType); SysFreeString(v.ItemType);
                SysFreeString(v.Value); SysFreeString(v.PropertyName);
            }
        if (sources)
            for (unsigned int i=0;i<sourceCount;++i)
            {
                auto& s=sources[i];
                SysFreeString(s.TargetType); SysFreeString(s.Name);
                SysFreeString(s.SrcInfo.FileName); SysFreeString(s.SrcInfo.Hash);
            }
        CoTaskMemFree(values); CoTaskMemFree(sources);
    }
    HRESULT Read(IVisualTreeService* service, InstanceHandle element)
    {
        return service->GetPropertyValuesChain(element,&sourceCount,&sources,&valueCount,&values);
    }
};

inline bool IsSearchBox(const VisualElement& element)
{
    return element.Handle!=0 && Equals(element.Name,L"FileExplorerSearchBox") &&
        Equals(element.Type,L"Microsoft.UI.Xaml.Controls.AutoSuggestBox");
}

// Only overwrite a uniquely identified, visible, default-valued property.
// A local, animated, styled, unknown, or ambiguous value is not ours to replace.
inline const PropertyChainValue* FindVisibility(const PropertyChain& chain, bool& hasLocal)
{
    hasLocal=false;
    const PropertyChainValue* effective=nullptr;
    if (!chain.values || !chain.sources) return nullptr;
    for (unsigned int i=0;i<chain.valueCount;++i)
    {
        const auto& v=chain.values[i];
        if (!Equals(v.PropertyName,L"Visibility")) continue;
        if (v.PropertyChainIndex>=chain.sourceCount) return nullptr;
        if (chain.sources[v.PropertyChainIndex].Source==BaseValueSourceLocal) hasLocal=true;
        if (!v.Overridden)
        {
            if (effective) return nullptr;
            effective=&v;
        }
    }
    return effective;
}

class VisibilityTransaction
{
    const DWORD m_thread=GetCurrentThreadId();
    InstanceHandle m_element=0;
    unsigned int m_index=0;
public:
    VisibilityTransaction()=default;
    VisibilityTransaction(const VisibilityTransaction&)=delete;
    VisibilityTransaction& operator=(const VisibilityTransaction&)=delete;
    bool Active() const { return m_element!=0; }
    InstanceHandle Element() const { return m_element; }

    HRESULT Hide(IVisualTreeService* service,const VisualElement& element,
        void (*trace)(const char*,HRESULT)=nullptr)
    {
        if (GetCurrentThreadId()!=m_thread) return RPC_E_WRONG_THREAD;
        if (!service || !IsSearchBox(element) || Active()) return E_INVALIDARG;
        PropertyChain chain;
        HRESULT hr=chain.Read(service,element.Handle);
        if (trace) trace("READ_VISIBILITY_CHAIN",hr);
        if (FAILED(hr)) return hr;
        bool local=false;
        const auto* v=FindVisibility(chain,local);
        if (trace)
        {
            trace("CHAIN_VALUE_COUNT",static_cast<HRESULT>(chain.valueCount));
            trace("CHAIN_SOURCE_COUNT",static_cast<HRESULT>(chain.sourceCount));
            trace("CHAIN_HAS_LOCAL",local?S_FALSE:S_OK);
            if (v)
            {
                trace("CHAIN_PROPERTY_INDEX",static_cast<HRESULT>(v->Index));
                trace("CHAIN_EFFECTIVE_SOURCE",static_cast<HRESULT>(
                    chain.sources[v->PropertyChainIndex].Source));
                trace("CHAIN_TYPE_MATCH",Equals(v->Type,L"Microsoft.UI.Xaml.Visibility")?S_OK:S_FALSE);
                trace("CHAIN_VALUE_TYPE_MATCH",Equals(v->ValueType,L"Microsoft.UI.Xaml.Visibility")?S_OK:S_FALSE);
                trace("CHAIN_VISIBLE_MATCH",Equals(v->Value,L"Visible")?S_OK:S_FALSE);
                // Encode the bounded enum representation without guessing its format.
                const UINT length=v->Value?SysStringLen(v->Value):0;
                trace("CHAIN_VALUE_LENGTH",static_cast<HRESULT>(length));
                for (UINT i=0;i<length && i<64;++i)
                    trace("CHAIN_VALUE_UTF16",static_cast<HRESULT>(v->Value[i]));
            }
        }
        const char* rejection=nullptr;
        if (!v) rejection="REJECT_EFFECTIVE_VISIBILITY";
        else if (local) rejection="REJECT_LOCAL_VALUE";
        else if (!Equals(v->Type,L"Microsoft.UI.Xaml.Visibility")) rejection="REJECT_PROPERTY_TYPE";
        else if (!Equals(v->Value,L"Visible")) rejection="REJECT_PROPERTY_VALUE";
        else if (chain.sources[v->PropertyChainIndex].Source!=BaseValueSourceDefault)
            rejection="REJECT_PROPERTY_SOURCE";
        if (rejection)
        {
            hr=HRESULT_FROM_WIN32(ERROR_NOT_SUPPORTED);
            if (trace) trace(rejection,hr);
            return hr;
        }

        BSTR type=SysAllocString(v->Type), value=SysAllocString(L"Collapsed");
        if (!type || !value) { SysFreeString(type); SysFreeString(value); return E_OUTOFMEMORY; }
        InstanceHandle collapsed=0;
        hr=service->CreateInstance(type,value,&collapsed);
        if (trace) trace("CREATE_COLLAPSED_INSTANCE",hr);
        SysFreeString(type); SysFreeString(value);
        if (FAILED(hr)) return hr;
        if (!collapsed) return E_UNEXPECTED;
        // Record ownership before SetProperty in case a synchronous callback
        // observes a change; the session must verify and roll back on failure.
        m_element=element.Handle; m_index=v->Index;
        hr=service->SetProperty(m_element,collapsed,m_index);
        if (trace) trace("SET_VISIBILITY_PROPERTY",hr);
        if (FAILED(hr)) return hr; // caller must still inspect/restore
        if (!Active()) return E_UNEXPECTED; // removed during the call
        PropertyChain after;
        hr=after.Read(service,m_element);
        if (trace) trace("READ_AFTER_SET",hr);
        if (FAILED(hr)) return hr;
        const auto* changed=FindVisibility(after,local);
        if (!changed || !local || changed->Index!=m_index ||
            !Equals(changed->Type,L"Microsoft.UI.Xaml.Visibility") ||
            !Equals(changed->Value,L"Collapsed") ||
            after.sources[changed->PropertyChainIndex].Source!=BaseValueSourceLocal)
            return E_UNEXPECTED;
        return S_OK;
    }

    HRESULT Restore(IVisualTreeService* service)
    {
        if (GetCurrentThreadId()!=m_thread) return RPC_E_WRONG_THREAD;
        if (!service) return E_POINTER;
        if (!Active()) return S_FALSE;
        PropertyChain chain;
        HRESULT hr=chain.Read(service,m_element);
        if (FAILED(hr)) return hr;
        bool local=false;
        const auto* v=FindVisibility(chain,local);
        // A failed setter may have left the original default unchanged.
        if (v && !local && v->Index==m_index &&
            Equals(v->Type,L"Microsoft.UI.Xaml.Visibility") &&
            Equals(v->Value,L"Visible") &&
            chain.sources[v->PropertyChainIndex].Source==BaseValueSourceDefault)
        { m_element=0; m_index=0; return S_OK; }
        // Never clear a value which no longer matches the override.
        if (!v || !local || v->Index!=m_index ||
            !Equals(v->Type,L"Microsoft.UI.Xaml.Visibility") ||
            !Equals(v->Value,L"Collapsed") ||
            chain.sources[v->PropertyChainIndex].Source!=BaseValueSourceLocal)
            return HRESULT_FROM_WIN32(ERROR_NOT_SUPPORTED);
        hr=service->ClearProperty(m_element,m_index);
        if (FAILED(hr)) return hr;
        if (!Active()) return E_UNEXPECTED;
        PropertyChain after;
        hr=after.Read(service,m_element);
        if (FAILED(hr)) return hr;
        const auto* restored=FindVisibility(after,local);
        if (!restored || local || restored->Index!=m_index ||
            !Equals(restored->Type,L"Microsoft.UI.Xaml.Visibility") ||
            !Equals(restored->Value,L"Visible") ||
            after.sources[restored->PropertyChainIndex].Source!=BaseValueSourceDefault)
            return E_UNEXPECTED;
        m_element=0; m_index=0;
        return S_OK;
    }
    // Called only for a matching Remove notification, on the owning UI thread.
    void OnRemoved(InstanceHandle element)
    {
        if (GetCurrentThreadId()==m_thread && m_element==element)
        { m_element=0; m_index=0; }
    }
};
}
