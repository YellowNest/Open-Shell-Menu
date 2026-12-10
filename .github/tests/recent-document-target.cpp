#define WIN32_LEAN_AND_MEAN
#define STRICT_TYPED_ITEMIDS
#include <windows.h>
#include <iostream>
#include <filesystem>
#include <fstream>
#include <stdexcept>
#include <string>
#include "../../Src/StartMenu/StartMenuDLL/RecentDocumentLocation.h"

namespace fs=std::filesystem;
static void require(bool ok,const char* message)
{
	if (!ok) throw std::runtime_error(message);
}
struct Pidl
{
	PIDLIST_ABSOLUTE value;
	explicit Pidl(PIDLIST_ABSOLUTE p):value(p){}
	~Pidl(){if(value) ILFree(value);}
	Pidl(const Pidl&)=delete;
	Pidl& operator=(const Pidl&)=delete;
};
struct TempDirectory
{
	fs::path path;
	TempDirectory()
	{
		GUID id{};
		require(SUCCEEDED(CoCreateGuid(&id)),"CoCreateGuid failed");
		wchar_t name[40]{};
		require(StringFromGUID2(id,name,_countof(name))>0,"GUID conversion failed");
		path=fs::temp_directory_path()/name;
		require(fs::create_directory(path),"Cannot create fixture directory");
	}
	~TempDirectory(){std::error_code ec;fs::remove_all(path,ec);}
};
static std::wstring pathOf(PCIDLIST_ABSOLUTE pidl)
{
	wchar_t path[MAX_PATH]{};
	require(pidl && SHGetPathFromIDListW(pidl,path),"Expected a filesystem PIDL");
	return path;
}
static void createLink(const fs::path& linkPath,const fs::path& target)
{
	CComPtr<IShellLinkW> link;
	require(SUCCEEDED(link.CoCreateInstance(CLSID_ShellLink)),"ShellLink activation failed");
	require(SUCCEEDED(link->SetPath(target.c_str())),"SetPath failed");
	CComQIPtr<IPersistFile> file(link);
	require(file && SUCCEEDED(file->Save(linkPath.c_str(),TRUE)),"Save failed");
}
static void testLink(const fs::path& base,const wchar_t* name)
{
	fs::path original=base/(std::wstring(name)+L".txt");
	fs::path shortcut=base/(std::wstring(name)+L".lnk");
	{std::ofstream f(original);f<<"test";require(f.good(),"Document creation failed");}
	createLink(shortcut,original);
	Pidl input(ILCreateFromPathW(shortcut.c_str()));
	require(input.value!=nullptr,"Link PIDL creation failed");
	Pidl target(GetRecentDocumentTarget(input.value,true));
	require(target.value!=nullptr,"Recent link target missing");
	const fs::path resolved=pathOf(target.value);
	const fs::path unchanged=pathOf(input.value);
	std::wcout<<L"EXPECTED_DOCUMENT="<<original.native()<<L"\nRESOLVED_DOCUMENT="<<resolved.native()
		<<L"\nEXPECTED_SHORTCUT="<<shortcut.native()<<L"\nINPUT_PIDL="<<unchanged.native()<<std::endl;
	// A Shell PIDL may spell the same file with an expanded short path.
	// Compare file identities, not only the spelling of the path.
	require(fs::equivalent(resolved,original),"Resolved PIDL is not original document");
	require(fs::equivalent(unchanged,shortcut),"Input PIDL changed");
	Pidl ordinary(GetRecentDocumentTarget(input.value,false));
	require(!ordinary.value,"Ordinary shortcut must not be dereferenced");
	Pidl direct(ILCreateFromPathW(original.c_str()));
	require(direct.value!=nullptr,"Document PIDL creation failed");
	Pidl directResult(GetRecentDocumentTarget(direct.value,true));
	require(!directResult.value,"Direct document must retain original PIDL");
	std::wcout<<L"LINK_TARGET_PASS "<<name<<std::endl;
}
int wmain()
{
	HRESULT init=CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED);
	if(FAILED(init)) return 2;
	int result=0;
	try {
		TempDirectory fixture;
		testLink(fixture.path,L"document");
		testLink(fixture.path,L"spaces and \u00e5\u00e4\u00f6");
		fs::path corrupt=fixture.path/L"corrupt.lnk";
		{std::ofstream f(corrupt);f<<"not a shell link";require(f.good(),"Corrupt fixture creation failed");}
		Pidl invalid(ILCreateFromPathW(corrupt.c_str()));
		require(invalid.value!=nullptr,"Corrupt fixture PIDL missing");
		Pidl ignored(GetRecentDocumentTarget(invalid.value,true));
		require(!ignored.value,"Malformed link must fall back to original item");
		require(!GetRecentDocumentTarget(nullptr,true),"Null input must return null");
		std::cout<<"RECENT_DOCUMENT_TARGET_NATIVE_TESTS_PASS"<<std::endl;
	} catch(const std::exception& e){std::cerr<<e.what()<<std::endl;result=1;}
	CoUninitialize();
	return result;
}
