#define _POSIX_C_SOURCE 200809L
#include <dlfcn.h>
#include <node_api.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "swiftmmkv.h"

// Type tags for opaque handles so passing the wrong handle type throws TypeError.
static const napi_type_tag TAG_CONFIG = {0x73776d6d6b766366ULL, 0x0000000000000001ULL};
static const napi_type_tag TAG_STORE = {0x73776d6d6b767374ULL, 0x0000000000000002ULL};
static const napi_type_tag TAG_SUB = {0x73776d6d6b767362ULL, 0x0000000000000003ULL};

// Function pointer table loaded dynamically from libswiftmmkv.{so,dylib}.
typedef struct SwiftMMKVApi {
  uint32_t (*abi_version)(void);
  const char *(*status_message)(swiftmmkv_status);

  swiftmmkv_expiry (*expiry_never)(void);
  swiftmmkv_expiry (*expiry_after)(double);
  swiftmmkv_expiry (*expiry_at)(double);

  swiftmmkv_configuration *(*configuration_create)(const char *, swiftmmkv_mode);
  swiftmmkv_configuration *(*configuration_create_temporary)(void);
  void (*configuration_destroy)(swiftmmkv_configuration *);
  void (*configuration_set_id)(swiftmmkv_configuration *, const char *);
  void (*configuration_set_directory)(swiftmmkv_configuration *, const char *);
  void (*configuration_directory)(const swiftmmkv_configuration *, char *, size_t, size_t *);
  void (*configuration_set_mode)(swiftmmkv_configuration *, swiftmmkv_mode);
  void (*configuration_set_read_only)(swiftmmkv_configuration *, bool);
  void (*configuration_set_encryption)(swiftmmkv_configuration *, swiftmmkv_encryption, const void *, size_t);
  void (*configuration_set_expected_capacity)(swiftmmkv_configuration *, size_t);
  void (*configuration_set_recovery)(swiftmmkv_configuration *, swiftmmkv_recovery);
  void (*configuration_set_file_protection)(swiftmmkv_configuration *, swiftmmkv_file_protection);
  void (*configuration_set_compare_before_set)(swiftmmkv_configuration *, bool);
  void (*configuration_set_item_size_limit)(swiftmmkv_configuration *, size_t);
  void (*configuration_set_default_expiry)(swiftmmkv_configuration *, swiftmmkv_expiry);

  swiftmmkv_status (*store_open)(const swiftmmkv_configuration *, swiftmmkv_store **);
  void (*store_destroy)(swiftmmkv_store *);

  bool (*store_set_bool)(swiftmmkv_store *, const char *, bool, swiftmmkv_expiry);
  bool (*store_set_int32)(swiftmmkv_store *, const char *, int32_t, swiftmmkv_expiry);
  bool (*store_set_uint32)(swiftmmkv_store *, const char *, uint32_t, swiftmmkv_expiry);
  bool (*store_set_int64)(swiftmmkv_store *, const char *, int64_t, swiftmmkv_expiry);
  bool (*store_set_uint64)(swiftmmkv_store *, const char *, uint64_t, swiftmmkv_expiry);
  bool (*store_set_float)(swiftmmkv_store *, const char *, float, swiftmmkv_expiry);
  bool (*store_set_double)(swiftmmkv_store *, const char *, double, swiftmmkv_expiry);
  bool (*store_set_string)(swiftmmkv_store *, const char *, const char *, swiftmmkv_expiry);
  bool (*store_set_bytes)(swiftmmkv_store *, const char *, const void *, size_t, swiftmmkv_expiry);
  bool (*store_set_strings)(swiftmmkv_store *, const char *, const char *, size_t, swiftmmkv_expiry);

  bool (*store_get_bool)(swiftmmkv_store *, const char *, bool *);
  bool (*store_get_int32)(swiftmmkv_store *, const char *, int32_t *);
  bool (*store_get_uint32)(swiftmmkv_store *, const char *, uint32_t *);
  bool (*store_get_int64)(swiftmmkv_store *, const char *, int64_t *);
  bool (*store_get_uint64)(swiftmmkv_store *, const char *, uint64_t *);
  bool (*store_get_float)(swiftmmkv_store *, const char *, float *);
  bool (*store_get_double)(swiftmmkv_store *, const char *, double *);
  bool (*store_value_size)(swiftmmkv_store *, const char *, size_t *);
  bool (*store_get_string)(swiftmmkv_store *, const char *, char *, size_t, size_t *);
  bool (*store_get_bytes)(swiftmmkv_store *, const char *, void *, size_t, size_t *);
  bool (*store_get_strings)(swiftmmkv_store *, const char *, char *, size_t, size_t *, size_t *);

  bool (*store_contains)(swiftmmkv_store *, const char *);
  size_t (*store_count)(swiftmmkv_store *);
  void (*store_keys)(swiftmmkv_store *, char *, size_t, size_t *, size_t *);
  void (*store_keys_under)(swiftmmkv_store *, const char *, const char *, char *, size_t, size_t *, size_t *);

  bool (*store_remove)(swiftmmkv_store *, const char *);
  void (*store_remove_many)(swiftmmkv_store *, const char *, size_t);
  void (*store_remove_under)(swiftmmkv_store *, const char *, const char *);
  void (*store_remove_all)(swiftmmkv_store *, bool);
  size_t (*store_import_all)(swiftmmkv_store *, swiftmmkv_store *);

  void (*store_with_exclusive_lock)(swiftmmkv_store *, void *, swiftmmkv_locked_callback);
  bool (*store_lock_exclusive)(swiftmmkv_store *);
  bool (*store_unlock_exclusive)(swiftmmkv_store *);

  void (*subscription_cancel)(swiftmmkv_subscription *);
  swiftmmkv_subscription *(*store_subscribe)(
    swiftmmkv_store *, void *, swiftmmkv_change_callback, swiftmmkv_context_release);
  swiftmmkv_subscription *(*store_subscribe_key)(
    swiftmmkv_store *, const char *, void *, swiftmmkv_change_callback, swiftmmkv_context_release);
  swiftmmkv_subscription *(*store_subscribe_under)(
    swiftmmkv_store *, const char *, const char *, void *, swiftmmkv_change_callback,
    swiftmmkv_context_release);
  void (*store_check_for_external_changes)(swiftmmkv_store *);

  bool (*store_is_suspended)(swiftmmkv_store *);
  void (*store_suspend)(swiftmmkv_store *);
  void (*store_resume)(swiftmmkv_store *);
  bool (*store_is_closed)(swiftmmkv_store *);
  void (*store_close)(swiftmmkv_store *);

  size_t (*store_byte_size)(swiftmmkv_store *);
  size_t (*store_used_byte_size)(swiftmmkv_store *);
  void (*store_trim)(swiftmmkv_store *);
  void (*store_release_memory)(swiftmmkv_store *);
  void (*store_sync)(swiftmmkv_store *);
  bool (*store_is_expiry_enabled)(swiftmmkv_store *);
  swiftmmkv_status (*store_disable_expiry)(swiftmmkv_store *);
  swiftmmkv_status (*store_rekey)(swiftmmkv_store *, swiftmmkv_encryption, const void *, size_t);
  swiftmmkv_status (*store_back_up)(swiftmmkv_store *, const char *);
  swiftmmkv_status (*store_restore)(swiftmmkv_store *, const char *, bool *);

  bool (*directory_contains_store)(const char *, const char *);
  bool (*directory_is_store_valid)(const char *, const char *);
  swiftmmkv_status (*directory_remove_store)(const char *, const char *, bool *);
  swiftmmkv_status (*directory_remove_all_stores)(const char *, size_t *);
  swiftmmkv_status (*directory_back_up_store)(const char *, const char *, const char *, bool *);
  swiftmmkv_status (*directory_back_up_all_stores)(const char *, const char *, size_t *);
  swiftmmkv_status (*directory_restore_store)(const char *, const char *, const char *, bool *);
  swiftmmkv_status (*directory_restore_all_stores)(const char *, const char *, size_t *);

  swiftmmkv_log_level (*log_minimum_level)(void);
  void (*log_set_minimum_level)(swiftmmkv_log_level);
  void (*log_set_handler)(void *, swiftmmkv_log_callback, swiftmmkv_context_release);
  swiftmmkv_subscription *(*subscribe_to_integrity_failures)(
    void *, swiftmmkv_integrity_failure_callback, swiftmmkv_context_release);
} SwiftMMKVApi;

typedef struct HandleBox {
  void *ptr;
} HandleBox;

typedef struct EnvApi EnvApi;

typedef struct SubNode {
  HandleBox *box;
  struct SubNode *prev;
  struct SubNode *next;
} SubNode;

struct EnvApi {
  SwiftMMKVApi api;
  void *dl_handle;
  napi_env env;
  pthread_t owner_thread;
  atomic_bool closing;
  SubNode *active_subs;
  bool owns_log_handler;
};

static napi_value throw_error(napi_env env, const char *msg) {
  napi_throw_error(env, NULL, msg);
  return NULL;
}

static napi_value throw_type_error(napi_env env, const char *msg) {
  napi_throw_type_error(env, NULL, msg);
  return NULL;
}

static napi_value throw_range_error(napi_env env, const char *msg) {
  napi_throw_range_error(env, NULL, msg);
  return NULL;
}

static napi_value get_undefined(napi_env env) {
  napi_value v;
  napi_get_undefined(env, &v);
  return v;
}

// MARK: - Argument helpers

static char *dup_js_string(napi_env env, napi_value val, size_t *out_len) {
  size_t len = 0;
  if (napi_get_value_string_utf8(env, val, NULL, 0, &len) != napi_ok) {
    throw_type_error(env, "Expected a string");
    return NULL;
  }
  char *buf = (char *)malloc(len + 1);
  if (!buf) {
    throw_error(env, "Out of memory");
    return NULL;
  }
  size_t written = 0;
  if (napi_get_value_string_utf8(env, val, buf, len + 1, &written) != napi_ok) {
    free(buf);
    throw_type_error(env, "Expected a string");
    return NULL;
  }
  buf[written] = '\0';
  if (out_len) {
    *out_len = written;
  }
  return buf;
}

static bool dup_nullable_js_string(napi_env env, napi_value val, char **out_str) {
  napi_valuetype type;
  if (napi_typeof(env, val, &type) != napi_ok) {
    throw_type_error(env, "Expected string or null");
    return false;
  }
  if (type == napi_null || type == napi_undefined) {
    *out_str = NULL;
    return true;
  }
  *out_str = dup_js_string(env, val, NULL);
  return *out_str != NULL;
}

static bool get_bool_arg(napi_env env, napi_value val, bool *out) {
  if (napi_get_value_bool(env, val, out) != napi_ok) {
    throw_type_error(env, "Expected a boolean");
    return false;
  }
  return true;
}

static bool get_int32_arg(napi_env env, napi_value val, int32_t *out) {
  if (napi_get_value_int32(env, val, out) != napi_ok) {
    throw_type_error(env, "Expected an int32");
    return false;
  }
  return true;
}

static bool get_uint32_arg(napi_env env, napi_value val, uint32_t *out) {
  if (napi_get_value_uint32(env, val, out) != napi_ok) {
    throw_type_error(env, "Expected a uint32");
    return false;
  }
  return true;
}

static bool get_int64_arg(napi_env env, napi_value val, int64_t *out) {
  bool lossless = false;
  if (napi_get_value_bigint_int64(env, val, out, &lossless) != napi_ok) {
    throw_type_error(env, "Expected a bigint (int64)");
    return false;
  }
  if (!lossless) {
    throw_range_error(env, "bigint value overflows int64");
    return false;
  }
  return true;
}

static bool get_uint64_arg(napi_env env, napi_value val, uint64_t *out) {
  bool lossless = false;
  if (napi_get_value_bigint_uint64(env, val, out, &lossless) != napi_ok) {
    throw_type_error(env, "Expected a bigint (uint64)");
    return false;
  }
  if (!lossless) {
    throw_range_error(env, "bigint value overflows uint64");
    return false;
  }
  return true;
}

static bool get_double_arg(napi_env env, napi_value val, double *out) {
  if (napi_get_value_double(env, val, out) != napi_ok) {
    throw_type_error(env, "Expected a number");
    return false;
  }
  return true;
}

static bool get_size_arg(napi_env env, napi_value val, size_t *out) {
  double d = 0;
  if (napi_get_value_double(env, val, &d) != napi_ok || d < 0) {
    throw_type_error(env, "Expected a non-negative integer");
    return false;
  }
  *out = (size_t)d;
  return true;
}

static bool get_nullable_bytes_arg(
  napi_env env, napi_value val, const void **out_data, size_t *out_len) {
  napi_valuetype type;
  if (napi_typeof(env, val, &type) != napi_ok) {
    throw_type_error(env, "Expected Uint8Array or null");
    return false;
  }
  if (type == napi_null || type == napi_undefined) {
    *out_data = NULL;
    *out_len = 0;
    return true;
  }
  bool is_ta = false;
  if (napi_is_typedarray(env, val, &is_ta) == napi_ok && is_ta) {
    napi_typedarray_type ta_type;
    size_t length = 0;
    void *data = NULL;
    if (napi_get_typedarray_info(env, val, &ta_type, &length, &data, NULL, NULL) != napi_ok ||
        ta_type != napi_uint8_array) {
      throw_type_error(env, "Expected Uint8Array");
      return false;
    }
    *out_data = data;
    *out_len = length;
    return true;
  }
  throw_type_error(env, "Expected Uint8Array or null");
  return false;
}

static bool pack_js_string_array(
  napi_env env, napi_value arr, char **out_buf, size_t *out_size) {
  bool is_arr = false;
  if (napi_is_array(env, arr, &is_arr) != napi_ok || !is_arr) {
    throw_type_error(env, "Expected an array of strings");
    return false;
  }
  uint32_t count = 0;
  napi_get_array_length(env, arr, &count);
  if (count == 0) {
    *out_buf = NULL;
    *out_size = 0;
    return true;
  }

  size_t total = 0;
  size_t *lengths = (size_t *)malloc(sizeof(size_t) * count);
  if (!lengths) {
    throw_error(env, "Out of memory");
    return false;
  }
  for (uint32_t i = 0; i < count; i++) {
    napi_value item;
    napi_get_element(env, arr, i, &item);
    size_t len = 0;
    if (napi_get_value_string_utf8(env, item, NULL, 0, &len) != napi_ok) {
      free(lengths);
      throw_type_error(env, "Expected an array of strings");
      return false;
    }
    lengths[i] = len;
    total += len + 1;
  }

  char *buf = (char *)malloc(total);
  if (!buf) {
    free(lengths);
    throw_error(env, "Out of memory");
    return false;
  }

  size_t offset = 0;
  for (uint32_t i = 0; i < count; i++) {
    napi_value item;
    napi_get_element(env, arr, i, &item);
    size_t written = 0;
    napi_get_value_string_utf8(env, item, buf + offset, lengths[i] + 1, &written);
    if (memchr(buf + offset, '\0', written) != NULL) {
      free(buf);
      free(lengths);
      throw_type_error(env, "Packed string lists cannot contain U+0000");
      return false;
    }
    buf[offset + written] = '\0';
    offset += written + 1;
  }

  free(lengths);
  *out_buf = buf;
  *out_size = offset;
  return true;
}

static napi_value unpack_string_list(
  napi_env env, const char *buf, size_t size, size_t count) {
  napi_value arr;
  if (napi_create_array_with_length(env, count, &arr) != napi_ok) {
    return NULL;
  }
  size_t offset = 0;
  for (size_t i = 0; i < count; i++) {
    if (offset > size) {
      break;
    }
    const char *start = buf + offset;
    size_t remaining = size - offset;
    const char *nul = (const char *)memchr(start, '\0', remaining);
    size_t len = nul ? (size_t)(nul - start) : remaining;
    napi_value str;
    napi_create_string_utf8(env, start, len, &str);
    napi_set_element(env, arr, (uint32_t)i, str);
    offset += len + (nul ? 1 : 0);
  }
  return arr;
}

static napi_value create_uint8_array_copy(napi_env env, const void *src, size_t len) {
  void *ab_data = NULL;
  napi_value ab;
  if (napi_create_arraybuffer(env, len, &ab_data, &ab) != napi_ok) {
    return NULL;
  }
  if (len > 0 && src != NULL && ab_data != NULL) {
    memcpy(ab_data, src, len);
  }
  napi_value u8;
  if (napi_create_typedarray(env, napi_uint8_array, len, ab, 0, &u8) != napi_ok) {
    return NULL;
  }
  return u8;
}

// MARK: - Handle boxes

static void handle_box_finalize(napi_env env, void *data, void *hint) {
  (void)env;
  (void)hint;
  free(data);
}

static napi_value wrap_handle(napi_env env, void *ptr, const napi_type_tag *tag, HandleBox **out_box) {
  HandleBox *box = (HandleBox *)malloc(sizeof(HandleBox));
  if (!box) {
    return throw_error(env, "Out of memory");
  }
  box->ptr = ptr;
  napi_value obj;
  if (napi_create_external(env, box, handle_box_finalize, NULL, &obj) != napi_ok) {
    free(box);
    return NULL;
  }
  if (napi_type_tag_object(env, obj, tag) != napi_ok) {
    return NULL;
  }
  if (out_box) {
    *out_box = box;
  }
  return obj;
}

static bool unwrap_handle(
  napi_env env, napi_value val, const napi_type_tag *tag, bool allow_null, HandleBox **out_box) {
  napi_valuetype type;
  if (napi_typeof(env, val, &type) != napi_ok) {
    throw_type_error(env, "Expected native handle");
    return false;
  }
  if (type == napi_null || type == napi_undefined) {
    if (allow_null) {
      *out_box = NULL;
      return true;
    }
    throw_type_error(env, "Expected non-null native handle");
    return false;
  }
  bool matches = false;
  if (napi_check_object_type_tag(env, val, tag, &matches) != napi_ok || !matches) {
    throw_type_error(env, "Invalid SwiftMMKV handle type");
    return false;
  }
  HandleBox *box = NULL;
  if (napi_get_value_external(env, val, (void **)&box) != napi_ok || box == NULL) {
    throw_type_error(env, "Invalid SwiftMMKV handle");
    return false;
  }
  if (!allow_null && box->ptr == NULL) {
    throw_error(env, "SwiftMMKV handle has already been destroyed");
    return false;
  }
  *out_box = box;
  return true;
}

// Track active subscriptions per env so env teardown cancels them before env dies.
static void track_sub(EnvApi *ea, HandleBox *box) {
  SubNode *node = (SubNode *)malloc(sizeof(SubNode));
  if (!node) return;
  node->box = box;
  node->prev = NULL;
  node->next = ea->active_subs;
  if (ea->active_subs) {
    ea->active_subs->prev = node;
  }
  ea->active_subs = node;
}

static void untrack_sub(EnvApi *ea, HandleBox *box) {
  for (SubNode *n = ea->active_subs; n != NULL; n = n->next) {
    if (n->box == box) {
      if (n->prev) n->prev->next = n->next;
      else ea->active_subs = n->next;
      if (n->next) n->next->prev = n->prev;
      free(n);
      return;
    }
  }
}

// MARK: - Callbacks (thread-safe via TSFN + atomic dual refcount)

typedef enum CallbackKind {
  CB_CHANGE = 1,
  CB_LOG = 2,
  CB_INTEGRITY = 3,
} CallbackKind;

typedef struct CallbackContext {
  EnvApi *env_api;
  napi_threadsafe_function tsfn;
  napi_ref js_fn_ref;
  atomic_int refcount;
  CallbackKind kind;
} CallbackContext;

typedef struct CopiedChangePayload {
  char **keys;
  size_t key_count;
  bool is_external;
} CopiedChangePayload;

typedef struct CopiedLogPayload {
  int32_t level;
  char *text;
  char *file;
  char *function_name;
  int32_t line;
} CopiedLogPayload;

typedef struct CopiedIntegrityPayload {
  char *id;
  int32_t kind;
} CopiedIntegrityPayload;

static void free_change_payload(CopiedChangePayload *p) {
  if (!p) return;
  for (size_t i = 0; i < p->key_count; i++) {
    free(p->keys[i]);
  }
  free(p->keys);
  free(p);
}

static void free_log_payload(CopiedLogPayload *p) {
  if (!p) return;
  free(p->text);
  free(p->file);
  free(p->function_name);
  free(p);
}

static void free_integrity_payload(CopiedIntegrityPayload *p) {
  if (!p) return;
  free(p->id);
  free(p);
}

static void callback_ctx_release_one(CallbackContext *ctx) {
  if (atomic_fetch_sub(&ctx->refcount, 1) == 1) {
    free(ctx);
  }
}

static void on_c_context_release(void *raw_ctx) {
  CallbackContext *ctx = (CallbackContext *)raw_ctx;
  if (!ctx) return;
  if (ctx->tsfn) {
    napi_release_threadsafe_function(ctx->tsfn, napi_tsfn_release);
  }
  callback_ctx_release_one(ctx);
}

static void tsfn_finalize(napi_env env, void *finalize_data, void *finalize_hint) {
  (void)finalize_hint;
  CallbackContext *ctx = (CallbackContext *)finalize_data;
  if (!ctx) return;
  if (env != NULL && ctx->js_fn_ref != NULL) {
    napi_delete_reference(env, ctx->js_fn_ref);
    ctx->js_fn_ref = NULL;
  }
  callback_ctx_release_one(ctx);
}

static void invoke_js_payload(napi_env env, napi_value js_fn, CallbackKind kind, void *data) {
  if (env == NULL || js_fn == NULL) {
    if (kind == CB_CHANGE) free_change_payload((CopiedChangePayload *)data);
    else if (kind == CB_LOG) free_log_payload((CopiedLogPayload *)data);
    else if (kind == CB_INTEGRITY) free_integrity_payload((CopiedIntegrityPayload *)data);
    return;
  }

  napi_handle_scope scope;
  if (napi_open_handle_scope(env, &scope) != napi_ok) {
    if (kind == CB_CHANGE) free_change_payload((CopiedChangePayload *)data);
    else if (kind == CB_LOG) free_log_payload((CopiedLogPayload *)data);
    else if (kind == CB_INTEGRITY) free_integrity_payload((CopiedIntegrityPayload *)data);
    return;
  }

  napi_value undef;
  napi_get_undefined(env, &undef);

  if (kind == CB_CHANGE) {
    CopiedChangePayload *p = (CopiedChangePayload *)data;
    napi_value obj, keys_arr, is_ext;
    napi_create_object(env, &obj);
    napi_create_array_with_length(env, p->key_count, &keys_arr);
    for (size_t i = 0; i < p->key_count; i++) {
      napi_value ks;
      napi_create_string_utf8(env, p->keys[i], NAPI_AUTO_LENGTH, &ks);
      napi_set_element(env, keys_arr, (uint32_t)i, ks);
    }
    napi_get_boolean(env, p->is_external, &is_ext);
    napi_set_named_property(env, obj, "keys", keys_arr);
    napi_set_named_property(env, obj, "isExternal", is_ext);
    free_change_payload(p);

    napi_value argv[1] = {obj};
    napi_status st = napi_call_function(env, undef, js_fn, 1, argv, NULL);
    if (st == napi_pending_exception) {
      napi_value ignored;
      napi_get_and_clear_last_exception(env, &ignored);
    }
  } else if (kind == CB_LOG) {
    CopiedLogPayload *p = (CopiedLogPayload *)data;
    napi_value obj, level_v, text_v, file_v, fn_v, line_v;
    napi_create_object(env, &obj);
    napi_create_int32(env, p->level, &level_v);
    napi_create_string_utf8(env, p->text ? p->text : "", NAPI_AUTO_LENGTH, &text_v);
    napi_create_string_utf8(env, p->file ? p->file : "", NAPI_AUTO_LENGTH, &file_v);
    napi_create_string_utf8(env, p->function_name ? p->function_name : "", NAPI_AUTO_LENGTH, &fn_v);
    napi_create_int32(env, p->line, &line_v);
    napi_set_named_property(env, obj, "level", level_v);
    napi_set_named_property(env, obj, "text", text_v);
    napi_set_named_property(env, obj, "file", file_v);
    napi_set_named_property(env, obj, "functionName", fn_v);
    napi_set_named_property(env, obj, "line", line_v);
    free_log_payload(p);

    napi_value argv[1] = {obj};
    napi_status st = napi_call_function(env, undef, js_fn, 1, argv, NULL);
    if (st == napi_pending_exception) {
      napi_value ignored;
      napi_get_and_clear_last_exception(env, &ignored);
    }
  } else if (kind == CB_INTEGRITY) {
    CopiedIntegrityPayload *p = (CopiedIntegrityPayload *)data;
    napi_value id_v, kind_v;
    napi_create_string_utf8(env, p->id ? p->id : "", NAPI_AUTO_LENGTH, &id_v);
    napi_create_int32(env, p->kind, &kind_v);
    free_integrity_payload(p);

    napi_value argv[2] = {id_v, kind_v};
    napi_status st = napi_call_function(env, undef, js_fn, 2, argv, NULL);
    if (st == napi_pending_exception) {
      napi_value ignored;
      napi_get_and_clear_last_exception(env, &ignored);
    }
  }

  napi_close_handle_scope(env, scope);
}

static void tsfn_call_js(napi_env env, napi_value js_cb, void *context, void *data) {
  CallbackContext *ctx = (CallbackContext *)context;
  invoke_js_payload(env, js_cb, ctx->kind, data);
}

static void dispatch_payload(CallbackContext *ctx, void *payload) {
  if (!ctx || !payload) return;
  EnvApi *ea = ctx->env_api;
  if (atomic_load(&ea->closing)) {
    invoke_js_payload(NULL, NULL, ctx->kind, payload);
    return;
  }
  if (pthread_equal(pthread_self(), ea->owner_thread)) {
    napi_env env = ea->env;
    napi_handle_scope scope;
    if (napi_open_handle_scope(env, &scope) == napi_ok) {
      napi_value fn = NULL;
      if (ctx->js_fn_ref != NULL &&
          napi_get_reference_value(env, ctx->js_fn_ref, &fn) == napi_ok &&
          fn != NULL) {
        invoke_js_payload(env, fn, ctx->kind, payload);
      } else {
        invoke_js_payload(NULL, NULL, ctx->kind, payload);
      }
      napi_close_handle_scope(env, scope);
    } else {
      invoke_js_payload(NULL, NULL, ctx->kind, payload);
    }
  } else {
    napi_status st = napi_call_threadsafe_function(ctx->tsfn, payload, napi_tsfn_blocking);
    if (st != napi_ok) {
      invoke_js_payload(NULL, NULL, ctx->kind, payload);
    }
  }
}

static char *c_strdup(const char *s) {
  if (!s) return NULL;
  size_t len = strlen(s);
  char *copy = (char *)malloc(len + 1);
  if (copy) memcpy(copy, s, len + 1);
  return copy;
}

static void c_change_trampoline(void *raw_ctx, const swiftmmkv_change_batch *batch) {
  CallbackContext *ctx = (CallbackContext *)raw_ctx;
  if (!ctx || !batch) return;
  CopiedChangePayload *p = (CopiedChangePayload *)malloc(sizeof(CopiedChangePayload));
  if (!p) return;
  p->key_count = batch->key_count;
  p->is_external = batch->is_external;
  p->keys = NULL;
  if (batch->key_count > 0 && batch->keys != NULL) {
    p->keys = (char **)calloc(batch->key_count, sizeof(char *));
    if (!p->keys) {
      free(p);
      return;
    }
    for (size_t i = 0; i < batch->key_count; i++) {
      p->keys[i] = c_strdup(batch->keys[i] ? batch->keys[i] : "");
    }
  }
  dispatch_payload(ctx, p);
}

static void c_log_trampoline(
  void *raw_ctx, swiftmmkv_log_level level, const char *text, const char *file,
  const char *function_name, int32_t line) {
  CallbackContext *ctx = (CallbackContext *)raw_ctx;
  if (!ctx) return;
  CopiedLogPayload *p = (CopiedLogPayload *)malloc(sizeof(CopiedLogPayload));
  if (!p) return;
  p->level = level;
  p->text = c_strdup(text);
  p->file = c_strdup(file);
  p->function_name = c_strdup(function_name);
  p->line = line;
  dispatch_payload(ctx, p);
}

static void c_integrity_trampoline(
  void *raw_ctx, const char *id, swiftmmkv_integrity_failure_kind kind) {
  CallbackContext *ctx = (CallbackContext *)raw_ctx;
  if (!ctx) return;
  CopiedIntegrityPayload *p = (CopiedIntegrityPayload *)malloc(sizeof(CopiedIntegrityPayload));
  if (!p) return;
  p->id = c_strdup(id);
  p->kind = kind;
  dispatch_payload(ctx, p);
}

static CallbackContext *create_callback_context(
  napi_env env, EnvApi *ea, napi_value js_fn, CallbackKind kind) {
  napi_valuetype type;
  if (napi_typeof(env, js_fn, &type) != napi_ok || type != napi_function) {
    throw_type_error(env, "Expected a callback function");
    return NULL;
  }
  CallbackContext *ctx = (CallbackContext *)calloc(1, sizeof(CallbackContext));
  if (!ctx) {
    throw_error(env, "Out of memory");
    return NULL;
  }
  ctx->env_api = ea;
  ctx->kind = kind;
  atomic_init(&ctx->refcount, 2);

  if (napi_create_reference(env, js_fn, 1, &ctx->js_fn_ref) != napi_ok) {
    free(ctx);
    throw_error(env, "Failed to retain callback reference");
    return NULL;
  }

  napi_value resource_name;
  napi_create_string_utf8(env, "swiftmmkv.callback", NAPI_AUTO_LENGTH, &resource_name);
  if (napi_create_threadsafe_function(
        env, js_fn, NULL, resource_name, 0, 1, ctx, tsfn_finalize, ctx, tsfn_call_js, &ctx->tsfn) !=
      napi_ok) {
    napi_delete_reference(env, ctx->js_fn_ref);
    free(ctx);
    throw_error(env, "Failed to create threadsafe function");
    return NULL;
  }
  // Do not keep Node's event loop alive solely because of a subscription.
  napi_unref_threadsafe_function(env, ctx->tsfn);
  return ctx;
}

// MARK: - N-API wrappers for every function in swiftmmkv.h

#define GET_ARGS_0()                                                                               \
  EnvApi *ea = NULL;                                                                               \
  size_t argc = 0;                                                                                 \
  napi_get_cb_info(env, info, &argc, NULL, NULL, (void **)&ea);

#define GET_ARGS(N)                                                                                \
  EnvApi *ea = NULL;                                                                               \
  size_t argc = (N);                                                                               \
  napi_value args[(N)];                                                                            \
  napi_get_cb_info(env, info, &argc, args, NULL, (void **)&ea);                                    \
  if (argc < (N)) return throw_type_error(env, "Not enough arguments");

// Version & status
static napi_value fn_abi_version(napi_env env, napi_callback_info info) {
  GET_ARGS_0();
  napi_value out;
  napi_create_uint32(env, ea->api.abi_version(), &out);
  return out;
}

static napi_value fn_status_message(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  int32_t st = 0;
  if (!get_int32_arg(env, args[0], &st)) return NULL;
  const char *msg = ea->api.status_message(st);
  napi_value out;
  napi_create_string_utf8(env, msg ? msg : "", NAPI_AUTO_LENGTH, &out);
  return out;
}

// Expiry
static napi_value fn_expiry_never(napi_env env, napi_callback_info info) {
  GET_ARGS_0();
  napi_value out;
  napi_create_bigint_uint64(env, ea->api.expiry_never(), &out);
  return out;
}

static napi_value fn_expiry_after(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  double sec = 0;
  if (!get_double_arg(env, args[0], &sec)) return NULL;
  napi_value out;
  napi_create_bigint_uint64(env, ea->api.expiry_after(sec), &out);
  return out;
}

static napi_value fn_expiry_at(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  double sec = 0;
  if (!get_double_arg(env, args[0], &sec)) return NULL;
  napi_value out;
  napi_create_bigint_uint64(env, ea->api.expiry_at(sec), &out);
  return out;
}

// Configuration
static napi_value fn_config_create(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  char *dir = dup_js_string(env, args[0], NULL);
  if (!dir) return NULL;
  int32_t mode = 0;
  if (!get_int32_arg(env, args[1], &mode)) {
    free(dir);
    return NULL;
  }
  swiftmmkv_configuration *cfg = ea->api.configuration_create(dir, mode);
  free(dir);
  return wrap_handle(env, cfg, &TAG_CONFIG, NULL);
}

static napi_value fn_config_create_temporary(napi_env env, napi_callback_info info) {
  GET_ARGS_0();
  swiftmmkv_configuration *cfg = ea->api.configuration_create_temporary();
  return wrap_handle(env, cfg, &TAG_CONFIG, NULL);
}

static napi_value fn_config_destroy(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_CONFIG, true, &box)) return NULL;
  if (box && box->ptr) {
    ea->api.configuration_destroy((swiftmmkv_configuration *)box->ptr);
    box->ptr = NULL;
  }
  return get_undefined(env);
}

static napi_value fn_config_set_id(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_CONFIG, false, &box)) return NULL;
  char *id = dup_js_string(env, args[1], NULL);
  if (!id) return NULL;
  ea->api.configuration_set_id((swiftmmkv_configuration *)box->ptr, id);
  free(id);
  return get_undefined(env);
}

static napi_value fn_config_set_directory(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_CONFIG, false, &box)) return NULL;
  char *dir = dup_js_string(env, args[1], NULL);
  if (!dir) return NULL;
  ea->api.configuration_set_directory((swiftmmkv_configuration *)box->ptr, dir);
  free(dir);
  return get_undefined(env);
}

static napi_value fn_config_directory(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_CONFIG, false, &box)) return NULL;
  const swiftmmkv_configuration *cfg = (const swiftmmkv_configuration *)box->ptr;

  char stack_buf[256];
  size_t out_len = 0;
  ea->api.configuration_directory(cfg, stack_buf, sizeof(stack_buf), &out_len);
  if (out_len < sizeof(stack_buf)) {
    napi_value out;
    napi_create_string_utf8(env, stack_buf, out_len, &out);
    return out;
  }
  for (int attempt = 0; attempt < 16; attempt++) {
    size_t cap = out_len + 1;
    char *heap = (char *)malloc(cap);
    if (!heap) return throw_error(env, "Out of memory");
    size_t actual = 0;
    ea->api.configuration_directory(cfg, heap, cap, &actual);
    if (actual < cap) {
      napi_value out;
      napi_create_string_utf8(env, heap, actual, &out);
      free(heap);
      return out;
    }
    free(heap);
    out_len = actual;
  }
  return throw_error(env, "Failed to read configuration directory after retries");
}

static napi_value fn_config_set_mode(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_CONFIG, false, &box)) return NULL;
  int32_t mode = 0;
  if (!get_int32_arg(env, args[1], &mode)) return NULL;
  ea->api.configuration_set_mode((swiftmmkv_configuration *)box->ptr, mode);
  return get_undefined(env);
}

static napi_value fn_config_set_read_only(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_CONFIG, false, &box)) return NULL;
  bool ro = false;
  if (!get_bool_arg(env, args[1], &ro)) return NULL;
  ea->api.configuration_set_read_only((swiftmmkv_configuration *)box->ptr, ro);
  return get_undefined(env);
}

static napi_value fn_config_set_encryption(napi_env env, napi_callback_info info) {
  GET_ARGS(3);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_CONFIG, false, &box)) return NULL;
  int32_t enc = 0;
  if (!get_int32_arg(env, args[1], &enc)) return NULL;
  const void *key = NULL;
  size_t key_len = 0;
  if (!get_nullable_bytes_arg(env, args[2], &key, &key_len)) return NULL;
  ea->api.configuration_set_encryption((swiftmmkv_configuration *)box->ptr, enc, key, key_len);
  return get_undefined(env);
}

static napi_value fn_config_set_expected_capacity(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_CONFIG, false, &box)) return NULL;
  size_t bytes = 0;
  if (!get_size_arg(env, args[1], &bytes)) return NULL;
  ea->api.configuration_set_expected_capacity((swiftmmkv_configuration *)box->ptr, bytes);
  return get_undefined(env);
}

static napi_value fn_config_set_recovery(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_CONFIG, false, &box)) return NULL;
  int32_t rec = 0;
  if (!get_int32_arg(env, args[1], &rec)) return NULL;
  ea->api.configuration_set_recovery((swiftmmkv_configuration *)box->ptr, rec);
  return get_undefined(env);
}

static napi_value fn_config_set_file_protection(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_CONFIG, false, &box)) return NULL;
  int32_t prot = 0;
  if (!get_int32_arg(env, args[1], &prot)) return NULL;
  ea->api.configuration_set_file_protection((swiftmmkv_configuration *)box->ptr, prot);
  return get_undefined(env);
}

static napi_value fn_config_set_compare_before_set(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_CONFIG, false, &box)) return NULL;
  bool enabled = false;
  if (!get_bool_arg(env, args[1], &enabled)) return NULL;
  ea->api.configuration_set_compare_before_set((swiftmmkv_configuration *)box->ptr, enabled);
  return get_undefined(env);
}

static napi_value fn_config_set_item_size_limit(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_CONFIG, false, &box)) return NULL;
  size_t bytes = 0;
  if (!get_size_arg(env, args[1], &bytes)) return NULL;
  ea->api.configuration_set_item_size_limit((swiftmmkv_configuration *)box->ptr, bytes);
  return get_undefined(env);
}

static napi_value fn_config_set_default_expiry(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_CONFIG, false, &box)) return NULL;
  uint64_t exp = 0;
  if (!get_uint64_arg(env, args[1], &exp)) return NULL;
  ea->api.configuration_set_default_expiry((swiftmmkv_configuration *)box->ptr, exp);
  return get_undefined(env);
}

// Store open / destroy
static napi_value fn_store_open(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *cfg_box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_CONFIG, false, &cfg_box)) return NULL;
  swiftmmkv_store *store = NULL;
  swiftmmkv_status status =
    ea->api.store_open((const swiftmmkv_configuration *)cfg_box->ptr, &store);

  napi_value obj, st_v, store_v;
  napi_create_object(env, &obj);
  napi_create_int32(env, status, &st_v);
  if (status == SWIFTMMKV_OK && store != NULL) {
    store_v = wrap_handle(env, store, &TAG_STORE, NULL);
    if (!store_v) {
      ea->api.store_destroy(store);
      return NULL;
    }
  } else {
    napi_get_null(env, &store_v);
  }
  napi_set_named_property(env, obj, "status", st_v);
  napi_set_named_property(env, obj, "store", store_v);
  return obj;
}

static napi_value fn_store_destroy(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, true, &box)) return NULL;
  if (box && box->ptr) {
    ea->api.store_destroy((swiftmmkv_store *)box->ptr);
    box->ptr = NULL;
  }
  return get_undefined(env);
}

// Writes
static napi_value fn_store_set_bool(napi_env env, napi_callback_info info) {
  GET_ARGS(4);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  bool val = false;
  uint64_t exp = 0;
  if (!get_bool_arg(env, args[2], &val) || !get_uint64_arg(env, args[3], &exp)) {
    free(key);
    return NULL;
  }
  bool ok = ea->api.store_set_bool((swiftmmkv_store *)box->ptr, key, val, exp);
  free(key);
  napi_value out;
  napi_get_boolean(env, ok, &out);
  return out;
}

static napi_value fn_store_set_int32(napi_env env, napi_callback_info info) {
  GET_ARGS(4);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  int32_t val = 0;
  uint64_t exp = 0;
  if (!get_int32_arg(env, args[2], &val) || !get_uint64_arg(env, args[3], &exp)) {
    free(key);
    return NULL;
  }
  bool ok = ea->api.store_set_int32((swiftmmkv_store *)box->ptr, key, val, exp);
  free(key);
  napi_value out;
  napi_get_boolean(env, ok, &out);
  return out;
}

static napi_value fn_store_set_uint32(napi_env env, napi_callback_info info) {
  GET_ARGS(4);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  uint32_t val = 0;
  uint64_t exp = 0;
  if (!get_uint32_arg(env, args[2], &val) || !get_uint64_arg(env, args[3], &exp)) {
    free(key);
    return NULL;
  }
  bool ok = ea->api.store_set_uint32((swiftmmkv_store *)box->ptr, key, val, exp);
  free(key);
  napi_value out;
  napi_get_boolean(env, ok, &out);
  return out;
}

static napi_value fn_store_set_int64(napi_env env, napi_callback_info info) {
  GET_ARGS(4);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  int64_t val = 0;
  uint64_t exp = 0;
  if (!get_int64_arg(env, args[2], &val) || !get_uint64_arg(env, args[3], &exp)) {
    free(key);
    return NULL;
  }
  bool ok = ea->api.store_set_int64((swiftmmkv_store *)box->ptr, key, val, exp);
  free(key);
  napi_value out;
  napi_get_boolean(env, ok, &out);
  return out;
}

static napi_value fn_store_set_uint64(napi_env env, napi_callback_info info) {
  GET_ARGS(4);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  uint64_t val = 0;
  uint64_t exp = 0;
  if (!get_uint64_arg(env, args[2], &val) || !get_uint64_arg(env, args[3], &exp)) {
    free(key);
    return NULL;
  }
  bool ok = ea->api.store_set_uint64((swiftmmkv_store *)box->ptr, key, val, exp);
  free(key);
  napi_value out;
  napi_get_boolean(env, ok, &out);
  return out;
}

static napi_value fn_store_set_float(napi_env env, napi_callback_info info) {
  GET_ARGS(4);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  double val = 0;
  uint64_t exp = 0;
  if (!get_double_arg(env, args[2], &val) || !get_uint64_arg(env, args[3], &exp)) {
    free(key);
    return NULL;
  }
  bool ok = ea->api.store_set_float((swiftmmkv_store *)box->ptr, key, (float)val, exp);
  free(key);
  napi_value out;
  napi_get_boolean(env, ok, &out);
  return out;
}

static napi_value fn_store_set_double(napi_env env, napi_callback_info info) {
  GET_ARGS(4);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  double val = 0;
  uint64_t exp = 0;
  if (!get_double_arg(env, args[2], &val) || !get_uint64_arg(env, args[3], &exp)) {
    free(key);
    return NULL;
  }
  bool ok = ea->api.store_set_double((swiftmmkv_store *)box->ptr, key, val, exp);
  free(key);
  napi_value out;
  napi_get_boolean(env, ok, &out);
  return out;
}

static napi_value fn_store_set_string(napi_env env, napi_callback_info info) {
  GET_ARGS(4);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  char *val = dup_js_string(env, args[2], NULL);
  if (!val) {
    free(key);
    return NULL;
  }
  uint64_t exp = 0;
  if (!get_uint64_arg(env, args[3], &exp)) {
    free(key);
    free(val);
    return NULL;
  }
  bool ok = ea->api.store_set_string((swiftmmkv_store *)box->ptr, key, val, exp);
  free(key);
  free(val);
  napi_value out;
  napi_get_boolean(env, ok, &out);
  return out;
}

static napi_value fn_store_set_bytes(napi_env env, napi_callback_info info) {
  GET_ARGS(4);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  const void *bytes = NULL;
  size_t count = 0;
  uint64_t exp = 0;
  if (!get_nullable_bytes_arg(env, args[2], &bytes, &count) ||
      !get_uint64_arg(env, args[3], &exp)) {
    free(key);
    return NULL;
  }
  bool ok = ea->api.store_set_bytes((swiftmmkv_store *)box->ptr, key, bytes, count, exp);
  free(key);
  napi_value out;
  napi_get_boolean(env, ok, &out);
  return out;
}

static napi_value fn_store_set_strings(napi_env env, napi_callback_info info) {
  GET_ARGS(4);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  char *packed = NULL;
  size_t size = 0;
  uint64_t exp = 0;
  if (!pack_js_string_array(env, args[2], &packed, &size) ||
      !get_uint64_arg(env, args[3], &exp)) {
    free(key);
    free(packed);
    return NULL;
  }
  bool ok = ea->api.store_set_strings((swiftmmkv_store *)box->ptr, key, packed, size, exp);
  free(key);
  free(packed);
  napi_value out;
  napi_get_boolean(env, ok, &out);
  return out;
}

// Reads
static napi_value fn_store_get_bool(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  bool val = false;
  bool found = ea->api.store_get_bool((swiftmmkv_store *)box->ptr, key, &val);
  free(key);
  if (!found) return get_undefined(env);
  napi_value out;
  napi_get_boolean(env, val, &out);
  return out;
}

static napi_value fn_store_get_int32(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  int32_t val = 0;
  bool found = ea->api.store_get_int32((swiftmmkv_store *)box->ptr, key, &val);
  free(key);
  if (!found) return get_undefined(env);
  napi_value out;
  napi_create_int32(env, val, &out);
  return out;
}

static napi_value fn_store_get_uint32(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  uint32_t val = 0;
  bool found = ea->api.store_get_uint32((swiftmmkv_store *)box->ptr, key, &val);
  free(key);
  if (!found) return get_undefined(env);
  napi_value out;
  napi_create_uint32(env, val, &out);
  return out;
}

static napi_value fn_store_get_int64(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  int64_t val = 0;
  bool found = ea->api.store_get_int64((swiftmmkv_store *)box->ptr, key, &val);
  free(key);
  if (!found) return get_undefined(env);
  napi_value out;
  napi_create_bigint_int64(env, val, &out);
  return out;
}

static napi_value fn_store_get_uint64(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  uint64_t val = 0;
  bool found = ea->api.store_get_uint64((swiftmmkv_store *)box->ptr, key, &val);
  free(key);
  if (!found) return get_undefined(env);
  napi_value out;
  napi_create_bigint_uint64(env, val, &out);
  return out;
}

static napi_value fn_store_get_float(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  float val = 0;
  bool found = ea->api.store_get_float((swiftmmkv_store *)box->ptr, key, &val);
  free(key);
  if (!found) return get_undefined(env);
  napi_value out;
  napi_create_double(env, (double)val, &out);
  return out;
}

static napi_value fn_store_get_double(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  double val = 0;
  bool found = ea->api.store_get_double((swiftmmkv_store *)box->ptr, key, &val);
  free(key);
  if (!found) return get_undefined(env);
  napi_value out;
  napi_create_double(env, val, &out);
  return out;
}

static napi_value fn_store_value_size(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  size_t sz = 0;
  bool found = ea->api.store_value_size((swiftmmkv_store *)box->ptr, key, &sz);
  free(key);
  if (!found) return get_undefined(env);
  napi_value out;
  napi_create_double(env, (double)sz, &out);
  return out;
}

static napi_value fn_store_get_string(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  swiftmmkv_store *store = (swiftmmkv_store *)box->ptr;

  char stack_buf[256];
  size_t out_len = 0;
  if (!ea->api.store_get_string(store, key, stack_buf, sizeof(stack_buf), &out_len)) {
    free(key);
    return get_undefined(env);
  }
  if (out_len < sizeof(stack_buf)) {
    free(key);
    napi_value out;
    napi_create_string_utf8(env, stack_buf, out_len, &out);
    return out;
  }
  for (int attempt = 0; attempt < 16; attempt++) {
    size_t cap = out_len + 1;
    char *heap = (char *)malloc(cap);
    if (!heap) {
      free(key);
      return throw_error(env, "Out of memory");
    }
    size_t actual = 0;
    bool found = ea->api.store_get_string(store, key, heap, cap, &actual);
    if (!found) {
      free(heap);
      free(key);
      return get_undefined(env);
    }
    if (actual < cap) {
      napi_value out;
      napi_create_string_utf8(env, heap, actual, &out);
      free(heap);
      free(key);
      return out;
    }
    free(heap);
    out_len = actual;
  }
  free(key);
  return throw_error(env, "String value kept growing across retries");
}

static napi_value fn_store_get_bytes(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  swiftmmkv_store *store = (swiftmmkv_store *)box->ptr;

  uint8_t stack_buf[256];
  size_t out_count = 0;
  if (!ea->api.store_get_bytes(store, key, stack_buf, sizeof(stack_buf), &out_count)) {
    free(key);
    return get_undefined(env);
  }
  if (out_count <= sizeof(stack_buf)) {
    free(key);
    return create_uint8_array_copy(env, stack_buf, out_count);
  }
  for (int attempt = 0; attempt < 16; attempt++) {
    size_t cap = out_count;
    uint8_t *heap = (uint8_t *)malloc(cap > 0 ? cap : 1);
    if (!heap) {
      free(key);
      return throw_error(env, "Out of memory");
    }
    size_t actual = 0;
    bool found = ea->api.store_get_bytes(store, key, heap, cap, &actual);
    if (!found) {
      free(heap);
      free(key);
      return get_undefined(env);
    }
    if (actual <= cap) {
      napi_value out = create_uint8_array_copy(env, heap, actual);
      free(heap);
      free(key);
      return out;
    }
    free(heap);
    out_count = actual;
  }
  free(key);
  return throw_error(env, "Byte value kept growing across retries");
}

static napi_value fn_store_get_strings(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  swiftmmkv_store *store = (swiftmmkv_store *)box->ptr;

  char stack_buf[512];
  size_t out_size = 0, out_count = 0;
  if (!ea->api.store_get_strings(store, key, stack_buf, sizeof(stack_buf), &out_size, &out_count)) {
    free(key);
    return get_undefined(env);
  }
  if (out_size <= sizeof(stack_buf)) {
    free(key);
    return unpack_string_list(env, stack_buf, out_size, out_count);
  }
  for (int attempt = 0; attempt < 16; attempt++) {
    size_t cap = out_size;
    char *heap = (char *)malloc(cap > 0 ? cap : 1);
    if (!heap) {
      free(key);
      return throw_error(env, "Out of memory");
    }
    size_t actual_size = 0, actual_count = 0;
    bool found = ea->api.store_get_strings(store, key, heap, cap, &actual_size, &actual_count);
    if (!found) {
      free(heap);
      free(key);
      return get_undefined(env);
    }
    if (actual_size <= cap) {
      napi_value out = unpack_string_list(env, heap, actual_size, actual_count);
      free(heap);
      free(key);
      return out;
    }
    free(heap);
    out_size = actual_size;
  }
  free(key);
  return throw_error(env, "String list kept growing across retries");
}

// Keys & removal
static napi_value fn_store_contains(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  bool ok = ea->api.store_contains((swiftmmkv_store *)box->ptr, key);
  free(key);
  napi_value out;
  napi_get_boolean(env, ok, &out);
  return out;
}

static napi_value fn_store_count(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  napi_value out;
  napi_create_double(env, (double)ea->api.store_count((swiftmmkv_store *)box->ptr), &out);
  return out;
}

static napi_value fn_store_keys(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  swiftmmkv_store *store = (swiftmmkv_store *)box->ptr;

  char stack_buf[512];
  size_t out_size = 0, out_count = 0;
  ea->api.store_keys(store, stack_buf, sizeof(stack_buf), &out_size, &out_count);
  if (out_size <= sizeof(stack_buf)) {
    return unpack_string_list(env, stack_buf, out_size, out_count);
  }
  for (int attempt = 0; attempt < 16; attempt++) {
    size_t cap = out_size;
    char *heap = (char *)malloc(cap > 0 ? cap : 1);
    if (!heap) return throw_error(env, "Out of memory");
    size_t actual_size = 0, actual_count = 0;
    ea->api.store_keys(store, heap, cap, &actual_size, &actual_count);
    if (actual_size <= cap) {
      napi_value out = unpack_string_list(env, heap, actual_size, actual_count);
      free(heap);
      return out;
    }
    free(heap);
    out_size = actual_size;
  }
  return throw_error(env, "Key list kept growing across retries");
}

static napi_value fn_store_keys_under(napi_env env, napi_callback_info info) {
  GET_ARGS(3);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *prefix = dup_js_string(env, args[1], NULL);
  if (!prefix) return NULL;
  char *sep = NULL;
  if (!dup_nullable_js_string(env, args[2], &sep)) {
    free(prefix);
    return NULL;
  }
  swiftmmkv_store *store = (swiftmmkv_store *)box->ptr;

  char stack_buf[512];
  size_t out_size = 0, out_count = 0;
  ea->api.store_keys_under(store, prefix, sep, stack_buf, sizeof(stack_buf), &out_size, &out_count);
  if (out_size <= sizeof(stack_buf)) {
    free(prefix);
    free(sep);
    return unpack_string_list(env, stack_buf, out_size, out_count);
  }
  for (int attempt = 0; attempt < 16; attempt++) {
    size_t cap = out_size;
    char *heap = (char *)malloc(cap > 0 ? cap : 1);
    if (!heap) {
      free(prefix);
      free(sep);
      return throw_error(env, "Out of memory");
    }
    size_t actual_size = 0, actual_count = 0;
    ea->api.store_keys_under(store, prefix, sep, heap, cap, &actual_size, &actual_count);
    if (actual_size <= cap) {
      napi_value out = unpack_string_list(env, heap, actual_size, actual_count);
      free(heap);
      free(prefix);
      free(sep);
      return out;
    }
    free(heap);
    out_size = actual_size;
  }
  free(prefix);
  free(sep);
  return throw_error(env, "Key list under prefix kept growing across retries");
}

static napi_value fn_store_remove(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  bool removed = ea->api.store_remove((swiftmmkv_store *)box->ptr, key);
  free(key);
  napi_value out;
  napi_get_boolean(env, removed, &out);
  return out;
}

static napi_value fn_store_remove_many(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *packed = NULL;
  size_t size = 0;
  if (!pack_js_string_array(env, args[1], &packed, &size)) return NULL;
  ea->api.store_remove_many((swiftmmkv_store *)box->ptr, packed, size);
  free(packed);
  return get_undefined(env);
}

static napi_value fn_store_remove_under(napi_env env, napi_callback_info info) {
  GET_ARGS(3);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *prefix = dup_js_string(env, args[1], NULL);
  if (!prefix) return NULL;
  char *sep = NULL;
  if (!dup_nullable_js_string(env, args[2], &sep)) {
    free(prefix);
    return NULL;
  }
  ea->api.store_remove_under((swiftmmkv_store *)box->ptr, prefix, sep);
  free(prefix);
  free(sep);
  return get_undefined(env);
}

static napi_value fn_store_remove_all(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  bool keeping = false;
  if (!get_bool_arg(env, args[1], &keeping)) return NULL;
  ea->api.store_remove_all((swiftmmkv_store *)box->ptr, keeping);
  return get_undefined(env);
}

static napi_value fn_store_import_all(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *dst = NULL, *src = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &dst)) return NULL;
  if (!unwrap_handle(env, args[1], &TAG_STORE, false, &src)) return NULL;
  size_t count = ea->api.store_import_all((swiftmmkv_store *)dst->ptr, (swiftmmkv_store *)src->ptr);
  napi_value out;
  napi_create_double(env, (double)count, &out);
  return out;
}

// Exclusive access
typedef struct LockedCallState {
  napi_env env;
  napi_value js_store;
  napi_value js_body;
  napi_ref exception_ref;
  bool has_exception;
} LockedCallState;

static void c_locked_trampoline(void *context, swiftmmkv_store *store) {
  (void)store;
  LockedCallState *st = (LockedCallState *)context;
  napi_handle_scope scope;
  if (napi_open_handle_scope(st->env, &scope) != napi_ok) {
    return;
  }
  napi_value undef;
  napi_get_undefined(st->env, &undef);
  napi_value argv[1] = {st->js_store};
  napi_status call_st = napi_call_function(st->env, undef, st->js_body, 1, argv, NULL);
  if (call_st == napi_pending_exception) {
    napi_value exc;
    if (napi_get_and_clear_last_exception(st->env, &exc) == napi_ok) {
      napi_create_reference(st->env, exc, 1, &st->exception_ref);
      st->has_exception = true;
    }
  }
  napi_close_handle_scope(st->env, scope);
}

static napi_value fn_store_with_exclusive_lock(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  napi_valuetype fn_type;
  if (napi_typeof(env, args[1], &fn_type) != napi_ok || fn_type != napi_function) {
    return throw_type_error(env, "Expected a callback function");
  }
  LockedCallState st = {
    .env = env,
    .js_store = args[0],
    .js_body = args[1],
    .exception_ref = NULL,
    .has_exception = false,
  };
  ea->api.store_with_exclusive_lock((swiftmmkv_store *)box->ptr, &st, c_locked_trampoline);
  if (st.has_exception && st.exception_ref != NULL) {
    napi_value exc;
    napi_get_reference_value(env, st.exception_ref, &exc);
    napi_delete_reference(env, st.exception_ref);
    napi_throw(env, exc);
    return NULL;
  }
  return get_undefined(env);
}

static napi_value fn_store_lock_exclusive(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  bool ok = ea->api.store_lock_exclusive((swiftmmkv_store *)box->ptr);
  napi_value out;
  napi_get_boolean(env, ok, &out);
  return out;
}

static napi_value fn_store_unlock_exclusive(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  bool ok = ea->api.store_unlock_exclusive((swiftmmkv_store *)box->ptr);
  napi_value out;
  napi_get_boolean(env, ok, &out);
  return out;
}

// Changes & subscriptions
static napi_value fn_subscription_cancel(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_SUB, true, &box)) return NULL;
  if (box && box->ptr) {
    untrack_sub(ea, box);
    swiftmmkv_subscription *sub = (swiftmmkv_subscription *)box->ptr;
    box->ptr = NULL;
    ea->api.subscription_cancel(sub);
  }
  return get_undefined(env);
}

static napi_value fn_store_subscribe(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  CallbackContext *ctx = create_callback_context(env, ea, args[1], CB_CHANGE);
  if (!ctx) return NULL;
  swiftmmkv_subscription *sub =
    ea->api.store_subscribe((swiftmmkv_store *)box->ptr, ctx, c_change_trampoline, on_c_context_release);
  HandleBox *sub_box = NULL;
  napi_value wrapped = wrap_handle(env, sub, &TAG_SUB, &sub_box);
  if (!wrapped) {
    ea->api.subscription_cancel(sub);
    return NULL;
  }
  track_sub(ea, sub_box);
  return wrapped;
}

static napi_value fn_store_subscribe_key(napi_env env, napi_callback_info info) {
  GET_ARGS(3);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *key = dup_js_string(env, args[1], NULL);
  if (!key) return NULL;
  CallbackContext *ctx = create_callback_context(env, ea, args[2], CB_CHANGE);
  if (!ctx) {
    free(key);
    return NULL;
  }
  swiftmmkv_subscription *sub = ea->api.store_subscribe_key(
    (swiftmmkv_store *)box->ptr, key, ctx, c_change_trampoline, on_c_context_release);
  free(key);
  HandleBox *sub_box = NULL;
  napi_value wrapped = wrap_handle(env, sub, &TAG_SUB, &sub_box);
  if (!wrapped) {
    ea->api.subscription_cancel(sub);
    return NULL;
  }
  track_sub(ea, sub_box);
  return wrapped;
}

static napi_value fn_store_subscribe_under(napi_env env, napi_callback_info info) {
  GET_ARGS(4);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *prefix = dup_js_string(env, args[1], NULL);
  if (!prefix) return NULL;
  char *sep = NULL;
  if (!dup_nullable_js_string(env, args[2], &sep)) {
    free(prefix);
    return NULL;
  }
  CallbackContext *ctx = create_callback_context(env, ea, args[3], CB_CHANGE);
  if (!ctx) {
    free(prefix);
    free(sep);
    return NULL;
  }
  swiftmmkv_subscription *sub = ea->api.store_subscribe_under(
    (swiftmmkv_store *)box->ptr, prefix, sep, ctx, c_change_trampoline, on_c_context_release);
  free(prefix);
  free(sep);
  HandleBox *sub_box = NULL;
  napi_value wrapped = wrap_handle(env, sub, &TAG_SUB, &sub_box);
  if (!wrapped) {
    ea->api.subscription_cancel(sub);
    return NULL;
  }
  track_sub(ea, sub_box);
  return wrapped;
}

static napi_value fn_store_check_for_external_changes(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  ea->api.store_check_for_external_changes((swiftmmkv_store *)box->ptr);
  return get_undefined(env);
}

// Suspension & closing
static napi_value fn_store_is_suspended(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  napi_value out;
  napi_get_boolean(env, ea->api.store_is_suspended((swiftmmkv_store *)box->ptr), &out);
  return out;
}

static napi_value fn_store_suspend(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  ea->api.store_suspend((swiftmmkv_store *)box->ptr);
  return get_undefined(env);
}

static napi_value fn_store_resume(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  ea->api.store_resume((swiftmmkv_store *)box->ptr);
  return get_undefined(env);
}

static napi_value fn_store_is_closed(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  napi_value out;
  napi_get_boolean(env, ea->api.store_is_closed((swiftmmkv_store *)box->ptr), &out);
  return out;
}

static napi_value fn_store_close(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  ea->api.store_close((swiftmmkv_store *)box->ptr);
  return get_undefined(env);
}

// Maintenance & backup
static napi_value fn_store_byte_size(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  napi_value out;
  napi_create_double(env, (double)ea->api.store_byte_size((swiftmmkv_store *)box->ptr), &out);
  return out;
}

static napi_value fn_store_used_byte_size(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  napi_value out;
  napi_create_double(env, (double)ea->api.store_used_byte_size((swiftmmkv_store *)box->ptr), &out);
  return out;
}

static napi_value fn_store_trim(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  ea->api.store_trim((swiftmmkv_store *)box->ptr);
  return get_undefined(env);
}

static napi_value fn_store_release_memory(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  ea->api.store_release_memory((swiftmmkv_store *)box->ptr);
  return get_undefined(env);
}

static napi_value fn_store_sync(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  ea->api.store_sync((swiftmmkv_store *)box->ptr);
  return get_undefined(env);
}

static napi_value fn_store_is_expiry_enabled(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  napi_value out;
  napi_get_boolean(env, ea->api.store_is_expiry_enabled((swiftmmkv_store *)box->ptr), &out);
  return out;
}

static napi_value fn_store_disable_expiry(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  napi_value out;
  napi_create_int32(env, ea->api.store_disable_expiry((swiftmmkv_store *)box->ptr), &out);
  return out;
}

static napi_value fn_store_rekey(napi_env env, napi_callback_info info) {
  GET_ARGS(3);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  int32_t enc = 0;
  if (!get_int32_arg(env, args[1], &enc)) return NULL;
  const void *key = NULL;
  size_t key_len = 0;
  if (!get_nullable_bytes_arg(env, args[2], &key, &key_len)) return NULL;
  napi_value out;
  napi_create_int32(env, ea->api.store_rekey((swiftmmkv_store *)box->ptr, enc, key, key_len), &out);
  return out;
}

static napi_value fn_store_back_up(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *backup = dup_js_string(env, args[1], NULL);
  if (!backup) return NULL;
  swiftmmkv_status st = ea->api.store_back_up((swiftmmkv_store *)box->ptr, backup);
  free(backup);
  napi_value out;
  napi_create_int32(env, st, &out);
  return out;
}

static napi_value fn_store_restore(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  HandleBox *box = NULL;
  if (!unwrap_handle(env, args[0], &TAG_STORE, false, &box)) return NULL;
  char *backup = dup_js_string(env, args[1], NULL);
  if (!backup) return NULL;
  bool restored = false;
  swiftmmkv_status st = ea->api.store_restore((swiftmmkv_store *)box->ptr, backup, &restored);
  free(backup);
  napi_value obj, st_v, rest_v;
  napi_create_object(env, &obj);
  napi_create_int32(env, st, &st_v);
  napi_get_boolean(env, restored, &rest_v);
  napi_set_named_property(env, obj, "status", st_v);
  napi_set_named_property(env, obj, "restored", rest_v);
  return obj;
}

// Directories
static napi_value fn_dir_contains_store(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  char *dir = dup_js_string(env, args[0], NULL);
  if (!dir) return NULL;
  char *id = dup_js_string(env, args[1], NULL);
  if (!id) {
    free(dir);
    return NULL;
  }
  bool ok = ea->api.directory_contains_store(dir, id);
  free(dir);
  free(id);
  napi_value out;
  napi_get_boolean(env, ok, &out);
  return out;
}

static napi_value fn_dir_is_store_valid(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  char *dir = dup_js_string(env, args[0], NULL);
  if (!dir) return NULL;
  char *id = dup_js_string(env, args[1], NULL);
  if (!id) {
    free(dir);
    return NULL;
  }
  bool ok = ea->api.directory_is_store_valid(dir, id);
  free(dir);
  free(id);
  napi_value out;
  napi_get_boolean(env, ok, &out);
  return out;
}

static napi_value fn_dir_remove_store(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  char *dir = dup_js_string(env, args[0], NULL);
  if (!dir) return NULL;
  char *id = dup_js_string(env, args[1], NULL);
  if (!id) {
    free(dir);
    return NULL;
  }
  bool removed = false;
  swiftmmkv_status st = ea->api.directory_remove_store(dir, id, &removed);
  free(dir);
  free(id);
  napi_value obj, st_v, rem_v;
  napi_create_object(env, &obj);
  napi_create_int32(env, st, &st_v);
  napi_get_boolean(env, removed, &rem_v);
  napi_set_named_property(env, obj, "status", st_v);
  napi_set_named_property(env, obj, "removed", rem_v);
  return obj;
}

static napi_value fn_dir_remove_all_stores(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  char *dir = dup_js_string(env, args[0], NULL);
  if (!dir) return NULL;
  size_t count = 0;
  swiftmmkv_status st = ea->api.directory_remove_all_stores(dir, &count);
  free(dir);
  napi_value obj, st_v, cnt_v;
  napi_create_object(env, &obj);
  napi_create_int32(env, st, &st_v);
  napi_create_double(env, (double)count, &cnt_v);
  napi_set_named_property(env, obj, "status", st_v);
  napi_set_named_property(env, obj, "count", cnt_v);
  return obj;
}

static napi_value fn_dir_back_up_store(napi_env env, napi_callback_info info) {
  GET_ARGS(3);
  char *dir = dup_js_string(env, args[0], NULL);
  if (!dir) return NULL;
  char *id = dup_js_string(env, args[1], NULL);
  if (!id) {
    free(dir);
    return NULL;
  }
  char *backup = dup_js_string(env, args[2], NULL);
  if (!backup) {
    free(dir);
    free(id);
    return NULL;
  }
  bool backed_up = false;
  swiftmmkv_status st = ea->api.directory_back_up_store(dir, id, backup, &backed_up);
  free(dir);
  free(id);
  free(backup);
  napi_value obj, st_v, b_v;
  napi_create_object(env, &obj);
  napi_create_int32(env, st, &st_v);
  napi_get_boolean(env, backed_up, &b_v);
  napi_set_named_property(env, obj, "status", st_v);
  napi_set_named_property(env, obj, "backedUp", b_v);
  return obj;
}

static napi_value fn_dir_back_up_all_stores(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  char *dir = dup_js_string(env, args[0], NULL);
  if (!dir) return NULL;
  char *backup = dup_js_string(env, args[1], NULL);
  if (!backup) {
    free(dir);
    return NULL;
  }
  size_t count = 0;
  swiftmmkv_status st = ea->api.directory_back_up_all_stores(dir, backup, &count);
  free(dir);
  free(backup);
  napi_value obj, st_v, cnt_v;
  napi_create_object(env, &obj);
  napi_create_int32(env, st, &st_v);
  napi_create_double(env, (double)count, &cnt_v);
  napi_set_named_property(env, obj, "status", st_v);
  napi_set_named_property(env, obj, "count", cnt_v);
  return obj;
}

static napi_value fn_dir_restore_store(napi_env env, napi_callback_info info) {
  GET_ARGS(3);
  char *dir = dup_js_string(env, args[0], NULL);
  if (!dir) return NULL;
  char *id = dup_js_string(env, args[1], NULL);
  if (!id) {
    free(dir);
    return NULL;
  }
  char *backup = dup_js_string(env, args[2], NULL);
  if (!backup) {
    free(dir);
    free(id);
    return NULL;
  }
  bool restored = false;
  swiftmmkv_status st = ea->api.directory_restore_store(dir, id, backup, &restored);
  free(dir);
  free(id);
  free(backup);
  napi_value obj, st_v, r_v;
  napi_create_object(env, &obj);
  napi_create_int32(env, st, &st_v);
  napi_get_boolean(env, restored, &r_v);
  napi_set_named_property(env, obj, "status", st_v);
  napi_set_named_property(env, obj, "restored", r_v);
  return obj;
}

static napi_value fn_dir_restore_all_stores(napi_env env, napi_callback_info info) {
  GET_ARGS(2);
  char *dir = dup_js_string(env, args[0], NULL);
  if (!dir) return NULL;
  char *backup = dup_js_string(env, args[1], NULL);
  if (!backup) {
    free(dir);
    return NULL;
  }
  size_t count = 0;
  swiftmmkv_status st = ea->api.directory_restore_all_stores(dir, backup, &count);
  free(dir);
  free(backup);
  napi_value obj, st_v, cnt_v;
  napi_create_object(env, &obj);
  napi_create_int32(env, st, &st_v);
  napi_create_double(env, (double)count, &cnt_v);
  napi_set_named_property(env, obj, "status", st_v);
  napi_set_named_property(env, obj, "count", cnt_v);
  return obj;
}

// Logging & integrity failures
static napi_value fn_log_minimum_level(napi_env env, napi_callback_info info) {
  GET_ARGS_0();
  napi_value out;
  napi_create_int32(env, ea->api.log_minimum_level(), &out);
  return out;
}

static napi_value fn_log_set_minimum_level(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  int32_t level = 0;
  if (!get_int32_arg(env, args[0], &level)) return NULL;
  ea->api.log_set_minimum_level(level);
  return get_undefined(env);
}

static napi_value fn_log_set_handler(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  napi_valuetype type;
  if (napi_typeof(env, args[0], &type) != napi_ok) {
    return throw_type_error(env, "Expected function or null");
  }
  if (type == napi_null || type == napi_undefined) {
    ea->api.log_set_handler(NULL, NULL, NULL);
    ea->owns_log_handler = false;
    return get_undefined(env);
  }
  CallbackContext *ctx = create_callback_context(env, ea, args[0], CB_LOG);
  if (!ctx) return NULL;
  ea->owns_log_handler = true;
  ea->api.log_set_handler(ctx, c_log_trampoline, on_c_context_release);
  return get_undefined(env);
}

static napi_value fn_subscribe_to_integrity_failures(napi_env env, napi_callback_info info) {
  GET_ARGS(1);
  CallbackContext *ctx = create_callback_context(env, ea, args[0], CB_INTEGRITY);
  if (!ctx) return NULL;
  swiftmmkv_subscription *sub =
    ea->api.subscribe_to_integrity_failures(ctx, c_integrity_trampoline, on_c_context_release);
  HandleBox *sub_box = NULL;
  napi_value wrapped = wrap_handle(env, sub, &TAG_SUB, &sub_box);
  if (!wrapped) {
    ea->api.subscription_cancel(sub);
    return NULL;
  }
  track_sub(ea, sub_box);
  return wrapped;
}

// MARK: - Dynamic loading & env cleanup

static void env_api_cleanup(void *arg) {
  EnvApi *ea = (EnvApi *)arg;
  if (!ea) return;
  atomic_store(&ea->closing, true);
  while (ea->active_subs != NULL) {
    SubNode *n = ea->active_subs;
    ea->active_subs = n->next;
    if (n->box && n->box->ptr) {
      swiftmmkv_subscription *sub = (swiftmmkv_subscription *)n->box->ptr;
      n->box->ptr = NULL;
      ea->api.subscription_cancel(sub);
    }
    free(n);
  }
  if (ea->owns_log_handler) {
    ea->api.log_set_handler(NULL, NULL, NULL);
    ea->owns_log_handler = false;
  }
  // Intentionally do not dlclose libswiftmmkv: Swift runtime metadata stays registered per process.
  free(ea);
}

#define LOAD_SYM(field, sym_name)                                                                  \
  do {                                                                                             \
    void *sym = dlsym(dl, #sym_name);                                                              \
    if (!sym) {                                                                                    \
      free(ea);                                                                                    \
      return throw_error(env, "Missing symbol in libswiftmmkv: " #sym_name);                       \
    }                                                                                              \
    memcpy(&ea->api.field, &sym, sizeof(sym));                                                     \
  } while (0)

#define EXPORT_FN(js_name, c_fn)                                                                   \
  do {                                                                                             \
    napi_value fn;                                                                                 \
    if (napi_create_function(env, js_name, NAPI_AUTO_LENGTH, c_fn, ea, &fn) != napi_ok ||          \
        napi_set_named_property(env, obj, js_name, fn) != napi_ok) {                               \
      return NULL;                                                                                 \
    }                                                                                              \
  } while (0)

static napi_value fn_load_library(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value args[1];
  napi_get_cb_info(env, info, &argc, args, NULL, NULL);
  if (argc < 1) {
    return throw_type_error(env, "loadLibrary(path) requires a library path");
  }
  char *lib_path = dup_js_string(env, args[0], NULL);
  if (!lib_path) return NULL;

  void *dl = dlopen(lib_path, RTLD_NOW | RTLD_LOCAL);
  free(lib_path);
  if (!dl) {
    const char *err = dlerror();
    return throw_error(env, err ? err : "dlopen failed");
  }

  EnvApi *ea = (EnvApi *)calloc(1, sizeof(EnvApi));
  if (!ea) return throw_error(env, "Out of memory");
  ea->dl_handle = dl;
  ea->env = env;
  ea->owner_thread = pthread_self();
  atomic_init(&ea->closing, false);

  // Check ABI version first before requiring every symbol so ABI mismatches report cleanly.
  LOAD_SYM(abi_version, swiftmmkv_abi_version);
  uint32_t actual_abi = ea->api.abi_version();
  if (actual_abi != SWIFTMMKV_ABI_VERSION) {
    free(ea);
    return throw_error(env, "SwiftMMKV ABI version mismatch");
  }

  LOAD_SYM(status_message, swiftmmkv_status_message);
  LOAD_SYM(expiry_never, swiftmmkv_expiry_never);
  LOAD_SYM(expiry_after, swiftmmkv_expiry_after);
  LOAD_SYM(expiry_at, swiftmmkv_expiry_at);

  LOAD_SYM(configuration_create, swiftmmkv_configuration_create);
  LOAD_SYM(configuration_create_temporary, swiftmmkv_configuration_create_temporary);
  LOAD_SYM(configuration_destroy, swiftmmkv_configuration_destroy);
  LOAD_SYM(configuration_set_id, swiftmmkv_configuration_set_id);
  LOAD_SYM(configuration_set_directory, swiftmmkv_configuration_set_directory);
  LOAD_SYM(configuration_directory, swiftmmkv_configuration_directory);
  LOAD_SYM(configuration_set_mode, swiftmmkv_configuration_set_mode);
  LOAD_SYM(configuration_set_read_only, swiftmmkv_configuration_set_read_only);
  LOAD_SYM(configuration_set_encryption, swiftmmkv_configuration_set_encryption);
  LOAD_SYM(configuration_set_expected_capacity, swiftmmkv_configuration_set_expected_capacity);
  LOAD_SYM(configuration_set_recovery, swiftmmkv_configuration_set_recovery);
  LOAD_SYM(configuration_set_file_protection, swiftmmkv_configuration_set_file_protection);
  LOAD_SYM(configuration_set_compare_before_set, swiftmmkv_configuration_set_compare_before_set);
  LOAD_SYM(configuration_set_item_size_limit, swiftmmkv_configuration_set_item_size_limit);
  LOAD_SYM(configuration_set_default_expiry, swiftmmkv_configuration_set_default_expiry);

  LOAD_SYM(store_open, swiftmmkv_store_open);
  LOAD_SYM(store_destroy, swiftmmkv_store_destroy);

  LOAD_SYM(store_set_bool, swiftmmkv_store_set_bool);
  LOAD_SYM(store_set_int32, swiftmmkv_store_set_int32);
  LOAD_SYM(store_set_uint32, swiftmmkv_store_set_uint32);
  LOAD_SYM(store_set_int64, swiftmmkv_store_set_int64);
  LOAD_SYM(store_set_uint64, swiftmmkv_store_set_uint64);
  LOAD_SYM(store_set_float, swiftmmkv_store_set_float);
  LOAD_SYM(store_set_double, swiftmmkv_store_set_double);
  LOAD_SYM(store_set_string, swiftmmkv_store_set_string);
  LOAD_SYM(store_set_bytes, swiftmmkv_store_set_bytes);
  LOAD_SYM(store_set_strings, swiftmmkv_store_set_strings);

  LOAD_SYM(store_get_bool, swiftmmkv_store_get_bool);
  LOAD_SYM(store_get_int32, swiftmmkv_store_get_int32);
  LOAD_SYM(store_get_uint32, swiftmmkv_store_get_uint32);
  LOAD_SYM(store_get_int64, swiftmmkv_store_get_int64);
  LOAD_SYM(store_get_uint64, swiftmmkv_store_get_uint64);
  LOAD_SYM(store_get_float, swiftmmkv_store_get_float);
  LOAD_SYM(store_get_double, swiftmmkv_store_get_double);
  LOAD_SYM(store_value_size, swiftmmkv_store_value_size);
  LOAD_SYM(store_get_string, swiftmmkv_store_get_string);
  LOAD_SYM(store_get_bytes, swiftmmkv_store_get_bytes);
  LOAD_SYM(store_get_strings, swiftmmkv_store_get_strings);

  LOAD_SYM(store_contains, swiftmmkv_store_contains);
  LOAD_SYM(store_count, swiftmmkv_store_count);
  LOAD_SYM(store_keys, swiftmmkv_store_keys);
  LOAD_SYM(store_keys_under, swiftmmkv_store_keys_under);

  LOAD_SYM(store_remove, swiftmmkv_store_remove);
  LOAD_SYM(store_remove_many, swiftmmkv_store_remove_many);
  LOAD_SYM(store_remove_under, swiftmmkv_store_remove_under);
  LOAD_SYM(store_remove_all, swiftmmkv_store_remove_all);
  LOAD_SYM(store_import_all, swiftmmkv_store_import_all);

  LOAD_SYM(store_with_exclusive_lock, swiftmmkv_store_with_exclusive_lock);
  LOAD_SYM(store_lock_exclusive, swiftmmkv_store_lock_exclusive);
  LOAD_SYM(store_unlock_exclusive, swiftmmkv_store_unlock_exclusive);

  LOAD_SYM(subscription_cancel, swiftmmkv_subscription_cancel);
  LOAD_SYM(store_subscribe, swiftmmkv_store_subscribe);
  LOAD_SYM(store_subscribe_key, swiftmmkv_store_subscribe_key);
  LOAD_SYM(store_subscribe_under, swiftmmkv_store_subscribe_under);
  LOAD_SYM(store_check_for_external_changes, swiftmmkv_store_check_for_external_changes);

  LOAD_SYM(store_is_suspended, swiftmmkv_store_is_suspended);
  LOAD_SYM(store_suspend, swiftmmkv_store_suspend);
  LOAD_SYM(store_resume, swiftmmkv_store_resume);
  LOAD_SYM(store_is_closed, swiftmmkv_store_is_closed);
  LOAD_SYM(store_close, swiftmmkv_store_close);

  LOAD_SYM(store_byte_size, swiftmmkv_store_byte_size);
  LOAD_SYM(store_used_byte_size, swiftmmkv_store_used_byte_size);
  LOAD_SYM(store_trim, swiftmmkv_store_trim);
  LOAD_SYM(store_release_memory, swiftmmkv_store_release_memory);
  LOAD_SYM(store_sync, swiftmmkv_store_sync);
  LOAD_SYM(store_is_expiry_enabled, swiftmmkv_store_is_expiry_enabled);
  LOAD_SYM(store_disable_expiry, swiftmmkv_store_disable_expiry);
  LOAD_SYM(store_rekey, swiftmmkv_store_rekey);
  LOAD_SYM(store_back_up, swiftmmkv_store_back_up);
  LOAD_SYM(store_restore, swiftmmkv_store_restore);

  LOAD_SYM(directory_contains_store, swiftmmkv_directory_contains_store);
  LOAD_SYM(directory_is_store_valid, swiftmmkv_directory_is_store_valid);
  LOAD_SYM(directory_remove_store, swiftmmkv_directory_remove_store);
  LOAD_SYM(directory_remove_all_stores, swiftmmkv_directory_remove_all_stores);
  LOAD_SYM(directory_back_up_store, swiftmmkv_directory_back_up_store);
  LOAD_SYM(directory_back_up_all_stores, swiftmmkv_directory_back_up_all_stores);
  LOAD_SYM(directory_restore_store, swiftmmkv_directory_restore_store);
  LOAD_SYM(directory_restore_all_stores, swiftmmkv_directory_restore_all_stores);

  LOAD_SYM(log_minimum_level, swiftmmkv_log_minimum_level);
  LOAD_SYM(log_set_minimum_level, swiftmmkv_log_set_minimum_level);
  LOAD_SYM(log_set_handler, swiftmmkv_log_set_handler);
  LOAD_SYM(subscribe_to_integrity_failures, swiftmmkv_subscribe_to_integrity_failures);

  napi_add_env_cleanup_hook(env, env_api_cleanup, ea);

  napi_value obj;
  if (napi_create_object(env, &obj) != napi_ok) {
    return NULL;
  }

  EXPORT_FN("swiftmmkv_abi_version", fn_abi_version);
  EXPORT_FN("swiftmmkv_status_message", fn_status_message);
  EXPORT_FN("swiftmmkv_expiry_never", fn_expiry_never);
  EXPORT_FN("swiftmmkv_expiry_after", fn_expiry_after);
  EXPORT_FN("swiftmmkv_expiry_at", fn_expiry_at);

  EXPORT_FN("swiftmmkv_configuration_create", fn_config_create);
  EXPORT_FN("swiftmmkv_configuration_create_temporary", fn_config_create_temporary);
  EXPORT_FN("swiftmmkv_configuration_destroy", fn_config_destroy);
  EXPORT_FN("swiftmmkv_configuration_set_id", fn_config_set_id);
  EXPORT_FN("swiftmmkv_configuration_set_directory", fn_config_set_directory);
  EXPORT_FN("swiftmmkv_configuration_directory", fn_config_directory);
  EXPORT_FN("swiftmmkv_configuration_set_mode", fn_config_set_mode);
  EXPORT_FN("swiftmmkv_configuration_set_read_only", fn_config_set_read_only);
  EXPORT_FN("swiftmmkv_configuration_set_encryption", fn_config_set_encryption);
  EXPORT_FN("swiftmmkv_configuration_set_expected_capacity", fn_config_set_expected_capacity);
  EXPORT_FN("swiftmmkv_configuration_set_recovery", fn_config_set_recovery);
  EXPORT_FN("swiftmmkv_configuration_set_file_protection", fn_config_set_file_protection);
  EXPORT_FN("swiftmmkv_configuration_set_compare_before_set", fn_config_set_compare_before_set);
  EXPORT_FN("swiftmmkv_configuration_set_item_size_limit", fn_config_set_item_size_limit);
  EXPORT_FN("swiftmmkv_configuration_set_default_expiry", fn_config_set_default_expiry);

  EXPORT_FN("swiftmmkv_store_open", fn_store_open);
  EXPORT_FN("swiftmmkv_store_destroy", fn_store_destroy);

  EXPORT_FN("swiftmmkv_store_set_bool", fn_store_set_bool);
  EXPORT_FN("swiftmmkv_store_set_int32", fn_store_set_int32);
  EXPORT_FN("swiftmmkv_store_set_uint32", fn_store_set_uint32);
  EXPORT_FN("swiftmmkv_store_set_int64", fn_store_set_int64);
  EXPORT_FN("swiftmmkv_store_set_uint64", fn_store_set_uint64);
  EXPORT_FN("swiftmmkv_store_set_float", fn_store_set_float);
  EXPORT_FN("swiftmmkv_store_set_double", fn_store_set_double);
  EXPORT_FN("swiftmmkv_store_set_string", fn_store_set_string);
  EXPORT_FN("swiftmmkv_store_set_bytes", fn_store_set_bytes);
  EXPORT_FN("swiftmmkv_store_set_strings", fn_store_set_strings);

  EXPORT_FN("swiftmmkv_store_get_bool", fn_store_get_bool);
  EXPORT_FN("swiftmmkv_store_get_int32", fn_store_get_int32);
  EXPORT_FN("swiftmmkv_store_get_uint32", fn_store_get_uint32);
  EXPORT_FN("swiftmmkv_store_get_int64", fn_store_get_int64);
  EXPORT_FN("swiftmmkv_store_get_uint64", fn_store_get_uint64);
  EXPORT_FN("swiftmmkv_store_get_float", fn_store_get_float);
  EXPORT_FN("swiftmmkv_store_get_double", fn_store_get_double);
  EXPORT_FN("swiftmmkv_store_value_size", fn_store_value_size);
  EXPORT_FN("swiftmmkv_store_get_string", fn_store_get_string);
  EXPORT_FN("swiftmmkv_store_get_bytes", fn_store_get_bytes);
  EXPORT_FN("swiftmmkv_store_get_strings", fn_store_get_strings);

  EXPORT_FN("swiftmmkv_store_contains", fn_store_contains);
  EXPORT_FN("swiftmmkv_store_count", fn_store_count);
  EXPORT_FN("swiftmmkv_store_keys", fn_store_keys);
  EXPORT_FN("swiftmmkv_store_keys_under", fn_store_keys_under);

  EXPORT_FN("swiftmmkv_store_remove", fn_store_remove);
  EXPORT_FN("swiftmmkv_store_remove_many", fn_store_remove_many);
  EXPORT_FN("swiftmmkv_store_remove_under", fn_store_remove_under);
  EXPORT_FN("swiftmmkv_store_remove_all", fn_store_remove_all);
  EXPORT_FN("swiftmmkv_store_import_all", fn_store_import_all);

  EXPORT_FN("swiftmmkv_store_with_exclusive_lock", fn_store_with_exclusive_lock);
  EXPORT_FN("swiftmmkv_store_lock_exclusive", fn_store_lock_exclusive);
  EXPORT_FN("swiftmmkv_store_unlock_exclusive", fn_store_unlock_exclusive);

  EXPORT_FN("swiftmmkv_subscription_cancel", fn_subscription_cancel);
  EXPORT_FN("swiftmmkv_store_subscribe", fn_store_subscribe);
  EXPORT_FN("swiftmmkv_store_subscribe_key", fn_store_subscribe_key);
  EXPORT_FN("swiftmmkv_store_subscribe_under", fn_store_subscribe_under);
  EXPORT_FN("swiftmmkv_store_check_for_external_changes", fn_store_check_for_external_changes);

  EXPORT_FN("swiftmmkv_store_is_suspended", fn_store_is_suspended);
  EXPORT_FN("swiftmmkv_store_suspend", fn_store_suspend);
  EXPORT_FN("swiftmmkv_store_resume", fn_store_resume);
  EXPORT_FN("swiftmmkv_store_is_closed", fn_store_is_closed);
  EXPORT_FN("swiftmmkv_store_close", fn_store_close);

  EXPORT_FN("swiftmmkv_store_byte_size", fn_store_byte_size);
  EXPORT_FN("swiftmmkv_store_used_byte_size", fn_store_used_byte_size);
  EXPORT_FN("swiftmmkv_store_trim", fn_store_trim);
  EXPORT_FN("swiftmmkv_store_release_memory", fn_store_release_memory);
  EXPORT_FN("swiftmmkv_store_sync", fn_store_sync);
  EXPORT_FN("swiftmmkv_store_is_expiry_enabled", fn_store_is_expiry_enabled);
  EXPORT_FN("swiftmmkv_store_disable_expiry", fn_store_disable_expiry);
  EXPORT_FN("swiftmmkv_store_rekey", fn_store_rekey);
  EXPORT_FN("swiftmmkv_store_back_up", fn_store_back_up);
  EXPORT_FN("swiftmmkv_store_restore", fn_store_restore);

  EXPORT_FN("swiftmmkv_directory_contains_store", fn_dir_contains_store);
  EXPORT_FN("swiftmmkv_directory_is_store_valid", fn_dir_is_store_valid);
  EXPORT_FN("swiftmmkv_directory_remove_store", fn_dir_remove_store);
  EXPORT_FN("swiftmmkv_directory_remove_all_stores", fn_dir_remove_all_stores);
  EXPORT_FN("swiftmmkv_directory_back_up_store", fn_dir_back_up_store);
  EXPORT_FN("swiftmmkv_directory_back_up_all_stores", fn_dir_back_up_all_stores);
  EXPORT_FN("swiftmmkv_directory_restore_store", fn_dir_restore_store);
  EXPORT_FN("swiftmmkv_directory_restore_all_stores", fn_dir_restore_all_stores);

  EXPORT_FN("swiftmmkv_log_minimum_level", fn_log_minimum_level);
  EXPORT_FN("swiftmmkv_log_set_minimum_level", fn_log_set_minimum_level);
  EXPORT_FN("swiftmmkv_log_set_handler", fn_log_set_handler);
  EXPORT_FN("swiftmmkv_subscribe_to_integrity_failures", fn_subscribe_to_integrity_failures);

  return obj;
}

static napi_value init_addon(napi_env env, napi_value exports) {
  napi_value fn;
  if (napi_create_function(env, "loadLibrary", NAPI_AUTO_LENGTH, fn_load_library, NULL, &fn) !=
      napi_ok) {
    return NULL;
  }
  napi_set_named_property(env, exports, "loadLibrary", fn);
  return exports;
}

NAPI_MODULE(swiftmmkv, init_addon)
