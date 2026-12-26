// What the C drivers share. A driver loads one engine, then answers each request line on standard input,
// "language<TAB>mode<TAB>path" (the protocol of cohere-asr.c's --batch), with one JSON line on standard output.
#pragma once
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct {
    char line[4096], *language, *mode, *path;
    float *samples;
    int count;
} request;

// Reads a request and its audio: the 16 kHz mono 16-bit WAV files with a 44-byte header that clips.py writes.
static int next_request(request *r) {
    if (!fgets(r->line, sizeof r->line, stdin)) return 0;
    r->language = strtok(r->line, "\t");
    r->mode = strtok(NULL, "\t");
    r->path = strtok(NULL, "\n");
    FILE *f = r->path ? fopen(r->path, "rb") : NULL;
    if (!f) {
        fprintf(stderr, "bad request\n");
        exit(1);
    }
    fseek(f, 0, SEEK_END);
    r->count = (int)((ftell(f) - 44) / 2);
    fseek(f, 44, SEEK_SET);
    short *pcm = (short *)malloc(r->count * sizeof *pcm);
    r->samples = (float *)malloc(r->count * sizeof *r->samples);
    if (fread(pcm, sizeof *pcm, r->count, f) != (size_t)r->count) exit(1);
    for (int i = 0; i < r->count; i++) r->samples[i] = pcm[i] / 32768.f;
    free(pcm);
    fclose(f);
    return 1;
}

static double now_ms(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }

// `tokens` and `steps` are the engine's own counts of what its decoder wrote and how often it ran; 0 is "it does not say".
static void reply(request *r, double wall_ms, double encoder_ms, double decoder_ms, int tokens, int steps, const char *text) {
    printf("{\"wall_ms\":%.3f,\"encoder_ms\":%.3f,\"decoder_ms\":%.3f,\"tokens\":%d,\"steps\":%d,\"text\":\"", wall_ms,
           encoder_ms, decoder_ms, tokens, steps);
    for (const unsigned char *c = (const unsigned char *)text; *c; c++)
        if (*c < 0x20 || *c == '"' || *c == '\\') printf("\\u%04x", *c);
        else putchar(*c);
    puts("\"}");
    fflush(stdout);
    free(r->samples);
}
