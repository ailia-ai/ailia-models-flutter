// miniaudio (public domain / MIT), pinned in hook/build.dart.
#define MA_NO_ENGINE
#define MA_NO_RESOURCE_MANAGER
#define MA_NO_NODE_GRAPH
#define MA_NO_GENERATION
#define MA_NO_DECODING
#define MA_NO_ENCODING
#define MINIAUDIO_IMPLEMENTATION
#include "miniaudio.h"

#ifdef _WIN32
#define API __declspec(dllexport)
#else
#define API __attribute__((visibility("default")))
#endif

typedef struct {
    ma_device device;
    ma_pcm_rb ring;
    ma_uint32 channels, threshold, ended, underruns;
    ma_bool32 buffering;
    ma_bool32 opened;
} Output;

// The device callback is the only reader. No locks, allocations or Dart calls.
static void render(Output* p, float* out, ma_uint32 frames) {
    ma_uint32 available = ma_pcm_rb_available_read(&p->ring);
    ma_uint32 ended = ma_atomic_load_32(&p->ended);
    if (p->buffering && !ended && available < p->threshold) {
        memset(out, 0, frames * p->channels * sizeof(float));
        return;
    }
    p->buffering = MA_FALSE;
    while (frames) {
        ma_uint32 count = frames;
        void* src = NULL;
        ma_pcm_rb_acquire_read(&p->ring, &count, &src);
        if (!count) {
            memset(out, 0, frames * p->channels * sizeof(float));
            if (!ended) {
                ma_atomic_store_32(&p->underruns, ma_atomic_load_32(&p->underruns) + 1);
                p->buffering = MA_TRUE;
            }
            return;
        }
        memcpy(out, src, count * p->channels * sizeof(float));
        ma_pcm_rb_commit_read(&p->ring, count);
        frames -= count;
        out += count * p->channels;
    }
}

static void callback(ma_device* device, void* out, const void* in, ma_uint32 frames) {
    (void)in;
    render((Output*)device->pUserData, (float*)out, frames);
}

API void pcm_close(Output* p) {
    if (p->opened) ma_device_uninit(&p->device);
    ma_pcm_rb_uninit(&p->ring);
    free(p);
}

API Output* pcm_open(ma_uint32 rate, ma_uint32 channels, ma_uint32 capacity, ma_uint32 threshold, int manual) {
    Output* p = (Output*)calloc(1, sizeof(Output));
    if (!p) return NULL;
    if (ma_pcm_rb_init(ma_format_f32, channels, capacity, NULL, NULL, &p->ring) != MA_SUCCESS) {
        free(p);
        return NULL;
    }
    p->channels = channels;
    p->threshold = threshold;
    p->buffering = MA_TRUE;
    if (!manual) {
        ma_device_config config = ma_device_config_init(ma_device_type_playback);
        config.playback.format = ma_format_f32;
        config.playback.channels = channels;
        config.sampleRate = rate;
        config.periodSizeInMilliseconds = 10;
        config.periods = 3;
        config.dataCallback = callback;
        config.pUserData = p;
        if (ma_device_init(NULL, &config, &p->device) != MA_SUCCESS) {
            pcm_close(p);
            return NULL;
        }
        p->opened = MA_TRUE;
        if (ma_device_start(&p->device) != MA_SUCCESS) {
            pcm_close(p);
            return NULL;
        }
    }
    return p;
}

API ma_uint32 pcm_write(Output* p, const double* input, ma_uint32 frames) {
    ma_uint32 written = 0;
    while (written < frames) {
        ma_uint32 count = frames - written;
        void* dst = NULL;
        ma_pcm_rb_acquire_write(&p->ring, &count, &dst);
        if (!count) break;
        for (ma_uint32 i = 0; i < count * p->channels; ++i)
            ((float*)dst)[i] = (float)*input++;
        ma_pcm_rb_commit_write(&p->ring, count);
        written += count;
    }
    return written;
}

API ma_uint32 pcm_pending(Output* p) { return ma_pcm_rb_available_read(&p->ring); }
API ma_uint32 pcm_underruns(Output* p) { return ma_atomic_load_32(&p->underruns); }
API void pcm_end(Output* p) { ma_atomic_store_32(&p->ended, 1); }
API void pcm_render_test(Output* p, float* out, ma_uint32 frames) {
    if (!p->opened) render(p, out, frames);
}
