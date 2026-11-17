#ifndef MANABAR_ZSTD_JSONL_H
#define MANABAR_ZSTD_JSONL_H

#include <stddef.h>

/// 每遇到一条以换行结束的完整行就回调一次。`bytes` 不含换行，不保证以 NUL 结尾。
typedef void (*ManaBarZstdLineCallback)(void *context, const char *bytes, size_t length);

/// 流式解开一整个 `.jsonl.zst`（单帧或多帧都可以）。成功返回 0。
/// 末尾没有换行的残行丢弃，和明文 JSONL 读取器一致。
int ManaBarZstdForEachLine(const char *path, void *context, ManaBarZstdLineCallback callback);

#endif
