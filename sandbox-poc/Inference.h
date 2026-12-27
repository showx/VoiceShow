#pragma once
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint64_t peakBytes;
    double loadSeconds, talkSeconds, decodeSeconds;
    int32_t samples;
    int32_t reusedWeights;
} InferenceStats;

// Synchronous, single caller. speaker = -1 for Base without a voice reference.
int qwen_render(const char *resources, const int32_t *ids, int32_t count,
                int32_t speaker, int32_t language, uint32_t seed, float *pcm, int32_t capacity,
                InferenceStats *stats, char *error, size_t errorSize);

#ifdef __cplusplus
}
#endif
