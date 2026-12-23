#include "include/sotto_audio.h"

#include <pipewire/pipewire.h>
#include <spa/param/audio/format-utils.h>
#include <spa/utils/result.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CAPTURE_RATE 16000
#define PLAY_RATE 48000

typedef struct device {
    struct device *next;
    uint32_t id;
    sotto_audio_device info;
} device;

typedef struct playback {
    struct playback *next;
    sotto_audio *owner;
    struct pw_stream *stream;
    struct spa_hook hook;
    float *samples;
    size_t count, offset;
    bool finished;
} playback;

struct sotto_audio {
    sotto_audio_events events;
    struct pw_thread_loop *loop;
    struct pw_context *context;
    struct pw_core *core;
    struct spa_hook core_hook;
    struct pw_registry *registry;
    struct spa_hook registry_hook;
    int sync_seq;
    bool synced, broken;
    device *devices;
    struct pw_stream *capture;
    struct spa_hook capture_hook;
    playback *playing;
    /// Runs cue_ended outside of the streams' own callbacks.
    struct spa_source *cue_ended;
};

// All callbacks below run on the PipeWire loop thread with the loop locked.

static void core_done(void *data, uint32_t id, int seq) {
    sotto_audio *a = data;
    if (id == PW_ID_CORE && seq == a->sync_seq) {
        a->synced = true;
        pw_thread_loop_signal(a->loop, false);
    }
}
static void core_error(void *data, uint32_t id, int seq, int res, const char *message) {
    sotto_audio *a = data;
    if (id == PW_ID_CORE && res == -EPIPE) {
        a->broken = true;
        pw_thread_loop_signal(a->loop, false);
        if (a->events.devices_changed) a->events.devices_changed(a->events.context);
    }
}
static const struct pw_core_events core_events = {PW_VERSION_CORE_EVENTS, .done = core_done, .error = core_error};

static void registry_global(void *data, uint32_t id, uint32_t permissions, const char *type, uint32_t version, const struct spa_dict *props) {
    sotto_audio *a = data;
    if (!props || strcmp(type, PW_TYPE_INTERFACE_Node) != 0) return;
    const char *class = spa_dict_lookup(props, PW_KEY_MEDIA_CLASS);
    const char *name = spa_dict_lookup(props, PW_KEY_NODE_NAME);
    if (!class || !name || strncmp(class, "Audio/Source", 12) != 0) return;
    const char *description = spa_dict_lookup(props, PW_KEY_NODE_DESCRIPTION);
    if (!description) description = spa_dict_lookup(props, PW_KEY_NODE_NICK);
    device *d = calloc(1, sizeof *d);
    if (!d) return;
    d->id = id;
    snprintf(d->info.name, sizeof d->info.name, "%s", name);
    snprintf(d->info.description, sizeof d->info.description, "%s", description ? description : name);
    d->next = a->devices;
    a->devices = d;
    if (a->synced && a->events.devices_changed) a->events.devices_changed(a->events.context);
}
static void registry_remove(void *data, uint32_t id) {
    sotto_audio *a = data;
    for (device **p = &a->devices; *p; p = &(*p)->next) {
        if ((*p)->id != id) continue;
        device *gone = *p;
        *p = gone->next;
        free(gone);
        if (a->events.devices_changed) a->events.devices_changed(a->events.context);
        return;
    }
}
static const struct pw_registry_events registry_events = {
    PW_VERSION_REGISTRY_EVENTS, .global = registry_global, .global_remove = registry_remove};

static void capture_process(void *data) {
    sotto_audio *a = data;
    struct pw_buffer *b;
    while ((b = pw_stream_dequeue_buffer(a->capture))) {
        struct spa_data *d = &b->buffer->datas[0];
        if (d->data && d->chunk->size && a->events.samples) {
            uint32_t offset = SPA_MIN(d->chunk->offset, d->maxsize);
            uint32_t size = SPA_MIN(d->chunk->size, d->maxsize - offset);
            a->events.samples(a->events.context, SPA_PTROFF(d->data, offset, const float), size / sizeof(float));
        }
        pw_stream_queue_buffer(a->capture, b);
    }
}
static const struct pw_stream_events capture_events = {PW_VERSION_STREAM_EVENTS, .process = capture_process};

static void playback_process(void *data) {
    playback *p = data;
    struct pw_buffer *b = pw_stream_dequeue_buffer(p->stream);
    if (!b) return;
    struct spa_data *d = &b->buffer->datas[0];
    if (d->data) {
        size_t room = d->maxsize / sizeof(float);
        if (b->requested && b->requested < room) room = b->requested;
        size_t left = p->count - p->offset, n = left < room ? left : room;
        memcpy(d->data, p->samples + p->offset, n * sizeof(float));
        memset((float *)d->data + n, 0, (room - n) * sizeof(float));
        p->offset += n;
        d->chunk->offset = 0;
        d->chunk->stride = sizeof(float);
        d->chunk->size = (uint32_t)(room * sizeof(float));
    }
    pw_stream_queue_buffer(p->stream, b);
    if (p->offset >= p->count) pw_stream_flush(p->stream, true);
}
static void playback_drained(void *data) {
    playback *p = data;
    p->finished = true;
    pw_loop_signal_event(pw_thread_loop_get_loop(p->owner->loop), p->owner->cue_ended);
}
static const struct pw_stream_events playback_events = {
    PW_VERSION_STREAM_EVENTS, .process = playback_process, .drained = playback_drained};

/// Frees cues that ended (or all of them). Never from inside a stream's own callback.
static void reap_playback(sotto_audio *a, bool all) {
    for (playback **p = &a->playing; *p;) {
        playback *q = *p;
        if (!all && !q->finished) {
            p = &q->next;
            continue;
        }
        *p = q->next;
        pw_stream_destroy(q->stream);
        free(q->samples);
        free(q);
    }
}

/// Lets the sound card sleep again right after a cue.
static void cue_ended(void *data, uint64_t count) { reap_playback(data, false); }

static const struct spa_pod *mono_format(struct spa_pod_builder *b, uint32_t rate) {
    struct spa_audio_info_raw info = {.format = SPA_AUDIO_FORMAT_F32, .rate = rate, .channels = 1, .position = {SPA_AUDIO_CHANNEL_MONO}};
    return spa_format_audio_raw_build(b, SPA_PARAM_EnumFormat, &info);
}

sotto_audio *sotto_audio_new(const sotto_audio_events *events) {
    pw_init(NULL, NULL);
    sotto_audio *a = calloc(1, sizeof *a);
    if (!a) return NULL;
    a->events = *events;
    a->loop = pw_thread_loop_new("sotto-audio", NULL);
    if (a->loop) a->cue_ended = pw_loop_add_event(pw_thread_loop_get_loop(a->loop), cue_ended, a);
    a->context = a->loop ? pw_context_new(pw_thread_loop_get_loop(a->loop), NULL, 0) : NULL;
    if (!a->context || pw_thread_loop_start(a->loop) != 0) {
        if (a->loop) pw_thread_loop_destroy(a->loop);
        free(a);
        return NULL;
    }
    return a;
}

static void disconnect_locked(sotto_audio *a) {
    if (a->capture) pw_stream_destroy(a->capture);
    a->capture = NULL;
    reap_playback(a, true);
    if (a->registry) pw_proxy_destroy((struct pw_proxy *)a->registry);
    a->registry = NULL;
    if (a->core) pw_core_disconnect(a->core);
    a->core = NULL;
    while (a->devices) {
        device *d = a->devices;
        a->devices = d->next;
        free(d);
    }
    a->broken = a->synced = false;
}

bool sotto_audio_connect(sotto_audio *a) {
    pw_thread_loop_lock(a->loop);
    if (a->core && a->broken) disconnect_locked(a);
    if (!a->core) {
        a->core = pw_context_connect(a->context, NULL, 0);
        if (a->core) {
            spa_zero(a->core_hook);
            spa_zero(a->registry_hook);
            pw_core_add_listener(a->core, &a->core_hook, &core_events, a);
            a->registry = pw_core_get_registry(a->core, PW_VERSION_REGISTRY, 0);
            pw_registry_add_listener(a->registry, &a->registry_hook, &registry_events, a);
            a->sync_seq = pw_core_sync(a->core, PW_ID_CORE, 0);
            // Wait for the current device list.
            while (!a->synced && !a->broken) {
                if (pw_thread_loop_timed_wait(a->loop, 2) != 0) break;
            }
            if (!a->synced) disconnect_locked(a);
        }
    }
    bool ok = a->core != NULL;
    pw_thread_loop_unlock(a->loop);
    return ok;
}

int sotto_audio_devices(sotto_audio *a, sotto_audio_device *out, int max) {
    pw_thread_loop_lock(a->loop);
    int n = 0;
    if (!a->broken) {
        for (device *d = a->devices; d && n < max; d = d->next) out[n++] = d->info;
    }
    pw_thread_loop_unlock(a->loop);
    return n;
}

bool sotto_audio_start(sotto_audio *a, const char *wanted) {
    if (!sotto_audio_connect(a)) return false;
    sotto_audio_stop(a);
    pw_thread_loop_lock(a->loop);
    bool present = false;
    for (device *d = a->devices; d && wanted; d = d->next) present |= strcmp(d->info.name, wanted) == 0;
    struct pw_properties *props = pw_properties_new(
        PW_KEY_MEDIA_TYPE, "Audio", PW_KEY_MEDIA_CATEGORY, "Capture", PW_KEY_MEDIA_ROLE, "Communication",
        PW_KEY_NODE_NAME, "sotto", PW_KEY_NODE_DESCRIPTION, "Sotto", PW_KEY_APP_NAME, "Sotto",
        // Small buffers keep the waveform lively.
        PW_KEY_NODE_LATENCY, "512/16000", NULL);
    if (present) pw_properties_set(props, PW_KEY_TARGET_OBJECT, wanted);
    a->capture = pw_stream_new(a->core, "Dictation", props);
    int result = -1;
    if (a->capture) {
        spa_zero(a->capture_hook);
        pw_stream_add_listener(a->capture, &a->capture_hook, &capture_events, a);
        uint8_t buffer[1024];
        struct spa_pod_builder b = SPA_POD_BUILDER_INIT(buffer, sizeof buffer);
        const struct spa_pod *params[] = {mono_format(&b, CAPTURE_RATE)};
        // Not real-time: samples are handled on the loop thread, where locking is fine.
        // PipeWire moves the stream to another microphone if this one is unplugged.
        result = pw_stream_connect(a->capture, PW_DIRECTION_INPUT, PW_ID_ANY,
                                   PW_STREAM_FLAG_AUTOCONNECT | PW_STREAM_FLAG_MAP_BUFFERS, params, 1);
        if (result < 0) {
            pw_stream_destroy(a->capture);
            a->capture = NULL;
        }
    }
    pw_thread_loop_unlock(a->loop);
    return result >= 0;
}

void sotto_audio_stop(sotto_audio *a) {
    pw_thread_loop_lock(a->loop);
    if (a->capture) pw_stream_destroy(a->capture);
    a->capture = NULL;
    pw_thread_loop_unlock(a->loop);
}

void sotto_audio_play(sotto_audio *a, const float *samples, size_t count) {
    if (!count || !sotto_audio_connect(a)) return;
    pw_thread_loop_lock(a->loop);
    playback *p = calloc(1, sizeof *p);
    float *copy = malloc(count * sizeof(float));
    if (p && copy) {
        memcpy(copy, samples, count * sizeof(float));
        p->owner = a;
        p->samples = copy;
        p->count = count;
        p->stream = pw_stream_new(a->core, "Sound cue", pw_properties_new(
            PW_KEY_MEDIA_TYPE, "Audio", PW_KEY_MEDIA_CATEGORY, "Playback", PW_KEY_MEDIA_ROLE, "Notification",
            PW_KEY_NODE_NAME, "sotto-cue", PW_KEY_APP_NAME, "Sotto", NULL));
        pw_stream_add_listener(p->stream, &p->hook, &playback_events, p);
        uint8_t buffer[1024];
        struct spa_pod_builder b = SPA_POD_BUILDER_INIT(buffer, sizeof buffer);
        const struct spa_pod *params[] = {mono_format(&b, PLAY_RATE)};
        pw_stream_connect(p->stream, PW_DIRECTION_OUTPUT, PW_ID_ANY,
                          PW_STREAM_FLAG_AUTOCONNECT | PW_STREAM_FLAG_MAP_BUFFERS, params, 1);
        p->next = a->playing;
        a->playing = p;
    } else {
        free(p);
        free(copy);
    }
    pw_thread_loop_unlock(a->loop);
}

void sotto_audio_free(sotto_audio *a) {
    if (!a) return;
    pw_thread_loop_lock(a->loop);
    disconnect_locked(a);
    pw_thread_loop_unlock(a->loop);
    pw_thread_loop_stop(a->loop);
    pw_loop_destroy_source(pw_thread_loop_get_loop(a->loop), a->cue_ended);
    pw_context_destroy(a->context);
    pw_thread_loop_destroy(a->loop);
    free(a);
}
