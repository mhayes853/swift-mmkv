#include "trampolines.h"
#include <pthread.h>

extern void swiftmmkvGoLockedCallback(uintptr_t handle, swiftmmkv_store *store);
extern void swiftmmkvGoChangeCallback(uintptr_t handle, const swiftmmkv_change_batch *batch);
extern void swiftmmkvGoLogCallback(
  uintptr_t handle, swiftmmkv_log_level level, const char *text,
  const char *file, const char *function, int32_t line);
extern void swiftmmkvGoIntegrityFailureCallback(
  uintptr_t handle, const char *id, swiftmmkv_integrity_failure_kind kind);
extern void swiftmmkvGoContextRelease(uintptr_t handle);

static void locked_trampoline(void *context, swiftmmkv_store *store) {
  swiftmmkvGoLockedCallback((uintptr_t)context, store);
}

static void change_trampoline(void *context, const swiftmmkv_change_batch *batch) {
  swiftmmkvGoChangeCallback((uintptr_t)context, batch);
}

static void log_trampoline(
  void *context, swiftmmkv_log_level level, const char *text,
  const char *file, const char *function, int32_t line) {
  swiftmmkvGoLogCallback((uintptr_t)context, level, text, file, function, line);
}

static void integrity_trampoline(
  void *context, const char *id, swiftmmkv_integrity_failure_kind kind) {
  swiftmmkvGoIntegrityFailureCallback((uintptr_t)context, id, kind);
}

static void release_trampoline(void *context) {
  swiftmmkvGoContextRelease((uintptr_t)context);
}

uint64_t swiftmmkv_go_current_thread_id(void) {
  return (uint64_t)(uintptr_t)pthread_self();
}

void swiftmmkv_go_store_with_exclusive_lock(
  swiftmmkv_store *store, uintptr_t handle) {
  swiftmmkv_store_with_exclusive_lock(store, (void *)handle, locked_trampoline);
}

swiftmmkv_subscription *swiftmmkv_go_store_subscribe(
  swiftmmkv_store *store, uintptr_t handle) {
  return swiftmmkv_store_subscribe(
    store, (void *)handle, change_trampoline, release_trampoline);
}

swiftmmkv_subscription *swiftmmkv_go_store_subscribe_key(
  swiftmmkv_store *store, const char *key, uintptr_t handle) {
  return swiftmmkv_store_subscribe_key(
    store, key, (void *)handle, change_trampoline, release_trampoline);
}

swiftmmkv_subscription *swiftmmkv_go_store_subscribe_under(
  swiftmmkv_store *store, const char *prefix, const char *separator,
  uintptr_t handle) {
  return swiftmmkv_store_subscribe_under(
    store, prefix, separator, (void *)handle, change_trampoline, release_trampoline);
}

void swiftmmkv_go_log_set_handler(uintptr_t handle) {
  swiftmmkv_log_set_handler((void *)handle, log_trampoline, release_trampoline);
}

void swiftmmkv_go_log_clear_handler(void) {
  swiftmmkv_log_set_handler(NULL, NULL, NULL);
}

swiftmmkv_subscription *swiftmmkv_go_subscribe_to_integrity_failures(
  uintptr_t handle) {
  return swiftmmkv_subscribe_to_integrity_failures(
    (void *)handle, integrity_trampoline, release_trampoline);
}
