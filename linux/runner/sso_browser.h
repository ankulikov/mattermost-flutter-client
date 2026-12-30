#ifndef MATTERMOST_SSO_BROWSER_H_
#define MATTERMOST_SSO_BROWSER_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

void register_sso_browser(FlBinaryMessenger* messenger, GtkWindow* parent);

#endif
