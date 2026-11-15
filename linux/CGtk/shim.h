// The C side of the Linux app: GTK 4 and WebKitGTK 6, plus the few calls Swift cannot make
// itself (variadic functions and macros).
#include <gtk/gtk.h>
#include <webkit/webkit.h>

// g_object_new is variadic. One content manager and one network session for every tab.
static inline GtkWidget *lean_web_view_new(WebKitUserContentManager *ucm, WebKitNetworkSession *session) {
    return GTK_WIDGET(g_object_new(WEBKIT_TYPE_WEB_VIEW, "user-content-manager", ucm,
                                   "network-session", session, NULL));
}

// Same, for a view that a page opens with window.open; it must share the opener's process.
static inline GtkWidget *lean_web_view_new_related(WebKitWebView *opener) {
    return GTK_WIDGET(g_object_new(WEBKIT_TYPE_WEB_VIEW, "related-view", opener, NULL));
}

// g_object_set is variadic: asks GTK for the dark variant of its own widgets (entries, scrollbars).
static inline void lean_prefer_dark(gboolean dark) {
    g_object_set(gtk_settings_get_default(), "gtk-application-prefer-dark-theme", dark, NULL);
}
