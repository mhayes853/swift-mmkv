#pragma once

#include <ReactCommon/CallInvoker.h>
#include <jsi/jsi.h>
#include <memory>

namespace swiftmmkv::rn {

/**
 * Installs `global.__SwiftMMKVRaw` on the given JSI runtime, exposing every function
 * declared in `swiftmmkv.h`. Verifies `swiftmmkv_abi_version() == SWIFTMMKV_ABI_VERSION`
 * and throws a `jsi::JSError` on mismatch.
 */
void installSwiftMMKVBindings(
  facebook::jsi::Runtime &runtime,
  std::shared_ptr<facebook::react::CallInvoker> callInvoker);

} // namespace swiftmmkv::rn
