#include "TalkieGranite.h"
#include "vendor/transcribe.h"
#include <dlfcn.h>
#include <limits.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Exact header/source pin; the runtime API returns an abbreviated Git SHA.
 * tools/native/granite_runtime.py verifies and records the full source SHA. */
static const char *TG_REVISION = "4d7c1ccefd39e5a9ea36cca5f8fefc6dcc14b99b";

#define TG_SYMBOLS(X) \
    X(transcribe_version) X(transcribe_version_commit) \
    X(transcribe_abi_struct_size) X(transcribe_abi_struct_align) \
    X(transcribe_status_string) X(transcribe_model_load_params_init) \
    X(transcribe_model_load_file) X(transcribe_model_free) \
    X(transcribe_model_arch_string) X(transcribe_model_device) \
    X(transcribe_device_info_init) X(transcribe_device_get_info) \
    X(transcribe_session_params_init) X(transcribe_session_init) \
    X(transcribe_session_free) X(transcribe_run_params_init) \
    X(transcribe_set_abort_callback) X(transcribe_run) X(transcribe_raw_text)

struct TGContext {
    void *library;
    struct transcribe_model *model;
    struct transcribe_session *session;
    atomic_bool canceled;
    atomic_bool running;
#define TG_FIELD(name) __typeof__(&name) name;
    TG_SYMBOLS(TG_FIELD)
#undef TG_FIELD
};

static void tg_error(char *out, size_t capacity, const char *message) {
    if (out && capacity) snprintf(out, capacity, "%s", message ? message : "Granite runtime failed");
}

static bool tg_aborted(void *user_data) {
    TGContext *ctx = user_data;
    return atomic_load_explicit(&ctx->canceled, memory_order_relaxed);
}

void tg_cancel(TGContext *ctx) {
    if (ctx) atomic_store_explicit(&ctx->canceled, true, memory_order_relaxed);
}

void tg_reset_cancel(TGContext *ctx) {
    if (ctx) atomic_store_explicit(&ctx->canceled, false, memory_order_relaxed);
}

void tg_destroy(TGContext *ctx) {
    if (!ctx) return;
    /* Ownership contract: no concurrent caller remains when this runs. */
    if (ctx->session) ctx->transcribe_session_free(ctx->session);
    if (ctx->model) ctx->transcribe_model_free(ctx->model);
    if (ctx->library) dlclose(ctx->library);
    free(ctx);
}

static bool tg_status(TGContext *ctx, transcribe_status status, char *error, size_t capacity) {
    if (status == TRANSCRIBE_OK) return true;
    tg_error(error, capacity, ctx->transcribe_status_string(status));
    return false;
}

TGContext *tg_create(const char *library_path, const char *model_path, char *error, size_t capacity) {
    tg_error(error, capacity, "");
    if (!library_path || library_path[0] != '/' || !model_path || model_path[0] != '/') {
        tg_error(error, capacity, "Granite requires absolute runtime and model paths");
        return NULL;
    }
    TGContext *ctx = calloc(1, sizeof(*ctx));
    if (!ctx) { tg_error(error, capacity, "Granite context allocation failed"); return NULL; }
    atomic_init(&ctx->canceled, false);
    atomic_init(&ctx->running, false);
    /* Keep runtime code registered until process exit. Models, sessions, GPU
     * buffers and thread pools are still freed explicitly on destroy. */
    ctx->library = dlopen(library_path, RTLD_NOW | RTLD_LOCAL | RTLD_NODELETE);
    if (!ctx->library) { tg_error(error, capacity, dlerror()); goto fail; }
#define TG_LOAD(name) do { \
    void *symbol = dlsym(ctx->library, #name); \
    if (!symbol) { tg_error(error, capacity, "Granite runtime is missing " #name); goto fail; } \
    memcpy(&ctx->name, &symbol, sizeof(symbol)); \
} while (0);
    TG_SYMBOLS(TG_LOAD)
#undef TG_LOAD
    const char *version = ctx->transcribe_version();
    const char *revision = ctx->transcribe_version_commit();
    if (!version || strcmp(version, "0.4.1") || !revision || strlen(revision) < 7 ||
        strlen(revision) > strlen(TG_REVISION) || strncmp(TG_REVISION, revision, strlen(revision))) {
        tg_error(error, capacity, "Granite runtime version or source revision mismatch"); goto fail;
    }
#define TG_ABI(kind, type) do { \
    if (ctx->transcribe_abi_struct_size(kind) != sizeof(type) || \
        ctx->transcribe_abi_struct_align(kind) != _Alignof(type)) { \
        tg_error(error, capacity, "Granite C ABI mismatch: " #type); goto fail; \
    } \
} while (0)
    TG_ABI(TRANSCRIBE_ABI_MODEL_LOAD_PARAMS, struct transcribe_model_load_params);
    TG_ABI(TRANSCRIBE_ABI_SESSION_PARAMS, struct transcribe_session_params);
    TG_ABI(TRANSCRIBE_ABI_RUN_PARAMS, struct transcribe_run_params);
    TG_ABI(TRANSCRIBE_ABI_DEVICE_INFO, struct transcribe_device_info);
#undef TG_ABI
    struct transcribe_model_load_params load;
    ctx->transcribe_model_load_params_init(&load);
    load.backend = TRANSCRIBE_BACKEND_METAL;
    load.no_mmap = false;
    if (!tg_status(ctx, ctx->transcribe_model_load_file(model_path, &load, &ctx->model), error, capacity)) goto fail;
    const char *arch = ctx->transcribe_model_arch_string(ctx->model);
    if (!arch || strcmp(arch, "granite_speech5_ctc")) {
        tg_error(error, capacity, "Granite model architecture mismatch"); goto fail;
    }
    struct transcribe_device_info device;
    ctx->transcribe_device_info_init(&device);
    if (!tg_status(ctx, ctx->transcribe_device_get_info(ctx->transcribe_model_device(ctx->model), &device), error, capacity)) goto fail;
    if (!device.kind || strcmp(device.kind, "metal")) {
        tg_error(error, capacity, "Granite requires the Metal device backend"); goto fail;
    }
    struct transcribe_session_params session;
    ctx->transcribe_session_params_init(&session);
    session.n_threads = 4;
    if (!tg_status(ctx, ctx->transcribe_session_init(ctx->model, &session, &ctx->session), error, capacity)) goto fail;
    ctx->transcribe_set_abort_callback(ctx->session, tg_aborted, ctx);
    return ctx;
fail:
    tg_destroy(ctx);
    return NULL;
}

char *tg_transcribe(TGContext *ctx, const float *samples, size_t count, char *error, size_t capacity) {
    tg_error(error, capacity, "");
    if (!ctx || !samples || !count || count > INT_MAX) {
        tg_error(error, capacity, "Invalid Granite PCM input"); return NULL;
    }
    bool expected = false;
    if (!atomic_compare_exchange_strong(&ctx->running, &expected, true)) {
        tg_error(error, capacity, "Granite context already has an active transcription"); return NULL;
    }
    char *copy = NULL;
    if (tg_aborted(ctx)) { tg_error(error, capacity, "Granite transcription canceled"); goto done; }
    struct transcribe_run_params params;
    ctx->transcribe_run_params_init(&params);
    const transcribe_status status = ctx->transcribe_run(ctx->session, samples, (int)count, &params);
    if (tg_aborted(ctx)) { tg_error(error, capacity, "Granite transcription canceled"); goto done; }
    if (!tg_status(ctx, status, error, capacity)) goto done;
    const char *text = ctx->transcribe_raw_text(ctx->session);
    if (!text) { tg_error(error, capacity, "Granite returned no raw text"); goto done; }
    copy = strdup(text);
    if (!copy) tg_error(error, capacity, "Granite text allocation failed");
done:
    atomic_store(&ctx->running, false);
    return copy;
}

void tg_free_text(char *text) { free(text); }
