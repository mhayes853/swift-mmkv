#ifndef SWIFTMMKV_GO_TRAMPOLINES_H
#define SWIFTMMKV_GO_TRAMPOLINES_H

#include <stdint.h>
#include "swiftmmkv.h"

uint64_t swiftmmkv_go_current_thread_id(void);

void swiftmmkv_go_store_with_exclusive_lock(
  swiftmmkv_store *store, uintptr_t handle);

swiftmmkv_subscription *swiftmmkv_go_store_subscribe(
  swiftmmkv_store *store, uintptr_t handle);

swiftmmkv_subscription *swiftmmkv_go_store_subscribe_key(
  swiftmmkv_store *store, const char *key, uintptr_t handle);

swiftmmkv_subscription *swiftmmkv_go_store_subscribe_under(
  swiftmmkv_store *store, const char *prefix, const char *separator,
  uintptr_t handle);

void swiftmmkv_go_log_set_handler(uintptr_t handle);
void swiftmmkv_go_log_clear_handler(void);

swiftmmkv_subscription *swiftmmkv_go_subscribe_to_integrity_failures(
  uintptr_t handle);

#endif
