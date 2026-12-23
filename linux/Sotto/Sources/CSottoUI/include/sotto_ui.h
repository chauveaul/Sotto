// GTK 4, libadwaita and cairo behind a small interface, so the Swift code needs
// neither their headers nor their casts. Main thread only.
#ifndef SOTTO_UI_H
#define SOTTO_UI_H

#include <stdbool.h>
#include <stdint.h>

typedef struct _GtkWidget GtkWidget;
typedef struct _cairo cairo_t;

typedef void (*ui_action)(void *context);
/// Called once `context` is no longer needed.
typedef void (*ui_release)(void *context);

// MARK: Application

typedef struct {
    void *context;
    /// Once, in the first instance.
    void (*startup)(void *context);
    /// Arguments of this or a later launch. A returned string is printed in the terminal
    /// it was typed in, then freed.
    char *(*command)(void *context, int argc, const char *const *argv, const char *directory);
    void (*shutdown)(void *context);
} ui_app_events;

/// Runs until ui_quit. A second launch hands its arguments to the first and returns.
int ui_run(const char *app_id, int argc, char **argv, const ui_app_events *events);
bool ui_is_running(const char *app_id);
void ui_quit(void);
/// False when the desktop asks for reduced motion.
bool ui_animations_enabled(void);
void ui_on_signal(int unix_signal, ui_action action, void *context);
/// Calls `action` whenever `fd` is readable. Returns an id for ui_unwatch.
unsigned ui_watch_fd(int fd, ui_action action, void *context);
void ui_unwatch(unsigned id);

// MARK: Drawing

typedef struct { double r, g, b, a; } ui_color;

void draw_round_rect(cairo_t *cr, double x, double y, double w, double h, double radius);
/// Flat on the right, rounded on the left. `open` leaves the right side out, for borders.
void draw_flush_right(cairo_t *cr, double x, double y, double w, double h, double radius, bool open);
void draw_circle(cairo_t *cr, double cx, double cy, double radius);
void draw_move(cairo_t *cr, double x, double y);
void draw_line(cairo_t *cr, double x, double y);
void draw_curve(cairo_t *cr, double x1, double y1, double x2, double y2, double x3, double y3);
void draw_arc(cairo_t *cr, double cx, double cy, double radius, double from, double to);
void draw_close(cairo_t *cr);
void draw_fill(cairo_t *cr, ui_color color);
void draw_fill_gradient(cairo_t *cr, double x1, double y1, double x2, double y2, const ui_color *stops, int count);
void draw_stroke(cairo_t *cr, ui_color color, double width);
/// Soft shadow of the current path, which stays in place.
void draw_shadow(cairo_t *cr, ui_color color, double radius, double dx, double dy);
void draw_save(cairo_t *cr);
void draw_restore(cairo_t *cr);
void draw_translate(cairo_t *cr, double x, double y);
void draw_scale(cairo_t *cr, double x, double y);
void draw_clip(cairo_t *cr);
/// Everything between push and pop is drawn at this opacity.
void draw_push(cairo_t *cr);
void draw_pop(cairo_t *cr, double opacity);

typedef struct { double width, height; } ui_size;
/// Pango markup, wrapped at `width` (0 for no wrapping) and cut after `lines`.
ui_size draw_text_size(const char *markup, double size, int weight, double width, int lines, double spacing);
void draw_text(cairo_t *cr, const char *markup, double x, double y, double size, int weight, double width, int lines, double spacing, ui_color color);

typedef struct ui_image ui_image;
ui_image *ui_image_new(int width, int height, int scale);
cairo_t *ui_image_context(ui_image *image);
/// Premultiplied ARGB32.
const uint8_t *ui_image_pixels(ui_image *image, int *width, int *height, int *stride);
void ui_image_free(ui_image *image);
bool ui_image_save_png(ui_image *image, const char *path);

// MARK: Overlay windows

typedef enum { UI_ENTER, UI_LEAVE, UI_CLICK } ui_pointer;

typedef struct {
    void *context;
    void (*draw)(void *context, cairo_t *cr, double width, double height);
    void (*pointer)(void *context, ui_pointer kind, double x, double y);
    /// Files dropped on the visible shape.
    void (*dropped)(void *context, const char *path);
    /// Every frame while animating. Return false to stop.
    bool (*tick)(void *context, double seconds);
} ui_overlay_events;

typedef struct ui_overlay ui_overlay;

/// Fixed-size transparent window at the middle of the right screen edge, above
/// fullscreen windows. It never takes keyboard focus. Only the region set with
/// ui_overlay_set_region receives the pointer.
ui_overlay *ui_overlay_new(const char *name, int width, int height, int right_margin, const ui_overlay_events *events);
void ui_overlay_set_region(ui_overlay *o, double x, double y, double w, double h);
void ui_overlay_redraw(ui_overlay *o);
void ui_overlay_animate(ui_overlay *o);
/// `on_focused_output`: open on the screen in use instead of the first one.
void ui_overlay_show(ui_overlay *o, bool on_focused_output);
void ui_overlay_hide(ui_overlay *o);
/// Largest scale of any screen, for images drawn elsewhere.
int ui_max_scale(void);
/// Calls back a moment after monitors were added or removed, for as long as the app runs.
void ui_watch_monitors(ui_action changed, void *context);

// MARK: Settings window

GtkWidget *ui_settings_window(const char *title, int width, int height);
void ui_window_present(GtkWidget *window);
void ui_window_toast(GtkWidget *window, const char *message);
GtkWidget *ui_page(GtkWidget *window, const char *title, const char *icon);
GtkWidget *ui_group(GtkWidget *page, const char *title, const char *description);
void ui_group_set_description(GtkWidget *group, const char *description);
/// Removes every row.
void ui_group_clear(GtkWidget *group);
void ui_set_visible(GtkWidget *widget, bool visible);
void ui_set_sensitive(GtkWidget *widget, bool sensitive);

GtkWidget *ui_row(GtkWidget *group, const char *title, const char *subtitle);
GtkWidget *ui_tall_row(GtkWidget *group, const char *title, const char *subtitle);
void ui_row_set(GtkWidget *row, const char *title, const char *subtitle);
/// `tone`: NULL, "success", "warning" or "accent".
void ui_row_icon(GtkWidget *row, const char *icon, const char *tone);
void ui_row_badge(GtkWidget *row, const char *text, const char *tone);
/// Text starting with "icon:" makes an icon button. `style`: NULL, "suggested-action" or "destructive-action".
GtkWidget *ui_row_button(GtkWidget *row, const char *text, const char *tooltip, const char *style, ui_action action, void *context, ui_release release);
void ui_button_set_label(GtkWidget *button, const char *text);

GtkWidget *ui_switch_row(GtkWidget *group, const char *title, const char *subtitle, void (*changed)(void *context, bool on), void *context, ui_release release);
GtkWidget *ui_choice_row(GtkWidget *group, const char *title, const char *subtitle, void (*changed)(void *context, int index), void *context, ui_release release);
GtkWidget *ui_slider_row(GtkWidget *group, const char *title, double min, double max, double step, void (*changed)(void *context, double value), void *context, ui_release release);
GtkWidget *ui_entry_row(GtkWidget *group, const char *title, ui_action submitted, void *context, ui_release release);
GtkWidget *ui_spinner_row(GtkWidget *group, const char *title);
GtkWidget *ui_text_block(GtkWidget *group, const char *text);
// These don't call `changed`.
void ui_switch_set(GtkWidget *row, bool on);
void ui_choice_set(GtkWidget *row, const char *const *labels, int count, int selected);
int ui_choice_get(GtkWidget *row);
void ui_slider_set(GtkWidget *row, double value, const char *label);
/// Free with ui_free.
char *ui_entry_get(GtkWidget *row);
void ui_entry_set(GtkWidget *row, const char *text);
void ui_free(void *text);

typedef enum { UI_OPEN_FILE, UI_OPEN_FOLDER, UI_SAVE_FILE } ui_file_mode;
/// `extensions` is a space-separated list, or NULL for any file.
void ui_choose_file(GtkWidget *window, const char *title, ui_file_mode mode, const char *name, const char *extensions, void (*chosen)(void *context, const char *path), void *context, ui_release release);

typedef struct { const char *name, *id; } ui_app;
/// Lets the user pick one of `open_apps` or an installed app.
void ui_choose_app(GtkWidget *window, const ui_app *open_apps, int count, void (*chosen)(void *context, const char *name, const char *id), void *context, ui_release release);

/// Reads one shortcut: `key` is an XKB name, NULL when cancelled with Esc.
void ui_capture_shortcut(GtkWidget *window, void (*captured)(void *context, const char *key, bool ctrl, bool alt, bool shift, bool super), void *context);
void ui_cancel_capture(GtkWidget *window);
/// Keysyms of a key by name, without and with Shift on the current layout.
bool ui_keysyms(const char *key, uint32_t *plain, uint32_t *shifted);

#endif
