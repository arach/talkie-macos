/* No weights are loaded. Exercise the real bridge's rejection/partial-load
 * cleanup paths against the real packaged runtime, not a fake inference API.
 * Usage: granite-bridge-smoke /absolute/path/libtalkie-granite-transcribe.dylib
 */
#include "TalkieGranite.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
    assert(argc == 2);
    char error[1024];
    assert(tg_create(NULL, "/missing.gguf", error, sizeof(error)) == NULL);
    assert(strstr(error, "absolute"));
    char tiny[2] = {'x', 'x'};
    assert(tg_create("relative", "/missing.gguf", tiny, sizeof(tiny)) == NULL);
    assert(tiny[1] == '\0');
    assert(tg_create("/missing-granite-runtime.dylib", "/missing.gguf", error, sizeof(error)) == NULL);
    assert(error[0]);
    /* Actual runtime resolves every symbol and checks ABI before model I/O. */
    for (int attempt = 0; attempt < 2; ++attempt) {
        assert(tg_create(argv[1], "/missing-granite-model.gguf", error, sizeof(error)) == NULL);
        assert(strcmp(error, "file not found") == 0);
    }
    assert(tg_transcribe(NULL, NULL, 0, error, sizeof(error)) == NULL);
    assert(strstr(error, "Invalid"));
    tg_cancel(NULL);
    tg_reset_cancel(NULL);
    tg_destroy(NULL);
    tg_free_text(NULL);
    puts("Granite bridge rejection and real-runtime ABI checks passed; no inference performed.");
    return 0;
}
