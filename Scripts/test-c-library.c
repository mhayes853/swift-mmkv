// A program that uses the C interface as a binding would, which Scripts/test-c-library.sh
// links with each kind of library that Scripts/build-c-library.sh builds.

#include "swiftmmkv.h"

#include <stdio.h>

#define CHECK(condition)                                  \
  if (!(condition)) {                                     \
    fprintf(stderr, "Failed: %s\n", #condition);          \
    return 1;                                             \
  }

int main(void) {
  CHECK(swiftmmkv_abi_version() == SWIFTMMKV_ABI_VERSION);

  swiftmmkv_configuration *configuration = swiftmmkv_configuration_create_temporary();
  swiftmmkv_store *store = NULL;
  CHECK(swiftmmkv_store_open(configuration, &store) == SWIFTMMKV_OK);
  swiftmmkv_configuration_destroy(configuration);

  CHECK(swiftmmkv_store_lock_exclusive(store));
  CHECK(swiftmmkv_store_set_int32(store, "count", 7, swiftmmkv_expiry_never()));
  CHECK(swiftmmkv_store_unlock_exclusive(store));
  CHECK(!swiftmmkv_store_unlock_exclusive(store));

  int32_t count = 0;
  CHECK(swiftmmkv_store_get_int32(store, "count", &count));
  CHECK(count == 7);

  swiftmmkv_store_destroy(store);
  return 0;
}
