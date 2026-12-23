#include "include/sotto_desktop.h"

#include <gio/gio.h>

#define NAME "org.freedesktop.a11y.Manager"
#define PATH "/org/freedesktop/a11y/Manager"
#define IFACE "org.freedesktop.a11y.KeyboardMonitor"
#define MAX_GRABS 8

enum { SHIFT = 1, CAPS = 2, CTRL = 4, ALT = 8, NUM = 16, SUPER = 64 };
static const uint32_t REAL_MODS = SHIFT | CTRL | ALT | SUPER;

static struct {
    GDBusConnection *bus;
    guint subscription;
    sotto_key_grab grabs[MAX_GRABS];
    int count;
    bool down[MAX_GRABS];
    void (*callback)(void *context, int id, bool pressed);
    void *context;
} state;

static uint32_t keysym_with(const sotto_key_grab *g, uint32_t mods) {
    bool letter = g->keysym >= 'a' && g->keysym <= 'z';
    bool upper = ((mods & SHIFT) != 0) != (letter && (mods & CAPS));
    return upper ? g->shifted_keysym : g->keysym;
}

/// The service matches the exact modifier mask, locks included, so Num Lock and
/// Caps Lock need grabs of their own. While a key is held it is grabbed with every
/// mask: its release must arrive even if the modifiers were let go first.
static bool send_grabs(void) {
    GVariantBuilder keys;
    g_variant_builder_init(&keys, G_VARIANT_TYPE("a(uu)"));
    for (int i = 0; i < state.count; i++) {
        const sotto_key_grab *g = &state.grabs[i];
        for (uint32_t mods = 0; mods < 128; mods++) {
            if (!state.down[i] && (mods & REAL_MODS) != g->modifiers) continue;
            if (!state.down[i] && (mods & 32)) continue;
            g_variant_builder_add(&keys, "(uu)", keysym_with(g, mods), mods);
        }
    }
    GVariant *none = g_variant_new_array(G_VARIANT_TYPE_UINT32, NULL, 0);
    GVariant *reply = g_dbus_connection_call_sync(state.bus, NAME, PATH, IFACE, "SetKeyGrabs",
                                                  g_variant_new("(@aua(uu))", none, &keys), NULL,
                                                  G_DBUS_CALL_FLAGS_NO_AUTO_START, 1000, NULL, NULL);
    if (!reply) return false;
    g_variant_unref(reply);
    return true;
}

static void key_event(GDBusConnection *bus, const char *sender, const char *path, const char *iface, const char *signal,
                      GVariant *parameters, gpointer data) {
    if (!g_variant_is_of_type(parameters, G_VARIANT_TYPE("(buuuq)"))) return;
    gboolean released;
    guint32 mods, keysym, unichar;
    guint16 keycode;
    g_variant_get(parameters, "(buuuq)", &released, &mods, &keysym, &unichar, &keycode);
    for (int i = 0; i < state.count; i++) {
        const sotto_key_grab *g = &state.grabs[i];
        if (keysym != g->keysym && keysym != g->shifted_keysym) continue;
        // Repeats and presses with other modifiers don't count.
        if (released ? !state.down[i] : (state.down[i] || (mods & REAL_MODS) != g->modifiers)) continue;
        state.down[i] = !released;
        int id = g->id;
        send_grabs();
        if (state.callback) state.callback(state.context, id, !released);
        return;
    }
}

bool sotto_keys_grab(const sotto_key_grab *grabs, int count, void (*callback)(void *, int, bool), void *context) {
    if (!state.bus) {
        state.bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
        if (!state.bus) return false;
        state.subscription = g_dbus_connection_signal_subscribe(state.bus, NAME, IFACE, "KeyEvent", PATH, NULL,
                                                                G_DBUS_SIGNAL_FLAGS_NONE, key_event, NULL, NULL);
    }
    bool down[MAX_GRABS] = {false};
    count = CLAMP(count, 0, MAX_GRABS);
    // A key that is still held stays held, e.g. when Esc is added while the hotkey is down.
    for (int i = 0; i < count; i++) {
        for (int j = 0; j < state.count; j++) {
            if (state.grabs[j].id == grabs[i].id && state.grabs[j].keysym == grabs[i].keysym) down[i] = state.down[j];
        }
    }
    for (int i = 0; i < count; i++) {
        state.grabs[i] = grabs[i];
        state.down[i] = down[i];
    }
    state.count = count;
    state.callback = callback;
    state.context = context;
    return send_grabs();
}
