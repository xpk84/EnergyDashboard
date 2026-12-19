#include "ProcessSensors.h"

#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/proc_info.h>

static uint64_t start_identity(const struct proc_bsdinfo *info) {
    if (info->pbi_start_tvsec > (UINT64_MAX - info->pbi_start_tvusec) / 1000000ULL) {
        return UINT64_MAX;
    }
    return info->pbi_start_tvsec * 1000000ULL + info->pbi_start_tvusec;
}

static uint64_t cumulative_cpu(const struct proc_taskinfo *info) {
    if (UINT64_MAX - info->pti_total_user < info->pti_total_system) {
        return UINT64_MAX;
    }
    return info->pti_total_user + info->pti_total_system;
}

static void copy_display_name(
    char destination[ED_PROCESS_NAME_CAPACITY], const struct proc_bsdinfo *info, pid_t pid
) {
    const int has_registered_name = info->pbi_name[0] != '\0';
    const char *source = has_registered_name ? info->pbi_name : info->pbi_comm;
    size_t source_capacity =
        has_registered_name ? sizeof(info->pbi_name) : sizeof(info->pbi_comm);
    size_t length = strnlen(source, source_capacity);
    if (length == 0) {
        (void)snprintf(destination, ED_PROCESS_NAME_CAPACITY, "pid-%d", pid);
        return;
    }
    if (length >= ED_PROCESS_NAME_CAPACITY) {
        length = ED_PROCESS_NAME_CAPACITY - 1;
    }
    memcpy(destination, source, length);
    destination[length] = '\0';
}

size_t ed_read_process_counters(EDProcessCounter *counters, size_t capacity) {
    if (counters == NULL || capacity == 0) {
        return 0;
    }

    int required_bytes = proc_listpids(PROC_ALL_PIDS, 0, NULL, 0);
    if (required_bytes <= 0) {
        return 0;
    }
    size_t pid_capacity = (size_t)required_bytes / sizeof(pid_t) + 32;
    if (pid_capacity > (size_t)INT32_MAX / sizeof(pid_t)) {
        return 0;
    }
    pid_t *pids = calloc(pid_capacity, sizeof(pid_t));
    if (pids == NULL) {
        return 0;
    }

    int returned_bytes = proc_listpids(
        PROC_ALL_PIDS, 0, pids, (int)(pid_capacity * sizeof(pid_t)));
    if (returned_bytes <= 0) {
        free(pids);
        return 0;
    }

    size_t output_count = 0;
    size_t pid_count = (size_t)returned_bytes / sizeof(pid_t);
    for (size_t index = 0; index < pid_count && output_count < capacity; ++index) {
        pid_t pid = pids[index];
        if (pid <= 0) {
            continue;
        }
        struct proc_taskallinfo info = {0};
        int bytes = proc_pidinfo(
            pid, PROC_PIDTASKALLINFO, 0, &info, (int)sizeof(info));
        if (bytes != (int)sizeof(info)) {
            continue;
        }

        EDProcessCounter *counter = &counters[output_count++];
        memset(counter, 0, sizeof(*counter));
        counter->pid = pid;
        counter->start_identity = start_identity(&info.pbsd);
        counter->cumulative_cpu_nanoseconds = cumulative_cpu(&info.ptinfo);
        counter->resident_bytes = info.ptinfo.pti_resident_size;
        copy_display_name(counter->display_name, &info.pbsd, pid);
    }

    free(pids);
    return output_count;
}
