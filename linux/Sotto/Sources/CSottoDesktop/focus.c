#include "include/sotto_desktop.h"

#include <atspi/atspi.h>
#include <gio/gio.h>

static AtspiAccessible *focused;

static void focus_changed(AtspiEvent *event, void *data) {
    if (event->detail1 && event->source) {
        g_set_object(&focused, event->source);
    } else if (event->source == focused) {
        g_clear_object(&focused);
    }
    g_boxed_free(ATSPI_TYPE_EVENT, event);
}

void sotto_a11y_start(void) {
    GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!bus) return;
    // Firefox and Qt publish their text fields only while this is set.
    g_dbus_connection_call(bus, "org.a11y.Bus", "/org/a11y/bus", "org.freedesktop.DBus.Properties", "Set",
                           g_variant_new("(ssv)", "org.a11y.Status", "IsEnabled", g_variant_new_boolean(TRUE)), NULL,
                           G_DBUS_CALL_FLAGS_NONE, 2000, NULL, NULL, NULL);
    g_object_unref(bus);
    if (atspi_init() > 1) return;
    // A stuck app must not hold up the start of a recording.
    atspi_set_timeout(150, 1000);
    AtspiEventListener *listener = atspi_event_listener_new(focus_changed, NULL, NULL);
    atspi_event_listener_register(listener, "object:state-changed:focused", NULL);
}

sotto_a11y_field sotto_a11y_focused(void) {
    sotto_a11y_field f = {0};
    if (!focused) return f;
    AtspiStateSet *states = atspi_accessible_get_state_set(focused);
    bool current = states && atspi_state_set_contains(states, ATSPI_STATE_FOCUSED);
    g_clear_object(&states);
    if (!current) return f;
    GError *error = NULL;
    f.found = true;
    f.pid = atspi_accessible_get_process_id(focused, &error);
    g_clear_error(&error);
    f.is_password = atspi_accessible_get_role(focused, &error) == ATSPI_ROLE_PASSWORD_TEXT;
    g_clear_error(&error);
    // Never read text from password fields.
    AtspiText *text = f.is_password ? NULL : atspi_accessible_get_text_iface(focused);
    if (!text) return f;
    int caret = atspi_text_get_caret_offset(text, &error);
    if (!error && caret > 0) f.before = atspi_text_get_text(text, MAX(0, caret - 120), caret, &error);
    g_clear_error(&error);
    if (atspi_text_get_n_selections(text, &error) > 0 && !error) {
        AtspiRange *range = atspi_text_get_selection(text, 0, &error);
        if (range && !error && range->end_offset != range->start_offset) {
            f.selection = atspi_text_get_text(text, MIN(range->start_offset, range->end_offset),
                                              MAX(range->start_offset, range->end_offset), &error);
        }
        g_free(range);
    }
    g_clear_error(&error);
    g_object_unref(text);
    return f;
}

void sotto_a11y_free(sotto_a11y_field *f) {
    g_clear_pointer(&f->before, g_free);
    g_clear_pointer(&f->selection, g_free);
}
