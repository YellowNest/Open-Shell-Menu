#pragma once
#include <stdio.h>

// Diagnostic branch only. The marker must exist before Explorer starts.
static void ExplorerBandProbe( const char *event, HRESULT hr=S_OK )
{
	wchar_t path[MAX_PATH];
	DWORD len=GetTempPathW(_countof(path),path);
	if (!len || len>=_countof(path) || wcscat_s(path,L"OpenShell-ExplorerBand-2365.log"))
		return;
	HANDLE file=CreateFileW(path,FILE_APPEND_DATA,FILE_SHARE_READ|FILE_SHARE_WRITE|FILE_SHARE_DELETE,NULL,OPEN_EXISTING,FILE_ATTRIBUTE_NORMAL,NULL);
	if (file==INVALID_HANDLE_VALUE)
		return;
	char line[160];
	int count=sprintf_s(line,"pid=%lu tid=%lu %s hr=0x%08lX\r\n",GetCurrentProcessId(),GetCurrentThreadId(),event,(unsigned long)hr);
	if (count>0)
	{
		DWORD written;
		WriteFile(file,line,count,&written,NULL);
	}
	CloseHandle(file);
}
