#ifndef MATTERMOST_SSO_BROWSER_POLICY_H_
#define MATTERMOST_SSO_BROWSER_POLICY_H_

#include <glib.h>

#include <string>

// Keep aligned with SsoBrowserPolicy in Dart. These checks run before WebKit
// follows a navigation; Dart validates the returned URL and cookie again.
namespace mattermost_sso {
inline bool allowed(const char* url) {
  if (!url) return false;
  g_autoptr(GUri) uri = g_uri_parse(url, G_URI_FLAGS_ENCODED_PATH, nullptr);
  if (!uri || !g_uri_get_host(uri) || !*g_uri_get_host(uri) ||
      g_uri_get_userinfo(uri))
    return false;
  const char* scheme = g_uri_get_scheme(uri);
  if (g_strcmp0(scheme, "https") == 0) return true;
  if (g_strcmp0(scheme, "http") != 0) return false;
  const char* host = g_uri_get_host(uri);
  return g_ascii_strcasecmp(host, "localhost") == 0 ||
         g_strcmp0(host, "127.0.0.1") == 0 || g_strcmp0(host, "::1") == 0;
}

inline int port(GUri* uri) {
  const int explicit_port = g_uri_get_port(uri);
  return explicit_port >= 0
             ? explicit_port
             : (g_strcmp0(g_uri_get_scheme(uri), "https") == 0 ? 443 : 80);
}

inline std::string path(GUri* uri) {
  std::string value = g_uri_get_path(uri);
  if (value.empty()) return "/";
  if (value.size() > 1 && value.back() == '/') value.pop_back();
  return value;
}

inline bool expected_return(const char* server, const char* url) {
  if (!allowed(server) || !allowed(url)) return false;
  g_autoptr(GUri) origin =
      g_uri_parse(server, G_URI_FLAGS_ENCODED_PATH, nullptr);
  g_autoptr(GUri) navigation =
      g_uri_parse(url, G_URI_FLAGS_ENCODED_PATH, nullptr);
  if (g_strcmp0(g_uri_get_scheme(origin), g_uri_get_scheme(navigation)) != 0 ||
      g_ascii_strcasecmp(g_uri_get_host(origin), g_uri_get_host(navigation)) !=
          0 ||
      port(origin) != port(navigation))
    return false;
  const std::string base = path(origin);
  const std::string destination = path(navigation);
  return base == "/" || destination == base ||
         destination.compare(0, base.size() + 1, base + "/") == 0;
}
}  // namespace mattermost_sso
#endif
