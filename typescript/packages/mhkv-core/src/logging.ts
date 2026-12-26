import { createSubscription, type Subscription } from './changes/subscription.js';
import {
  MHKV_INTEGRITY_FAILURE_CHECKSUM,
  MHKV_INTEGRITY_FAILURE_FILE_LENGTH,
  MHKV_INTEGRITY_FAILURE_WRONG_ENCRYPTION_KEY,
  MHKV_LOG_ERROR,
  MHKV_LOG_INFO,
  MHKV_LOG_NONE,
  MHKV_LOG_WARNING,
  type MHKVRaw,
} from './raw.js';

const LOG_LEVEL_TO_RAW = {
  info: MHKV_LOG_INFO,
  warning: MHKV_LOG_WARNING,
  error: MHKV_LOG_ERROR,
  none: MHKV_LOG_NONE,
} as const;

export type LogLevel = keyof typeof LOG_LEVEL_TO_RAW;
export type IntegrityFailureKind = 'checksum' | 'file-length' | 'wrong-encryption-key';

const RAW_TO_LOG_LEVEL = new Map<number, LogLevel>(
  (Object.entries(LOG_LEVEL_TO_RAW) as [LogLevel, number][]).map(([k, v]) => [v, k]),
);

export interface LogMessage {
  readonly level: Exclude<LogLevel, 'none'>;
  readonly text: string;
  readonly file: string;
  readonly functionName: string;
  readonly line: number;
}

export interface MMKVLogController {
  /** Applies to native messages and TypeScript diagnostics on this backend. */
  minimumLevel: LogLevel;
  /** Pass null to restore the default destinations. */
  setHandler(handler: ((message: LogMessage) => void) | null): void;
  /** Log a TypeScript diagnostic. The handler receives the package name as file and zero as line. */
  write(level: LogMessage['level'], source: string, text: string, operation?: string): void;
}

export interface IntegrityFailure {
  readonly id: string;
  readonly kind: IntegrityFailureKind;
}

// Clients and stores wrapping the same backend share its single log handler.
const controllers = new WeakMap<MHKVRaw, MMKVLogController>();

export function logControllerFor(raw: MHKVRaw): MMKVLogController {
  const existing = controllers.get(raw);
  if (existing) return existing;

  let handler: ((message: LogMessage) => void) | null = null;
  const controller: MMKVLogController = {
    get minimumLevel(): LogLevel {
      return RAW_TO_LOG_LEVEL.get(raw.mhkv_log_minimum_level()) ?? 'warning';
    },
    set minimumLevel(level: LogLevel) {
      raw.mhkv_log_set_minimum_level(LOG_LEVEL_TO_RAW[level]);
    },
    setHandler(next) {
      raw.mhkv_log_set_handler(next === null ? null : (msg) => {
        const level = RAW_TO_LOG_LEVEL.get(msg.level) ?? 'warning';
        next({
          level: level === 'none' ? 'info' : level,
          text: msg.text,
          file: msg.file,
          functionName: msg.functionName,
          line: msg.line,
        });
      });
      handler = next;
    },
    write(level, source, text, operation = '') {
      if (LOG_LEVEL_TO_RAW[level] < raw.mhkv_log_minimum_level()) return;
      try {
        if (handler) {
          handler({ level, text, file: source, functionName: operation, line: 0 });
        } else {
          console[level === 'warning' ? 'warn' : level](`[${source}] ${text}`);
        }
      } catch {
        // A diagnostic must not interrupt the operation that reported it.
      }
    },
  };
  controllers.set(raw, controller);
  return controller;
}

const RAW_TO_INTEGRITY_FAILURE_KIND = new Map<number, IntegrityFailureKind>([
  [MHKV_INTEGRITY_FAILURE_CHECKSUM, 'checksum'],
  [MHKV_INTEGRITY_FAILURE_FILE_LENGTH, 'file-length'],
  [MHKV_INTEGRITY_FAILURE_WRONG_ENCRYPTION_KEY, 'wrong-encryption-key'],
]);

export function createIntegrityFailureSubscriber(
  raw: MHKVRaw,
): (listener: (failure: IntegrityFailure) => void) => Subscription {
  return (listener) => {
    const handle = raw.mhkv_subscribe_to_integrity_failures((id, kind) => {
      listener({
        id,
        kind: RAW_TO_INTEGRITY_FAILURE_KIND.get(kind) ?? 'checksum',
      });
    });
    return createSubscription(() => raw.mhkv_subscription_cancel(handle));
  };
}
