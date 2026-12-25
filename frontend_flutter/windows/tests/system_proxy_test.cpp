// From windows/ in an x64 MSVC developer prompt:
// cl /std:c++17 /EHsc /utf-8 /fsanitize=address tests\system_proxy_test.cpp
#include "../runner/system_proxy.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cwchar>

namespace {
void Check(bool condition, const char* message) {
  if (!condition) {
    std::fprintf(stderr, "%s\n", message);
    std::exit(1);
  }
}

wchar_t* Copy(const wchar_t* text) {
  const auto size = (std::wcslen(text) + 1) * sizeof(wchar_t);
  auto* buffer = static_cast<wchar_t*>(GlobalAlloc(GMEM_FIXED, size));
  if (buffer == nullptr) {
    std::fputs("GlobalAlloc failed\n", stderr);
    std::exit(1);
  }
  std::memcpy(buffer, text, size);
  return buffer;
}

using Config = WINHTTP_CURRENT_USER_IE_PROXY_CONFIG;

BOOL WINAPI Fail(Config* config) {
  Check(!config->fAutoDetect && !config->lpszProxy &&
            !config->lpszProxyBypass && !config->lpszAutoConfigUrl,
        "Config not zero initialized");
  // Output is not valid on failure. Accessing or freeing this would be wrong.
  static wchar_t invalid[] = L"ignore";
  config->lpszProxy = invalid;
  return FALSE;
}

BOOL WINAPI NoProxy(Config* config) {
  config->lpszProxyBypass = Copy(L"<local>");
  config->lpszAutoConfigUrl = Copy(L"http://localhost/proxy.pac");
  return TRUE;
}

BOOL WINAPI Valid(Config* config) {
  NoProxy(config);
  config->lpszProxy = Copy(L"http=localhost:8080;https=127.0.0.1:7890");
  return TRUE;
}

BOOL WINAPI InvalidUtf16(Config* config) {
  config->lpszProxy = Copy(L"\xD800");
  return TRUE;
}

BOOL WINAPI Unicode(Config* config) {
  config->lpszProxy = Copy(L"\u4ee3\u7406:8888");
  return TRUE;
}
}  // namespace

int main() {
  for (int i = 0; i < 10000; ++i) {
    Check(system_proxy::Read(Fail) == "No Proxy", "WinHTTP failure");
    Check(system_proxy::Read(NoProxy) == "No Proxy", "PAC only");
    Check(system_proxy::Read(Valid) == "http=localhost:8080;https=127.0.0.1:7890",
          "Proxy string changed");
    Check(system_proxy::Read(InvalidUtf16) == "No Proxy", "Invalid UTF-16");
    Check(system_proxy::Read(Unicode) == u8"\u4ee3\u7406:8888", "UTF-8 conversion");
  }
  Check(!system_proxy::Read().empty(), "Real WinHTTP returned empty string");
  std::puts("PASS: 5 cases x 10000 iterations and real WinHTTP smoke test");
}
