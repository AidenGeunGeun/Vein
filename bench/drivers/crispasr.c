// crispasr MODEL.gguf
#include "cohere_v2.h"
#include "driver.h"

int main(int argc, char **argv) {
    struct cohere_v2_context_params p = cohere_v2_context_default_params();
    p.word_timestamps = false;
    p.verbosity = 0;
    struct cohere_v2_context *ctx = cohere_v2_init_from_file(argv[1], p);
    if (!ctx) return 1;
    request r;
    while (next_request(&r)) {
        double start = now_ms();
        struct cohere_v2_result *out =
            cohere_v2_transcribe_with_timestamps(ctx, r.samples, r.count, r.language, r.mode, false);
        double wall = now_ms() - start;
        if (!out) return 1;
        reply(&r, wall, 0, 0, out->n_tokens, 0, out->text);
        cohere_v2_result_free(out);
    }
    cohere_v2_free(ctx);
}
