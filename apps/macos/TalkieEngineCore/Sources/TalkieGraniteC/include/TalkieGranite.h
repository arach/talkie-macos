#ifndef TALKIE_GRANITE_H
#define TALKIE_GRANITE_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct TGContext TGContext;

/* Synchronous operations. The owner must serialize create/run/reset/destroy
 * off the UI thread. Only cancel may run concurrently with transcribe.
 * A context owns one model and one session. Never destroy during a run.
 * Paths are UTF-8, absolute paths. No downloads or subprocesses are started.
 * Error buffers may be NULL/zero-sized; otherwise errors are NUL-terminated. */
TGContext *tg_create(const char *runtime_library_path, const char *model_path,
                     char *error, size_t error_capacity);

/* Original valid samples, mono Float32 at 16 kHz. No padding, normalization,
 * chunking, prompting, or cleanup is added. NULL means failure/cancellation.
 * Successful raw text (including an empty string) is copied and caller-owned.
 * Mid-encoder cancellation is unavailable; canceled results are discarded. */
char *tg_transcribe(TGContext *context, const float *samples, size_t sample_count,
                    char *error, size_t error_capacity);
void tg_free_text(char *text);
void tg_cancel(TGContext *context);
/* Call only before the next request, never while a previous request runs. */
void tg_reset_cancel(TGContext *context);
void tg_destroy(TGContext *context);

#ifdef __cplusplus
}
#endif
#endif
