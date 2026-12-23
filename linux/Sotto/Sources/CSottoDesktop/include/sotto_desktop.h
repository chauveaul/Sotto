// D-Bus services Sotto talks to: niri's keyboard monitor, the tray, the
// accessibility bus and the desktop portal. Main thread only.
#ifndef SOTTO_DESKTOP_H
#define SOTTO_DESKTOP_H

#include <stdbool.h>
#include <stdint.h>

// MARK: Swift's main queue on GLib's main loop

/// Without this, `DispatchQueue.main` and `@MainActor` tasks never run under GTK.
void sotto_attach_main_queue(void);

// MARK: Key grabs, through org.freedesktop.a11y.KeyboardMonitor (niri)

typedef struct {
    int id;
    /// Keysym without and with Shift: which one arrives depends on Shift and Caps Lock.
    uint32_t keysym, shifted_keysym;
    /// XKB mask: Shift 1, Ctrl 4, Alt 8, Super 64.
    uint32_t modifiers;
} sotto_key_grab;

/// Grabs exactly these keys for all apps, replacing earlier grabs. `count` 0 releases
/// them; so does quitting. False when the compositor has no such service.
bool sotto_keys_grab(const sotto_key_grab *grabs, int count, void (*callback)(void *context, int id, bool pressed), void *context);

// MARK: Tray icon, through StatusNotifierItem

typedef struct {
    /// Greater than 0, unique.
    int id;
    /// 0 for the top level, or the id of a submenu.
    int parent;
    /// NULL draws a separator.
    const char *label;
    /// -1 plain, otherwise a radio item that is off (0) or on (1).
    int radio;
    bool is_submenu;
} sotto_menu_item;

typedef struct {
    void *context;
    /// The menu is about to open: call sotto_tray_set_menu now.
    void (*menu_opening)(void *context);
    void (*item_clicked)(void *context, int id);
    /// A tray appeared or disappeared.
    void (*host_changed)(void *context, bool present);
} sotto_tray_events;

void sotto_tray_show(const sotto_tray_events *events);
void sotto_tray_hide(void);
void sotto_tray_set_menu(const sotto_menu_item *items, int count);
/// Non-premultiplied ARGB32 in native byte order.
void sotto_tray_set_icon(const uint32_t *pixels, int size, const char *status_text);
bool sotto_tray_has_host(void);

// MARK: Focused text, through AT-SPI

typedef struct {
    bool found;
    bool is_password;
    uint32_t pid;
    /// Up to 120 characters before the cursor; free with sotto_a11y_free.
    char *before;
    char *selection;
} sotto_a11y_field;

/// Turns on accessibility support in running apps and follows the focused field.
void sotto_a11y_start(void);
sotto_a11y_field sotto_a11y_focused(void);
void sotto_a11y_free(sotto_a11y_field *field);

// MARK: Links

/// Opens a link outside this process, so the browser doesn't inherit Sotto's network block.
void sotto_open_link(const char *url);

#endif
