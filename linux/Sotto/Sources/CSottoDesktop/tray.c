#include "include/sotto_desktop.h"

#include <gio/gio.h>
#include <string.h>
#include <unistd.h>

#define WATCHER "org.kde.StatusNotifierWatcher"
#define WATCHER_PATH "/StatusNotifierWatcher"
#define ITEM_PATH "/StatusNotifierItem"
#define MENU_PATH "/MenuBar"

static const char XML[] =
    "<node>"
    "<interface name='org.kde.StatusNotifierItem'>"
    "<property name='Category' type='s' access='read'/><property name='Id' type='s' access='read'/>"
    "<property name='Title' type='s' access='read'/><property name='Status' type='s' access='read'/>"
    "<property name='IconName' type='s' access='read'/><property name='IconPixmap' type='a(iiay)' access='read'/>"
    "<property name='ToolTip' type='(sa(iiay)ss)' access='read'/><property name='ItemIsMenu' type='b' access='read'/>"
    "<property name='Menu' type='o' access='read'/>"
    "<method name='Activate'><arg type='i' direction='in'/><arg type='i' direction='in'/></method>"
    "<method name='SecondaryActivate'><arg type='i' direction='in'/><arg type='i' direction='in'/></method>"
    "<method name='ContextMenu'><arg type='i' direction='in'/><arg type='i' direction='in'/></method>"
    "<method name='Scroll'><arg type='i' direction='in'/><arg type='s' direction='in'/></method>"
    "<signal name='NewIcon'/><signal name='NewToolTip'/><signal name='NewStatus'><arg type='s'/></signal>"
    "</interface>"
    "<interface name='com.canonical.dbusmenu'>"
    "<property name='Version' type='u' access='read'/><property name='TextDirection' type='s' access='read'/>"
    "<property name='Status' type='s' access='read'/><property name='IconThemePath' type='as' access='read'/>"
    "<method name='GetLayout'><arg type='i' direction='in'/><arg type='i' direction='in'/><arg type='as' direction='in'/>"
    "<arg type='u' direction='out'/><arg type='(ia{sv}av)' direction='out'/></method>"
    "<method name='GetGroupProperties'><arg type='ai' direction='in'/><arg type='as' direction='in'/><arg type='a(ia{sv})' direction='out'/></method>"
    "<method name='GetProperty'><arg type='i' direction='in'/><arg type='s' direction='in'/><arg type='v' direction='out'/></method>"
    "<method name='Event'><arg type='i' direction='in'/><arg type='s' direction='in'/><arg type='v' direction='in'/><arg type='u' direction='in'/></method>"
    "<method name='EventGroup'><arg type='a(isvu)' direction='in'/><arg type='ai' direction='out'/></method>"
    "<method name='AboutToShow'><arg type='i' direction='in'/><arg type='b' direction='out'/></method>"
    "<method name='AboutToShowGroup'><arg type='ai' direction='in'/><arg type='ai' direction='out'/><arg type='ai' direction='out'/></method>"
    "<signal name='LayoutUpdated'><arg type='u'/><arg type='i'/></signal>"
    "<signal name='ItemsPropertiesUpdated'><arg type='a(ia{sv})'/><arg type='a(ias)'/></signal>"
    "</interface>"
    "</node>";

typedef struct {
    int id, parent, radio;
    char *label;
    bool is_submenu;
} entry;

static struct {
    sotto_tray_events events;
    GDBusConnection *bus;
    GDBusNodeInfo *node;
    guint item_id, menu_id, watch;
    char *watcher_owner;
    bool shown;
    GArray *entries;
    guint32 revision;
    int icon_size;
    GBytes *icon;
    char *status_text;
} tray;

static void clear_entry(gpointer p) { g_free(((entry *)p)->label); }

static GVariant *icon_variant(void) {
    GVariantBuilder b;
    g_variant_builder_init(&b, G_VARIANT_TYPE("a(iiay)"));
    if (tray.icon) {
        gsize size;
        const void *data = g_bytes_get_data(tray.icon, &size);
        g_variant_builder_add(&b, "(ii@ay)", tray.icon_size, tray.icon_size, g_variant_new_fixed_array(G_VARIANT_TYPE_BYTE, data, size, 1));
    }
    return g_variant_builder_end(&b);
}

static GVariant *entry_properties(const entry *e) {
    GVariantBuilder b;
    g_variant_builder_init(&b, G_VARIANT_TYPE_VARDICT);
    if (!e) {
        g_variant_builder_add(&b, "{sv}", "children-display", g_variant_new_string("submenu"));
    } else if (!e->label) {
        g_variant_builder_add(&b, "{sv}", "type", g_variant_new_string("separator"));
    } else {
        // Underscores would mark access keys.
        char **parts = g_strsplit(e->label, "_", -1);
        g_variant_builder_add(&b, "{sv}", "label", g_variant_new_take_string(g_strjoinv("__", parts)));
        g_strfreev(parts);
        g_variant_builder_add(&b, "{sv}", "enabled", g_variant_new_boolean(TRUE));
        g_variant_builder_add(&b, "{sv}", "visible", g_variant_new_boolean(TRUE));
        if (e->is_submenu) g_variant_builder_add(&b, "{sv}", "children-display", g_variant_new_string("submenu"));
        if (e->radio >= 0) {
            g_variant_builder_add(&b, "{sv}", "toggle-type", g_variant_new_string(e->is_submenu ? "" : "checkmark"));
            g_variant_builder_add(&b, "{sv}", "toggle-state", g_variant_new_int32(e->radio));
        }
    }
    return g_variant_builder_end(&b);
}

static const entry *find_entry(int id) {
    for (guint i = 0; tray.entries && i < tray.entries->len; i++) {
        entry *e = &g_array_index(tray.entries, entry, i);
        if (e->id == id) return e;
    }
    return NULL;
}

static GVariant *layout(int id, int depth) {
    GVariantBuilder children;
    g_variant_builder_init(&children, G_VARIANT_TYPE("av"));
    for (guint i = 0; depth != 0 && tray.entries && i < tray.entries->len; i++) {
        entry *e = &g_array_index(tray.entries, entry, i);
        if (e->parent == id) g_variant_builder_add(&children, "v", layout(e->id, depth - 1));
    }
    return g_variant_new("(i@a{sv}av)", id, entry_properties(id ? find_entry(id) : NULL), &children);
}

static void menu_event(int id, const char *type) {
    if (g_strcmp0(type, "clicked") == 0 && tray.events.item_clicked) tray.events.item_clicked(tray.events.context, id);
}

static void method_call(GDBusConnection *bus, const char *sender, const char *path, const char *iface, const char *method,
                        GVariant *args, GDBusMethodInvocation *call, gpointer data) {
    if (g_strcmp0(method, "GetLayout") == 0) {
        int parent, depth;
        g_variant_get(args, "(iias)", &parent, &depth, NULL);
        // Not every tray announces that it is about to open the menu.
        if (parent == 0 && tray.events.menu_opening) tray.events.menu_opening(tray.events.context);
        g_dbus_method_invocation_return_value(call, g_variant_new("(u@(ia{sv}av))", tray.revision, layout(parent, depth)));
    } else if (g_strcmp0(method, "GetGroupProperties") == 0) {
        GVariantIter *ids;
        int id;
        GVariantBuilder b;
        g_variant_builder_init(&b, G_VARIANT_TYPE("a(ia{sv})"));
        g_variant_get(args, "(aias)", &ids, NULL);
        while (g_variant_iter_next(ids, "i", &id)) {
            const entry *e = find_entry(id);
            if (e || id == 0) g_variant_builder_add(&b, "(i@a{sv})", id, entry_properties(e));
        }
        g_variant_iter_free(ids);
        g_dbus_method_invocation_return_value(call, g_variant_new("(a(ia{sv}))", &b));
    } else if (g_strcmp0(method, "GetProperty") == 0) {
        int id;
        const char *name;
        g_variant_get(args, "(i&s)", &id, &name);
        GVariant *all = g_variant_ref_sink(entry_properties(id ? find_entry(id) : NULL));
        GVariant *value = g_variant_lookup_value(all, name, NULL);
        if (value) g_dbus_method_invocation_return_value(call, g_variant_new("(v)", value));
        else g_dbus_method_invocation_return_error(call, G_DBUS_ERROR, G_DBUS_ERROR_INVALID_ARGS, "No such property");
        g_clear_pointer(&value, g_variant_unref);
        g_variant_unref(all);
    } else if (g_strcmp0(method, "Event") == 0) {
        int id;
        const char *type;
        g_variant_get(args, "(i&svu)", &id, &type, NULL, NULL);
        g_dbus_method_invocation_return_value(call, NULL);
        menu_event(id, type);
    } else if (g_strcmp0(method, "EventGroup") == 0) {
        GVariantIter *events;
        int id;
        const char *type;
        g_variant_get(args, "(a(isvu))", &events);
        g_dbus_method_invocation_return_value(call, g_variant_new("(@ai)", g_variant_new_array(G_VARIANT_TYPE_INT32, NULL, 0)));
        while (g_variant_iter_next(events, "(i&svu)", &id, &type, NULL, NULL)) menu_event(id, type);
        g_variant_iter_free(events);
    } else if (g_strcmp0(method, "AboutToShow") == 0) {
        g_dbus_method_invocation_return_value(call, g_variant_new("(b)", TRUE));
    } else if (g_strcmp0(method, "AboutToShowGroup") == 0) {
        GVariant *none = g_variant_new_array(G_VARIANT_TYPE_INT32, NULL, 0);
        g_dbus_method_invocation_return_value(call, g_variant_new("(@ai@ai)", none, g_variant_new_array(G_VARIANT_TYPE_INT32, NULL, 0)));
    } else {
        g_dbus_method_invocation_return_value(call, NULL);
    }
}

static GVariant *get_property(GDBusConnection *bus, const char *sender, const char *path, const char *iface, const char *name,
                              GError **error, gpointer data) {
    if (g_strcmp0(iface, "com.canonical.dbusmenu") == 0) {
        if (g_strcmp0(name, "Version") == 0) return g_variant_new_uint32(3);
        if (g_strcmp0(name, "TextDirection") == 0) return g_variant_new_string("ltr");
        if (g_strcmp0(name, "Status") == 0) return g_variant_new_string("normal");
        return g_variant_new_strv(NULL, 0);
    }
    if (g_strcmp0(name, "Category") == 0) return g_variant_new_string("ApplicationStatus");
    if (g_strcmp0(name, "Id") == 0) return g_variant_new_string("sotto");
    if (g_strcmp0(name, "Title") == 0) return g_variant_new_string("Sotto");
    if (g_strcmp0(name, "Status") == 0) return g_variant_new_string("Active");
    if (g_strcmp0(name, "IconName") == 0) return g_variant_new_string("");
    if (g_strcmp0(name, "IconPixmap") == 0) return icon_variant();
    if (g_strcmp0(name, "ToolTip") == 0) return g_variant_new("(s@a(iiay)ss)", "", icon_variant(), tray.status_text ? tray.status_text : "Sotto", "");
    if (g_strcmp0(name, "ItemIsMenu") == 0) return g_variant_new_boolean(TRUE);
    if (g_strcmp0(name, "Menu") == 0) return g_variant_new_object_path(MENU_PATH);
    return NULL;
}

static const GDBusInterfaceVTable vtable = {method_call, get_property, NULL, {0}};

static void register_item(void) {
    if (!tray.shown || !tray.watcher_owner) return;
    g_dbus_connection_call(tray.bus, WATCHER, WATCHER_PATH, WATCHER, "RegisterStatusNotifierItem",
                           g_variant_new("(s)", ITEM_PATH), NULL, G_DBUS_CALL_FLAGS_NONE, 2000, NULL, NULL, NULL);
}

static void watcher_appeared(GDBusConnection *bus, const char *name, const char *owner, gpointer data) {
    g_free(tray.watcher_owner);
    tray.watcher_owner = g_strdup(owner);
    register_item();
    if (tray.events.host_changed) tray.events.host_changed(tray.events.context, true);
}
static void watcher_vanished(GDBusConnection *bus, const char *name, gpointer data) {
    g_clear_pointer(&tray.watcher_owner, g_free);
    if (tray.events.host_changed) tray.events.host_changed(tray.events.context, false);
}

void sotto_tray_show(const sotto_tray_events *events) {
    tray.events = *events;
    if (tray.shown) return;
    // A connection of its own: hiding the icon then simply closes it, which is the
    // only way the protocol has to remove an item.
    char *address = g_dbus_address_get_for_bus_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!address) return;
    tray.bus = g_dbus_connection_new_for_address_sync(
        address, G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION, NULL, NULL, NULL);
    g_free(address);
    if (!tray.bus) return;
    if (!tray.node) tray.node = g_dbus_node_info_new_for_xml(XML, NULL);
    tray.shown = true;
    tray.item_id = g_dbus_connection_register_object(tray.bus, ITEM_PATH, tray.node->interfaces[0], &vtable, NULL, NULL, NULL);
    tray.menu_id = g_dbus_connection_register_object(tray.bus, MENU_PATH, tray.node->interfaces[1], &vtable, NULL, NULL, NULL);
    tray.watch = g_bus_watch_name_on_connection(tray.bus, WATCHER, G_BUS_NAME_WATCHER_FLAGS_NONE, watcher_appeared, watcher_vanished, NULL, NULL);
}

void sotto_tray_hide(void) {
    if (!tray.shown) return;
    tray.shown = false;
    g_bus_unwatch_name(tray.watch);
    g_dbus_connection_unregister_object(tray.bus, tray.item_id);
    g_dbus_connection_unregister_object(tray.bus, tray.menu_id);
    g_dbus_connection_close_sync(tray.bus, NULL, NULL);
    g_clear_object(&tray.bus);
    g_clear_pointer(&tray.watcher_owner, g_free);
}

void sotto_tray_set_menu(const sotto_menu_item *items, int count) {
    if (tray.entries) g_array_unref(tray.entries);
    tray.entries = g_array_new(FALSE, TRUE, sizeof(entry));
    g_array_set_clear_func(tray.entries, clear_entry);
    for (int i = 0; i < count; i++) {
        entry e = {items[i].id, items[i].parent, items[i].radio, g_strdup(items[i].label), items[i].is_submenu};
        g_array_append_val(tray.entries, e);
    }
    tray.revision++;
}

void sotto_tray_set_icon(const uint32_t *pixels, int size, const char *status_text) {
    guint32 *swapped = g_new(guint32, size * size);
    for (int i = 0; i < size * size; i++) swapped[i] = GUINT32_TO_BE(pixels[i]);
    g_clear_pointer(&tray.icon, g_bytes_unref);
    tray.icon = g_bytes_new_take(swapped, (gsize)(size * size) * 4);
    tray.icon_size = size;
    g_free(tray.status_text);
    tray.status_text = g_strdup(status_text);
    if (!tray.shown) return;
    g_dbus_connection_emit_signal(tray.bus, NULL, ITEM_PATH, "org.kde.StatusNotifierItem", "NewIcon", NULL, NULL);
    g_dbus_connection_emit_signal(tray.bus, NULL, ITEM_PATH, "org.kde.StatusNotifierItem", "NewToolTip", NULL, NULL);
    g_dbus_connection_emit_signal(tray.bus, NULL, MENU_PATH, "com.canonical.dbusmenu", "LayoutUpdated",
                                  g_variant_new("(ui)", ++tray.revision, 0), NULL);
}

bool sotto_tray_has_host(void) { return tray.watcher_owner != NULL; }
