#include "zstd_jsonl.h"

#include <stdio.h>
#include <stdlib.h>

typedef struct ZSTD_DCtx_s ZSTD_DCtx;
typedef ZSTD_DCtx ZSTD_DStream;

typedef struct {
    const void *src;
    size_t size;
    size_t pos;
} ZSTD_inBuffer;

typedef struct {
    void *dst;
    size_t size;
    size_t pos;
} ZSTD_outBuffer;

ZSTD_DStream *ZSTD_createDStream(void);
size_t ZSTD_freeDStream(ZSTD_DStream *zds);
size_t ZSTD_initDStream(ZSTD_DStream *zds);
size_t ZSTD_decompressStream(ZSTD_DStream *zds, ZSTD_outBuffer *output, ZSTD_inBuffer *input);
unsigned ZSTD_isError(size_t code);

static int emit_lines(unsigned char **line, size_t *length, size_t *capacity,
                      const unsigned char *data, size_t count,
                      void *context, ManaBarZstdLineCallback callback) {
    for (size_t i = 0; i < count; i++) {
        unsigned char byte = data[i];
        if (byte == '\n') {
            size_t outLength = *length;
            if (outLength > 0 && (*line)[outLength - 1] == '\r') {
                outLength--;
            }
            if (outLength > 0) {
                callback(context, (const char *)(*line), outLength);
            }
            *length = 0;
            continue;
        }
        if (*length == *capacity) {
            size_t next = *capacity == 0 ? 4096 : *capacity * 2;
            unsigned char *grown = realloc(*line, next);
            if (!grown) {
                return 1;
            }
            *line = grown;
            *capacity = next;
        }
        (*line)[(*length)++] = byte;
    }
    return 0;
}

static int decompress_buffer(ZSTD_DStream *stream,
                             ZSTD_inBuffer *input,
                             unsigned char *outBuffer,
                             size_t outCapacity,
                             unsigned char **line,
                             size_t *lineLength,
                             size_t *lineCapacity,
                             void *context,
                             ManaBarZstdLineCallback callback,
                             size_t *lastReturn) {
    while (input->pos < input->size) {
        size_t previousPos = input->pos;
        ZSTD_outBuffer output = { outBuffer, outCapacity, 0 };
        size_t result = ZSTD_decompressStream(stream, &output, input);
        if (ZSTD_isError(result)) {
            return 1;
        }
        if (emit_lines(line, lineLength, lineCapacity, outBuffer, output.pos, context, callback)) {
            return 1;
        }
        *lastReturn = result;
        if (input->pos == previousPos && output.pos == 0) {
            return 1;
        }
    }
    return 0;
}

int ManaBarZstdForEachLine(const char *path, void *context, ManaBarZstdLineCallback callback) {
    if (!path || !callback) {
        return 1;
    }
    FILE *file = fopen(path, "rb");
    if (!file) {
        return 1;
    }

    ZSTD_DStream *stream = ZSTD_createDStream();
    if (!stream) {
        fclose(file);
        return 1;
    }
    ZSTD_initDStream(stream);

    const size_t chunkSize = 256 * 1024;
    unsigned char *inBuffer = malloc(chunkSize);
    unsigned char *outBuffer = malloc(chunkSize);
    unsigned char *line = NULL;
    size_t lineLength = 0;
    size_t lineCapacity = 0;
    size_t lastReturn = 1;
    int failed = 0;

    if (!inBuffer || !outBuffer) {
        failed = 1;
    }

    while (!failed) {
        size_t read = fread(inBuffer, 1, chunkSize, file);
        if (read == 0) {
            if (ferror(file)) {
                failed = 1;
            }
            break;
        }
        ZSTD_inBuffer input = { inBuffer, read, 0 };
        if (decompress_buffer(stream, &input, outBuffer, chunkSize,
                              &line, &lineLength, &lineCapacity,
                              context, callback, &lastReturn)) {
            failed = 1;
        }
    }

    /* 输入读完后，解码器内部可能还留着不足一块输出缓冲的数据。 */
    for (int flush = 0; !failed && lastReturn != 0 && flush < 64; flush++) {
        ZSTD_inBuffer input = { NULL, 0, 0 };
        size_t before = lastReturn;
        ZSTD_outBuffer output = { outBuffer, chunkSize, 0 };
        size_t result = ZSTD_decompressStream(stream, &output, &input);
        if (ZSTD_isError(result)) {
            failed = 1;
            break;
        }
        if (emit_lines(&line, &lineLength, &lineCapacity, outBuffer, output.pos, context, callback)) {
            failed = 1;
            break;
        }
        lastReturn = result;
        if (result == before && output.pos == 0) {
            failed = 1;
            break;
        }
    }
    if (!failed && lastReturn != 0) {
        failed = 1;
    }

    free(line);
    free(outBuffer);
    free(inBuffer);
    ZSTD_freeDStream(stream);
    fclose(file);
    return failed ? 1 : 0;
}
