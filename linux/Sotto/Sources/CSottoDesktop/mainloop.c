#include "include/sotto_desktop.h"

#include <glib-unix.h>
#include <gio/gio.h>
#include <unistd.h>

// libdispatch's hooks for running its main queue on another event loop. They have
// no public header, but swift-corelibs-foundation's run loop relies on the same two.
extern int _dispatch_get_main_queue_handle_4CF(void);
extern void _dispatch_main_queue_callback_4CF(void *message);

static gboolean drain_main_queue(gint fd, GIOCondition condition, gpointer data) {
    uint64_t count;
    while (read(fd, &count, sizeof count) > 0) {}
    _dispatch_main_queue_callback_4CF(NULL);
    return G_SOURCE_CONTINUE;
}

void sotto_attach_main_queue(void) {
    int fd = _dispatch_get_main_queue_handle_4CF();
    g_unix_set_fd_nonblocking(fd, TRUE, NULL);
    g_unix_fd_add(fd, G_IO_IN, drain_main_queue, NULL);
}

static void link_opened(GObject *source, GAsyncResult *result, gpointer data) {
    char *url = data;
    GVariant *reply = g_dbus_connection_call_finish(G_DBUS_CONNECTION(source), result, NULL);
    if (reply) {
        g_variant_unref(reply);
    } else {
        // No portal. systemd-run gives the browser a unit of its own.
        const char *argv[] = {"systemd-run", "--user", "--collect", "--quiet", "xdg-open", url, NULL};
        g_spawn_async(NULL, (char **)argv, NULL, G_SPAWN_SEARCH_PATH, NULL, NULL, NULL, NULL);
    }
    g_free(url);
}

void sotto_open_link(const char *url) {
    GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!bus) return;
    GVariantBuilder options;
    g_variant_builder_init(&options, G_VARIANT_TYPE_VARDICT);
    g_dbus_connection_call(bus, "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
                           "org.freedesktop.portal.OpenURI", "OpenURI", g_variant_new("(ssa{sv})", "", url, &options),
                           NULL, G_DBUS_CALL_FLAGS_NONE, 5000, NULL, link_opened, g_strdup(url));
    g_object_unref(bus);
}
