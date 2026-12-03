#ifndef UNRING_CORE_H
#define UNRING_CORE_H

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct UnringEngine UnringEngine;

typedef enum {
    UNRING_WIDTH_HALF_OCTAVE = 0,
    UNRING_WIDTH_ONE_OCTAVE = 1,
} UnringNotchWidth;

typedef enum {
    UNRING_NOISE_OFF = 0,
    UNRING_NOISE_PINK = 1,
    UNRING_NOISE_BROWN = 2,
    UNRING_NOISE_WHITE = 3,
} UnringNoiseMode;

typedef enum {
    UNRING_EAR_BOTH = 0,
    UNRING_EAR_LEFT = 1,
    UNRING_EAR_RIGHT = 2,
} UnringEarTarget;

typedef struct {
    uint64_t total_frames;
    uint64_t active_system_frames;
    uint64_t active_ambient_frames;
    float peak_pre;
    float peak_post;
} UnringActivitySnapshot;

UnringEngine* unring_engine_create(double sample_rate);
void unring_engine_destroy(UnringEngine* engine);
void unring_engine_set_sample_rate(UnringEngine* engine, double sample_rate);
void unring_engine_set_enabled(UnringEngine* engine, bool enabled);
void unring_engine_set_spectrum_enabled(UnringEngine* engine, bool enabled);

void unring_engine_set_notch(
    UnringEngine* engine,
    float left_freq_hz,
    bool left_enabled,
    float right_freq_hz,
    bool right_enabled,
    UnringNotchWidth width
);

void unring_engine_set_ambient(
    UnringEngine* engine,
    float rain_gain,
    UnringNoiseMode noise_mode,
    float noise_gain,
    bool apply_notch_to_ambient,
    bool focus_at_pitch
);

/// Load an interleaved stereo Int16 PCM buffer directly for the Rain equal-power crossfade looper.
/// Pass NULL or 0 frames to clear the rain buffer.
void unring_engine_set_rain_buffer_i16(
    UnringEngine* engine,
    const int16_t* interleaved_stereo,
    size_t frame_count
);

bool unring_engine_has_rain_buffer(const UnringEngine* engine);

void unring_engine_set_calibration_tone(
    UnringEngine* engine,
    bool active,
    float freq_hz,
    float gain,
    UnringEarTarget ear
);

/// Clear the decoupled tap ring buffer (called when restarting/stopping system tap).
void unring_engine_clear_tap_buffer(UnringEngine* engine);

/// Push tapped system audio (interleaved) into the lock-free ring buffer from the Tap IOProc.
void unring_engine_push_tap_interleaved(
    UnringEngine* engine,
    const float* in_interleaved,
    uint32_t in_channels,
    uint32_t frame_count
);

/// Push tapped system audio (planar) into the lock-free ring buffer from the Tap IOProc.
void unring_engine_push_tap_planar(
    UnringEngine* engine,
    const float* in_left,
    const float* in_right,
    uint32_t frame_count
);

/// Render output audio (interleaved) by popping tapped system audio (if `use_tap_buffer` is true),
/// mixing ambient sound, applying the notch filter, and adding calibration tone.
void unring_engine_render_interleaved(
    UnringEngine* engine,
    bool use_tap_buffer,
    float* out_interleaved,
    uint32_t out_channels,
    uint32_t frame_count
);

/// Render output audio (planar) by popping tapped system audio (if `use_tap_buffer` is true),
/// mixing ambient sound, applying the notch filter, and adding calibration tone.
void unring_engine_render_planar(
    UnringEngine* engine,
    bool use_tap_buffer,
    float* out_left,
    float* out_right,
    uint32_t frame_count
);

bool unring_engine_get_spectrum(
    UnringEngine* engine,
    float* out_pre_db,
    float* out_post_db,
    size_t num_bins,
    float min_hz,
    float max_hz
);

UnringActivitySnapshot unring_engine_poll_activity(UnringEngine* engine);

#ifdef __cplusplus
}
#endif

#endif // UNRING_CORE_H
