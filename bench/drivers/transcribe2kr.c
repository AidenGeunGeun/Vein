// transcribe2kr MODEL.gguf THREADS COREML_ENCODER_DIR
#include "driver.h"
#include "transcribe2.h"

static double encoder_ms, decoder_ms;

// It tells its times only through its log.
static void log_line(enum t2_log_level level, const char *text, void *user) {
    const char *encode = strstr(text, "encode time ="), *decode = strstr(text, "decode time =");
    if (encode) sscanf(encode, "encode time = %lf", &encoder_ms);
    else if (decode) sscanf(decode, "decode time = %lf", &decoder_ms);
    else if (level <= T2_LOG_LEVEL_WARN) fputs(text, stderr);
}

int main(int argc, char **argv) {
    t2_log_set(log_line, NULL);
    struct t2_context_params cp = t2_context_default_params();
    cp.n_threads = atoi(argv[2]);
    cp.coreml_encoder = argv[3];
    struct t2_context *ctx = t2_init_from_file(argv[1], cp);
    if (!ctx) return 1;
    request r;
    while (next_request(&r)) {
        struct t2_full_params p = t2_full_default_params();
        p.language = r.language;
        p.transcript_mode = strcmp(r.mode, "clean") ? T2_MODE_VERBATIM : T2_MODE_CLEAN;
        p.timestamps = T2_TIMESTAMPS_NONE;
        t2_reset_timings(ctx);
        double start = now_ms();
        if (t2_full(ctx, p, r.samples, r.count)) return 1;
        double wall = now_ms() - start;
        t2_print_timings(ctx);
        int tokens = 0;
        for (int i = 0; i < t2_full_n_segments(ctx); i++) tokens += t2_full_n_tokens(ctx, i);
        reply(&r, wall, encoder_ms, decoder_ms, tokens, 0, t2_full_get_text(ctx));
    }
    t2_free(ctx);
}
