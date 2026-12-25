#pragma once

#include <windows.h>
#include <winhttp.h>

#include <memory>
#include <string>

#pragma comment(lib, "winhttp.lib")

namespace system_proxy {

inline std::string Read(
    decltype(&WinHttpGetIEProxyConfigForCurrentUser) query =
        &WinHttpGetIEProxyConfigForCurrentUser) {
  WINHTTP_CURRENT_USER_IE_PROXY_CONFIG config{};
  if (!query(&config)) {
    return "No Proxy";
  }

  // WinHTTP transfers three independently allocated strings on success.
  using GlobalString = std::unique_ptr<wchar_t, decltype(&GlobalFree)>;
  const GlobalString proxy(config.lpszProxy, &GlobalFree);
  const GlobalString bypass(config.lpszProxyBypass, &GlobalFree);
  const GlobalString pac(config.lpszAutoConfigUrl, &GlobalFree);
  if (!proxy || !*proxy) {
    return "No Proxy";
  }

  // Flutter's string codec expects UTF-8 without the terminating NUL.
  const int size = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS,
                                       proxy.get(), -1, nullptr, 0, nullptr, nullptr);
  if (size <= 1) {
    return "No Proxy";
  }
  std::string value(size, '\0');
  if (WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, proxy.get(), -1,
                          value.data(), size, nullptr, nullptr) != size) {
    return "No Proxy";
  }
  value.pop_back();
  return value;
}

}  // namespace system_proxy
