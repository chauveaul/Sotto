// Everything Sotto needs from the compositor besides its own windows: text input
// into other apps, the clipboard, synthetic key chords, global hotkeys and the
// focused app. One connection, used from one thread.
#ifndef SOTTO_WAYLAND_H
#define SOTTO_WAYLAND_H

#include <stdbool.h>
#include <stdint.h>

typedef struct sotto_wl sotto_wl;

typedef enum {
    SOTTO_HOTKEY_BOUND = 0,
    SOTTO_HOTKEY_TAKEN = 1,
    SOTTO_HOTKEY_REFUSED = 2,
    SOTTO_HOTKEY_REVOKED = 3,
} sotto_hotkey_status;

enum { SOTTO_MOD_SHIFT = 1, SOTTO_MOD_CTRL = 2, SOTTO_MOD_ALT = 4, SOTTO_MOD_SUPER = 8 };

typedef struct {
    void *context;
    void (*text_field_changed)(void *context);
    void (*hotkey)(void *context, int id, bool pressed);
    void (*hotkey_status)(void *context, int id, sotto_hotkey_status status, const char *message);
    void (*disconnected)(void *context);
} sotto_wl_events;

/// NULL when there is no Wayland display.
sotto_wl *sotto_wl_connect(const sotto_wl_events *events);
void sotto_wl_close(sotto_wl *w);
int sotto_wl_fd(sotto_wl *w);
/// Handles everything that has arrived. Call when the fd is readable.
void sotto_wl_process(sotto_wl *w);

bool sotto_wl_has_input_method(sotto_wl *w);
bool sotto_wl_has_virtual_keyboard(sotto_wl *w);
bool sotto_wl_has_clipboard(sotto_wl *w);
bool sotto_wl_has_hotkeys(sotto_wl *w);

// MARK: Text fields, through input-method-v2

typedef enum {
    /// Not requested, or the compositor has no such protocol.
    SOTTO_IM_OFF = 0,
    /// Another input method (fcitx5, ibus) holds the seat.
    SOTTO_IM_TAKEN = 1,
    SOTTO_IM_IDLE = 2,
    /// A text field that accepts committed text has focus.
    SOTTO_IM_ACTIVE = 3,
} sotto_im_status;

void sotto_im_enable(sotto_wl *w);
void sotto_im_disable(sotto_wl *w);
sotto_im_status sotto_im_get_status(sotto_wl *w);
/// After sotto_im_enable: waits until the focused field has reported in, or for
/// at most `timeout_ms`. True when a field is active.
bool sotto_im_wait(sotto_wl *w, int timeout_ms);

typedef struct {
    /// Text around the cursor, NULL when the app doesn't share it.
    const char *surrounding;
    /// Byte offsets into `surrounding`; they differ when text is selected.
    uint32_t cursor, anchor;
    bool is_password;
    bool is_terminal;
} sotto_text_field;

/// The focused field. `surrounding` stays valid until the next sotto_wl_process.
sotto_text_field sotto_im_field(sotto_wl *w);
/// Replaces `before`/`after` bytes around the cursor (or the selection) with `text`.
bool sotto_im_commit(sotto_wl *w, const char *text, uint32_t before, uint32_t after);

/// Shows a premultiplied ARGB32 image next to the text cursor, placed by the
/// compositor. It lets clicks through. Needs an enabled input method.
bool sotto_popup_show(sotto_wl *w, const uint8_t *pixels, int width, int height, int stride, int scale);
void sotto_popup_hide(sotto_wl *w);

// MARK: Focused app

/// app_id of the focused window, or NULL.
const char *sotto_wl_focused_app(sotto_wl *w);
/// Calls `each` with the title and app_id of every open window.
void sotto_wl_each_app(sotto_wl *w, void (*each)(void *context, const char *title, const char *app_id), void *context);

// MARK: Synthetic keys

/// Presses and releases one key: an XKB keysym of the US layout.
bool sotto_wl_tap(sotto_wl *w, uint32_t keysym, uint32_t modifiers, int times);

// MARK: Clipboard

/// Copies the current clipboard in the background, so it can be put back.
void sotto_clipboard_save(sotto_wl *w);
/// Puts `text` on the clipboard. `transient` asks clipboard managers not to keep it.
bool sotto_clipboard_set(sotto_wl *w, const char *text, bool transient);
/// Puts back what `sotto_clipboard_save` copied, unless something else was copied since.
bool sotto_clipboard_restore(sotto_wl *w);

// MARK: Global hotkeys, through xx-hotkey-v1

void sotto_hotkey_bind(sotto_wl *w, int id, uint32_t keysym, uint32_t modifiers, const char *description);
void sotto_hotkey_unbind(sotto_wl *w, int id);

#endif
