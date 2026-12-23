// Microphone capture, device list and sound cues over PipeWire.
#ifndef SOTTO_AUDIO_H
#define SOTTO_AUDIO_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct sotto_audio sotto_audio;

typedef struct {
    void *context;
    /// 16 kHz mono samples, on the audio thread.
    void (*samples)(void *context, const float *samples, size_t count);
    /// Microphones appeared or disappeared, on the audio thread.
    void (*devices_changed)(void *context);
} sotto_audio_events;

typedef struct {
    /// Stable across restarts and replugging.
    char name[256];
    char description[256];
} sotto_audio_device;

sotto_audio *sotto_audio_new(const sotto_audio_events *events);
void sotto_audio_free(sotto_audio *a);

/// Connects to PipeWire, or reconnects after it restarted. False when it isn't running.
bool sotto_audio_connect(sotto_audio *a);
/// Fills `out` and returns the number of microphones.
int sotto_audio_devices(sotto_audio *a, sotto_audio_device *out, int max);

/// Records from `device`, or from the default one when NULL or not plugged in.
bool sotto_audio_start(sotto_audio *a, const char *device);
/// Stops and releases the microphone. No more samples arrive once this returns.
void sotto_audio_stop(sotto_audio *a);

/// Plays mono 48 kHz samples once. The samples are copied.
void sotto_audio_play(sotto_audio *a, const float *samples, size_t count);

#endif
