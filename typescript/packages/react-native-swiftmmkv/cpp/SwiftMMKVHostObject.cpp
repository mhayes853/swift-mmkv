#include "SwiftMMKVHostObject.h"

#include <atomic>
#include <cstdint>
#include <cstring>
#include <exception>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <unordered_map>
#include <utility>
#include <vector>

#include "swiftmmkv.h"

namespace swiftmmkv::rn {

namespace jsi = facebook::jsi;
using facebook::react::CallInvoker;

namespace {

// MARK: - Opaque handle wrappers

class ConfigHandleHost final : public jsi::HostObject {
public:
  explicit ConfigHandleHost(swiftmmkv_configuration *ptr) : ptr_(ptr) {}
  swiftmmkv_configuration *ptr() const { return ptr_; }
  void clear() { ptr_ = nullptr; }

private:
  swiftmmkv_configuration *ptr_;
};

class StoreHandleHost final : public jsi::HostObject {
public:
  explicit StoreHandleHost(swiftmmkv_store *ptr) : ptr_(ptr) {}
  swiftmmkv_store *ptr() const { return ptr_; }
  void clear() { ptr_ = nullptr; }

private:
  swiftmmkv_store *ptr_;
};

class SubscriptionHandleHost final : public jsi::HostObject {
public:
  explicit SubscriptionHandleHost(swiftmmkv_subscription *ptr) : ptr_(ptr) {}
  swiftmmkv_subscription *ptr() const { return ptr_; }
  void clear() { ptr_ = nullptr; }

private:
  swiftmmkv_subscription *ptr_;
};

template <typename HostT>
std::shared_ptr<HostT> unwrapHandle(
  jsi::Runtime &rt, const jsi::Value &val, bool allowNull, const char *name) {
  if (val.isNull() || val.isUndefined()) {
    if (allowNull) return nullptr;
    throw jsi::JSError(rt, std::string("Expected non-null ") + name);
  }
  if (!val.isObject()) {
    throw jsi::JSError(rt, std::string("Expected ") + name + " handle");
  }
  auto obj = val.asObject(rt);
  if (!obj.isHostObject<HostT>(rt)) {
    throw jsi::JSError(rt, std::string("Invalid ") + name + " handle type");
  }
  auto host = obj.getHostObject<HostT>(rt);
  if (!allowNull && host->ptr() == nullptr) {
    throw jsi::JSError(rt, std::string(name) + " handle has already been destroyed");
  }
  return host;
}

// MARK: - Argument & return helpers

std::string requireString(jsi::Runtime &rt, const jsi::Value &val, const char *what) {
  if (!val.isString()) {
    throw jsi::JSError(rt, std::string("Expected string for ") + what);
  }
  return val.asString(rt).utf8(rt);
}

std::optional<std::string> optionalString(jsi::Runtime &rt, const jsi::Value &val, const char *what) {
  if (val.isNull() || val.isUndefined()) {
    return std::nullopt;
  }
  return requireString(rt, val, what);
}

bool requireBool(jsi::Runtime &rt, const jsi::Value &val, const char *what) {
  if (!val.isBool()) {
    throw jsi::JSError(rt, std::string("Expected boolean for ") + what);
  }
  return val.getBool();
}

double requireNumber(jsi::Runtime &rt, const jsi::Value &val, const char *what) {
  if (!val.isNumber()) {
    throw jsi::JSError(rt, std::string("Expected number for ") + what);
  }
  return val.getNumber();
}

int64_t requireInt64(jsi::Runtime &rt, const jsi::Value &val, const char *what) {
  if (!val.isBigInt()) {
    throw jsi::JSError(rt, std::string("Expected bigint for ") + what);
  }
  return val.asBigInt(rt).asInt64(rt);
}

uint64_t requireUint64(jsi::Runtime &rt, const jsi::Value &val, const char *what) {
  if (!val.isBigInt()) {
    throw jsi::JSError(rt, std::string("Expected bigint for ") + what);
  }
  return val.asBigInt(rt).asUint64(rt);
}

std::optional<std::vector<uint8_t>> optionalBytes(jsi::Runtime &rt, const jsi::Value &val) {
  if (val.isNull() || val.isUndefined()) {
    return std::nullopt;
  }
  if (!val.isObject()) {
    throw jsi::JSError(rt, "Expected Uint8Array or null");
  }
  auto obj = val.asObject(rt);
  if (obj.isArrayBuffer(rt)) {
    auto ab = obj.getArrayBuffer(rt);
    size_t len = ab.size(rt);
    std::vector<uint8_t> out(len);
    if (len > 0) {
      std::memcpy(out.data(), ab.data(rt), len);
    }
    return out;
  }
  auto bufVal = obj.getProperty(rt, "buffer");
  if (!bufVal.isObject() || !bufVal.asObject(rt).isArrayBuffer(rt)) {
    throw jsi::JSError(rt, "Expected Uint8Array or ArrayBuffer");
  }
  auto ab = bufVal.asObject(rt).getArrayBuffer(rt);
  size_t offset = static_cast<size_t>(obj.getProperty(rt, "byteOffset").asNumber());
  size_t length = static_cast<size_t>(obj.getProperty(rt, "byteLength").asNumber());
  if (offset + length > ab.size(rt)) {
    throw jsi::JSError(rt, "Uint8Array view exceeds underlying ArrayBuffer");
  }
  std::vector<uint8_t> out(length);
  if (length > 0) {
    std::memcpy(out.data(), ab.data(rt) + offset, length);
  }
  return out;
}

class VectorMutableBuffer final : public jsi::MutableBuffer {
public:
  explicit VectorMutableBuffer(std::vector<uint8_t> bytes) : bytes_(std::move(bytes)) {}
  size_t size() const override { return bytes_.size(); }
  uint8_t *data() override { return bytes_.data(); }

private:
  std::vector<uint8_t> bytes_;
};

jsi::Value makeUint8Array(jsi::Runtime &rt, std::vector<uint8_t> bytes) {
  auto buf = std::make_shared<VectorMutableBuffer>(std::move(bytes));
  jsi::ArrayBuffer ab(rt, buf);
  auto uint8Ctor = rt.global().getPropertyAsFunction(rt, "Uint8Array");
  return uint8Ctor.callAsConstructor(rt, std::move(ab));
}

std::vector<char> packStringArray(jsi::Runtime &rt, const jsi::Value &val) {
  if (!val.isObject() || !val.asObject(rt).isArray(rt)) {
    throw jsi::JSError(rt, "Expected array of strings");
  }
  auto arr = val.asObject(rt).asArray(rt);
  size_t count = arr.size(rt);
  std::vector<char> packed;
  for (size_t i = 0; i < count; i++) {
    std::string s = requireString(rt, arr.getValueAtIndex(rt, i), "string list item");
    if (s.find('\0') != std::string::npos) {
      throw jsi::JSError(rt, "Packed string lists cannot contain U+0000");
    }
    packed.insert(packed.end(), s.begin(), s.end());
    packed.push_back('\0');
  }
  return packed;
}

jsi::Array unpackStringList(jsi::Runtime &rt, const char *buf, size_t size, size_t count) {
  jsi::Array arr(rt, count);
  size_t offset = 0;
  for (size_t i = 0; i < count; i++) {
    if (offset > size) break;
    const char *start = buf + offset;
    size_t remaining = size - offset;
    const char *nul = static_cast<const char *>(std::memchr(start, '\0', remaining));
    size_t len = nul ? static_cast<size_t>(nul - start) : remaining;
    arr.setValueAtIndex(rt, i, jsi::String::createFromUtf8(rt, reinterpret_cast<const uint8_t *>(start), len));
    offset += len + (nul ? 1 : 0);
  }
  return arr;
}

// MARK: - Thread-safe callback context

struct RuntimeLifecycle {
  jsi::Runtime *rt;
  std::shared_ptr<CallInvoker> callInvoker;
  std::thread::id jsThreadId;
  std::atomic<bool> alive{true};
};

struct CallbackContext {
  std::shared_ptr<RuntimeLifecycle> lifecycle;
  std::shared_ptr<jsi::Function> jsFn;

  ~CallbackContext() {
    // Ensure jsi::Function is destroyed on the JS thread when runtime is still alive.
    if (jsFn && lifecycle && lifecycle->alive.load()) {
      auto fn = std::move(jsFn);
      auto lc = lifecycle;
      if (std::this_thread::get_id() == lc->jsThreadId) {
        fn.reset();
      } else {
        lc->callInvoker->invokeAsync([fn = std::move(fn), lc]() mutable {
          if (lc->alive.load()) {
            fn.reset();
          }
        });
      }
    }
  }
};

void releaseCallbackContext(void *rawCtx) {
  delete static_cast<CallbackContext *>(rawCtx);
}

void changeTrampoline(void *rawCtx, const swiftmmkv_change_batch *batch) {
  auto *ctx = static_cast<CallbackContext *>(rawCtx);
  if (!ctx || !batch || !ctx->lifecycle->alive.load()) return;

  // Copy batch keys synchronously before returning from C.
  std::vector<std::string> keys;
  keys.reserve(batch->key_count);
  for (size_t i = 0; i < batch->key_count; i++) {
    keys.emplace_back(batch->keys && batch->keys[i] ? batch->keys[i] : "");
  }
  bool isExternal = batch->is_external;

  auto lc = ctx->lifecycle;
  auto fn = ctx->jsFn;

  auto runOnJs = [lc, fn, keys = std::move(keys), isExternal]() {
    if (!lc->alive.load() || !fn) return;
    jsi::Runtime &rt = *lc->rt;
    try {
      jsi::Object obj(rt);
      jsi::Array arr(rt, keys.size());
      for (size_t i = 0; i < keys.size(); i++) {
        arr.setValueAtIndex(rt, i, jsi::String::createFromUtf8(rt, keys[i]));
      }
      obj.setProperty(rt, "keys", std::move(arr));
      obj.setProperty(rt, "isExternal", isExternal);
      fn->call(rt, std::move(obj));
    } catch (...) {
      // Never allow exceptions to cross the C boundary.
    }
  };

  if (std::this_thread::get_id() == lc->jsThreadId) {
    runOnJs();
  } else {
    lc->callInvoker->invokeAsync(std::move(runOnJs));
  }
}

void logTrampoline(
  void *rawCtx, swiftmmkv_log_level level, const char *text, const char *file,
  const char *functionName, int32_t line) {
  auto *ctx = static_cast<CallbackContext *>(rawCtx);
  if (!ctx || !ctx->lifecycle->alive.load()) return;

  std::string textCopy(text ? text : "");
  std::string fileCopy(file ? file : "");
  std::string fnCopy(functionName ? functionName : "");
  auto lc = ctx->lifecycle;
  auto fn = ctx->jsFn;

  auto runOnJs = [lc, fn, level, textCopy = std::move(textCopy), fileCopy = std::move(fileCopy),
                  fnCopy = std::move(fnCopy), line]() {
    if (!lc->alive.load() || !fn) return;
    jsi::Runtime &rt = *lc->rt;
    try {
      jsi::Object obj(rt);
      obj.setProperty(rt, "level", static_cast<double>(level));
      obj.setProperty(rt, "text", jsi::String::createFromUtf8(rt, textCopy));
      obj.setProperty(rt, "file", jsi::String::createFromUtf8(rt, fileCopy));
      obj.setProperty(rt, "functionName", jsi::String::createFromUtf8(rt, fnCopy));
      obj.setProperty(rt, "line", static_cast<double>(line));
      fn->call(rt, std::move(obj));
    } catch (...) {
    }
  };

  if (std::this_thread::get_id() == lc->jsThreadId) {
    runOnJs();
  } else {
    lc->callInvoker->invokeAsync(std::move(runOnJs));
  }
}

void integrityTrampoline(void *rawCtx, const char *id, swiftmmkv_integrity_failure_kind kind) {
  auto *ctx = static_cast<CallbackContext *>(rawCtx);
  if (!ctx || !ctx->lifecycle->alive.load()) return;

  std::string idCopy(id ? id : "");
  auto lc = ctx->lifecycle;
  auto fn = ctx->jsFn;

  auto runOnJs = [lc, fn, idCopy = std::move(idCopy), kind]() {
    if (!lc->alive.load() || !fn) return;
    jsi::Runtime &rt = *lc->rt;
    try {
      fn->call(rt, jsi::String::createFromUtf8(rt, idCopy), static_cast<double>(kind));
    } catch (...) {
    }
  };

  if (std::this_thread::get_id() == lc->jsThreadId) {
    runOnJs();
  } else {
    lc->callInvoker->invokeAsync(std::move(runOnJs));
  }
}

// MARK: - Main JSI HostObject exposing every function in swiftmmkv.h

class SwiftMMKVHostObject final : public jsi::HostObject {
public:
  SwiftMMKVHostObject(jsi::Runtime &rt, std::shared_ptr<CallInvoker> callInvoker)
    : lifecycle_(std::make_shared<RuntimeLifecycle>()) {
    lifecycle_->rt = &rt;
    lifecycle_->callInvoker = std::move(callInvoker);
    lifecycle_->jsThreadId = std::this_thread::get_id();
    registerAllMethods();
  }

  ~SwiftMMKVHostObject() override {
    lifecycle_->alive.store(false);
    std::lock_guard<std::mutex> lock(subsMutex_);
    for (auto &weakSub : activeSubs_) {
      if (auto sub = weakSub.lock()) {
        if (auto *ptr = sub->ptr()) {
          sub->clear();
          swiftmmkv_subscription_cancel(ptr);
        }
      }
    }
    if (ownsLogHandler_) {
      swiftmmkv_log_set_handler(nullptr, nullptr, nullptr);
      ownsLogHandler_ = false;
    }
  }

  jsi::Value get(jsi::Runtime &rt, const jsi::PropNameID &name) override {
    auto key = name.utf8(rt);
    auto it = methods_.find(key);
    if (it == methods_.end()) {
      return jsi::Value::undefined();
    }
    return jsi::Function::createFromHostFunction(rt, name, it->second.paramCount, it->second.fn);
  }

  std::vector<jsi::PropNameID> getPropertyNames(jsi::Runtime &rt) override {
    std::vector<jsi::PropNameID> names;
    names.reserve(methods_.size());
    for (const auto &kv : methods_) {
      names.push_back(jsi::PropNameID::forUtf8(rt, kv.first));
    }
    return names;
  }

private:
  struct MethodEntry {
    unsigned int paramCount;
    jsi::HostFunctionType fn;
  };

  void add(const char *name, unsigned int paramCount, jsi::HostFunctionType fn) {
    methods_.emplace(name, MethodEntry{paramCount, std::move(fn)});
  }

  jsi::Value wrapSub(jsi::Runtime &rt, swiftmmkv_subscription *sub) {
    auto host = std::make_shared<SubscriptionHandleHost>(sub);
    {
      std::lock_guard<std::mutex> lock(subsMutex_);
      activeSubs_.push_back(host);
    }
    return jsi::Object::createFromHostObject(rt, std::move(host));
  }

  CallbackContext *makeCallbackContext(jsi::Runtime &rt, const jsi::Value &fnVal) {
    if (!fnVal.isObject() || !fnVal.asObject(rt).isFunction(rt)) {
      throw jsi::JSError(rt, "Expected a callback function");
    }
    auto *ctx = new CallbackContext();
    ctx->lifecycle = lifecycle_;
    ctx->jsFn = std::make_shared<jsi::Function>(fnVal.asObject(rt).asFunction(rt));
    return ctx;
  }

  void registerAllMethods() {
    // Version & status
    add("swiftmmkv_abi_version", 0, [](jsi::Runtime &, const jsi::Value &, const jsi::Value *, size_t) {
      return jsi::Value(static_cast<double>(swiftmmkv_abi_version()));
    });

    add("swiftmmkv_status_message", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "status required");
      const char *msg = swiftmmkv_status_message(static_cast<swiftmmkv_status>(requireNumber(rt, args[0], "status")));
      return jsi::String::createFromUtf8(rt, msg ? msg : "");
    });

    // Expiry
    add("swiftmmkv_expiry_never", 0, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *, size_t) {
      return jsi::BigInt::fromUint64(rt, swiftmmkv_expiry_never());
    });

    add("swiftmmkv_expiry_after", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "seconds required");
      return jsi::BigInt::fromUint64(rt, swiftmmkv_expiry_after(requireNumber(rt, args[0], "seconds")));
    });

    add("swiftmmkv_expiry_at", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "secondsSince1970 required");
      return jsi::BigInt::fromUint64(rt, swiftmmkv_expiry_at(requireNumber(rt, args[0], "secondsSince1970")));
    });

    // Configuration
    add("swiftmmkv_configuration_create", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "directory and mode required");
      auto dir = requireString(rt, args[0], "directory");
      auto mode = static_cast<swiftmmkv_mode>(requireNumber(rt, args[1], "mode"));
      auto *cfg = swiftmmkv_configuration_create(dir.c_str(), mode);
      return jsi::Object::createFromHostObject(rt, std::make_shared<ConfigHandleHost>(cfg));
    });

    add("swiftmmkv_configuration_create_temporary", 0, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *, size_t) {
      auto *cfg = swiftmmkv_configuration_create_temporary();
      return jsi::Object::createFromHostObject(rt, std::make_shared<ConfigHandleHost>(cfg));
    });

    add("swiftmmkv_configuration_destroy", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) return jsi::Value::undefined();
      auto host = unwrapHandle<ConfigHandleHost>(rt, args[0], true, "configuration");
      if (host && host->ptr()) {
        auto *ptr = host->ptr();
        host->clear();
        swiftmmkv_configuration_destroy(ptr);
      }
      return jsi::Value::undefined();
    });

    add("swiftmmkv_configuration_set_id", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "config and id required");
      auto cfg = unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration");
      auto id = requireString(rt, args[1], "id");
      swiftmmkv_configuration_set_id(cfg->ptr(), id.c_str());
      return jsi::Value::undefined();
    });

    add("swiftmmkv_configuration_set_directory", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "config and directory required");
      auto cfg = unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration");
      auto dir = requireString(rt, args[1], "directory");
      swiftmmkv_configuration_set_directory(cfg->ptr(), dir.c_str());
      return jsi::Value::undefined();
    });

    add("swiftmmkv_configuration_directory", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "config required");
      auto cfg = unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration");
      char stackBuf[256];
      size_t outLen = 0;
      swiftmmkv_configuration_directory(cfg->ptr(), stackBuf, sizeof(stackBuf), &outLen);
      if (outLen < sizeof(stackBuf)) {
        return jsi::String::createFromUtf8(rt, reinterpret_cast<const uint8_t *>(stackBuf), outLen);
      }
      for (int attempt = 0; attempt < 16; attempt++) {
        std::vector<char> buf(outLen + 1);
        size_t actual = 0;
        swiftmmkv_configuration_directory(cfg->ptr(), buf.data(), buf.size(), &actual);
        if (actual < buf.size()) {
          return jsi::String::createFromUtf8(rt, reinterpret_cast<const uint8_t *>(buf.data()), actual);
        }
        outLen = actual;
      }
      throw jsi::JSError(rt, "Failed to read configuration directory after retries");
    });

    add("swiftmmkv_configuration_set_mode", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "config and mode required");
      auto cfg = unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration");
      swiftmmkv_configuration_set_mode(cfg->ptr(), static_cast<swiftmmkv_mode>(requireNumber(rt, args[1], "mode")));
      return jsi::Value::undefined();
    });

    add("swiftmmkv_configuration_set_read_only", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "config and readOnly required");
      auto cfg = unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration");
      swiftmmkv_configuration_set_read_only(cfg->ptr(), requireBool(rt, args[1], "readOnly"));
      return jsi::Value::undefined();
    });

    add("swiftmmkv_configuration_set_encryption", 3, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 3) throw jsi::JSError(rt, "config, encryption, key required");
      auto cfg = unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration");
      auto enc = static_cast<swiftmmkv_encryption>(requireNumber(rt, args[1], "encryption"));
      auto key = optionalBytes(rt, args[2]);
      swiftmmkv_configuration_set_encryption(
        cfg->ptr(), enc, key ? key->data() : nullptr, key ? key->size() : 0);
      return jsi::Value::undefined();
    });

    add("swiftmmkv_configuration_set_expected_capacity", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "config and bytes required");
      auto cfg = unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration");
      swiftmmkv_configuration_set_expected_capacity(
        cfg->ptr(), static_cast<size_t>(requireNumber(rt, args[1], "bytes")));
      return jsi::Value::undefined();
    });

    add("swiftmmkv_configuration_set_recovery", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "config and recovery required");
      auto cfg = unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration");
      swiftmmkv_configuration_set_recovery(
        cfg->ptr(), static_cast<swiftmmkv_recovery>(requireNumber(rt, args[1], "recovery")));
      return jsi::Value::undefined();
    });

    add("swiftmmkv_configuration_set_file_protection", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "config and protection required");
      auto cfg = unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration");
      swiftmmkv_configuration_set_file_protection(
        cfg->ptr(),
        static_cast<swiftmmkv_file_protection>(requireNumber(rt, args[1], "protection")));
      return jsi::Value::undefined();
    });

    add("swiftmmkv_configuration_set_compare_before_set", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "config and enabled required");
      auto cfg = unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration");
      swiftmmkv_configuration_set_compare_before_set(cfg->ptr(), requireBool(rt, args[1], "enabled"));
      return jsi::Value::undefined();
    });

    add("swiftmmkv_configuration_set_item_size_limit", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "config and bytes required");
      auto cfg = unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration");
      swiftmmkv_configuration_set_item_size_limit(
        cfg->ptr(), static_cast<size_t>(requireNumber(rt, args[1], "bytes")));
      return jsi::Value::undefined();
    });

    add("swiftmmkv_configuration_set_default_expiry", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "config and expiry required");
      auto cfg = unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration");
      swiftmmkv_configuration_set_default_expiry(cfg->ptr(), requireUint64(rt, args[1], "expiry"));
      return jsi::Value::undefined();
    });

    // Stores
    add("swiftmmkv_store_open", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "config required");
      auto cfg = unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration");
      swiftmmkv_store *store = nullptr;
      swiftmmkv_status status = swiftmmkv_store_open(cfg->ptr(), &store);
      jsi::Object res(rt);
      res.setProperty(rt, "status", static_cast<double>(status));
      if (status == SWIFTMMKV_OK && store != nullptr) {
        res.setProperty(rt, "store", jsi::Object::createFromHostObject(rt, std::make_shared<StoreHandleHost>(store)));
      } else {
        res.setProperty(rt, "store", jsi::Value::null());
      }
      return res;
    });

    add("swiftmmkv_store_destroy", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) return jsi::Value::undefined();
      auto host = unwrapHandle<StoreHandleHost>(rt, args[0], true, "store");
      if (host && host->ptr()) {
        auto *ptr = host->ptr();
        host->clear();
        swiftmmkv_store_destroy(ptr);
      }
      return jsi::Value::undefined();
    });

    // Writes
    add("swiftmmkv_store_set_bool", 4, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 4) throw jsi::JSError(rt, "4 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      bool val = requireBool(rt, args[2], "value");
      uint64_t exp = requireUint64(rt, args[3], "expiry");
      return jsi::Value(swiftmmkv_store_set_bool(s->ptr(), key.c_str(), val, exp));
    });

    add("swiftmmkv_store_set_int32", 4, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 4) throw jsi::JSError(rt, "4 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      int32_t val = static_cast<int32_t>(requireNumber(rt, args[2], "value"));
      uint64_t exp = requireUint64(rt, args[3], "expiry");
      return jsi::Value(swiftmmkv_store_set_int32(s->ptr(), key.c_str(), val, exp));
    });

    add("swiftmmkv_store_set_uint32", 4, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 4) throw jsi::JSError(rt, "4 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      uint32_t val = static_cast<uint32_t>(requireNumber(rt, args[2], "value"));
      uint64_t exp = requireUint64(rt, args[3], "expiry");
      return jsi::Value(swiftmmkv_store_set_uint32(s->ptr(), key.c_str(), val, exp));
    });

    add("swiftmmkv_store_set_int64", 4, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 4) throw jsi::JSError(rt, "4 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      int64_t val = requireInt64(rt, args[2], "value");
      uint64_t exp = requireUint64(rt, args[3], "expiry");
      return jsi::Value(swiftmmkv_store_set_int64(s->ptr(), key.c_str(), val, exp));
    });

    add("swiftmmkv_store_set_uint64", 4, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 4) throw jsi::JSError(rt, "4 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      uint64_t val = requireUint64(rt, args[2], "value");
      uint64_t exp = requireUint64(rt, args[3], "expiry");
      return jsi::Value(swiftmmkv_store_set_uint64(s->ptr(), key.c_str(), val, exp));
    });

    add("swiftmmkv_store_set_float", 4, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 4) throw jsi::JSError(rt, "4 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      float val = static_cast<float>(requireNumber(rt, args[2], "value"));
      uint64_t exp = requireUint64(rt, args[3], "expiry");
      return jsi::Value(swiftmmkv_store_set_float(s->ptr(), key.c_str(), val, exp));
    });

    add("swiftmmkv_store_set_double", 4, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 4) throw jsi::JSError(rt, "4 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      double val = requireNumber(rt, args[2], "value");
      uint64_t exp = requireUint64(rt, args[3], "expiry");
      return jsi::Value(swiftmmkv_store_set_double(s->ptr(), key.c_str(), val, exp));
    });

    add("swiftmmkv_store_set_string", 4, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 4) throw jsi::JSError(rt, "4 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      auto val = requireString(rt, args[2], "value");
      uint64_t exp = requireUint64(rt, args[3], "expiry");
      return jsi::Value(swiftmmkv_store_set_string(s->ptr(), key.c_str(), val.c_str(), exp));
    });

    add("swiftmmkv_store_set_bytes", 4, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 4) throw jsi::JSError(rt, "4 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      auto bytes = optionalBytes(rt, args[2]);
      uint64_t exp = requireUint64(rt, args[3], "expiry");
      return jsi::Value(swiftmmkv_store_set_bytes(
        s->ptr(), key.c_str(), bytes ? bytes->data() : nullptr, bytes ? bytes->size() : 0, exp));
    });

    add("swiftmmkv_store_set_strings", 4, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 4) throw jsi::JSError(rt, "4 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      auto packed = packStringArray(rt, args[2]);
      uint64_t exp = requireUint64(rt, args[3], "expiry");
      return jsi::Value(swiftmmkv_store_set_strings(
        s->ptr(), key.c_str(), packed.empty() ? nullptr : packed.data(), packed.size(), exp));
    });

    // Reads
    add("swiftmmkv_store_get_bool", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      bool out = false;
      if (!swiftmmkv_store_get_bool(s->ptr(), key.c_str(), &out)) return jsi::Value::undefined();
      return jsi::Value(out);
    });

    add("swiftmmkv_store_get_int32", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      int32_t out = 0;
      if (!swiftmmkv_store_get_int32(s->ptr(), key.c_str(), &out)) return jsi::Value::undefined();
      return jsi::Value(static_cast<double>(out));
    });

    add("swiftmmkv_store_get_uint32", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      uint32_t out = 0;
      if (!swiftmmkv_store_get_uint32(s->ptr(), key.c_str(), &out)) return jsi::Value::undefined();
      return jsi::Value(static_cast<double>(out));
    });

    add("swiftmmkv_store_get_int64", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) -> jsi::Value {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      int64_t out = 0;
      if (!swiftmmkv_store_get_int64(s->ptr(), key.c_str(), &out)) return jsi::Value::undefined();
      return jsi::Value(rt, jsi::BigInt::fromInt64(rt, out));
    });

    add("swiftmmkv_store_get_uint64", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) -> jsi::Value {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      uint64_t out = 0;
      if (!swiftmmkv_store_get_uint64(s->ptr(), key.c_str(), &out)) return jsi::Value::undefined();
      return jsi::Value(rt, jsi::BigInt::fromUint64(rt, out));
    });

    add("swiftmmkv_store_get_float", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      float out = 0;
      if (!swiftmmkv_store_get_float(s->ptr(), key.c_str(), &out)) return jsi::Value::undefined();
      return jsi::Value(static_cast<double>(out));
    });

    add("swiftmmkv_store_get_double", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      double out = 0;
      if (!swiftmmkv_store_get_double(s->ptr(), key.c_str(), &out)) return jsi::Value::undefined();
      return jsi::Value(out);
    });

    add("swiftmmkv_store_value_size", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      size_t out = 0;
      if (!swiftmmkv_store_value_size(s->ptr(), key.c_str(), &out)) return jsi::Value::undefined();
      return jsi::Value(static_cast<double>(out));
    });

    add("swiftmmkv_store_get_string", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      char stackBuf[256];
      size_t outLen = 0;
      if (!swiftmmkv_store_get_string(s->ptr(), key.c_str(), stackBuf, sizeof(stackBuf), &outLen)) {
        return jsi::Value::undefined();
      }
      if (outLen < sizeof(stackBuf)) {
        return jsi::Value(jsi::String::createFromUtf8(rt, reinterpret_cast<const uint8_t *>(stackBuf), outLen));
      }
      for (int attempt = 0; attempt < 16; attempt++) {
        std::vector<char> buf(outLen + 1);
        size_t actual = 0;
        if (!swiftmmkv_store_get_string(s->ptr(), key.c_str(), buf.data(), buf.size(), &actual)) {
          return jsi::Value::undefined();
        }
        if (actual < buf.size()) {
          return jsi::Value(jsi::String::createFromUtf8(rt, reinterpret_cast<const uint8_t *>(buf.data()), actual));
        }
        outLen = actual;
      }
      throw jsi::JSError(rt, "String value kept growing across retries");
    });

    add("swiftmmkv_store_get_bytes", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      uint8_t stackBuf[256];
      size_t outCount = 0;
      if (!swiftmmkv_store_get_bytes(s->ptr(), key.c_str(), stackBuf, sizeof(stackBuf), &outCount)) {
        return jsi::Value::undefined();
      }
      if (outCount <= sizeof(stackBuf)) {
        return makeUint8Array(rt, std::vector<uint8_t>(stackBuf, stackBuf + outCount));
      }
      for (int attempt = 0; attempt < 16; attempt++) {
        std::vector<uint8_t> buf(outCount);
        size_t actual = 0;
        if (!swiftmmkv_store_get_bytes(s->ptr(), key.c_str(), buf.data(), buf.size(), &actual)) {
          return jsi::Value::undefined();
        }
        if (actual <= buf.size()) {
          buf.resize(actual);
          return makeUint8Array(rt, std::move(buf));
        }
        outCount = actual;
      }
      throw jsi::JSError(rt, "Byte value kept growing across retries");
    });

    add("swiftmmkv_store_get_strings", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      char stackBuf[512];
      size_t outSize = 0, outCount = 0;
      if (!swiftmmkv_store_get_strings(s->ptr(), key.c_str(), stackBuf, sizeof(stackBuf), &outSize, &outCount)) {
        return jsi::Value::undefined();
      }
      if (outSize <= sizeof(stackBuf)) {
        return jsi::Value(unpackStringList(rt, stackBuf, outSize, outCount));
      }
      for (int attempt = 0; attempt < 16; attempt++) {
        std::vector<char> buf(outSize);
        size_t actualSize = 0, actualCount = 0;
        if (!swiftmmkv_store_get_strings(
              s->ptr(), key.c_str(), buf.data(), buf.size(), &actualSize, &actualCount)) {
          return jsi::Value::undefined();
        }
        if (actualSize <= buf.size()) {
          return jsi::Value(unpackStringList(rt, buf.data(), actualSize, actualCount));
        }
        outSize = actualSize;
      }
      throw jsi::JSError(rt, "String list kept growing across retries");
    });

    // Keys & removal
    add("swiftmmkv_store_contains", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      return jsi::Value(swiftmmkv_store_contains(s->ptr(), key.c_str()));
    });

    add("swiftmmkv_store_count", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "store required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      return jsi::Value(static_cast<double>(swiftmmkv_store_count(s->ptr())));
    });

    add("swiftmmkv_store_keys", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "store required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      char stackBuf[512];
      size_t outSize = 0, outCount = 0;
      swiftmmkv_store_keys(s->ptr(), stackBuf, sizeof(stackBuf), &outSize, &outCount);
      if (outSize <= sizeof(stackBuf)) {
        return jsi::Value(unpackStringList(rt, stackBuf, outSize, outCount));
      }
      for (int attempt = 0; attempt < 16; attempt++) {
        std::vector<char> buf(outSize);
        size_t actualSize = 0, actualCount = 0;
        swiftmmkv_store_keys(s->ptr(), buf.data(), buf.size(), &actualSize, &actualCount);
        if (actualSize <= buf.size()) {
          return jsi::Value(unpackStringList(rt, buf.data(), actualSize, actualCount));
        }
        outSize = actualSize;
      }
      throw jsi::JSError(rt, "Key list kept growing across retries");
    });

    add("swiftmmkv_store_keys_under", 3, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 3) throw jsi::JSError(rt, "3 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto prefix = requireString(rt, args[1], "prefix");
      auto sep = optionalString(rt, args[2], "separator");
      char stackBuf[512];
      size_t outSize = 0, outCount = 0;
      swiftmmkv_store_keys_under(
        s->ptr(), prefix.c_str(), sep ? sep->c_str() : nullptr, stackBuf, sizeof(stackBuf),
        &outSize, &outCount);
      if (outSize <= sizeof(stackBuf)) {
        return jsi::Value(unpackStringList(rt, stackBuf, outSize, outCount));
      }
      for (int attempt = 0; attempt < 16; attempt++) {
        std::vector<char> buf(outSize);
        size_t actualSize = 0, actualCount = 0;
        swiftmmkv_store_keys_under(
          s->ptr(), prefix.c_str(), sep ? sep->c_str() : nullptr, buf.data(), buf.size(),
          &actualSize, &actualCount);
        if (actualSize <= buf.size()) {
          return jsi::Value(unpackStringList(rt, buf.data(), actualSize, actualCount));
        }
        outSize = actualSize;
      }
      throw jsi::JSError(rt, "Key list under prefix kept growing across retries");
    });

    add("swiftmmkv_store_remove", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      return jsi::Value(swiftmmkv_store_remove(s->ptr(), key.c_str()));
    });

    add("swiftmmkv_store_remove_many", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto packed = packStringArray(rt, args[1]);
      swiftmmkv_store_remove_many(s->ptr(), packed.empty() ? nullptr : packed.data(), packed.size());
      return jsi::Value::undefined();
    });

    add("swiftmmkv_store_remove_under", 3, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 3) throw jsi::JSError(rt, "3 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto prefix = requireString(rt, args[1], "prefix");
      auto sep = optionalString(rt, args[2], "separator");
      swiftmmkv_store_remove_under(s->ptr(), prefix.c_str(), sep ? sep->c_str() : nullptr);
      return jsi::Value::undefined();
    });

    add("swiftmmkv_store_remove_all", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      swiftmmkv_store_remove_all(s->ptr(), requireBool(rt, args[1], "keepingCapacity"));
      return jsi::Value::undefined();
    });

    add("swiftmmkv_store_import_all", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto dst = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto src = unwrapHandle<StoreHandleHost>(rt, args[1], false, "store");
      return jsi::Value(static_cast<double>(swiftmmkv_store_import_all(dst->ptr(), src->ptr())));
    });

    // Exclusive access
    add("swiftmmkv_store_with_exclusive_lock", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      if (!args[1].isObject() || !args[1].asObject(rt).isFunction(rt)) {
        throw jsi::JSError(rt, "Expected callback function");
      }
      auto body = args[1].asObject(rt).asFunction(rt);
      struct LockState {
        jsi::Runtime *rt;
        const jsi::Value *storeVal;
        jsi::Function *body;
        std::exception_ptr error;
      } st{&rt, &args[0], &body, nullptr};

      swiftmmkv_store_with_exclusive_lock(
        s->ptr(),
        &st,
        [](void *ctx, swiftmmkv_store *) {
          auto *state = static_cast<LockState *>(ctx);
          try {
            state->body->call(*state->rt, *state->storeVal);
          } catch (...) {
            state->error = std::current_exception();
          }
        });
      if (st.error) {
        std::rethrow_exception(st.error);
      }
      return jsi::Value::undefined();
    });

    add("swiftmmkv_store_lock_exclusive", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "store required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      return jsi::Value(swiftmmkv_store_lock_exclusive(s->ptr()));
    });

    add("swiftmmkv_store_unlock_exclusive", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "store required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      return jsi::Value(swiftmmkv_store_unlock_exclusive(s->ptr()));
    });

    // Changes
    add("swiftmmkv_subscription_cancel", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) return jsi::Value::undefined();
      auto host = unwrapHandle<SubscriptionHandleHost>(rt, args[0], true, "subscription");
      if (host && host->ptr()) {
        auto *ptr = host->ptr();
        host->clear();
        swiftmmkv_subscription_cancel(ptr);
      }
      return jsi::Value::undefined();
    });

    add("swiftmmkv_store_subscribe", 2, [this](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto *ctx = makeCallbackContext(rt, args[1]);
      auto *sub = swiftmmkv_store_subscribe(s->ptr(), ctx, changeTrampoline, releaseCallbackContext);
      return wrapSub(rt, sub);
    });

    add("swiftmmkv_store_subscribe_key", 3, [this](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 3) throw jsi::JSError(rt, "3 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      auto *ctx = makeCallbackContext(rt, args[2]);
      auto *sub = swiftmmkv_store_subscribe_key(
        s->ptr(), key.c_str(), ctx, changeTrampoline, releaseCallbackContext);
      return wrapSub(rt, sub);
    });

    add("swiftmmkv_store_subscribe_under", 4, [this](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 4) throw jsi::JSError(rt, "4 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto prefix = requireString(rt, args[1], "prefix");
      auto sep = optionalString(rt, args[2], "separator");
      auto *ctx = makeCallbackContext(rt, args[3]);
      auto *sub = swiftmmkv_store_subscribe_under(
        s->ptr(), prefix.c_str(), sep ? sep->c_str() : nullptr, ctx, changeTrampoline,
        releaseCallbackContext);
      return wrapSub(rt, sub);
    });

    add("swiftmmkv_store_check_for_external_changes", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "store required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      swiftmmkv_store_check_for_external_changes(s->ptr());
      return jsi::Value::undefined();
    });

    // Suspension & closing
    add("swiftmmkv_store_is_suspended", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "store required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      return jsi::Value(swiftmmkv_store_is_suspended(s->ptr()));
    });

    add("swiftmmkv_store_suspend", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "store required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      swiftmmkv_store_suspend(s->ptr());
      return jsi::Value::undefined();
    });

    add("swiftmmkv_store_resume", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "store required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      swiftmmkv_store_resume(s->ptr());
      return jsi::Value::undefined();
    });

    add("swiftmmkv_store_is_closed", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "store required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      return jsi::Value(swiftmmkv_store_is_closed(s->ptr()));
    });

    add("swiftmmkv_store_close", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "store required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      swiftmmkv_store_close(s->ptr());
      return jsi::Value::undefined();
    });

    // Maintenance & backup
    add("swiftmmkv_store_byte_size", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "store required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      return jsi::Value(static_cast<double>(swiftmmkv_store_byte_size(s->ptr())));
    });

    add("swiftmmkv_store_used_byte_size", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "store required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      return jsi::Value(static_cast<double>(swiftmmkv_store_used_byte_size(s->ptr())));
    });

    add("swiftmmkv_store_trim", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "store required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      swiftmmkv_store_trim(s->ptr());
      return jsi::Value::undefined();
    });

    add("swiftmmkv_store_release_memory", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "store required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      swiftmmkv_store_release_memory(s->ptr());
      return jsi::Value::undefined();
    });

    add("swiftmmkv_store_sync", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "store required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      swiftmmkv_store_sync(s->ptr());
      return jsi::Value::undefined();
    });

    add("swiftmmkv_store_is_expiry_enabled", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "store required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      return jsi::Value(swiftmmkv_store_is_expiry_enabled(s->ptr()));
    });

    add("swiftmmkv_store_disable_expiry", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "store required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      return jsi::Value(static_cast<double>(swiftmmkv_store_disable_expiry(s->ptr())));
    });

    add("swiftmmkv_store_rekey", 3, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 3) throw jsi::JSError(rt, "3 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto enc = static_cast<swiftmmkv_encryption>(requireNumber(rt, args[1], "encryption"));
      auto key = optionalBytes(rt, args[2]);
      return jsi::Value(static_cast<double>(swiftmmkv_store_rekey(
        s->ptr(), enc, key ? key->data() : nullptr, key ? key->size() : 0)));
    });

    add("swiftmmkv_store_back_up", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto backup = requireString(rt, args[1], "backup");
      return jsi::Value(static_cast<double>(swiftmmkv_store_back_up(s->ptr(), backup.c_str())));
    });

    add("swiftmmkv_store_restore", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto backup = requireString(rt, args[1], "backup");
      bool restored = false;
      swiftmmkv_status st = swiftmmkv_store_restore(s->ptr(), backup.c_str(), &restored);
      jsi::Object res(rt);
      res.setProperty(rt, "status", static_cast<double>(st));
      res.setProperty(rt, "restored", restored);
      return res;
    });

    // Directories
    add("swiftmmkv_directory_contains_store", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto dir = requireString(rt, args[0], "directory");
      auto id = requireString(rt, args[1], "id");
      return jsi::Value(swiftmmkv_directory_contains_store(dir.c_str(), id.c_str()));
    });

    add("swiftmmkv_directory_is_store_valid", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto dir = requireString(rt, args[0], "directory");
      auto id = requireString(rt, args[1], "id");
      return jsi::Value(swiftmmkv_directory_is_store_valid(dir.c_str(), id.c_str()));
    });

    add("swiftmmkv_directory_remove_store", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto dir = requireString(rt, args[0], "directory");
      auto id = requireString(rt, args[1], "id");
      bool removed = false;
      swiftmmkv_status st = swiftmmkv_directory_remove_store(dir.c_str(), id.c_str(), &removed);
      jsi::Object res(rt);
      res.setProperty(rt, "status", static_cast<double>(st));
      res.setProperty(rt, "removed", removed);
      return res;
    });

    add("swiftmmkv_directory_remove_all_stores", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "directory required");
      auto dir = requireString(rt, args[0], "directory");
      size_t removedCount = 0;
      swiftmmkv_status st = swiftmmkv_directory_remove_all_stores(dir.c_str(), &removedCount);
      jsi::Object res(rt);
      res.setProperty(rt, "status", static_cast<double>(st));
      res.setProperty(rt, "count", static_cast<double>(removedCount));
      return res;
    });

    add("swiftmmkv_directory_back_up_store", 3, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 3) throw jsi::JSError(rt, "3 arguments required");
      auto dir = requireString(rt, args[0], "directory");
      auto id = requireString(rt, args[1], "id");
      auto backup = requireString(rt, args[2], "backup");
      bool backedUp = false;
      swiftmmkv_status st =
        swiftmmkv_directory_back_up_store(dir.c_str(), id.c_str(), backup.c_str(), &backedUp);
      jsi::Object res(rt);
      res.setProperty(rt, "status", static_cast<double>(st));
      res.setProperty(rt, "backedUp", backedUp);
      return res;
    });

    add("swiftmmkv_directory_back_up_all_stores", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto dir = requireString(rt, args[0], "directory");
      auto backup = requireString(rt, args[1], "backup");
      size_t cnt = 0;
      swiftmmkv_status st = swiftmmkv_directory_back_up_all_stores(dir.c_str(), backup.c_str(), &cnt);
      jsi::Object res(rt);
      res.setProperty(rt, "status", static_cast<double>(st));
      res.setProperty(rt, "count", static_cast<double>(cnt));
      return res;
    });

    add("swiftmmkv_directory_restore_store", 3, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 3) throw jsi::JSError(rt, "3 arguments required");
      auto dir = requireString(rt, args[0], "directory");
      auto id = requireString(rt, args[1], "id");
      auto backup = requireString(rt, args[2], "backup");
      bool restored = false;
      swiftmmkv_status st =
        swiftmmkv_directory_restore_store(dir.c_str(), id.c_str(), backup.c_str(), &restored);
      jsi::Object res(rt);
      res.setProperty(rt, "status", static_cast<double>(st));
      res.setProperty(rt, "restored", restored);
      return res;
    });

    add("swiftmmkv_directory_restore_all_stores", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 2) throw jsi::JSError(rt, "2 arguments required");
      auto dir = requireString(rt, args[0], "directory");
      auto backup = requireString(rt, args[1], "backup");
      size_t cnt = 0;
      swiftmmkv_status st = swiftmmkv_directory_restore_all_stores(dir.c_str(), backup.c_str(), &cnt);
      jsi::Object res(rt);
      res.setProperty(rt, "status", static_cast<double>(st));
      res.setProperty(rt, "count", static_cast<double>(cnt));
      return res;
    });

    // Logging & integrity failures
    add("swiftmmkv_log_minimum_level", 0, [](jsi::Runtime &, const jsi::Value &, const jsi::Value *, size_t) {
      return jsi::Value(static_cast<double>(swiftmmkv_log_minimum_level()));
    });

    add("swiftmmkv_log_set_minimum_level", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "level required");
      swiftmmkv_log_set_minimum_level(
        static_cast<swiftmmkv_log_level>(requireNumber(rt, args[0], "level")));
      return jsi::Value::undefined();
    });

    add("swiftmmkv_log_set_handler", 1, [this](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1 || args[0].isNull() || args[0].isUndefined()) {
        swiftmmkv_log_set_handler(nullptr, nullptr, nullptr);
        ownsLogHandler_ = false;
        return jsi::Value::undefined();
      }
      auto *ctx = makeCallbackContext(rt, args[0]);
      ownsLogHandler_ = true;
      swiftmmkv_log_set_handler(ctx, logTrampoline, releaseCallbackContext);
      return jsi::Value::undefined();
    });

    add("swiftmmkv_subscribe_to_integrity_failures", 1, [this](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) throw jsi::JSError(rt, "callback required");
      auto *ctx = makeCallbackContext(rt, args[0]);
      auto *sub =
        swiftmmkv_subscribe_to_integrity_failures(ctx, integrityTrampoline, releaseCallbackContext);
      return wrapSub(rt, sub);
    });
  }

  std::shared_ptr<RuntimeLifecycle> lifecycle_;
  std::unordered_map<std::string, MethodEntry> methods_;
  std::mutex subsMutex_;
  std::vector<std::weak_ptr<SubscriptionHandleHost>> activeSubs_;
  bool ownsLogHandler_ = false;
};

} // namespace

void installSwiftMMKVBindings(
  jsi::Runtime &runtime, std::shared_ptr<CallInvoker> callInvoker) {
  uint32_t actualAbi = swiftmmkv_abi_version();
  if (actualAbi != SWIFTMMKV_ABI_VERSION) {
    throw jsi::JSError(
      runtime,
      "SwiftMMKV ABI version mismatch: expected " + std::to_string(SWIFTMMKV_ABI_VERSION) +
        ", got " + std::to_string(actualAbi));
  }
  auto host = std::make_shared<SwiftMMKVHostObject>(runtime, std::move(callInvoker));
  runtime.global().setProperty(
    runtime, "__SwiftMMKVRaw", jsi::Object::createFromHostObject(runtime, std::move(host)));
}

} // namespace swiftmmkv::rn
