#define _GNU_SOURCE
#include "include/sotto_wayland.h"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>

#include "protocols/ext-data-control-v1.h"
#include "protocols/input-method-unstable-v2.h"
#include "protocols/virtual-keyboard-unstable-v1.h"
#include "protocols/wlr-foreign-toplevel-management-unstable-v1.h"
#include "protocols/xx-hotkey-v1.h"

#define MAX_HOTKEYS 8
#define MAX_MIMES 32
/// Same limit as on macOS: larger clipboards are not copied aside.
#define MAX_SAVED_BYTES (8 * 1024 * 1024)
#define SAVE_TIMEOUT_MS 1500

// Values from text-input-unstable-v3.
enum { HINT_HIDDEN_TEXT = 0x40, HINT_SENSITIVE_DATA = 0x80, PURPOSE_PASSWORD = 12, PURPOSE_PIN = 9, PURPOSE_TERMINAL = 13 };

static const char *const TEXT_MIMES[] = {"text/plain;charset=utf-8", "text/plain", "UTF8_STRING", "TEXT", "STRING"};
/// KDE's convention, also honoured by wl-paste --watch and so by cliphist.
static const char *const SECRET_MIME = "x-kde-passwordManagerHint";

typedef struct {
    char *mime;
    char *data;
    size_t size;
} item;

typedef struct {
    item items[MAX_MIMES];
    int count;
} contents;

/// Clipboard contents being read on a background thread.
typedef struct {
    pthread_t thread;
    int fds[MAX_MIMES];
    contents result;
    bool complete;
} save_job;

typedef struct {
    struct ext_data_control_offer_v1 *offer;
    char *mimes[MAX_MIMES];
    int count;
} offer;

typedef struct {
    sotto_wl *owner;
    struct ext_data_control_source_v1 *source;
    contents contents;
} source;

typedef struct toplevel {
    struct toplevel *next;
    sotto_wl *owner;
    struct zwlr_foreign_toplevel_handle_v1 *handle;
    char *app_id, *title;
    bool activated, pending_activated;
} toplevel;

typedef struct {
    sotto_wl *owner;
    int id;
    struct xx_hotkey_v1 *hotkey;
} hotkey;

typedef struct {
    bool active;
    char *surrounding;
    uint32_t cursor, anchor, hint, purpose;
} field;

struct sotto_wl {
    sotto_wl_events events;
    struct wl_display *display;
    struct wl_registry *registry;
    struct wl_seat *seat;
    bool dead;

    struct zwp_input_method_manager_v2 *im_manager;
    struct zwp_input_method_v2 *im;
    bool im_taken;
    uint32_t im_serial;
    field pending, current;

    struct wl_compositor *compositor;
    struct wl_shm *shm;
    struct wl_surface *popup_surface;
    struct zwp_input_popup_surface_v2 *popup;

    struct zwp_virtual_keyboard_manager_v1 *vk_manager;
    struct zwp_virtual_keyboard_v1 *vk;
    struct xkb_keymap *keymap;

    struct ext_data_control_manager_v1 *dc_manager;
    struct ext_data_control_device_v1 *dc_device;
    offer *selection;
    source *own;
    save_job *save;

    struct zwlr_foreign_toplevel_manager_v1 *toplevel_manager;
    toplevel *toplevels;

    struct xx_hotkey_manager_v1 *hotkey_manager;
    hotkey hotkeys[MAX_HOTKEYS];
};

static uint32_t now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint32_t)(t.tv_sec * 1000 + t.tv_nsec / 1000000);
}

static void replace_string(char **slot, const char *value) {
    char *copy = value ? strdup(value) : NULL;
    free(*slot);
    *slot = copy;
}

static void contents_clear(contents *c) {
    for (int i = 0; i < c->count; i++) {
        free(c->items[i].mime);
        free(c->items[i].data);
    }
    c->count = 0;
}

static void contents_add(contents *c, const char *mime, const char *data, size_t size) {
    if (c->count == MAX_MIMES) return;
    item *it = &c->items[c->count];
    it->mime = strdup(mime);
    it->data = malloc(size + 1);
    if (!it->mime || !it->data) {
        free(it->mime);
        free(it->data);
        return;
    }
    memcpy(it->data, data, size);
    it->data[size] = 0;
    it->size = size;
    c->count++;
}

// MARK: - Input method

static void im_activate(void *data, struct zwp_input_method_v2 *im) {
    sotto_wl *w = data;
    free(w->pending.surrounding);
    memset(&w->pending, 0, sizeof w->pending);
    w->pending.active = true;
}
static void im_deactivate(void *data, struct zwp_input_method_v2 *im) {
    ((sotto_wl *)data)->pending.active = false;
}
static void im_surrounding(void *data, struct zwp_input_method_v2 *im, const char *text, uint32_t cursor, uint32_t anchor) {
    sotto_wl *w = data;
    replace_string(&w->pending.surrounding, text);
    uint32_t length = (uint32_t)strlen(text);
    w->pending.cursor = cursor > length ? length : cursor;
    w->pending.anchor = anchor > length ? length : anchor;
}
static void im_cause(void *data, struct zwp_input_method_v2 *im, uint32_t cause) {}
static void im_content(void *data, struct zwp_input_method_v2 *im, uint32_t hint, uint32_t purpose) {
    sotto_wl *w = data;
    w->pending.hint = hint;
    w->pending.purpose = purpose;
}
static void im_done(void *data, struct zwp_input_method_v2 *im) {
    sotto_wl *w = data;
    w->im_serial++;
    char *old = w->current.surrounding;
    w->current = w->pending;
    w->current.surrounding = w->pending.surrounding ? strdup(w->pending.surrounding) : NULL;
    free(old);
    if (w->events.text_field_changed) w->events.text_field_changed(w->events.context);
}
static void im_unavailable(void *data, struct zwp_input_method_v2 *im) {
    sotto_wl *w = data;
    sotto_im_disable(w);
    w->im_taken = true;
    if (w->events.text_field_changed) w->events.text_field_changed(w->events.context);
}
static const struct zwp_input_method_v2_listener im_listener = {
    im_activate, im_deactivate, im_surrounding, im_cause, im_content, im_done, im_unavailable};

void sotto_im_enable(sotto_wl *w) {
    if (w->im || !w->im_manager || !w->seat || w->dead) return;
    w->im_taken = false;
    w->im_serial = 0;
    w->im = zwp_input_method_manager_v2_get_input_method(w->im_manager, w->seat);
    zwp_input_method_v2_add_listener(w->im, &im_listener, w);
    wl_display_flush(w->display);
}

void sotto_im_disable(sotto_wl *w) {
    sotto_popup_hide(w);
    if (w->im) zwp_input_method_v2_destroy(w->im);
    w->im = NULL;
    w->im_taken = false;
    free(w->pending.surrounding);
    free(w->current.surrounding);
    memset(&w->pending, 0, sizeof w->pending);
    memset(&w->current, 0, sizeof w->current);
    if (!w->dead) wl_display_flush(w->display);
}

sotto_im_status sotto_im_get_status(sotto_wl *w) {
    if (w->im_taken) return SOTTO_IM_TAKEN;
    if (!w->im) return SOTTO_IM_OFF;
    return w->current.active ? SOTTO_IM_ACTIVE : SOTTO_IM_IDLE;
}

bool sotto_im_wait(sotto_wl *w, int timeout_ms) {
    uint32_t start = now_ms(), active_since = 0;
    while (w->im && !w->dead) {
        uint32_t now = now_ms();
        int left = timeout_ms - (int)(now - start);
        if (w->current.active) {
            // Qt and Firefox send their text a moment after the field itself; some apps never do.
            if (w->current.surrounding || w->current.purpose == PURPOSE_TERMINAL) break;
            if (!active_since) active_since = now;
            if (left > 60 - (int)(now - active_since)) left = 60 - (int)(now - active_since);
        }
        if (left <= 0) break;
        wl_display_flush(w->display);
        struct pollfd p = {wl_display_get_fd(w->display), POLLIN, 0};
        if (poll(&p, 1, left) < 0 && errno != EINTR) break;
        sotto_wl_process(w);
    }
    return w->current.active;
}

sotto_text_field sotto_im_field(sotto_wl *w) {
    sotto_text_field f = {0};
    if (!w->current.active) return f;
    f.surrounding = w->current.surrounding;
    f.cursor = w->current.cursor;
    f.anchor = w->current.anchor;
    f.is_password = w->current.purpose == PURPOSE_PASSWORD || w->current.purpose == PURPOSE_PIN ||
                    (w->current.hint & (HINT_HIDDEN_TEXT | HINT_SENSITIVE_DATA));
    f.is_terminal = w->current.purpose == PURPOSE_TERMINAL;
    return f;
}

bool sotto_im_commit(sotto_wl *w, const char *text, uint32_t before, uint32_t after) {
    if (!w->im || !w->current.active || w->dead) return false;
    if (before || after) zwp_input_method_v2_delete_surrounding_text(w->im, before, after);
    // Wayland messages are limited to 4 KiB: long text goes out in parts, cut
    // between characters.
    size_t length = strlen(text), offset = 0;
    bool first = true;
    while (offset < length || first) {
        size_t part = length - offset;
        if (part > 3000) {
            part = 3000;
            while (part > 0 && ((unsigned char)text[offset + part] & 0xC0) == 0x80) part--;
        }
        char *chunk = strndup(text + offset, part);
        if (!chunk) return false;
        if (part) zwp_input_method_v2_commit_string(w->im, chunk);
        zwp_input_method_v2_commit(w->im, w->im_serial);
        free(chunk);
        offset += part;
        first = false;
    }
    return wl_display_flush(w->display) >= 0;
}

// MARK: - Popup at the text cursor

static void popup_rectangle(void *d, struct zwp_input_popup_surface_v2 *p, int32_t x, int32_t y, int32_t width, int32_t height) {}
static const struct zwp_input_popup_surface_v2_listener popup_listener = {popup_rectangle};

static void buffer_release(void *d, struct wl_buffer *b) { wl_buffer_destroy(b); }
static const struct wl_buffer_listener buffer_listener = {buffer_release};

bool sotto_popup_show(sotto_wl *w, const uint8_t *pixels, int width, int height, int stride, int scale) {
    if (!w->im || !w->compositor || !w->shm || w->dead) return false;
    if (!w->popup) {
        w->popup_surface = wl_compositor_create_surface(w->compositor);
        struct wl_region *none = wl_compositor_create_region(w->compositor);
        wl_surface_set_input_region(w->popup_surface, none);
        wl_region_destroy(none);
        w->popup = zwp_input_method_v2_get_input_popup_surface(w->im, w->popup_surface);
        zwp_input_popup_surface_v2_add_listener(w->popup, &popup_listener, w);
    }
    size_t size = (size_t)stride * (size_t)height;
    int fd = memfd_create("sotto-popup", MFD_CLOEXEC);
    if (fd < 0) return false;
    void *memory = ftruncate(fd, (off_t)size) == 0 ? mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0) : MAP_FAILED;
    if (memory == MAP_FAILED) {
        close(fd);
        return false;
    }
    memcpy(memory, pixels, size);
    munmap(memory, size);
    struct wl_shm_pool *pool = wl_shm_create_pool(w->shm, fd, (int32_t)size);
    struct wl_buffer *buffer = wl_shm_pool_create_buffer(pool, 0, width, height, stride, WL_SHM_FORMAT_ARGB8888);
    wl_buffer_add_listener(buffer, &buffer_listener, NULL);
    wl_shm_pool_destroy(pool);
    close(fd);
    wl_surface_set_buffer_scale(w->popup_surface, scale);
    wl_surface_attach(w->popup_surface, buffer, 0, 0);
    wl_surface_damage_buffer(w->popup_surface, 0, 0, width, height);
    wl_surface_commit(w->popup_surface);
    return wl_display_flush(w->display) >= 0;
}

void sotto_popup_hide(sotto_wl *w) {
    if (!w->popup) return;
    zwp_input_popup_surface_v2_destroy(w->popup);
    wl_surface_destroy(w->popup_surface);
    w->popup = NULL;
    w->popup_surface = NULL;
    if (!w->dead) wl_display_flush(w->display);
}

// MARK: - Focused app

static void tl_title(void *d, struct zwlr_foreign_toplevel_handle_v1 *h, const char *title) {
    replace_string(&((toplevel *)d)->title, title);
}
static void tl_app_id(void *d, struct zwlr_foreign_toplevel_handle_v1 *h, const char *app_id) {
    replace_string(&((toplevel *)d)->app_id, app_id);
}
static void tl_output(void *d, struct zwlr_foreign_toplevel_handle_v1 *h, struct wl_output *o) {}
static void tl_state(void *d, struct zwlr_foreign_toplevel_handle_v1 *h, struct wl_array *state) {
    toplevel *t = d;
    t->pending_activated = false;
    uint32_t *s;
    wl_array_for_each(s, state) {
        if (*s == ZWLR_FOREIGN_TOPLEVEL_HANDLE_V1_STATE_ACTIVATED) t->pending_activated = true;
    }
}
static void tl_done(void *d, struct zwlr_foreign_toplevel_handle_v1 *h) {
    toplevel *t = d;
    t->activated = t->pending_activated;
}
static void tl_closed(void *d, struct zwlr_foreign_toplevel_handle_v1 *h) {
    toplevel *t = d;
    for (toplevel **p = &t->owner->toplevels; *p; p = &(*p)->next) {
        if (*p == t) {
            *p = t->next;
            break;
        }
    }
    zwlr_foreign_toplevel_handle_v1_destroy(h);
    free(t->app_id);
    free(t->title);
    free(t);
}
static void tl_parent(void *d, struct zwlr_foreign_toplevel_handle_v1 *h, struct zwlr_foreign_toplevel_handle_v1 *p) {}
static const struct zwlr_foreign_toplevel_handle_v1_listener toplevel_listener = {
    tl_title, tl_app_id, tl_output, tl_output, tl_state, tl_done, tl_closed, tl_parent};

static void tm_toplevel(void *data, struct zwlr_foreign_toplevel_manager_v1 *m, struct zwlr_foreign_toplevel_handle_v1 *h) {
    sotto_wl *w = data;
    toplevel *t = calloc(1, sizeof *t);
    if (!t) return;
    t->owner = w;
    t->handle = h;
    t->next = w->toplevels;
    w->toplevels = t;
    zwlr_foreign_toplevel_handle_v1_add_listener(h, &toplevel_listener, t);
}
static void tm_finished(void *data, struct zwlr_foreign_toplevel_manager_v1 *m) {}
static const struct zwlr_foreign_toplevel_manager_v1_listener toplevel_manager_listener = {tm_toplevel, tm_finished};

const char *sotto_wl_focused_app(sotto_wl *w) {
    for (toplevel *t = w->toplevels; t; t = t->next) {
        if (t->activated) return t->app_id;
    }
    return NULL;
}

void sotto_wl_each_app(sotto_wl *w, void (*each)(void *, const char *, const char *), void *context) {
    for (toplevel *t = w->toplevels; t; t = t->next) {
        if (t->app_id && *t->app_id) each(context, t->title ? t->title : t->app_id, t->app_id);
    }
}

// MARK: - Synthetic keys

static bool vk_ready(sotto_wl *w) {
    if (w->vk) return true;
    if (!w->vk_manager || !w->seat || w->dead) return false;
    // Always the US layout: the chords are then the same whatever layout the user has.
    struct xkb_context *context = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
    if (!context) return false;
    struct xkb_rule_names names = {.rules = "evdev", .model = "pc105", .layout = "us"};
    w->keymap = xkb_keymap_new_from_names(context, &names, XKB_KEYMAP_COMPILE_NO_FLAGS);
    xkb_context_unref(context);
    if (!w->keymap) return false;
    char *text = xkb_keymap_get_as_string(w->keymap, XKB_KEYMAP_FORMAT_TEXT_V1);
    if (!text) return false;
    size_t size = strlen(text) + 1;
    int fd = memfd_create("sotto-keymap", MFD_CLOEXEC);
    bool ok = fd >= 0 && write(fd, text, size) == (ssize_t)size;
    if (ok) {
        w->vk = zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(w->vk_manager, w->seat);
        zwp_virtual_keyboard_v1_keymap(w->vk, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, fd, (uint32_t)size);
        wl_display_flush(w->display);
    }
    if (fd >= 0) close(fd);
    free(text);
    return ok;
}

bool sotto_wl_tap(sotto_wl *w, uint32_t keysym, uint32_t modifiers, int times) {
    if (!vk_ready(w)) return false;
    uint32_t code = 0;
    for (xkb_keycode_t c = xkb_keymap_min_keycode(w->keymap); c <= xkb_keymap_max_keycode(w->keymap) && !code; c++) {
        const xkb_keysym_t *syms;
        if (xkb_keymap_key_get_syms_by_level(w->keymap, c, 0, 0, &syms) == 1 && syms[0] == keysym) code = c;
    }
    if (!code) return false;
    static const struct { uint32_t bit; const char *name; uint32_t code; } mods[] = {
        {SOTTO_MOD_CTRL, XKB_MOD_NAME_CTRL, 29}, {SOTTO_MOD_SHIFT, XKB_MOD_NAME_SHIFT, 42}, {SOTTO_MOD_ALT, XKB_MOD_NAME_ALT, 56}};
    uint32_t mask = 0;
    for (int i = 0; i < 3; i++) {
        if (!(modifiers & mods[i].bit)) continue;
        zwp_virtual_keyboard_v1_key(w->vk, now_ms(), mods[i].code, WL_KEYBOARD_KEY_STATE_PRESSED);
        mask |= 1u << xkb_keymap_mod_get_index(w->keymap, mods[i].name);
    }
    zwp_virtual_keyboard_v1_modifiers(w->vk, mask, 0, 0, 0);
    for (int i = 0; i < times; i++) {
        zwp_virtual_keyboard_v1_key(w->vk, now_ms(), code - 8, WL_KEYBOARD_KEY_STATE_PRESSED);
        zwp_virtual_keyboard_v1_key(w->vk, now_ms(), code - 8, WL_KEYBOARD_KEY_STATE_RELEASED);
    }
    for (int i = 2; i >= 0; i--) {
        if (modifiers & mods[i].bit) zwp_virtual_keyboard_v1_key(w->vk, now_ms(), mods[i].code, WL_KEYBOARD_KEY_STATE_RELEASED);
    }
    zwp_virtual_keyboard_v1_modifiers(w->vk, 0, 0, 0, 0);
    return wl_display_flush(w->display) >= 0;
}

// MARK: - Clipboard

static void offer_mime(void *data, struct ext_data_control_offer_v1 *o, const char *mime) {
    offer *f = data;
    if (f->count < MAX_MIMES) f->mimes[f->count++] = strdup(mime);
}
static const struct ext_data_control_offer_v1_listener offer_listener = {offer_mime};

static void offer_free(offer *f) {
    if (!f) return;
    ext_data_control_offer_v1_destroy(f->offer);
    for (int i = 0; i < f->count; i++) free(f->mimes[i]);
    free(f);
}

static void dc_offer(void *data, struct ext_data_control_device_v1 *d, struct ext_data_control_offer_v1 *o) {
    offer *f = calloc(1, sizeof *f);
    if (!f) return;
    f->offer = o;
    ext_data_control_offer_v1_add_listener(o, &offer_listener, f);
}
static void dc_selection(void *data, struct ext_data_control_device_v1 *d, struct ext_data_control_offer_v1 *o) {
    sotto_wl *w = data;
    offer_free(w->selection);
    w->selection = o ? ext_data_control_offer_v1_get_user_data(o) : NULL;
}
static void dc_finished(void *data, struct ext_data_control_device_v1 *d) {
    sotto_wl *w = data;
    ext_data_control_device_v1_destroy(d);
    w->dc_device = NULL;
}
static void dc_primary(void *data, struct ext_data_control_device_v1 *d, struct ext_data_control_offer_v1 *o) {
    if (o) offer_free(ext_data_control_offer_v1_get_user_data(o));
}
static const struct ext_data_control_device_v1_listener device_listener = {dc_offer, dc_selection, dc_finished, dc_primary};

typedef struct {
    int fd;
    char *data;
    size_t size;
} write_job;

/// Off the main thread: the receiving app may read slowly, or never.
static void *write_thread(void *arg) {
    write_job *job = arg;
    size_t offset = 0;
    while (offset < job->size) {
        struct pollfd p = {job->fd, POLLOUT, 0};
        if (poll(&p, 1, 5000) <= 0 || !(p.revents & POLLOUT)) break;
        ssize_t n = write(job->fd, job->data + offset, job->size - offset);
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (n <= 0) break;
        offset += (size_t)n;
    }
    close(job->fd);
    free(job->data);
    free(job);
    return NULL;
}

static void src_send(void *data, struct ext_data_control_source_v1 *s, const char *mime, int32_t fd) {
    source *src = data;
    for (int i = 0; i < src->contents.count; i++) {
        item *it = &src->contents.items[i];
        if (strcmp(it->mime, mime) != 0) continue;
        write_job *job = calloc(1, sizeof *job);
        char *copy = malloc(it->size + 1);
        pthread_t thread;
        if (job && copy) {
            memcpy(copy, it->data, it->size);
            *job = (write_job){fd, copy, it->size};
            fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
            if (pthread_create(&thread, NULL, write_thread, job) == 0) {
                pthread_detach(thread);
                return;
            }
        }
        free(job);
        free(copy);
        break;
    }
    close(fd);
}
static void source_free(source *src) {
    if (!src) return;
    if (src->owner->own == src) src->owner->own = NULL;
    ext_data_control_source_v1_destroy(src->source);
    contents_clear(&src->contents);
    free(src);
}
/// Something else was copied: the clipboard is no longer ours to restore.
static void src_cancelled(void *data, struct ext_data_control_source_v1 *s) { source_free(data); }
static const struct ext_data_control_source_v1_listener source_listener = {src_send, src_cancelled};

static bool clipboard_offer(sotto_wl *w, contents *c) {
    if (!w->dc_device || w->dead) return false;
    source *src = calloc(1, sizeof *src);
    if (!src) return false;
    src->owner = w;
    src->contents = *c;
    c->count = 0;
    src->source = ext_data_control_manager_v1_create_data_source(w->dc_manager);
    ext_data_control_source_v1_add_listener(src->source, &source_listener, src);
    for (int i = 0; i < src->contents.count; i++) {
        ext_data_control_source_v1_offer(src->source, src->contents.items[i].mime);
    }
    ext_data_control_device_v1_set_selection(w->dc_device, src->source);
    // The compositor cancels the previous source, which frees it.
    w->own = src;
    return wl_display_flush(w->display) >= 0;
}

static void *save_thread(void *arg) {
    save_job *job = arg;
    size_t total = 0;
    int open_count = job->result.count;
    uint32_t deadline = now_ms() + SAVE_TIMEOUT_MS;
    bool ok = true;
    while (open_count > 0 && ok) {
        struct pollfd polls[MAX_MIMES];
        for (int i = 0; i < job->result.count; i++) polls[i] = (struct pollfd){job->fds[i], POLLIN, 0};
        int left = (int)(deadline - now_ms());
        if (left <= 0 || poll(polls, (nfds_t)job->result.count, left) <= 0) {
            ok = false;
            break;
        }
        for (int i = 0; i < job->result.count && ok; i++) {
            if (job->fds[i] < 0 || !polls[i].revents) continue;
            char buffer[65536];
            ssize_t n = read(job->fds[i], buffer, sizeof buffer);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) {
                close(job->fds[i]);
                job->fds[i] = -1;
                open_count--;
                continue;
            }
            item *it = &job->result.items[i];
            total += (size_t)n;
            char *grown = total <= MAX_SAVED_BYTES ? realloc(it->data, it->size + (size_t)n + 1) : NULL;
            if (!grown) {
                ok = false;
                break;
            }
            memcpy(grown + it->size, buffer, (size_t)n);
            it->data = grown;
            it->size += (size_t)n;
        }
    }
    for (int i = 0; i < job->result.count; i++) {
        if (job->fds[i] >= 0) close(job->fds[i]);
    }
    job->complete = ok;
    return NULL;
}

static void save_discard(sotto_wl *w) {
    if (!w->save) return;
    pthread_join(w->save->thread, NULL);
    contents_clear(&w->save->result);
    free(w->save);
    w->save = NULL;
}

void sotto_clipboard_save(sotto_wl *w) {
    // While Sotto's own text is still on the clipboard, the earlier copy is the one to keep.
    if (w->own && w->save) return;
    save_discard(w);
    if (!w->selection || !w->selection->count || w->dead) return;
    save_job *job = calloc(1, sizeof *job);
    if (!job) return;
    for (int i = 0; i < w->selection->count; i++) {
        const char *mime = w->selection->mimes[i];
        int pipe_fds[2];
        if (!mime || pipe2(pipe_fds, O_CLOEXEC) != 0) continue;
        ext_data_control_offer_v1_receive(w->selection->offer, mime, pipe_fds[1]);
        wl_display_flush(w->display);
        close(pipe_fds[1]);
        int n = job->result.count++;
        job->fds[n] = pipe_fds[0];
        job->result.items[n].mime = strdup(mime);
    }
    if (pthread_create(&job->thread, NULL, save_thread, job) != 0) {
        for (int i = 0; i < job->result.count; i++) close(job->fds[i]);
        contents_clear(&job->result);
        free(job);
        return;
    }
    w->save = job;
}

bool sotto_clipboard_set(sotto_wl *w, const char *text, bool transient) {
    contents c = {0};
    size_t size = strlen(text);
    for (size_t i = 0; i < sizeof TEXT_MIMES / sizeof *TEXT_MIMES; i++) contents_add(&c, TEXT_MIMES[i], text, size);
    if (transient) contents_add(&c, SECRET_MIME, "secret", 6);
    bool ok = clipboard_offer(w, &c);
    if (!ok) contents_clear(&c);
    if (!transient) save_discard(w);
    return ok;
}

bool sotto_clipboard_restore(sotto_wl *w) {
    if (!w->save) return false;
    bool restored = false;
    if (w->own) {
        pthread_join(w->save->thread, NULL);
        if (w->save->complete) {
            restored = clipboard_offer(w, &w->save->result);
            w->own = NULL;
        }
        contents_clear(&w->save->result);
        free(w->save);
        w->save = NULL;
    } else {
        save_discard(w);
    }
    return restored;
}

// MARK: - Hotkeys

static void hk_status(hotkey *h, sotto_hotkey_status status, const char *message) {
    if (h->owner->events.hotkey_status) h->owner->events.hotkey_status(h->owner->events.context, h->id, status, message);
}
static void hk_bound(void *d, struct xx_hotkey_v1 *k) { hk_status(d, SOTTO_HOTKEY_BOUND, ""); }
static void hk_denied(void *d, struct xx_hotkey_v1 *k, uint32_t reason, const char *message) {
    hk_status(d, reason == XX_HOTKEY_V1_DENY_REASON_ALREADY_BOUND ? SOTTO_HOTKEY_TAKEN : SOTTO_HOTKEY_REFUSED, message);
}
static void hk_revoked(void *d, struct xx_hotkey_v1 *k, const char *message) {
    hotkey *h = d;
    xx_hotkey_v1_destroy(k);
    h->hotkey = NULL;
    hk_status(h, SOTTO_HOTKEY_REVOKED, message);
}
static void hk_triggered(void *d, struct xx_hotkey_v1 *k, uint32_t serial, uint32_t time) {
    hotkey *h = d;
    if (h->owner->events.hotkey) h->owner->events.hotkey(h->owner->events.context, h->id, true);
}
static void hk_released(void *d, struct xx_hotkey_v1 *k, uint32_t serial, uint32_t time) {
    hotkey *h = d;
    if (h->owner->events.hotkey) h->owner->events.hotkey(h->owner->events.context, h->id, false);
}
static const struct xx_hotkey_v1_listener hotkey_listener = {hk_bound, hk_denied, hk_revoked, hk_triggered, hk_released};

void sotto_hotkey_bind(sotto_wl *w, int id, uint32_t keysym, uint32_t modifiers, const char *description) {
    if (id < 0 || id >= MAX_HOTKEYS || !w->hotkey_manager || w->dead) return;
    hotkey *h = &w->hotkeys[id];
    h->owner = w;
    h->id = id;
    if (!h->hotkey) {
        h->hotkey = xx_hotkey_manager_v1_create_hotkey(w->hotkey_manager);
        xx_hotkey_v1_add_listener(h->hotkey, &hotkey_listener, h);
    }
    xx_hotkey_v1_set_description(h->hotkey, description);
    xx_hotkey_v1_set_key_trigger(h->hotkey, keysym, modifiers);
    xx_hotkey_v1_commit(h->hotkey);
    wl_display_flush(w->display);
}

void sotto_hotkey_unbind(sotto_wl *w, int id) {
    if (id < 0 || id >= MAX_HOTKEYS || !w->hotkeys[id].hotkey) return;
    xx_hotkey_v1_destroy(w->hotkeys[id].hotkey);
    w->hotkeys[id].hotkey = NULL;
    if (!w->dead) wl_display_flush(w->display);
}

// MARK: - Connection

static void on_global(void *data, struct wl_registry *r, uint32_t name, const char *interface, uint32_t version) {
    sotto_wl *w = data;
#define BIND(field, iface, max) \
    if (!w->field && strcmp(interface, iface##_interface.name) == 0) \
        w->field = wl_registry_bind(r, name, &iface##_interface, version < (max) ? version : (max))
    BIND(seat, wl_seat, 1);
    BIND(compositor, wl_compositor, 4);
    BIND(shm, wl_shm, 1);
    BIND(im_manager, zwp_input_method_manager_v2, 1);
    BIND(vk_manager, zwp_virtual_keyboard_manager_v1, 1);
    BIND(dc_manager, ext_data_control_manager_v1, 1);
    BIND(toplevel_manager, zwlr_foreign_toplevel_manager_v1, 3);
    BIND(hotkey_manager, xx_hotkey_manager_v1, 1);
#undef BIND
}
static void on_global_remove(void *data, struct wl_registry *r, uint32_t name) {}
static const struct wl_registry_listener registry_listener = {on_global, on_global_remove};

sotto_wl *sotto_wl_connect(const sotto_wl_events *events) {
    struct wl_display *display = wl_display_connect(NULL);
    if (!display) return NULL;
    sotto_wl *w = calloc(1, sizeof *w);
    if (!w) {
        wl_display_disconnect(display);
        return NULL;
    }
    w->display = display;
    w->registry = wl_display_get_registry(display);
    wl_registry_add_listener(w->registry, &registry_listener, w);
    wl_display_roundtrip(display);
    if (w->dc_manager && w->seat) {
        w->dc_device = ext_data_control_manager_v1_get_data_device(w->dc_manager, w->seat);
        ext_data_control_device_v1_add_listener(w->dc_device, &device_listener, w);
    }
    if (w->toplevel_manager) zwlr_foreign_toplevel_manager_v1_add_listener(w->toplevel_manager, &toplevel_manager_listener, w);
    if (w->hotkey_manager) xx_hotkey_manager_v1_set_app_id(w->hotkey_manager, "dev.chauveau.sotto");
    wl_display_roundtrip(display);
    wl_display_roundtrip(display);
    if (events) w->events = *events;
    return w;
}

int sotto_wl_fd(sotto_wl *w) { return wl_display_get_fd(w->display); }

void sotto_wl_process(sotto_wl *w) {
    if (w->dead) return;
    while (wl_display_prepare_read(w->display) != 0) wl_display_dispatch_pending(w->display);
    wl_display_flush(w->display);
    struct pollfd p = {wl_display_get_fd(w->display), POLLIN, 0};
    if (poll(&p, 1, 0) > 0) {
        wl_display_read_events(w->display);
    } else {
        wl_display_cancel_read(w->display);
    }
    wl_display_dispatch_pending(w->display);
    wl_display_flush(w->display);
    if (wl_display_get_error(w->display)) {
        w->dead = true;
        if (w->events.disconnected) w->events.disconnected(w->events.context);
    }
}

void sotto_wl_close(sotto_wl *w) {
    if (!w) return;
    memset(&w->events, 0, sizeof w->events);
    for (int i = 0; i < MAX_HOTKEYS; i++) sotto_hotkey_unbind(w, i);
    sotto_im_disable(w);
    save_discard(w);
    source_free(w->own);
    if (w->vk) zwp_virtual_keyboard_v1_destroy(w->vk);
    if (w->keymap) xkb_keymap_unref(w->keymap);
    while (w->toplevels) tl_closed(w->toplevels, w->toplevels->handle);
    offer_free(w->selection);
    wl_display_flush(w->display);
    wl_display_disconnect(w->display);
    free(w);
}

bool sotto_wl_has_input_method(sotto_wl *w) { return w->im_manager && w->seat; }
bool sotto_wl_has_virtual_keyboard(sotto_wl *w) { return w->vk_manager && w->seat; }
bool sotto_wl_has_clipboard(sotto_wl *w) { return w->dc_device; }
bool sotto_wl_has_hotkeys(sotto_wl *w) { return w->hotkey_manager; }
