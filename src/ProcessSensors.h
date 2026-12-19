#pragma once

#include <stddef.h>
#include <stdint.h>

#define ED_PROCESS_NAME_CAPACITY 64

typedef struct {
    int32_t pid;
    uint64_t start_identity;
    uint64_t cumulative_cpu_nanoseconds;
    uint64_t resident_bytes;
    char display_name[ED_PROCESS_NAME_CAPACITY];
} EDProcessCounter;

size_t ed_read_process_counters(EDProcessCounter *counters, size_t capacity);
