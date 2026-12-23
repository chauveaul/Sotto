#include "include/sotto_ui.h"

#include <adwaita.h>
#include <gdk/wayland/gdkwayland.h>
#include <glib-unix.h>
#include <gtk4-layer-shell.h>
#include <math.h>

// MARK: - Application

static struct {
    GtkApplication *app;
    ui_app_events events;
    bool started;
} state;

static const char CSS[] =
    "@define-color accent_bg_color #F5A623; @define-color accent_fg_color #14161B; @define-color accent_color #FCBF4B;"
    ".sotto-overlay { background: transparent; }"
    // GTK would outline the whole window, not the pill, while a file is dragged over it.
    ".sotto-overlay :drop(active) { box-shadow: none; outline: none; border: none; }"
    ".badge { font-size: 10px; font-weight: 600; padding: 2px 7px; border-radius: 9px; background: alpha(currentColor, .14); }"
    ".transcript { padding: 10px; }";

static void on_startup(GApplication *app, gpointer data) {
    adw_init();
    adw_style_manager_set_color_scheme(adw_style_manager_get_default(), ADW_COLOR_SCHEME_FORCE_DARK);
    GtkCssProvider *css = gtk_css_provider_new();
    gtk_css_provider_load_from_string(css, CSS);
    gtk_style_context_add_provider_for_display(gdk_display_get_default(), GTK_STYLE_PROVIDER(css), GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    g_object_unref(css);
    gtk_window_set_default_icon_name("dev.chauveau.sotto");
    // Sotto has no window most of the time.
    g_application_hold(app);
    state.started = true;
    state.events.startup(state.events.context);
}

static int on_command_line(GApplication *app, GApplicationCommandLine *line, gpointer data) {
    int argc;
    char **argv = g_application_command_line_get_arguments(line, &argc);
    char *answer = state.events.command(state.events.context, argc, (const char *const *)argv, g_application_command_line_get_cwd(line));
    if (answer) g_application_command_line_print_literal(line, answer);
    free(answer);
    g_strfreev(argv);
    return 0;
}

static void on_shutdown(GApplication *app, gpointer data) {
    if (state.started) state.events.shutdown(state.events.context);
}

int ui_run(const char *app_id, int argc, char **argv, const ui_app_events *events) {
    // Small shapes drawn with cairo: a GPU context would only cost memory and start-up time.
    g_setenv("GSK_RENDERER", "cairo", FALSE);
    state.events = *events;
    state.app = gtk_application_new(app_id, G_APPLICATION_HANDLES_COMMAND_LINE);
    g_signal_connect_after(state.app, "startup", G_CALLBACK(on_startup), NULL);
    g_signal_connect(state.app, "command-line", G_CALLBACK(on_command_line), NULL);
    g_signal_connect(state.app, "shutdown", G_CALLBACK(on_shutdown), NULL);
    int status = g_application_run(G_APPLICATION(state.app), argc, argv);
    g_clear_object(&state.app);
    return status;
}

bool ui_is_running(const char *app_id) {
    GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!bus) return false;
    gboolean owned = FALSE;
    GVariant *reply = g_dbus_connection_call_sync(bus, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameHasOwner",
                                                  g_variant_new("(s)", app_id), G_VARIANT_TYPE("(b)"), G_DBUS_CALL_FLAGS_NONE, 2000, NULL, NULL);
    if (reply) {
        g_variant_get(reply, "(b)", &owned);
        g_variant_unref(reply);
    }
    g_object_unref(bus);
    return owned;
}

void ui_quit(void) {
    if (state.app) g_application_quit(G_APPLICATION(state.app));
}

bool ui_animations_enabled(void) {
    gboolean on = TRUE;
    GtkSettings *settings = gtk_settings_get_default();
    if (settings) g_object_get(settings, "gtk-enable-animations", &on, NULL);
    return on;
}

typedef struct {
    ui_action action;
    void *context;
} simple_action;

static gboolean run_simple(gpointer data) {
    simple_action *a = data;
    a->action(a->context);
    return G_SOURCE_CONTINUE;
}
static gboolean run_fd(gint fd, GIOCondition condition, gpointer data) { return run_simple(data); }

static simple_action *simple_new(ui_action action, void *context) {
    simple_action *a = g_new(simple_action, 1);
    *a = (simple_action){action, context};
    return a;
}

void ui_on_signal(int unix_signal, ui_action action, void *context) {
    g_unix_signal_add_full(G_PRIORITY_DEFAULT, unix_signal, run_simple, simple_new(action, context), g_free);
}
unsigned ui_watch_fd(int fd, ui_action action, void *context) {
    return g_unix_fd_add_full(G_PRIORITY_DEFAULT, fd, G_IO_IN | G_IO_HUP | G_IO_ERR, run_fd, simple_new(action, context), g_free);
}
void ui_unwatch(unsigned id) {
    if (id) g_source_remove(id);
}

// MARK: - Drawing

void draw_round_rect(cairo_t *cr, double x, double y, double w, double h, double r) {
    r = fmin(r, fmin(w, h) / 2);
    cairo_new_path(cr);
    cairo_arc(cr, x + w - r, y + r, r, -G_PI_2, 0);
    cairo_arc(cr, x + w - r, y + h - r, r, 0, G_PI_2);
    cairo_arc(cr, x + r, y + h - r, r, G_PI_2, G_PI);
    cairo_arc(cr, x + r, y + r, r, G_PI, 1.5 * G_PI);
    cairo_close_path(cr);
}
void draw_flush_right(cairo_t *cr, double x, double y, double w, double h, double r, bool open) {
    r = fmin(r, fmin(w, h / 2));
    cairo_new_path(cr);
    cairo_move_to(cr, x + w, y);
    cairo_arc_negative(cr, x + r, y + r, r, 1.5 * G_PI, G_PI);
    cairo_arc_negative(cr, x + r, y + h - r, r, G_PI, G_PI_2);
    cairo_line_to(cr, x + w, y + h);
    if (!open) cairo_close_path(cr);
}
void draw_circle(cairo_t *cr, double cx, double cy, double r) {
    cairo_new_path(cr);
    cairo_arc(cr, cx, cy, r, 0, 2 * G_PI);
}
void draw_move(cairo_t *cr, double x, double y) { cairo_move_to(cr, x, y); }
void draw_line(cairo_t *cr, double x, double y) { cairo_line_to(cr, x, y); }
void draw_curve(cairo_t *cr, double x1, double y1, double x2, double y2, double x3, double y3) { cairo_curve_to(cr, x1, y1, x2, y2, x3, y3); }
void draw_arc(cairo_t *cr, double cx, double cy, double r, double from, double to) { cairo_arc(cr, cx, cy, r, from, to); }
void draw_close(cairo_t *cr) { cairo_close_path(cr); }
void draw_fill(cairo_t *cr, ui_color c) {
    cairo_set_source_rgba(cr, c.r, c.g, c.b, c.a);
    cairo_fill(cr);
}
void draw_fill_gradient(cairo_t *cr, double x1, double y1, double x2, double y2, const ui_color *stops, int count) {
    cairo_pattern_t *p = cairo_pattern_create_linear(x1, y1, x2, y2);
    for (int i = 0; i < count; i++) {
        cairo_pattern_add_color_stop_rgba(p, count > 1 ? (double)i / (count - 1) : 0, stops[i].r, stops[i].g, stops[i].b, stops[i].a);
    }
    cairo_set_source(cr, p);
    cairo_fill(cr);
    cairo_pattern_destroy(p);
}
void draw_stroke(cairo_t *cr, ui_color c, double width) {
    cairo_set_source_rgba(cr, c.r, c.g, c.b, c.a);
    cairo_set_line_width(cr, width);
    cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND);
    cairo_set_line_join(cr, CAIRO_LINE_JOIN_ROUND);
    cairo_stroke(cr);
}
// One pass of a box blur over `count` pixels, `step` bytes apart.
static void box_blur(uint8_t *pixels, int count, int step, int box, uint8_t *row) {
    int before = box / 2, sum = 0;
    for (int i = 0; i < count; i++) row[i] = pixels[i * step];
    for (int i = 0; i < box - before && i < count; i++) sum += row[i];
    for (int i = 0; i < count; i++) {
        pixels[i * step] = sum / box;
        if (i + box - before < count) sum += row[i + box - before];
        if (i - before >= 0) sum -= row[i - before];
    }
}
void draw_shadow(cairo_t *cr, ui_color c, double radius, double dx, double dy) {
    // As in SwiftUI, the radius is the blur's standard deviation. Three box blurs
    // come very close to a Gaussian. One pixel per point is enough for something so soft.
    double x1, y1, x2, y2;
    cairo_path_extents(cr, &x1, &y1, &x2, &y2);
    int margin = (int)ceil(radius * 3);
    double left = floor(x1) - margin, top = floor(y1) - margin;
    int width = (int)(ceil(x2) - left) + margin, height = (int)(ceil(y2) - top) + margin;
    cairo_path_t *path = cairo_copy_path(cr);
    cairo_surface_t *mask = cairo_image_surface_create(CAIRO_FORMAT_A8, width, height);
    cairo_t *shape = cairo_create(mask);
    cairo_translate(shape, -left, -top);
    cairo_append_path(shape, path);
    cairo_fill(shape);
    cairo_destroy(shape);
    cairo_surface_flush(mask);
    uint8_t *pixels = cairo_image_surface_get_data(mask);
    if (pixels) {
        int stride = cairo_image_surface_get_stride(mask);
        int box = MAX(1, (int)(radius * 1.88 + 0.5)) | 1;
        uint8_t *row = g_malloc(MAX(width, height));
        for (int pass = 0; pass < 3; pass++) {
            for (int y = 0; y < height; y++) box_blur(pixels + y * stride, width, 1, box, row);
            for (int x = 0; x < width; x++) box_blur(pixels + x, height, stride, box, row);
        }
        g_free(row);
        cairo_surface_mark_dirty(mask);
        cairo_set_source_rgba(cr, c.r, c.g, c.b, c.a);
        cairo_mask_surface(cr, mask, left + dx, top + dy);
    }
    cairo_surface_destroy(mask);
    cairo_new_path(cr);
    cairo_append_path(cr, path);
    cairo_path_destroy(path);
}
void draw_save(cairo_t *cr) { cairo_save(cr); }
void draw_restore(cairo_t *cr) { cairo_restore(cr); }
void draw_translate(cairo_t *cr, double x, double y) { cairo_translate(cr, x, y); }
void draw_scale(cairo_t *cr, double x, double y) { cairo_scale(cr, x, y); }
void draw_clip(cairo_t *cr) { cairo_clip(cr); }
void draw_push(cairo_t *cr) { cairo_push_group(cr); }
void draw_pop(cairo_t *cr, double opacity) {
    cairo_pop_group_to_source(cr);
    cairo_paint_with_alpha(cr, opacity);
}

static PangoLayout *layout_for(cairo_t *cr, const char *markup, double size, int weight, double width, int lines, double spacing) {
    PangoLayout *layout;
    if (cr) {
        layout = pango_cairo_create_layout(cr);
    } else {
        PangoContext *context = pango_font_map_create_context(pango_cairo_font_map_get_default());
        layout = pango_layout_new(context);
        g_object_unref(context);
    }
    PangoFontDescription *font = pango_font_description_from_string("Inter, Cantarell, sans-serif");
    pango_font_description_set_absolute_size(font, size * PANGO_SCALE);
    pango_font_description_set_weight(font, (PangoWeight)weight);
    pango_layout_set_font_description(layout, font);
    pango_font_description_free(font);
    pango_layout_set_spacing(layout, (int)(spacing * PANGO_SCALE));
    pango_layout_set_wrap(layout, PANGO_WRAP_WORD_CHAR);
    if (width > 0) {
        pango_layout_set_width(layout, (int)(width * PANGO_SCALE));
        pango_layout_set_height(layout, -lines);
        pango_layout_set_ellipsize(layout, PANGO_ELLIPSIZE_END);
    }
    pango_layout_set_markup(layout, markup, -1);
    return layout;
}
ui_size draw_text_size(const char *markup, double size, int weight, double width, int lines, double spacing) {
    PangoLayout *layout = layout_for(NULL, markup, size, weight, width, lines, spacing);
    int w, h;
    pango_layout_get_size(layout, &w, &h);
    g_object_unref(layout);
    return (ui_size){ceil((double)w / PANGO_SCALE), ceil((double)h / PANGO_SCALE)};
}
void draw_text(cairo_t *cr, const char *markup, double x, double y, double size, int weight, double width, int lines, double spacing, ui_color c) {
    PangoLayout *layout = layout_for(cr, markup, size, weight, width, lines, spacing);
    cairo_set_source_rgba(cr, c.r, c.g, c.b, c.a);
    cairo_move_to(cr, x, y);
    pango_cairo_show_layout(cr, layout);
    cairo_new_path(cr);
    g_object_unref(layout);
}

struct ui_image {
    cairo_surface_t *surface;
    cairo_t *cr;
};
ui_image *ui_image_new(int width, int height, int scale) {
    ui_image *image = g_new(ui_image, 1);
    image->surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, width * scale, height * scale);
    cairo_surface_set_device_scale(image->surface, scale, scale);
    image->cr = cairo_create(image->surface);
    return image;
}
cairo_t *ui_image_context(ui_image *image) { return image->cr; }
const uint8_t *ui_image_pixels(ui_image *image, int *width, int *height, int *stride) {
    cairo_surface_flush(image->surface);
    *width = cairo_image_surface_get_width(image->surface);
    *height = cairo_image_surface_get_height(image->surface);
    *stride = cairo_image_surface_get_stride(image->surface);
    return cairo_image_surface_get_data(image->surface);
}
bool ui_image_save_png(ui_image *image, const char *path) { return cairo_surface_write_to_png(image->surface, path) == CAIRO_STATUS_SUCCESS; }
void ui_image_free(ui_image *image) {
    cairo_destroy(image->cr);
    cairo_surface_destroy(image->surface);
    g_free(image);
}

// MARK: - Overlay windows

struct ui_overlay {
    ui_overlay_events events;
    GtkWidget *window, *area;
    int width, height;
    cairo_rectangle_int_t region;
    guint tick;
    gint64 last_frame;
    bool on_focused;
};

static void overlay_draw(GtkDrawingArea *area, cairo_t *cr, int w, int h, gpointer data) {
    ui_overlay *o = data;
    if (o->events.draw) o->events.draw(o->events.context, cr, w, h);
}
static void overlay_enter(GtkEventControllerMotion *c, double x, double y, gpointer data) {
    ui_overlay *o = data;
    if (o->events.pointer) o->events.pointer(o->events.context, UI_ENTER, x, y);
}
static void overlay_leave(GtkEventControllerMotion *c, gpointer data) {
    ui_overlay *o = data;
    if (o->events.pointer) o->events.pointer(o->events.context, UI_LEAVE, 0, 0);
}
static void overlay_click(GtkGestureClick *g, int n, double x, double y, gpointer data) {
    ui_overlay *o = data;
    if (o->events.pointer) o->events.pointer(o->events.context, UI_CLICK, x, y);
}
static gboolean overlay_drop(GtkDropTarget *target, const GValue *value, double x, double y, gpointer data) {
    ui_overlay *o = data;
    if (!G_VALUE_HOLDS(value, GDK_TYPE_FILE_LIST)) return FALSE;
    GSList *files = gdk_file_list_get_files(g_value_get_boxed(value));
    char *path = files ? g_file_get_path(files->data) : NULL;
    if (path && o->events.dropped) o->events.dropped(o->events.context, path);
    g_free(path);
    g_slist_free(files);
    return TRUE;
}
static void apply_region(ui_overlay *o) {
    GdkSurface *surface = gtk_native_get_surface(GTK_NATIVE(o->window));
    if (!surface) return;
    cairo_region_t *region = cairo_region_create_rectangle(&o->region);
    gdk_surface_set_input_region(surface, region);
    cairo_region_destroy(region);
}

ui_overlay *ui_overlay_new(const char *name, int width, int height, int right_margin, const ui_overlay_events *events) {
    ui_overlay *o = g_new0(ui_overlay, 1);
    o->events = *events;
    o->width = width;
    o->height = height;
    o->window = gtk_window_new();
    GtkWindow *window = GTK_WINDOW(o->window);
    gtk_window_set_decorated(window, FALSE);
    gtk_window_set_default_size(window, width, height);
    gtk_widget_add_css_class(o->window, "sotto-overlay");
    gtk_layer_init_for_window(window);
    gtk_layer_set_namespace(window, name);
    gtk_layer_set_layer(window, GTK_LAYER_SHELL_LAYER_OVERLAY);
    gtk_layer_set_anchor(window, GTK_LAYER_SHELL_EDGE_RIGHT, TRUE);
    gtk_layer_set_margin(window, GTK_LAYER_SHELL_EDGE_RIGHT, right_margin);
    gtk_layer_set_exclusive_zone(window, -1);
    gtk_layer_set_keyboard_mode(window, GTK_LAYER_SHELL_KEYBOARD_MODE_NONE);

    o->area = gtk_drawing_area_new();
    gtk_widget_set_size_request(o->area, width, height);
    gtk_drawing_area_set_draw_func(GTK_DRAWING_AREA(o->area), overlay_draw, o, NULL);
    gtk_window_set_child(window, o->area);
    if (events->pointer) {
        GtkEventController *motion = gtk_event_controller_motion_new();
        g_signal_connect(motion, "enter", G_CALLBACK(overlay_enter), o);
        // The pointer may already be there when the pill becomes idle again.
        g_signal_connect(motion, "motion", G_CALLBACK(overlay_enter), o);
        g_signal_connect(motion, "leave", G_CALLBACK(overlay_leave), o);
        gtk_widget_add_controller(o->area, motion);
        GtkGesture *click = gtk_gesture_click_new();
        g_signal_connect(click, "pressed", G_CALLBACK(overlay_click), o);
        gtk_widget_add_controller(o->area, GTK_EVENT_CONTROLLER(click));
    }
    if (events->dropped) {
        GtkDropTarget *drop = gtk_drop_target_new(GDK_TYPE_FILE_LIST, GDK_ACTION_COPY);
        g_signal_connect(drop, "drop", G_CALLBACK(overlay_drop), o);
        gtk_widget_add_controller(o->area, GTK_EVENT_CONTROLLER(drop));
    }
    // GTK resets the input region when it lays the window out again.
    g_signal_connect_swapped(o->window, "map", G_CALLBACK(apply_region), o);
    return o;
}
void ui_overlay_set_region(ui_overlay *o, double x, double y, double w, double h) {
    o->region = (cairo_rectangle_int_t){(int)floor(x), (int)floor(y), (int)ceil(w), (int)ceil(h)};
    if (gtk_widget_get_mapped(o->window)) apply_region(o);
}
void ui_overlay_redraw(ui_overlay *o) { gtk_widget_queue_draw(o->area); }

static gboolean overlay_tick(GtkWidget *area, GdkFrameClock *clock, gpointer data) {
    ui_overlay *o = data;
    gint64 now = gdk_frame_clock_get_frame_time(clock);
    double seconds = o->last_frame ? fmin((now - o->last_frame) / 1e6, 0.05) : 1.0 / 60;
    o->last_frame = now;
    bool more = o->events.tick(o->events.context, seconds);
    gtk_widget_queue_draw(area);
    if (!more) o->tick = 0;
    return more ? G_SOURCE_CONTINUE : G_SOURCE_REMOVE;
}
void ui_overlay_animate(ui_overlay *o) {
    if (o->tick || !o->events.tick) return;
    o->last_frame = 0;
    o->tick = gtk_widget_add_tick_callback(o->area, overlay_tick, o, NULL);
}

static GdkMonitor *first_monitor(void) {
    // Wayland names no primary screen. The one at the top left of the layout is the closest thing.
    GListModel *monitors = gdk_display_get_monitors(gdk_display_get_default());
    GdkMonitor *best = NULL;
    int best_distance = G_MAXINT;
    for (guint i = 0; i < g_list_model_get_n_items(monitors); i++) {
        GdkMonitor *m = g_list_model_get_item(monitors, i);
        GdkRectangle r;
        gdk_monitor_get_geometry(m, &r);
        int distance = ABS(r.x) + ABS(r.y);
        if (distance < best_distance) {
            best = m;
            best_distance = distance;
        }
        g_object_unref(m);
    }
    return best;
}
void ui_overlay_show(ui_overlay *o, bool on_focused_output) {
    GtkWindow *window = GTK_WINDOW(o->window);
    // Without a monitor the compositor opens the window on the focused screen.
    if (on_focused_output && gtk_widget_get_visible(o->window)) gtk_widget_set_visible(o->window, FALSE);
    o->on_focused = on_focused_output;
    gtk_layer_set_monitor(window, on_focused_output ? NULL : first_monitor());
    gtk_widget_set_visible(o->window, TRUE);
    apply_region(o);
}
void ui_overlay_hide(ui_overlay *o) { gtk_widget_set_visible(o->window, FALSE); }

typedef struct {
    ui_action changed;
    void *context;
    guint pending;
} monitor_watch;
static gboolean monitors_settled(gpointer data) {
    monitor_watch *w = data;
    w->pending = 0;
    w->changed(w->context);
    return G_SOURCE_REMOVE;
}
static void monitors_changed(GListModel *model, guint position, guint removed, guint added, monitor_watch *w) {
    // Several changes arrive together, and the compositor moves things around afterwards.
    if (w->pending) g_source_remove(w->pending);
    w->pending = g_timeout_add(400, monitors_settled, w);
}
void ui_watch_monitors(ui_action changed, void *context) {
    monitor_watch *w = g_new(monitor_watch, 1);
    *w = (monitor_watch){changed, context, 0};
    g_signal_connect(gdk_display_get_monitors(gdk_display_get_default()), "items-changed", G_CALLBACK(monitors_changed), w);
}

int ui_max_scale(void) {
    GListModel *monitors = gdk_display_get_monitors(gdk_display_get_default());
    double scale = 1;
    for (guint i = 0; i < g_list_model_get_n_items(monitors); i++) {
        GdkMonitor *m = g_list_model_get_item(monitors, i);
        scale = fmax(scale, gdk_monitor_get_scale(m));
        g_object_unref(m);
    }
    return (int)ceil(scale);
}

// MARK: - Settings window

typedef struct {
    union {
        ui_action action;
        void (*on_bool)(void *, bool);
        void (*on_int)(void *, int);
        void (*on_double)(void *, double);
    };
    void *context;
    ui_release release;
} handler;

static void handler_free(gpointer data, GClosure *closure) {
    handler *h = data;
    if (h->release) h->release(h->context);
    g_free(h);
}
static handler *handler_new(void *context, ui_release release) {
    handler *h = g_new0(handler, 1);
    h->context = context;
    h->release = release;
    return h;
}
static bool is_quiet(void *widget) { return g_object_get_data(G_OBJECT(widget), "quiet") != NULL; }
static void set_quiet(GtkWidget *widget, bool quiet) { g_object_set_data(G_OBJECT(widget), "quiet", quiet ? widget : NULL); }

GtkWidget *ui_settings_window(const char *title, int width, int height) {
    GtkWidget *window = adw_window_new();
    gtk_window_set_title(GTK_WINDOW(window), title);
    gtk_window_set_default_size(GTK_WINDOW(window), width, height);
    gtk_window_set_hide_on_close(GTK_WINDOW(window), TRUE);
    gtk_widget_set_size_request(window, 360, 300);
    gtk_window_set_application(GTK_WINDOW(window), state.app);

    AdwViewStack *stack = ADW_VIEW_STACK(adw_view_stack_new());
    GtkWidget *switcher = adw_view_switcher_new();
    adw_view_switcher_set_stack(ADW_VIEW_SWITCHER(switcher), stack);
    adw_view_switcher_set_policy(ADW_VIEW_SWITCHER(switcher), ADW_VIEW_SWITCHER_POLICY_WIDE);
    GtkWidget *header = adw_header_bar_new();
    adw_header_bar_set_title_widget(ADW_HEADER_BAR(header), switcher);
    // In a narrow tile the tabs move to the bottom.
    GtkWidget *bottom = adw_view_switcher_bar_new();
    adw_view_switcher_bar_set_stack(ADW_VIEW_SWITCHER_BAR(bottom), stack);

    GtkWidget *view = adw_toolbar_view_new();
    adw_toolbar_view_add_top_bar(ADW_TOOLBAR_VIEW(view), header);
    adw_toolbar_view_add_bottom_bar(ADW_TOOLBAR_VIEW(view), bottom);
    adw_toolbar_view_set_content(ADW_TOOLBAR_VIEW(view), GTK_WIDGET(stack));
    GtkWidget *toasts = adw_toast_overlay_new();
    adw_toast_overlay_set_child(ADW_TOAST_OVERLAY(toasts), view);
    adw_window_set_content(ADW_WINDOW(window), toasts);

    AdwBreakpoint *narrow = adw_breakpoint_new(adw_breakpoint_condition_parse("max-width: 660sp"));
    GValue yes = G_VALUE_INIT, no = G_VALUE_INIT;
    g_value_init(&yes, G_TYPE_BOOLEAN);
    g_value_init(&no, G_TYPE_BOOLEAN);
    g_value_set_boolean(&yes, TRUE);
    adw_breakpoint_add_setter(narrow, G_OBJECT(bottom), "reveal", &yes);
    adw_breakpoint_add_setter(narrow, G_OBJECT(switcher), "visible", &no);
    adw_window_add_breakpoint(ADW_WINDOW(window), narrow);

    g_object_set_data(G_OBJECT(window), "stack", stack);
    g_object_set_data(G_OBJECT(window), "toasts", toasts);
    return window;
}
void ui_window_present(GtkWidget *window) { gtk_window_present(GTK_WINDOW(window)); }
void ui_window_toast(GtkWidget *window, const char *message) {
    AdwToast *toast = adw_toast_new("");
    adw_toast_set_use_markup(toast, FALSE);
    adw_toast_set_title(toast, message);
    adw_toast_overlay_add_toast(g_object_get_data(G_OBJECT(window), "toasts"), toast);
}
GtkWidget *ui_page(GtkWidget *window, const char *title, const char *icon) {
    GtkWidget *page = adw_preferences_page_new();
    adw_view_stack_add_titled_with_icon(g_object_get_data(G_OBJECT(window), "stack"), page, title, title, icon);
    return page;
}
GtkWidget *ui_group(GtkWidget *page, const char *title, const char *description) {
    GtkWidget *group = adw_preferences_group_new();
    char *escaped = g_markup_escape_text(title, -1);
    adw_preferences_group_set_title(ADW_PREFERENCES_GROUP(group), escaped);
    g_free(escaped);
    ui_group_set_description(group, description);
    adw_preferences_page_add(ADW_PREFERENCES_PAGE(page), ADW_PREFERENCES_GROUP(group));
    g_object_set_data_full(G_OBJECT(group), "rows", g_ptr_array_new(), (GDestroyNotify)g_ptr_array_unref);
    return group;
}
void ui_group_set_description(GtkWidget *group, const char *description) {
    char *escaped = description ? g_markup_escape_text(description, -1) : NULL;
    adw_preferences_group_set_description(ADW_PREFERENCES_GROUP(group), escaped);
    g_free(escaped);
}
static void group_add(GtkWidget *group, GtkWidget *row) {
    adw_preferences_group_add(ADW_PREFERENCES_GROUP(group), row);
    g_ptr_array_add(g_object_get_data(G_OBJECT(group), "rows"), row);
}
void ui_group_clear(GtkWidget *group) {
    GPtrArray *rows = g_object_get_data(G_OBJECT(group), "rows");
    for (guint i = 0; i < rows->len; i++) adw_preferences_group_remove(ADW_PREFERENCES_GROUP(group), rows->pdata[i]);
    g_ptr_array_set_size(rows, 0);
}
void ui_set_visible(GtkWidget *widget, bool visible) { gtk_widget_set_visible(widget, visible); }
void ui_set_sensitive(GtkWidget *widget, bool sensitive) { gtk_widget_set_sensitive(widget, sensitive); }

void ui_row_set(GtkWidget *row, const char *title, const char *subtitle) {
    adw_preferences_row_set_use_markup(ADW_PREFERENCES_ROW(row), FALSE);
    adw_preferences_row_set_title(ADW_PREFERENCES_ROW(row), title);
    if (ADW_IS_ACTION_ROW(row)) adw_action_row_set_subtitle(ADW_ACTION_ROW(row), subtitle ? subtitle : "");
}
GtkWidget *ui_row(GtkWidget *group, const char *title, const char *subtitle) {
    GtkWidget *row = adw_action_row_new();
    ui_row_set(row, title, subtitle);
    group_add(group, row);
    return row;
}
/// Text over the whole width, with badges at the top and buttons below it.
GtkWidget *ui_tall_row(GtkWidget *group, const char *title, const char *subtitle) {
    GtkWidget *row = adw_preferences_row_new();
    adw_preferences_row_set_title(ADW_PREFERENCES_ROW(row), title);
    gtk_list_box_row_set_activatable(GTK_LIST_BOX_ROW(row), FALSE);
    GtkWidget *box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 4), *top = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6);
    GtkWidget *badges = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6), *buttons = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8);
    GtkWidget *name = gtk_label_new(title), *detail = gtk_label_new(subtitle);
    gtk_label_set_wrap(GTK_LABEL(name), TRUE);
    gtk_label_set_xalign(GTK_LABEL(name), 0);
    gtk_widget_set_hexpand(name, TRUE);
    gtk_label_set_wrap(GTK_LABEL(detail), TRUE);
    gtk_label_set_xalign(GTK_LABEL(detail), 0);
    gtk_widget_add_css_class(detail, "caption");
    gtk_widget_add_css_class(detail, "dim-label");
    gtk_widget_set_margin_top(buttons, 6);
    gtk_widget_set_margin_start(box, 12);
    gtk_widget_set_margin_end(box, 12);
    gtk_widget_set_margin_top(box, 12);
    gtk_widget_set_margin_bottom(box, 12);
    gtk_box_append(GTK_BOX(top), name);
    gtk_box_append(GTK_BOX(top), badges);
    gtk_box_append(GTK_BOX(box), top);
    gtk_box_append(GTK_BOX(box), detail);
    gtk_box_append(GTK_BOX(box), buttons);
    gtk_list_box_row_set_child(GTK_LIST_BOX_ROW(row), box);
    gtk_widget_set_visible(buttons, FALSE);
    g_object_set_data(G_OBJECT(row), "badges", badges);
    g_object_set_data(G_OBJECT(row), "buttons", buttons);
    group_add(group, row);
    return row;
}
void ui_row_icon(GtkWidget *row, const char *icon, const char *tone) {
    GtkWidget *old = g_object_get_data(G_OBJECT(row), "icon");
    if (old) adw_action_row_remove(ADW_ACTION_ROW(row), old);
    GtkWidget *image = gtk_image_new_from_icon_name(icon);
    if (tone) gtk_widget_add_css_class(image, tone);
    adw_action_row_add_prefix(ADW_ACTION_ROW(row), image);
    g_object_set_data(G_OBJECT(row), "icon", image);
}
void ui_row_badge(GtkWidget *row, const char *text, const char *tone) {
    GtkWidget *label = gtk_label_new(text);
    gtk_widget_add_css_class(label, "badge");
    if (tone) gtk_widget_add_css_class(label, tone);
    gtk_widget_set_valign(label, GTK_ALIGN_CENTER);
    GtkWidget *badges = g_object_get_data(G_OBJECT(row), "badges");
    if (badges) gtk_box_append(GTK_BOX(badges), label);
    else adw_action_row_add_suffix(ADW_ACTION_ROW(row), label);
}
void ui_button_set_label(GtkWidget *button, const char *text) {
    if (g_str_has_prefix(text, "icon:")) gtk_button_set_icon_name(GTK_BUTTON(button), text + 5);
    else gtk_button_set_label(GTK_BUTTON(button), text);
}
static void run_action(gpointer data) {
    handler *h = data;
    h->action(h->context);
}
GtkWidget *ui_row_button(GtkWidget *row, const char *text, const char *tooltip, const char *style, ui_action action, void *context, ui_release release) {
    GtkWidget *button = gtk_button_new();
    ui_button_set_label(button, text);
    if (g_str_has_prefix(text, "icon:")) gtk_widget_add_css_class(button, "flat");
    if (style) gtk_widget_add_css_class(button, style);
    if (tooltip) gtk_widget_set_tooltip_text(button, tooltip);
    gtk_widget_set_valign(button, GTK_ALIGN_CENTER);
    handler *h = handler_new(context, release);
    h->action = action;
    g_signal_connect_data(button, "clicked", G_CALLBACK(run_action), h, handler_free, G_CONNECT_SWAPPED);
    GtkWidget *buttons = g_object_get_data(G_OBJECT(row), "buttons");
    if (buttons) {
        gtk_box_append(GTK_BOX(buttons), button);
        gtk_widget_set_visible(buttons, TRUE);
    } else if (ADW_IS_ENTRY_ROW(row)) adw_entry_row_add_suffix(ADW_ENTRY_ROW(row), button);
    else adw_action_row_add_suffix(ADW_ACTION_ROW(row), button);
    return button;
}

static void switch_changed(GObject *row, GParamSpec *p, handler *h) {
    if (!is_quiet(row)) h->on_bool(h->context, adw_switch_row_get_active(ADW_SWITCH_ROW(row)));
}
GtkWidget *ui_switch_row(GtkWidget *group, const char *title, const char *subtitle, void (*changed)(void *, bool), void *context, ui_release release) {
    GtkWidget *row = adw_switch_row_new();
    ui_row_set(row, title, subtitle);
    handler *h = handler_new(context, release);
    h->on_bool = changed;
    g_signal_connect_data(row, "notify::active", G_CALLBACK(switch_changed), h, handler_free, 0);
    group_add(group, row);
    return row;
}
void ui_switch_set(GtkWidget *row, bool on) {
    set_quiet(row, true);
    adw_switch_row_set_active(ADW_SWITCH_ROW(row), on);
    set_quiet(row, false);
}

static void choice_changed(GObject *row, GParamSpec *p, handler *h) {
    guint selected = adw_combo_row_get_selected(ADW_COMBO_ROW(row));
    if (!is_quiet(row) && h->on_int && selected != GTK_INVALID_LIST_POSITION) h->on_int(h->context, (int)selected);
}
GtkWidget *ui_choice_row(GtkWidget *group, const char *title, const char *subtitle, void (*changed)(void *, int), void *context, ui_release release) {
    GtkWidget *row = adw_combo_row_new();
    ui_row_set(row, title, subtitle);
    handler *h = handler_new(context, release);
    h->on_int = changed;
    g_signal_connect_data(row, "notify::selected", G_CALLBACK(choice_changed), h, handler_free, 0);
    group_add(group, row);
    return row;
}
void ui_choice_set(GtkWidget *row, const char *const *labels, int count, int selected) {
    set_quiet(row, true);
    // Replacing the list closes an open menu, so only when it really changed.
    GListModel *old = adw_combo_row_get_model(ADW_COMBO_ROW(row));
    bool same = old && (int)g_list_model_get_n_items(old) == count;
    for (int i = 0; same && i < count; i++) same = g_strcmp0(gtk_string_list_get_string(GTK_STRING_LIST(old), (guint)i), labels[i]) == 0;
    if (!same) {
        GtkStringList *list = gtk_string_list_new(NULL);
        for (int i = 0; i < count; i++) gtk_string_list_append(list, labels[i]);
        adw_combo_row_set_model(ADW_COMBO_ROW(row), G_LIST_MODEL(list));
        g_object_unref(list);
    }
    adw_combo_row_set_selected(ADW_COMBO_ROW(row), (guint)selected);
    set_quiet(row, false);
}
int ui_choice_get(GtkWidget *row) { return (int)adw_combo_row_get_selected(ADW_COMBO_ROW(row)); }

static void slider_changed(GtkRange *range, handler *h) {
    if (!is_quiet(range)) h->on_double(h->context, gtk_range_get_value(range));
}
GtkWidget *ui_slider_row(GtkWidget *group, const char *title, double min, double max, double step, void (*changed)(void *, double), void *context, ui_release release) {
    GtkWidget *row = adw_action_row_new();
    ui_row_set(row, title, NULL);
    GtkWidget *scale = gtk_scale_new_with_range(GTK_ORIENTATION_HORIZONTAL, min, max, step);
    gtk_widget_set_size_request(scale, 190, -1);
    gtk_widget_set_valign(scale, GTK_ALIGN_CENTER);
    GtkWidget *label = gtk_label_new("");
    gtk_widget_add_css_class(label, "numeric");
    adw_action_row_add_suffix(ADW_ACTION_ROW(row), scale);
    adw_action_row_add_suffix(ADW_ACTION_ROW(row), label);
    g_object_set_data(G_OBJECT(row), "scale", scale);
    g_object_set_data(G_OBJECT(row), "label", label);
    handler *h = handler_new(context, release);
    h->on_double = changed;
    g_signal_connect_data(scale, "value-changed", G_CALLBACK(slider_changed), h, handler_free, 0);
    group_add(group, row);
    return row;
}
void ui_slider_set(GtkWidget *row, double value, const char *text) {
    GtkWidget *scale = g_object_get_data(G_OBJECT(row), "scale");
    set_quiet(scale, true);
    gtk_range_set_value(GTK_RANGE(scale), value);
    set_quiet(scale, false);
    gtk_label_set_text(g_object_get_data(G_OBJECT(row), "label"), text);
}

GtkWidget *ui_entry_row(GtkWidget *group, const char *title, ui_action submitted, void *context, ui_release release) {
    GtkWidget *row = adw_entry_row_new();
    ui_row_set(row, title, NULL);
    handler *h = handler_new(context, release);
    h->action = submitted;
    g_signal_connect_data(row, "entry-activated", G_CALLBACK(run_action), h, handler_free, G_CONNECT_SWAPPED);
    group_add(group, row);
    return row;
}
char *ui_entry_get(GtkWidget *row) { return g_strdup(gtk_editable_get_text(GTK_EDITABLE(row))); }
void ui_entry_set(GtkWidget *row, const char *text) { gtk_editable_set_text(GTK_EDITABLE(row), text); }
void ui_free(void *text) { g_free(text); }

GtkWidget *ui_spinner_row(GtkWidget *group, const char *title) {
    GtkWidget *row = ui_row(group, title, NULL);
    adw_action_row_add_prefix(ADW_ACTION_ROW(row), adw_spinner_new());
    return row;
}
GtkWidget *ui_text_block(GtkWidget *group, const char *text) {
    GtkWidget *label = gtk_label_new(text);
    gtk_label_set_wrap(GTK_LABEL(label), TRUE);
    gtk_label_set_wrap_mode(GTK_LABEL(label), PANGO_WRAP_WORD_CHAR);
    gtk_label_set_selectable(GTK_LABEL(label), TRUE);
    gtk_label_set_xalign(GTK_LABEL(label), 0);
    gtk_label_set_yalign(GTK_LABEL(label), 0);
    gtk_widget_add_css_class(label, "transcript");
    GtkWidget *content = label;
    if (g_utf8_strlen(text, -1) > 350) {
        // A fixed height: a scrolled window doesn't ask for more when its text wraps.
        content = gtk_scrolled_window_new();
        gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(content), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC);
        gtk_widget_set_size_request(content, -1, 140);
        gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(content), label);
    }
    GtkWidget *row = adw_preferences_row_new();
    gtk_list_box_row_set_child(GTK_LIST_BOX_ROW(row), content);
    gtk_list_box_row_set_activatable(GTK_LIST_BOX_ROW(row), FALSE);
    group_add(group, row);
    return row;
}

typedef struct {
    ui_file_mode mode;
    void (*chosen)(void *, const char *);
    void *context;
    ui_release release;
} file_request;

static void file_request_finish(file_request *r, GFile *file) {
    char *path = file ? g_file_get_path(file) : NULL;
    if (path) r->chosen(r->context, path);
    g_free(path);
    g_clear_object(&file);
    if (r->release) r->release(r->context);
    g_free(r);
}
G_GNUC_BEGIN_IGNORE_DEPRECATIONS
static void in_process_response(GtkDialog *chooser, int response, gpointer data) {
    GFile *file = response == GTK_RESPONSE_ACCEPT ? gtk_file_chooser_get_file(GTK_FILE_CHOOSER(chooser)) : NULL;
    gtk_window_destroy(GTK_WINDOW(chooser));
    file_request_finish(data, file);
}
static void choose_file_in_process(GtkFileDialog *dialog, file_request *r) {
    GtkFileChooserAction action = r->mode == UI_OPEN_FILE     ? GTK_FILE_CHOOSER_ACTION_OPEN
                                  : r->mode == UI_OPEN_FOLDER ? GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER
                                                              : GTK_FILE_CHOOSER_ACTION_SAVE;
    GtkWidget *chooser = gtk_file_chooser_dialog_new(
        gtk_file_dialog_get_title(dialog), NULL, action, "_Cancel", GTK_RESPONSE_CANCEL,
        r->mode == UI_SAVE_FILE ? "_Save" : "_Open", GTK_RESPONSE_ACCEPT, NULL);
    GListModel *filters = gtk_file_dialog_get_filters(dialog);
    GtkFileFilter *filter = filters ? g_list_model_get_item(filters, 0) : NULL;
    if (filter) {
        gtk_file_chooser_add_filter(GTK_FILE_CHOOSER(chooser), filter);
        g_object_unref(filter);
    }
    const char *name = gtk_file_dialog_get_initial_name(dialog);
    if (name && r->mode == UI_SAVE_FILE) gtk_file_chooser_set_current_name(GTK_FILE_CHOOSER(chooser), name);
    g_signal_connect(chooser, "response", G_CALLBACK(in_process_response), r);
    gtk_window_present(GTK_WINDOW(chooser));
}
G_GNUC_END_IGNORE_DEPRECATIONS
static void file_chosen(GObject *source, GAsyncResult *result, gpointer data) {
    file_request *r = data;
    GtkFileDialog *dialog = GTK_FILE_DIALOG(source);
    GError *error = NULL;
    GFile *file = r->mode == UI_OPEN_FILE     ? gtk_file_dialog_open_finish(dialog, result, &error)
                  : r->mode == UI_OPEN_FOLDER ? gtk_file_dialog_select_folder_finish(dialog, result, &error)
                                              : gtk_file_dialog_save_finish(dialog, result, &error);
    bool closed = g_error_matches(error, GTK_DIALOG_ERROR, GTK_DIALOG_ERROR_DISMISSED) ||
                  g_error_matches(error, GTK_DIALOG_ERROR, GTK_DIALOG_ERROR_CANCELLED);
    if (error && !closed) {
        // The desktop's own chooser is missing or crashed, e.g. niri without Files.
        g_message("file chooser: %s", error->message);
        choose_file_in_process(dialog, r);
    } else {
        file_request_finish(r, file);
    }
    g_clear_error(&error);
}
void ui_choose_file(GtkWidget *window, const char *title, ui_file_mode mode, const char *name, const char *extensions, void (*chosen)(void *, const char *), void *context, ui_release release) {
    file_request *r = g_new(file_request, 1);
    *r = (file_request){mode, chosen, context, release};
    GtkFileDialog *dialog = gtk_file_dialog_new();
    gtk_file_dialog_set_title(dialog, title);
    if (name) gtk_file_dialog_set_initial_name(dialog, name);
    if (extensions) {
        GtkFileFilter *filter = gtk_file_filter_new();
        gtk_file_filter_set_name(filter, "Supported files");
        char **list = g_strsplit(extensions, " ", -1);
        for (char **e = list; *e; e++) gtk_file_filter_add_suffix(filter, *e);
        g_strfreev(list);
        GListStore *filters = g_list_store_new(GTK_TYPE_FILE_FILTER);
        g_list_store_append(filters, filter);
        gtk_file_dialog_set_filters(dialog, G_LIST_MODEL(filters));
        g_object_unref(filter);
        g_object_unref(filters);
    }
    GtkWindow *parent = window && gtk_widget_get_visible(window) ? GTK_WINDOW(window) : NULL;
    if (mode == UI_OPEN_FILE) gtk_file_dialog_open(dialog, parent, NULL, file_chosen, r);
    else if (mode == UI_OPEN_FOLDER) gtk_file_dialog_select_folder(dialog, parent, NULL, file_chosen, r);
    else gtk_file_dialog_save(dialog, parent, NULL, file_chosen, r);
    g_object_unref(dialog);
}

typedef struct {
    void (*chosen)(void *, const char *, const char *);
    void *context;
    ui_release release;
    AdwDialog *dialog;
} app_request;

static void app_request_free(gpointer data) {
    app_request *r = data;
    if (r->release) r->release(r->context);
    g_free(r);
}
static void app_activated(GtkListBox *box, GtkListBoxRow *row, app_request *r) {
    r->chosen(r->context, g_object_get_data(G_OBJECT(row), "name"), g_object_get_data(G_OBJECT(row), "id"));
    adw_dialog_close(r->dialog);
}
static gboolean app_matches(GtkListBoxRow *row, gpointer entry) {
    char *needle = g_utf8_casefold(gtk_editable_get_text(GTK_EDITABLE(entry)), -1);
    char *name = g_utf8_casefold(g_object_get_data(G_OBJECT(row), "name"), -1);
    char *id = g_utf8_casefold(g_object_get_data(G_OBJECT(row), "id"), -1);
    gboolean match = strstr(name, needle) || strstr(id, needle);
    g_free(needle);
    g_free(name);
    g_free(id);
    return match;
}
static void add_app(GtkWidget *box, GHashTable *seen, const char *name, const char *id, bool open) {
    if (!id || !*id || !g_hash_table_add(seen, g_ascii_strdown(id, -1))) return;
    GtkWidget *row = adw_action_row_new();
    ui_row_set(row, name, id);
    gtk_list_box_row_set_activatable(GTK_LIST_BOX_ROW(row), TRUE);
    if (open) ui_row_badge(row, "Open now", "accent");
    g_object_set_data_full(G_OBJECT(row), "name", g_strdup(name), g_free);
    g_object_set_data_full(G_OBJECT(row), "id", g_strdup(id), g_free);
    gtk_list_box_append(GTK_LIST_BOX(box), row);
}
static int by_name(gconstpointer a, gconstpointer b) {
    return g_utf8_collate(g_app_info_get_display_name(*(GAppInfo **)a), g_app_info_get_display_name(*(GAppInfo **)b));
}
void ui_choose_app(GtkWidget *window, const ui_app *open_apps, int count, void (*chosen)(void *, const char *, const char *), void *context, ui_release release) {
    GtkWidget *box = gtk_list_box_new();
    gtk_widget_add_css_class(box, "boxed-list");
    gtk_widget_set_valign(box, GTK_ALIGN_START);
    GHashTable *seen = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
    // Open windows first: theirs are the exact IDs Sotto will see.
    for (int i = 0; i < count; i++) add_app(box, seen, open_apps[i].name, open_apps[i].id, true);
    GList *all = g_app_info_get_all();
    GPtrArray *sorted = g_ptr_array_new();
    for (GList *l = all; l; l = l->next) {
        if (g_app_info_should_show(l->data)) g_ptr_array_add(sorted, l->data);
    }
    g_ptr_array_sort(sorted, by_name);
    for (guint i = 0; i < sorted->len; i++) {
        GAppInfo *app = sorted->pdata[i];
        char *class = NULL;
        g_object_get(app, "startup-wm-class", &class, NULL);
        char *id = class && *class ? g_strdup(class) : g_strdup(g_app_info_get_id(app));
        if (id && g_str_has_suffix(id, ".desktop")) id[strlen(id) - 8] = 0;
        add_app(box, seen, g_app_info_get_display_name(app), id, false);
        g_free(id);
        g_free(class);
    }
    g_ptr_array_unref(sorted);
    g_list_free_full(all, g_object_unref);
    g_hash_table_unref(seen);

    GtkWidget *search = gtk_search_entry_new();
    gtk_list_box_set_filter_func(GTK_LIST_BOX(box), app_matches, search, NULL);
    g_signal_connect_swapped(search, "search-changed", G_CALLBACK(gtk_list_box_invalidate_filter), box);
    GtkWidget *column = gtk_box_new(GTK_ORIENTATION_VERTICAL, 12);
    gtk_widget_set_margin_start(column, 14);
    gtk_widget_set_margin_end(column, 14);
    gtk_widget_set_margin_top(column, 4);
    gtk_widget_set_margin_bottom(column, 14);
    GtkWidget *scroll = gtk_scrolled_window_new();
    gtk_widget_set_vexpand(scroll, TRUE);
    gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(scroll), box);
    gtk_box_append(GTK_BOX(column), search);
    gtk_box_append(GTK_BOX(column), scroll);
    GtkWidget *view = adw_toolbar_view_new();
    adw_toolbar_view_add_top_bar(ADW_TOOLBAR_VIEW(view), adw_header_bar_new());
    adw_toolbar_view_set_content(ADW_TOOLBAR_VIEW(view), column);
    AdwDialog *dialog = adw_dialog_new();
    adw_dialog_set_title(dialog, "Pick an App");
    adw_dialog_set_content_width(dialog, 420);
    adw_dialog_set_content_height(dialog, 480);
    adw_dialog_set_child(dialog, view);
    app_request *r = g_new(app_request, 1);
    *r = (app_request){chosen, context, release, dialog};
    g_signal_connect_data(box, "row-activated", G_CALLBACK(app_activated), r, NULL, 0);
    g_object_set_data_full(G_OBJECT(dialog), "request", r, app_request_free);
    adw_dialog_present(dialog, window);
}

// MARK: Shortcut capture

typedef struct {
    void (*captured)(void *, const char *, bool, bool, bool, bool);
    void *context;
    GtkEventController *controller;
} capture;

void ui_cancel_capture(GtkWidget *window) {
    capture *c = g_object_steal_data(G_OBJECT(window), "capture");
    if (!c) return;
    gtk_widget_remove_controller(window, c->controller);
    GdkSurface *surface = gtk_native_get_surface(GTK_NATIVE(window));
    if (surface) gdk_toplevel_restore_system_shortcuts(GDK_TOPLEVEL(surface));
    g_free(c);
}

/// The keysym of a physical key without modifiers, in the layout in use.
static guint plain_keysym(guint keycode, GdkEvent *event) {
    guint keyval = 0;
    gdk_display_translate_key(gdk_display_get_default(), keycode, 0, (int)gdk_key_event_get_layout(event), &keyval, NULL, NULL, NULL);
    return keyval;
}

static gboolean finish_capture(gpointer data) {
    GtkWidget *window = data;
    ui_cancel_capture(window);
    g_object_unref(window);
    return G_SOURCE_REMOVE;
}
static gboolean capture_key(GtkEventControllerKey *controller, guint keyval, guint keycode, GdkModifierType mods, GtkWidget *window) {
    capture *c = g_object_get_data(G_OBJECT(window), "capture");
    if (!c) return FALSE;
    GdkEvent *event = gtk_event_controller_get_current_event(GTK_EVENT_CONTROLLER(controller));
    if (gdk_key_event_is_modifier(event)) return TRUE;
    bool ctrl = mods & GDK_CONTROL_MASK, alt = mods & GDK_ALT_MASK, shift = mods & GDK_SHIFT_MASK, super = mods & GDK_SUPER_MASK;
    if (keyval == GDK_KEY_Escape) {
        c->captured(c->context, NULL, false, false, false, false);
    } else {
        // At least one real modifier, so normal typing isn't taken away everywhere.
        if (!ctrl && !alt && !super) return TRUE;
        const char *name = gdk_keyval_name(gdk_keyval_to_lower(plain_keysym(keycode, event)));
        if (!name) return TRUE;
        c->captured(c->context, name, ctrl, alt, shift, super);
    }
    // Not from inside the controller's own signal.
    g_idle_add(finish_capture, g_object_ref(window));
    return TRUE;
}
void ui_capture_shortcut(GtkWidget *window, void (*captured)(void *, const char *, bool, bool, bool, bool), void *context) {
    ui_cancel_capture(window);
    capture *c = g_new(capture, 1);
    *c = (capture){captured, context, gtk_event_controller_key_new()};
    gtk_event_controller_set_propagation_phase(c->controller, GTK_PHASE_CAPTURE);
    g_signal_connect(c->controller, "key-pressed", G_CALLBACK(capture_key), window);
    gtk_widget_add_controller(window, c->controller);
    g_object_set_data(G_OBJECT(window), "capture", c);
    // Lets combinations the compositor uses reach this window.
    GdkSurface *surface = gtk_native_get_surface(GTK_NATIVE(window));
    if (surface) gdk_toplevel_inhibit_system_shortcuts(GDK_TOPLEVEL(surface), NULL);
}

bool ui_keysyms(const char *key, uint32_t *plain, uint32_t *shifted) {
    guint keyval = gdk_keyval_from_name(key);
    if (keyval == GDK_KEY_VoidSymbol || keyval == 0) return false;
    *plain = keyval;
    *shifted = gdk_keyval_to_upper(keyval);
    GdkKeymapKey *keys;
    int n;
    if (gdk_display_map_keyval(gdk_display_get_default(), keyval, &keys, &n)) {
        guint with_shift = 0;
        if (n > 0 && gdk_display_translate_key(gdk_display_get_default(), keys[0].keycode, GDK_SHIFT_MASK, keys[0].group, &with_shift, NULL, NULL, NULL) && with_shift)
            *shifted = with_shift;
        g_free(keys);
    }
    return true;
}
