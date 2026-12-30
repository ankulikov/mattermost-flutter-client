#include "sso_browser.h"

#include <webkit2/webkit2.h>

#include <memory>
#include <string>

#include "sso_browser_policy.h"

namespace {
void respond(FlMethodCall* call, FlValue* value) {
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_success_response_new(value));
  // Never log a response error: the response may contain a session cookie.
  fl_method_call_respond(call, response, nullptr);
}

FlValue* outcome(const char* status) {
  FlValue* value = fl_value_new_map();
  fl_value_set_string_take(value, "status", fl_value_new_string(status));
  return value;
}

class Attempt : public std::enable_shared_from_this<Attempt> {
 public:
  Attempt(FlMethodCall* call, std::string server)
      : call_(FL_METHOD_CALL(g_object_ref(call))), server_(std::move(server)) {}
  ~Attempt() {
    g_clear_object(&call_);
    g_clear_object(&context_);
    g_clear_object(&cancellable_);
    if (result_) fl_value_unref(result_);
  }

  void start(GtkWindow* parent, const char* url) {
    // Never use the default WebKit context: each attempt has a fresh in-memory
    // store, including identity-provider cookies, cache and local storage.
    context_ = webkit_web_context_new_ephemeral();
    webkit_web_context_set_cache_model(context_,
                                       WEBKIT_CACHE_MODEL_DOCUMENT_VIEWER);
    cancellable_ = g_cancellable_new();
    view_ = WEBKIT_WEB_VIEW(webkit_web_view_new_with_context(context_));
    WebKitSettings* settings = webkit_web_view_get_settings(view_);
    g_object_set(settings, "javascript-can-open-windows-automatically", FALSE,
                 "allow-file-access-from-file-urls", FALSE,
                 "allow-universal-access-from-file-urls", FALSE, nullptr);

    window_ = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    gtk_window_set_title(GTK_WINDOW(window_), "Mattermost");
    gtk_window_set_default_size(GTK_WINDOW(window_), 960, 720);
    gtk_window_set_transient_for(GTK_WINDOW(window_), parent);
    gtk_window_set_modal(GTK_WINDOW(window_), TRUE);
    gtk_window_set_destroy_with_parent(GTK_WINDOW(window_), TRUE);
    gtk_container_add(GTK_CONTAINER(window_), GTK_WIDGET(view_));
    g_signal_connect(window_, "destroy",
                     G_CALLBACK(+[](GtkWidget*, gpointer data) {
                       auto* self = static_cast<Attempt*>(data);
                       self->window_ = nullptr;
                       self->view_ = nullptr;
                       self->finish("cancelled");
                     }),
                     this);
    g_signal_connect(view_, "decide-policy", G_CALLBACK(decide_policy), this);
    g_signal_connect(view_, "load-changed", G_CALLBACK(load_changed), this);
    g_signal_connect(
        view_, "load-failed",
        G_CALLBACK(+[](WebKitWebView*, WebKitLoadEvent, const gchar*,
                       GError* error, gpointer data) -> gboolean {
          if (!g_error_matches(error, WEBKIT_NETWORK_ERROR,
                               WEBKIT_NETWORK_ERROR_CANCELLED))
            static_cast<Attempt*>(data)->finish("loadingFailed");
          return TRUE;
        }),
        this);
    g_signal_connect(
        view_, "load-failed-with-tls-errors",
        G_CALLBACK(+[](WebKitWebView*, const gchar*, GTlsCertificate*,
                       GTlsCertificateFlags, gpointer data) -> gboolean {
          static_cast<Attempt*>(data)->finish("loadingFailed");
          return TRUE;
        }),
        this);
    g_signal_connect(
        view_, "permission-request",
        G_CALLBACK(+[](WebKitWebView*, WebKitPermissionRequest* request,
                       gpointer) -> gboolean {
          webkit_permission_request_deny(request);
          return TRUE;
        }),
        nullptr);
    g_signal_connect(view_, "create",
                     G_CALLBACK(+[](WebKitWebView*, WebKitNavigationAction*,
                                    gpointer data) -> WebKitWebView* {
                       static_cast<Attempt*>(data)->finish("popupBlocked");
                       return nullptr;
                     }),
                     this);
    g_signal_connect(
        view_, "web-process-terminated",
        G_CALLBACK(+[](WebKitWebView*, WebKitWebProcessTerminationReason,
                       gpointer data) {
          static_cast<Attempt*>(data)->finish("loadingFailed");
        }),
        this);
    g_signal_connect(context_, "download-started",
                     G_CALLBACK(+[](WebKitWebContext*, WebKitDownload* download,
                                    gpointer data) {
                       webkit_download_cancel(download);
                       static_cast<Attempt*>(data)->finish("unsafeNavigation");
                     }),
                     this);
    gtk_widget_show_all(window_);
    webkit_web_view_load_uri(view_, url);
  }

  void finish(const char* status, FlValue* success = nullptr) {
    if (finishing_) return;
    finishing_ = true;
    result_ = success ? fl_value_ref(success) : outcome(status);
    g_cancellable_cancel(cancellable_);
    g_signal_handlers_disconnect_by_data(context_, this);
    if (view_) g_signal_handlers_disconnect_by_data(view_, this);
    if (view_) webkit_web_view_stop_loading(view_);
    if (window_) gtk_widget_destroy(window_);
    // Clear and await completion even on cancellation or failure. Discarding
    // the ephemeral context afterward also discards all browser state.
    auto* keep_alive = new std::shared_ptr<Attempt>(shared_from_this());
    webkit_website_data_manager_clear(
        webkit_web_context_get_website_data_manager(context_),
        WEBKIT_WEBSITE_DATA_ALL, 0, nullptr,
        +[](GObject* object, GAsyncResult* result, gpointer data) {
          std::unique_ptr<std::shared_ptr<Attempt>> holder(
              static_cast<std::shared_ptr<Attempt>*>(data));
          Attempt& self = **holder;
          g_autoptr(GError) error = nullptr;
          if (!webkit_website_data_manager_clear_finish(
                  WEBKIT_WEBSITE_DATA_MANAGER(object), result, &error)) {
            self.complete(false);
          } else {
            self.verify_cleanup();
          }
        },
        keep_alive);
  }

 private:
  void verify_cleanup() {
    auto* keep_alive = new std::shared_ptr<Attempt>(shared_from_this());
    webkit_cookie_manager_get_all_cookies(
        webkit_web_context_get_cookie_manager(context_), nullptr,
        +[](GObject* object, GAsyncResult* result, gpointer data) {
          std::unique_ptr<std::shared_ptr<Attempt>> holder(
              static_cast<std::shared_ptr<Attempt>*>(data));
          g_autoptr(GError) error = nullptr;
          GList* cookies = webkit_cookie_manager_get_all_cookies_finish(
              WEBKIT_COOKIE_MANAGER(object), result, &error);
          const bool clean = !error && !cookies;
          g_list_free_full(cookies,
                           reinterpret_cast<GDestroyNotify>(soup_cookie_free));
          (**holder).complete(clean);
        },
        keep_alive);
  }

  void complete(bool clean) {
    if (!clean) {
      fl_value_unref(result_);
      result_ = outcome("cookieStore");
    }
    respond(call_, result_);
    g_clear_object(&call_);
    fl_value_unref(result_);
    result_ = nullptr;
    completed_ = true;
    release_context_later();
  }

  void release_context_later() {
    if (!completed_ || pending_cookie_read_ || release_scheduled_) return;
    release_scheduled_ = true;
    // The CookieManager's GTask still owns its source object until our async
    // callback returns. WebKit requires its context to outlive that manager.
    // Release the context on the next main-loop turn, after GTask unwinds.
    auto* keep_alive = new std::shared_ptr<Attempt>(shared_from_this());
    g_idle_add_full(
        G_PRIORITY_DEFAULT_IDLE,
        +[](gpointer data) -> gboolean {
          g_clear_object(
              &(*static_cast<std::shared_ptr<Attempt>*>(data))->context_);
          return G_SOURCE_REMOVE;
        },
        keep_alive,
        +[](gpointer data) {
          delete static_cast<std::shared_ptr<Attempt>*>(data);
        });
  }

  static gboolean decide_policy(WebKitWebView*, WebKitPolicyDecision* decision,
                                WebKitPolicyDecisionType type, gpointer data) {
    auto* self = static_cast<Attempt*>(data);
    if (self->finishing_) {
      webkit_policy_decision_ignore(decision);
      return TRUE;
    }
    if (type == WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION) {
      webkit_policy_decision_ignore(decision);
      self->finish("popupBlocked");
      return TRUE;
    }
    if (type == WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION) {
      WebKitNavigationAction* action =
          webkit_navigation_policy_decision_get_navigation_action(
              WEBKIT_NAVIGATION_POLICY_DECISION(decision));
      const char* url = webkit_uri_request_get_uri(
          webkit_navigation_action_get_request(action));
      if (!mattermost_sso::allowed(url)) {
        webkit_policy_decision_ignore(decision);
        self->finish("unsafeNavigation");
        return TRUE;
      }
    }
    if (type == WEBKIT_POLICY_DECISION_TYPE_RESPONSE) {
      auto* response = WEBKIT_RESPONSE_POLICY_DECISION(decision);
      if (!webkit_response_policy_decision_is_mime_type_supported(response)) {
        webkit_policy_decision_ignore(decision);
        self->finish("loadingFailed");
        return TRUE;
      }
      if (webkit_response_policy_decision_is_main_frame_main_resource(
              response) &&
          webkit_uri_response_get_status_code(
              webkit_response_policy_decision_get_response(response)) >= 400) {
        webkit_policy_decision_ignore(decision);
        self->finish("loadingFailed");
        return TRUE;
      }
    }
    return FALSE;
  }

  static void load_changed(WebKitWebView* view, WebKitLoadEvent event,
                           gpointer data) {
    auto* self = static_cast<Attempt*>(data);
    if (event != WEBKIT_LOAD_FINISHED || self->finishing_ || self->checking_)
      return;
    const char* url = webkit_web_view_get_uri(view);
    if (!mattermost_sso::expected_return(self->server_.c_str(), url)) return;
    self->checking_ = true;
    self->return_url_ = url;
    self->read_cookie();
  }

  void read_cookie() {
    if (finishing_) return;
    pending_cookie_read_ = true;
    auto* keep_alive = new std::shared_ptr<Attempt>(shared_from_this());
    webkit_cookie_manager_get_cookies(
        webkit_web_context_get_cookie_manager(context_), server_.c_str(),
        cancellable_,
        +[](GObject* object, GAsyncResult* result, gpointer data) {
          std::unique_ptr<std::shared_ptr<Attempt>> holder(
              static_cast<std::shared_ptr<Attempt>*>(data));
          Attempt& self = **holder;
          g_autoptr(GError) error = nullptr;
          GList* cookies = webkit_cookie_manager_get_cookies_finish(
              WEBKIT_COOKIE_MANAGER(object), result, &error);
          if (!self.finishing_) {
            if (error) {
              self.finish("cookieStore");
            } else {
              self.accept_cookie(cookies);
            }
          }
          g_list_free_full(cookies,
                           reinterpret_cast<GDestroyNotify>(soup_cookie_free));
          self.pending_cookie_read_ = false;
          self.release_context_later();
        },
        keep_alive);
  }

  void accept_cookie(GList* cookies) {
    // Navigation can change while the native cookie read is in flight.
    if (!view_ || !mattermost_sso::expected_return(
                      server_.c_str(), webkit_web_view_get_uri(view_))) {
      checking_ = false;
      return;
    }
    for (GList* item = cookies; item; item = item->next) {
      auto* cookie = static_cast<SoupCookie*>(item->data);
      if (g_strcmp0(soup_cookie_get_name(cookie), "MMAUTHTOKEN") != 0) continue;
      g_autoptr(FlValue) result = outcome("success");
      fl_value_set_string_take(result, "returnUrl",
                               fl_value_new_string(return_url_.c_str()));
      FlValue* value = fl_value_new_map();
      fl_value_set_string_take(
          value, "name", fl_value_new_string(soup_cookie_get_name(cookie)));
      fl_value_set_string_take(
          value, "value", fl_value_new_string(soup_cookie_get_value(cookie)));
      fl_value_set_string_take(
          value, "domain", fl_value_new_string(soup_cookie_get_domain(cookie)));
      fl_value_set_string_take(
          value, "path", fl_value_new_string(soup_cookie_get_path(cookie)));
      fl_value_set_string_take(result, "cookie", value);
      finish("success", result);
      return;
    }
    if (++polls_ >= 3) {
      finish("tokenMissing");
      return;
    }
    auto* keep_alive = new std::shared_ptr<Attempt>(shared_from_this());
    g_timeout_add_full(
        G_PRIORITY_DEFAULT, 150,
        +[](gpointer data) -> gboolean {
          (*static_cast<std::shared_ptr<Attempt>*>(data))->read_cookie();
          return G_SOURCE_REMOVE;
        },
        keep_alive,
        +[](gpointer data) {
          delete static_cast<std::shared_ptr<Attempt>*>(data);
        });
  }

  FlMethodCall* call_;
  std::string server_;
  std::string return_url_;
  WebKitWebContext* context_ = nullptr;
  GCancellable* cancellable_ = nullptr;
  GtkWidget* window_ = nullptr;
  WebKitWebView* view_ = nullptr;
  FlValue* result_ = nullptr;
  bool finishing_ = false;
  bool checking_ = false;
  bool pending_cookie_read_ = false;
  bool completed_ = false;
  bool release_scheduled_ = false;
  int polls_ = 0;
};

struct Browser {
  GtkWindow* parent;
  std::shared_ptr<Attempt> active;
};

const char* string_argument(FlValue* args, const char* key) {
  if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) return nullptr;
  FlValue* value = fl_value_lookup_string(args, key);
  return value && fl_value_get_type(value) == FL_VALUE_TYPE_STRING
             ? fl_value_get_string(value)
             : nullptr;
}
}  // namespace

void register_sso_browser(FlBinaryMessenger* messenger, GtkWindow* parent) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel = fl_method_channel_new(
      messenger, "mattermost/linux_sso", FL_METHOD_CODEC(codec));
  auto* browser = new Browser{parent, nullptr};
  fl_method_channel_set_method_call_handler(
      channel,
      +[](FlMethodChannel*, FlMethodCall* call, gpointer data) {
        auto* browser = static_cast<Browser*>(data);
        const char* method = fl_method_call_get_name(call);
        if (g_strcmp0(method, "cancel") == 0) {
          if (browser->active) browser->active->finish("cancelled");
          respond(call, nullptr);
          return;
        }
        if (g_strcmp0(method, "authenticate") != 0) {
          g_autoptr(FlMethodResponse) response =
              FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
          fl_method_call_respond(call, response, nullptr);
          return;
        }
        FlValue* args = fl_method_call_get_args(call);
        const char* server = string_argument(args, "serverUrl");
        const char* start = string_argument(args, "startUrl");
        if (!server || !start ||
            !mattermost_sso::expected_return(server, start)) {
          g_autoptr(FlValue) result = outcome("invalidServer");
          respond(call, result);
          return;
        }
        if (browser->active) browser->active->finish("cancelled");
        browser->active = std::make_shared<Attempt>(call, server);
        browser->active->start(browser->parent, start);
      },
      browser,
      +[](gpointer data) {
        auto* browser = static_cast<Browser*>(data);
        if (browser->active) browser->active->finish("cancelled");
        delete browser;
      });
}
