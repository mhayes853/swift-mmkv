#include "SwiftMMKVHostObject.h"

#include <atomic>
#include <cstdint>
#include <cstring>
#include <exception>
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

template <typename PtrT>
class HandleHost final : public jsi::HostObject {
public:
  explicit HandleHost(PtrT *ptr) : ptr_(ptr) {}
  PtrT *ptr() const { return ptr_; }
  void clear() { ptr_ = nullptr; }

private:
  PtrT *ptr_;
};

using ConfigHandleHost = HandleHost<swiftmmkv_configuration>;
using StoreHandleHost = HandleHost<swiftmmkv_store>;
using SubscriptionHandleHost = HandleHost<swiftmmkv_subscription>;

template <typename HostT>
std::shared_ptr<HostT> unwrapHandle(
  jsi::Runtime &rt, const jsi::Value &val, bool allowNull, const char *name) {
  if (val.isNull() || val.isUndefined()) {
    if (allowNull) return nullptr;
    throw jsi::JSError(rt, std::string("Expected non-null ") + name);
  }
  if (!val.isObject() || !val.asObject(rt).isHostObject<HostT>(rt)) {
    throw jsi::JSError(rt, std::string("Invalid ") + name + " handle");
  }
  auto host = val.asObject(rt).getHostObject<HostT>(rt);
  if (!allowNull && host->ptr() == nullptr) {
    throw jsi::JSError(rt, std::string(name) + " handle has already been destroyed");
  }
  return host;
}

// MARK: - Argument & value helpers

void requireArgs(jsi::Runtime &rt, size_t count, size_t needed) {
  if (count < needed) {
    throw jsi::JSError(rt, "Expected at least " + std::to_string(needed) + " argument(s)");
  }
}

std::string requireString(jsi::Runtime &rt, const jsi::Value &val, const char *what) {
  if (!val.isString()) throw jsi::JSError(rt, std::string("Expected string for ") + what);
  return val.asString(rt).utf8(rt);
}

std::optional<std::string> optionalString(jsi::Runtime &rt, const jsi::Value &val, const char *what) {
  return (val.isNull() || val.isUndefined()) ? std::nullopt : std::optional<std::string>(requireString(rt, val, what));
}

bool requireBool(jsi::Runtime &rt, const jsi::Value &val, const char *what) {
  if (!val.isBool()) throw jsi::JSError(rt, std::string("Expected boolean for ") + what);
  return val.getBool();
}

double requireNumber(jsi::Runtime &rt, const jsi::Value &val, const char *what) {
  if (!val.isNumber()) throw jsi::JSError(rt, std::string("Expected number for ") + what);
  return val.getNumber();
}

int64_t requireInt64(jsi::Runtime &rt, const jsi::Value &val, const char *what) {
  if (!val.isBigInt()) throw jsi::JSError(rt, std::string("Expected bigint for ") + what);
  return val.asBigInt(rt).asInt64(rt);
}

uint64_t requireUint64(jsi::Runtime &rt, const jsi::Value &val, const char *what) {
  if (!val.isBigInt()) throw jsi::JSError(rt, std::string("Expected bigint for ") + what);
  return val.asBigInt(rt).asUint64(rt);
}

std::optional<std::vector<uint8_t>> optionalBytes(jsi::Runtime &rt, const jsi::Value &val) {
  if (val.isNull() || val.isUndefined()) return std::nullopt;
  if (!val.isObject()) throw jsi::JSError(rt, "Expected Uint8Array or null");
  auto obj = val.asObject(rt);
  if (obj.isArrayBuffer(rt)) {
    auto ab = obj.getArrayBuffer(rt);
    return std::vector<uint8_t>(ab.data(rt), ab.data(rt) + ab.size(rt));
  }
  auto bufVal = obj.getProperty(rt, "buffer");
  if (!bufVal.isObject() || !bufVal.asObject(rt).isArrayBuffer(rt)) {
    throw jsi::JSError(rt, "Expected Uint8Array or ArrayBuffer");
  }
  auto ab = bufVal.asObject(rt).getArrayBuffer(rt);
  size_t offset = static_cast<size_t>(obj.getProperty(rt, "byteOffset").asNumber());
  size_t length = static_cast<size_t>(obj.getProperty(rt, "byteLength").asNumber());
  if (offset + length > ab.size(rt)) throw jsi::JSError(rt, "Uint8Array view exceeds ArrayBuffer");
  return std::vector<uint8_t>(ab.data(rt) + offset, ab.data(rt) + offset + length);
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
  jsi::ArrayBuffer ab(rt, std::make_shared<VectorMutableBuffer>(std::move(bytes)));
  return rt.global().getPropertyAsFunction(rt, "Uint8Array").callAsConstructor(rt, std::move(ab));
}

jsi::Object makeStatusObject(jsi::Runtime &rt, swiftmmkv_status st, const char *field, jsi::Value val) {
  jsi::Object obj(rt);
  obj.setProperty(rt, "status", static_cast<double>(st));
  obj.setProperty(rt, field, std::move(val));
  return obj;
}

std::vector<char> packStringArray(jsi::Runtime &rt, const jsi::Value &val) {
  if (!val.isObject() || !val.asObject(rt).isArray(rt)) {
    throw jsi::JSError(rt, "Expected array of strings");
  }
  auto arr = val.asObject(rt).asArray(rt);
  std::vector<char> packed;
  for (size_t i = 0, n = arr.size(rt); i < n; i++) {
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
  for (size_t i = 0; i < count && offset <= size; i++) {
    const char *start = buf + offset;
    const char *nul = static_cast<const char *>(std::memchr(start, '\0', size - offset));
    size_t len = nul ? static_cast<size_t>(nul - start) : (size - offset);
    arr.setValueAtIndex(
      rt, i, jsi::String::createFromUtf8(rt, reinterpret_cast<const uint8_t *>(start), len));
    offset += len + (nul ? 1 : 0);
  }
  return arr;
}

// MARK: - Variable-size read retry helpers (per swiftmmkv.h "Buffers")

template <typename ReadFn>
jsi::Value readStringWithRetry(jsi::Runtime &rt, ReadFn &&read) {
  char stackBuf[256];
  size_t needed = 0;
  if (!read(stackBuf, sizeof(stackBuf), &needed)) return jsi::Value::undefined();
  if (needed < sizeof(stackBuf)) {
    return jsi::String::createFromUtf8(rt, reinterpret_cast<const uint8_t *>(stackBuf), needed);
  }
  for (int attempt = 0; attempt < 16; attempt++) {
    std::vector<char> buf(needed + 1);
    size_t actual = 0;
    if (!read(buf.data(), buf.size(), &actual)) return jsi::Value::undefined();
    if (actual < buf.size()) {
      return jsi::String::createFromUtf8(rt, reinterpret_cast<const uint8_t *>(buf.data()), actual);
    }
    needed = actual;
  }
  throw jsi::JSError(rt, "String value kept growing across retries");
}

template <typename ReadFn>
jsi::Value readBytesWithRetry(jsi::Runtime &rt, ReadFn &&read) {
  uint8_t stackBuf[256];
  size_t needed = 0;
  if (!read(stackBuf, sizeof(stackBuf), &needed)) return jsi::Value::undefined();
  if (needed <= sizeof(stackBuf)) {
    return makeUint8Array(rt, std::vector<uint8_t>(stackBuf, stackBuf + needed));
  }
  for (int attempt = 0; attempt < 16; attempt++) {
    std::vector<uint8_t> buf(needed);
    size_t actual = 0;
    if (!read(buf.data(), buf.size(), &actual)) return jsi::Value::undefined();
    if (actual <= buf.size()) {
      buf.resize(actual);
      return makeUint8Array(rt, std::move(buf));
    }
    needed = actual;
  }
  throw jsi::JSError(rt, "Byte value kept growing across retries");
}

template <typename ReadFn>
jsi::Value readStringListWithRetry(jsi::Runtime &rt, ReadFn &&read) {
  char stackBuf[512];
  size_t needed = 0, count = 0;
  if (!read(stackBuf, sizeof(stackBuf), &needed, &count)) return jsi::Value::undefined();
  if (needed <= sizeof(stackBuf)) return unpackStringList(rt, stackBuf, needed, count);
  for (int attempt = 0; attempt < 16; attempt++) {
    std::vector<char> buf(needed);
    size_t actualSize = 0, actualCount = 0;
    if (!read(buf.data(), buf.size(), &actualSize, &actualCount)) return jsi::Value::undefined();
    if (actualSize <= buf.size()) return unpackStringList(rt, buf.data(), actualSize, actualCount);
    needed = actualSize;
  }
  throw jsi::JSError(rt, "String list kept growing across retries");
}

// MARK: - Thread-safe callbacks

struct RuntimeLifecycle {
  jsi::Runtime *rt;
  std::shared_ptr<CallInvoker> callInvoker;
  std::thread::id jsThreadId;
  std::atomic<bool> alive{true};

  template <typename Fn>
  void runOnJs(Fn &&fn) {
    if (!alive.load()) return;
    if (std::this_thread::get_id() == jsThreadId) {
      fn();
    } else {
      callInvoker->invokeAsync(std::forward<Fn>(fn));
    }
  }
};

struct CallbackContext {
  std::shared_ptr<RuntimeLifecycle> lifecycle;
  std::shared_ptr<jsi::Function> jsFn;

  ~CallbackContext() {
    if (jsFn && lifecycle && lifecycle->alive.load()) {
      auto fn = std::move(jsFn);
      auto lc = lifecycle;
      lc->runOnJs([fn = std::move(fn), lc]() mutable {
        if (lc->alive.load()) fn.reset();
      });
    }
  }
};

void releaseCallbackContext(void *rawCtx) { delete static_cast<CallbackContext *>(rawCtx); }

void changeTrampoline(void *rawCtx, const swiftmmkv_change_batch *batch) {
  auto *ctx = static_cast<CallbackContext *>(rawCtx);
  if (!ctx || !batch || !ctx->lifecycle->alive.load()) return;
  std::vector<std::string> keys;
  keys.reserve(batch->key_count);
  for (size_t i = 0; i < batch->key_count; i++) {
    keys.emplace_back(batch->keys && batch->keys[i] ? batch->keys[i] : "");
  }
  auto lc = ctx->lifecycle;
  auto fn = ctx->jsFn;
  bool isExternal = batch->is_external;
  lc->runOnJs([lc, fn, keys = std::move(keys), isExternal]() {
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
    }
  });
}

void logTrampoline(
  void *rawCtx, swiftmmkv_log_level level, const char *text, const char *file,
  const char *functionName, int32_t line) {
  auto *ctx = static_cast<CallbackContext *>(rawCtx);
  if (!ctx || !ctx->lifecycle->alive.load()) return;
  auto lc = ctx->lifecycle;
  auto fn = ctx->jsFn;
  std::string textCopy(text ? text : ""), fileCopy(file ? file : ""), fnCopy(functionName ? functionName : "");
  lc->runOnJs([lc, fn, level, textCopy = std::move(textCopy), fileCopy = std::move(fileCopy),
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
  });
}

void integrityTrampoline(void *rawCtx, const char *id, swiftmmkv_integrity_failure_kind kind) {
  auto *ctx = static_cast<CallbackContext *>(rawCtx);
  if (!ctx || !ctx->lifecycle->alive.load()) return;
  auto lc = ctx->lifecycle;
  auto fn = ctx->jsFn;
  std::string idCopy(id ? id : "");
  lc->runOnJs([lc, fn, idCopy = std::move(idCopy), kind]() {
    if (!lc->alive.load() || !fn) return;
    try {
      fn->call(*lc->rt, jsi::String::createFromUtf8(*lc->rt, idCopy), static_cast<double>(kind));
    } catch (...) {
    }
  });
}

// MARK: - Main JSI HostObject exposing all 87 functions of swiftmmkv.h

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
    auto it = methods_.find(name.utf8(rt));
    if (it == methods_.end()) return jsi::Value::undefined();
    return jsi::Function::createFromHostFunction(rt, name, it->second.paramCount, it->second.fn);
  }

  std::vector<jsi::PropNameID> getPropertyNames(jsi::Runtime &rt) override {
    std::vector<jsi::PropNameID> names;
    names.reserve(methods_.size());
    for (const auto &kv : methods_) names.push_back(jsi::PropNameID::forUtf8(rt, kv.first));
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

  // Reusable registrations for common C function shapes.
  template <typename Fn>
  void addStoreOp(const char *name, Fn fn) {
    add(name, 1, [fn](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) -> jsi::Value {
      requireArgs(rt, count, 1);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      if constexpr (std::is_void_v<std::invoke_result_t<Fn, swiftmmkv_store *>>) {
        fn(s->ptr());
        return jsi::Value::undefined();
      } else if constexpr (std::is_same_v<std::invoke_result_t<Fn, swiftmmkv_store *>, bool>) {
        return jsi::Value(fn(s->ptr()));
      } else {
        return jsi::Value(static_cast<double>(fn(s->ptr())));
      }
    });
  }

  template <typename T, typename ParseFn, typename SetFn>
  void addStoreSet(const char *name, ParseFn parse, SetFn setFn) {
    add(name, 4, [parse, setFn](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 4);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      T val = parse(rt, args[2]);
      uint64_t exp = requireUint64(rt, args[3], "expiry");
      return jsi::Value(setFn(s->ptr(), key.c_str(), val, exp));
    });
  }

  template <typename T, typename GetFn, typename WrapFn>
  void addStoreGet(const char *name, GetFn getFn, WrapFn wrap) {
    add(name, 2, [getFn, wrap](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) -> jsi::Value {
      requireArgs(rt, count, 2);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      T out{};
      if (!getFn(s->ptr(), key.c_str(), &out)) return jsi::Value::undefined();
      return wrap(rt, out);
    });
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
      requireArgs(rt, count, 1);
      const char *msg = swiftmmkv_status_message(static_cast<swiftmmkv_status>(requireNumber(rt, args[0], "status")));
      return jsi::String::createFromUtf8(rt, msg ? msg : "");
    });

    // Expiry
    add("swiftmmkv_expiry_never", 0, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *, size_t) {
      return jsi::BigInt::fromUint64(rt, swiftmmkv_expiry_never());
    });
    add("swiftmmkv_expiry_after", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 1);
      return jsi::BigInt::fromUint64(rt, swiftmmkv_expiry_after(requireNumber(rt, args[0], "seconds")));
    });
    add("swiftmmkv_expiry_at", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 1);
      return jsi::BigInt::fromUint64(rt, swiftmmkv_expiry_at(requireNumber(rt, args[0], "secondsSince1970")));
    });

    // Configuration
    add("swiftmmkv_configuration_create", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      auto dir = requireString(rt, args[0], "directory");
      auto *cfg = swiftmmkv_configuration_create(dir.c_str(), static_cast<swiftmmkv_mode>(requireNumber(rt, args[1], "mode")));
      return jsi::Object::createFromHostObject(rt, std::make_shared<ConfigHandleHost>(cfg));
    });
    add("swiftmmkv_configuration_create_temporary", 0, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *, size_t) {
      return jsi::Object::createFromHostObject(
        rt, std::make_shared<ConfigHandleHost>(swiftmmkv_configuration_create_temporary()));
    });
    add("swiftmmkv_configuration_destroy", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) return jsi::Value::undefined();
      if (auto host = unwrapHandle<ConfigHandleHost>(rt, args[0], true, "configuration"); host && host->ptr()) {
        auto *ptr = host->ptr();
        host->clear();
        swiftmmkv_configuration_destroy(ptr);
      }
      return jsi::Value::undefined();
    });
    add("swiftmmkv_configuration_set_id", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      auto cfg = unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration");
      auto id = requireString(rt, args[1], "id");
      swiftmmkv_configuration_set_id(cfg->ptr(), id.c_str());
      return jsi::Value::undefined();
    });
    add("swiftmmkv_configuration_set_directory", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      auto cfg = unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration");
      auto dir = requireString(rt, args[1], "directory");
      swiftmmkv_configuration_set_directory(cfg->ptr(), dir.c_str());
      return jsi::Value::undefined();
    });
    add("swiftmmkv_configuration_directory", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 1);
      auto cfg = unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration");
      return readStringWithRetry(rt, [&](char *buf, size_t cap, size_t *outLen) {
        swiftmmkv_configuration_directory(cfg->ptr(), buf, cap, outLen);
        return true;
      });
    });
    add("swiftmmkv_configuration_set_mode", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      swiftmmkv_configuration_set_mode(
        unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration")->ptr(),
        static_cast<swiftmmkv_mode>(requireNumber(rt, args[1], "mode")));
      return jsi::Value::undefined();
    });
    add("swiftmmkv_configuration_set_read_only", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      swiftmmkv_configuration_set_read_only(
        unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration")->ptr(),
        requireBool(rt, args[1], "readOnly"));
      return jsi::Value::undefined();
    });
    add("swiftmmkv_configuration_set_encryption", 3, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 3);
      auto cfg = unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration");
      auto enc = static_cast<swiftmmkv_encryption>(requireNumber(rt, args[1], "encryption"));
      auto key = optionalBytes(rt, args[2]);
      swiftmmkv_configuration_set_encryption(cfg->ptr(), enc, key ? key->data() : nullptr, key ? key->size() : 0);
      return jsi::Value::undefined();
    });
    add("swiftmmkv_configuration_set_expected_capacity", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      swiftmmkv_configuration_set_expected_capacity(
        unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration")->ptr(),
        static_cast<size_t>(requireNumber(rt, args[1], "bytes")));
      return jsi::Value::undefined();
    });
    add("swiftmmkv_configuration_set_recovery", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      swiftmmkv_configuration_set_recovery(
        unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration")->ptr(),
        static_cast<swiftmmkv_recovery>(requireNumber(rt, args[1], "recovery")));
      return jsi::Value::undefined();
    });
    add("swiftmmkv_configuration_set_file_protection", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      swiftmmkv_configuration_set_file_protection(
        unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration")->ptr(),
        static_cast<swiftmmkv_file_protection>(requireNumber(rt, args[1], "protection")));
      return jsi::Value::undefined();
    });
    add("swiftmmkv_configuration_set_compare_before_set", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      swiftmmkv_configuration_set_compare_before_set(
        unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration")->ptr(),
        requireBool(rt, args[1], "enabled"));
      return jsi::Value::undefined();
    });
    add("swiftmmkv_configuration_set_item_size_limit", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      swiftmmkv_configuration_set_item_size_limit(
        unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration")->ptr(),
        static_cast<size_t>(requireNumber(rt, args[1], "bytes")));
      return jsi::Value::undefined();
    });
    add("swiftmmkv_configuration_set_default_expiry", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      swiftmmkv_configuration_set_default_expiry(
        unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration")->ptr(),
        requireUint64(rt, args[1], "expiry"));
      return jsi::Value::undefined();
    });

    // Stores
    add("swiftmmkv_store_open", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 1);
      auto cfg = unwrapHandle<ConfigHandleHost>(rt, args[0], false, "configuration");
      swiftmmkv_store *store = nullptr;
      swiftmmkv_status st = swiftmmkv_store_open(cfg->ptr(), &store);
      jsi::Value storeVal = (st == SWIFTMMKV_OK && store)
        ? jsi::Value(jsi::Object::createFromHostObject(rt, std::make_shared<StoreHandleHost>(store)))
        : jsi::Value::null();
      return makeStatusObject(rt, st, "store", std::move(storeVal));
    });
    add("swiftmmkv_store_destroy", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) return jsi::Value::undefined();
      if (auto host = unwrapHandle<StoreHandleHost>(rt, args[0], true, "store"); host && host->ptr()) {
        auto *ptr = host->ptr();
        host->clear();
        swiftmmkv_store_destroy(ptr);
      }
      return jsi::Value::undefined();
    });

    // Fixed-size writes
    addStoreSet<bool>("swiftmmkv_store_set_bool",
      [](jsi::Runtime &rt, const jsi::Value &v) { return requireBool(rt, v, "value"); },
      swiftmmkv_store_set_bool);
    addStoreSet<int32_t>("swiftmmkv_store_set_int32",
      [](jsi::Runtime &rt, const jsi::Value &v) { return static_cast<int32_t>(requireNumber(rt, v, "value")); },
      swiftmmkv_store_set_int32);
    addStoreSet<uint32_t>("swiftmmkv_store_set_uint32",
      [](jsi::Runtime &rt, const jsi::Value &v) { return static_cast<uint32_t>(requireNumber(rt, v, "value")); },
      swiftmmkv_store_set_uint32);
    addStoreSet<int64_t>("swiftmmkv_store_set_int64",
      [](jsi::Runtime &rt, const jsi::Value &v) { return requireInt64(rt, v, "value"); },
      swiftmmkv_store_set_int64);
    addStoreSet<uint64_t>("swiftmmkv_store_set_uint64",
      [](jsi::Runtime &rt, const jsi::Value &v) { return requireUint64(rt, v, "value"); },
      swiftmmkv_store_set_uint64);
    addStoreSet<float>("swiftmmkv_store_set_float",
      [](jsi::Runtime &rt, const jsi::Value &v) { return static_cast<float>(requireNumber(rt, v, "value")); },
      swiftmmkv_store_set_float);
    addStoreSet<double>("swiftmmkv_store_set_double",
      [](jsi::Runtime &rt, const jsi::Value &v) { return requireNumber(rt, v, "value"); },
      swiftmmkv_store_set_double);

    // Variable-size writes
    add("swiftmmkv_store_set_string", 4, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 4);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key"), val = requireString(rt, args[2], "value");
      return jsi::Value(swiftmmkv_store_set_string(s->ptr(), key.c_str(), val.c_str(), requireUint64(rt, args[3], "expiry")));
    });
    add("swiftmmkv_store_set_bytes", 4, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 4);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      auto bytes = optionalBytes(rt, args[2]);
      return jsi::Value(swiftmmkv_store_set_bytes(
        s->ptr(), key.c_str(), bytes ? bytes->data() : nullptr, bytes ? bytes->size() : 0,
        requireUint64(rt, args[3], "expiry")));
    });
    add("swiftmmkv_store_set_strings", 4, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 4);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      auto packed = packStringArray(rt, args[2]);
      return jsi::Value(swiftmmkv_store_set_strings(
        s->ptr(), key.c_str(), packed.empty() ? nullptr : packed.data(), packed.size(),
        requireUint64(rt, args[3], "expiry")));
    });

    // Fixed-size reads
    addStoreGet<bool>("swiftmmkv_store_get_bool", swiftmmkv_store_get_bool,
      [](jsi::Runtime &, bool v) { return jsi::Value(v); });
    addStoreGet<int32_t>("swiftmmkv_store_get_int32", swiftmmkv_store_get_int32,
      [](jsi::Runtime &, int32_t v) { return jsi::Value(static_cast<double>(v)); });
    addStoreGet<uint32_t>("swiftmmkv_store_get_uint32", swiftmmkv_store_get_uint32,
      [](jsi::Runtime &, uint32_t v) { return jsi::Value(static_cast<double>(v)); });
    addStoreGet<int64_t>("swiftmmkv_store_get_int64", swiftmmkv_store_get_int64,
      [](jsi::Runtime &rt, int64_t v) { return jsi::Value(rt, jsi::BigInt::fromInt64(rt, v)); });
    addStoreGet<uint64_t>("swiftmmkv_store_get_uint64", swiftmmkv_store_get_uint64,
      [](jsi::Runtime &rt, uint64_t v) { return jsi::Value(rt, jsi::BigInt::fromUint64(rt, v)); });
    addStoreGet<float>("swiftmmkv_store_get_float", swiftmmkv_store_get_float,
      [](jsi::Runtime &, float v) { return jsi::Value(static_cast<double>(v)); });
    addStoreGet<double>("swiftmmkv_store_get_double", swiftmmkv_store_get_double,
      [](jsi::Runtime &, double v) { return jsi::Value(v); });
    addStoreGet<size_t>("swiftmmkv_store_value_size", swiftmmkv_store_value_size,
      [](jsi::Runtime &, size_t v) { return jsi::Value(static_cast<double>(v)); });

    // Variable-size reads
    add("swiftmmkv_store_get_string", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      return readStringWithRetry(rt, [&](char *buf, size_t cap, size_t *outLen) {
        return swiftmmkv_store_get_string(s->ptr(), key.c_str(), buf, cap, outLen);
      });
    });
    add("swiftmmkv_store_get_bytes", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      return readBytesWithRetry(rt, [&](void *buf, size_t cap, size_t *outCount) {
        return swiftmmkv_store_get_bytes(s->ptr(), key.c_str(), buf, cap, outCount);
      });
    });
    add("swiftmmkv_store_get_strings", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      return readStringListWithRetry(rt, [&](char *buf, size_t cap, size_t *sz, size_t *cnt) {
        return swiftmmkv_store_get_strings(s->ptr(), key.c_str(), buf, cap, sz, cnt);
      });
    });

    // Keys & removal
    add("swiftmmkv_store_contains", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      return jsi::Value(swiftmmkv_store_contains(s->ptr(), key.c_str()));
    });
    addStoreOp("swiftmmkv_store_count", swiftmmkv_store_count);
    add("swiftmmkv_store_keys", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 1);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      return readStringListWithRetry(rt, [&](char *buf, size_t cap, size_t *sz, size_t *cnt) {
        swiftmmkv_store_keys(s->ptr(), buf, cap, sz, cnt);
        return true;
      });
    });
    add("swiftmmkv_store_keys_under", 3, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 3);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto prefix = requireString(rt, args[1], "prefix");
      auto sep = optionalString(rt, args[2], "separator");
      return readStringListWithRetry(rt, [&](char *buf, size_t cap, size_t *sz, size_t *cnt) {
        swiftmmkv_store_keys_under(s->ptr(), prefix.c_str(), sep ? sep->c_str() : nullptr, buf, cap, sz, cnt);
        return true;
      });
    });
    add("swiftmmkv_store_remove", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      return jsi::Value(swiftmmkv_store_remove(s->ptr(), key.c_str()));
    });
    add("swiftmmkv_store_remove_many", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto packed = packStringArray(rt, args[1]);
      swiftmmkv_store_remove_many(s->ptr(), packed.empty() ? nullptr : packed.data(), packed.size());
      return jsi::Value::undefined();
    });
    add("swiftmmkv_store_remove_under", 3, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 3);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto prefix = requireString(rt, args[1], "prefix");
      auto sep = optionalString(rt, args[2], "separator");
      swiftmmkv_store_remove_under(s->ptr(), prefix.c_str(), sep ? sep->c_str() : nullptr);
      return jsi::Value::undefined();
    });
    add("swiftmmkv_store_remove_all", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      swiftmmkv_store_remove_all(s->ptr(), requireBool(rt, args[1], "keepingCapacity"));
      return jsi::Value::undefined();
    });
    add("swiftmmkv_store_import_all", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      auto dst = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto src = unwrapHandle<StoreHandleHost>(rt, args[1], false, "store");
      return jsi::Value(static_cast<double>(swiftmmkv_store_import_all(dst->ptr(), src->ptr())));
    });

    // Exclusive access
    add("swiftmmkv_store_with_exclusive_lock", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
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
      swiftmmkv_store_with_exclusive_lock(s->ptr(), &st, [](void *ctx, swiftmmkv_store *) {
        auto *state = static_cast<LockState *>(ctx);
        try {
          state->body->call(*state->rt, *state->storeVal);
        } catch (...) {
          state->error = std::current_exception();
        }
      });
      if (st.error) std::rethrow_exception(st.error);
      return jsi::Value::undefined();
    });
    addStoreOp("swiftmmkv_store_lock_exclusive", swiftmmkv_store_lock_exclusive);
    addStoreOp("swiftmmkv_store_unlock_exclusive", swiftmmkv_store_unlock_exclusive);

    // Subscriptions & changes
    add("swiftmmkv_subscription_cancel", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1) return jsi::Value::undefined();
      if (auto host = unwrapHandle<SubscriptionHandleHost>(rt, args[0], true, "subscription"); host && host->ptr()) {
        auto *ptr = host->ptr();
        host->clear();
        swiftmmkv_subscription_cancel(ptr);
      }
      return jsi::Value::undefined();
    });
    add("swiftmmkv_store_subscribe", 2, [this](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      return wrapSub(rt, swiftmmkv_store_subscribe(s->ptr(), makeCallbackContext(rt, args[1]), changeTrampoline, releaseCallbackContext));
    });
    add("swiftmmkv_store_subscribe_key", 3, [this](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 3);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto key = requireString(rt, args[1], "key");
      return wrapSub(rt, swiftmmkv_store_subscribe_key(s->ptr(), key.c_str(), makeCallbackContext(rt, args[2]), changeTrampoline, releaseCallbackContext));
    });
    add("swiftmmkv_store_subscribe_under", 4, [this](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 4);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto prefix = requireString(rt, args[1], "prefix");
      auto sep = optionalString(rt, args[2], "separator");
      return wrapSub(rt, swiftmmkv_store_subscribe_under(
        s->ptr(), prefix.c_str(), sep ? sep->c_str() : nullptr, makeCallbackContext(rt, args[3]),
        changeTrampoline, releaseCallbackContext));
    });
    addStoreOp("swiftmmkv_store_check_for_external_changes", swiftmmkv_store_check_for_external_changes);

    // Lifecycle & maintenance
    addStoreOp("swiftmmkv_store_is_suspended", swiftmmkv_store_is_suspended);
    addStoreOp("swiftmmkv_store_suspend", swiftmmkv_store_suspend);
    addStoreOp("swiftmmkv_store_resume", swiftmmkv_store_resume);
    addStoreOp("swiftmmkv_store_is_closed", swiftmmkv_store_is_closed);
    addStoreOp("swiftmmkv_store_close", swiftmmkv_store_close);
    addStoreOp("swiftmmkv_store_byte_size", swiftmmkv_store_byte_size);
    addStoreOp("swiftmmkv_store_used_byte_size", swiftmmkv_store_used_byte_size);
    addStoreOp("swiftmmkv_store_trim", swiftmmkv_store_trim);
    addStoreOp("swiftmmkv_store_release_memory", swiftmmkv_store_release_memory);
    addStoreOp("swiftmmkv_store_sync", swiftmmkv_store_sync);
    addStoreOp("swiftmmkv_store_is_expiry_enabled", swiftmmkv_store_is_expiry_enabled);
    addStoreOp("swiftmmkv_store_disable_expiry", swiftmmkv_store_disable_expiry);

    add("swiftmmkv_store_rekey", 3, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 3);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto enc = static_cast<swiftmmkv_encryption>(requireNumber(rt, args[1], "encryption"));
      auto key = optionalBytes(rt, args[2]);
      return jsi::Value(static_cast<double>(
        swiftmmkv_store_rekey(s->ptr(), enc, key ? key->data() : nullptr, key ? key->size() : 0)));
    });
    add("swiftmmkv_store_back_up", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto backup = requireString(rt, args[1], "backup");
      return jsi::Value(static_cast<double>(swiftmmkv_store_back_up(s->ptr(), backup.c_str())));
    });
    add("swiftmmkv_store_restore", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      auto s = unwrapHandle<StoreHandleHost>(rt, args[0], false, "store");
      auto backup = requireString(rt, args[1], "backup");
      bool restored = false;
      swiftmmkv_status st = swiftmmkv_store_restore(s->ptr(), backup.c_str(), &restored);
      return makeStatusObject(rt, st, "restored", jsi::Value(restored));
    });

    // Directories
    add("swiftmmkv_directory_contains_store", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      auto dir = requireString(rt, args[0], "directory"), id = requireString(rt, args[1], "id");
      return jsi::Value(swiftmmkv_directory_contains_store(dir.c_str(), id.c_str()));
    });
    add("swiftmmkv_directory_is_store_valid", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      auto dir = requireString(rt, args[0], "directory"), id = requireString(rt, args[1], "id");
      return jsi::Value(swiftmmkv_directory_is_store_valid(dir.c_str(), id.c_str()));
    });
    add("swiftmmkv_directory_remove_store", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      auto dir = requireString(rt, args[0], "directory"), id = requireString(rt, args[1], "id");
      bool removed = false;
      return makeStatusObject(rt, swiftmmkv_directory_remove_store(dir.c_str(), id.c_str(), &removed), "removed", jsi::Value(removed));
    });
    add("swiftmmkv_directory_remove_all_stores", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 1);
      auto dir = requireString(rt, args[0], "directory");
      size_t cnt = 0;
      return makeStatusObject(rt, swiftmmkv_directory_remove_all_stores(dir.c_str(), &cnt), "count", jsi::Value(static_cast<double>(cnt)));
    });
    add("swiftmmkv_directory_back_up_store", 3, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 3);
      auto dir = requireString(rt, args[0], "directory"), id = requireString(rt, args[1], "id"), bak = requireString(rt, args[2], "backup");
      bool backedUp = false;
      return makeStatusObject(rt, swiftmmkv_directory_back_up_store(dir.c_str(), id.c_str(), bak.c_str(), &backedUp), "backedUp", jsi::Value(backedUp));
    });
    add("swiftmmkv_directory_back_up_all_stores", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      auto dir = requireString(rt, args[0], "directory"), bak = requireString(rt, args[1], "backup");
      size_t cnt = 0;
      return makeStatusObject(rt, swiftmmkv_directory_back_up_all_stores(dir.c_str(), bak.c_str(), &cnt), "count", jsi::Value(static_cast<double>(cnt)));
    });
    add("swiftmmkv_directory_restore_store", 3, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 3);
      auto dir = requireString(rt, args[0], "directory"), id = requireString(rt, args[1], "id"), bak = requireString(rt, args[2], "backup");
      bool restored = false;
      return makeStatusObject(rt, swiftmmkv_directory_restore_store(dir.c_str(), id.c_str(), bak.c_str(), &restored), "restored", jsi::Value(restored));
    });
    add("swiftmmkv_directory_restore_all_stores", 2, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 2);
      auto dir = requireString(rt, args[0], "directory"), bak = requireString(rt, args[1], "backup");
      size_t cnt = 0;
      return makeStatusObject(rt, swiftmmkv_directory_restore_all_stores(dir.c_str(), bak.c_str(), &cnt), "count", jsi::Value(static_cast<double>(cnt)));
    });

    // Logging & integrity failures
    add("swiftmmkv_log_minimum_level", 0, [](jsi::Runtime &, const jsi::Value &, const jsi::Value *, size_t) {
      return jsi::Value(static_cast<double>(swiftmmkv_log_minimum_level()));
    });
    add("swiftmmkv_log_set_minimum_level", 1, [](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 1);
      swiftmmkv_log_set_minimum_level(static_cast<swiftmmkv_log_level>(requireNumber(rt, args[0], "level")));
      return jsi::Value::undefined();
    });
    add("swiftmmkv_log_set_handler", 1, [this](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      if (count < 1 || args[0].isNull() || args[0].isUndefined()) {
        swiftmmkv_log_set_handler(nullptr, nullptr, nullptr);
        ownsLogHandler_ = false;
        return jsi::Value::undefined();
      }
      ownsLogHandler_ = true;
      swiftmmkv_log_set_handler(makeCallbackContext(rt, args[0]), logTrampoline, releaseCallbackContext);
      return jsi::Value::undefined();
    });
    add("swiftmmkv_subscribe_to_integrity_failures", 1, [this](jsi::Runtime &rt, const jsi::Value &, const jsi::Value *args, size_t count) {
      requireArgs(rt, count, 1);
      return wrapSub(rt, swiftmmkv_subscribe_to_integrity_failures(
        makeCallbackContext(rt, args[0]), integrityTrampoline, releaseCallbackContext));
    });
  }

  std::shared_ptr<RuntimeLifecycle> lifecycle_;
  std::unordered_map<std::string, MethodEntry> methods_;
  std::mutex subsMutex_;
  std::vector<std::weak_ptr<SubscriptionHandleHost>> activeSubs_;
  bool ownsLogHandler_ = false;
};

} // namespace

void installSwiftMMKVBindings(jsi::Runtime &runtime, std::shared_ptr<CallInvoker> callInvoker) {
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
