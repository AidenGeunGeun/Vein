// transcribe_cpp MODEL.gguf
#include "driver.h"
#include "transcribe.h"

static void check(transcribe_status s, const char *what) {
    if (s == TRANSCRIBE_OK) return;
    fprintf(stderr, "%s: %s\n", what, transcribe_status_string(s));
    exit(1);
}

int main(int argc, char **argv) {
    struct transcribe_session *session = NULL;
    check(transcribe_open(argv[1], NULL, NULL, &session), "open");
    request r;
    while (next_request(&r)) {
        struct transcribe_run_params p;
        transcribe_run_params_init(&p);
        p.language = r.language;
        p.timestamps = TRANSCRIBE_TIMESTAMPS_NONE;
        p.transcript_style = strcmp(r.mode, "clean") ? TRANSCRIBE_TRANSCRIPT_STYLE_VERBATIM : TRANSCRIBE_TRANSCRIPT_STYLE_CLEAN;
        double start = now_ms();
        check(transcribe_run(session, r.samples, r.count, &p), "run");
        double wall = now_ms() - start;
        struct transcribe_timings t;
        transcribe_timings_init(&t);
        transcribe_get_timings(session, &t);
        reply(&r, wall, t.mel_ms + t.encode_ms, t.decode_ms, transcribe_n_tokens(session), 0, transcribe_full_text(session));
    }
    transcribe_close(session);
}
