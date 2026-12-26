#ifndef FLCLASH_CONCORD_H
#define FLCLASH_CONCORD_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// The C ABI of ConcordCore.framework, declared in concord/bins/ios/src/abi.rs and concord/crates/ffi/src.
typedef struct {
    uint32_t worker_threads;
    uint64_t memory_limit;
    uint64_t memory_safety_margin;
} ConcordIosOptions;

int32_t concord_start(const ConcordIosOptions *options);
void concord_memory_pressure(int32_t level);
uint64_t concord_open_callback(bool (*deliver)(void *context, const uint8_t *data, size_t len),
                               void *context, void (*release)(void *context));
int32_t concord_send(uint64_t session, const uint8_t *data, size_t len);
void concord_close(uint64_t session);
uint64_t concord_adopt_fd(int32_t fd);
int32_t concord_listen(const char *path, const char *token);
void concord_listen_stop(void);

// Large allocations, and what a burst adds, in files under `directory`, outside the footprint: ios/Core/file_memory.rs.
void flc_file_memory(const char *directory);
uint64_t flc_file_memory_used(void);
/// Adds a line to the Core's log.
void flc_log(const char *message);

// Module scripts in the host's web views: ios/Core/web_script.rs. `program` names a script that needs a document, or
// is 0; run 0 only opens the view for those.
void flc_script_host(void (*start)(uint64_t run, uint64_t program), void (*stop)(uint64_t run));
typedef void (*FlcScriptAnswer)(void *context, uint16_t status, const uint8_t *head, size_t head_len,
                                const uint8_t *body, size_t body_len);
/// Answers once, before it returns or later on another thread.
void flc_script_call(const char *op, uint64_t run, const uint8_t *data, size_t len, void *context,
                     FlcScriptAnswer answer);
/// Ends a run whose web view is gone.
void flc_script_lost(uint64_t run);

/// The system resolvers as comma-separated `host:port`; returns how many.
int32_t flc_system_dns(char *buffer, size_t capacity);
/// This process's utun descriptor, still the system's to close, or -1.
int32_t flc_utun_fd(void);
/// The memory jetsam counts, 0 when it cannot be read.
uint64_t flc_footprint(void);
/// What the footprint is made of. Go's memory, for Tailscale, is the untagged part.
void flc_memory_report(char *buffer, size_t capacity);
#endif
