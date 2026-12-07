import { createSubscription, type Subscription } from './changes.js';
import {
  SWIFTMMKV_INTEGRITY_FAILURE_FILE_LENGTH,
  SWIFTMMKV_LOG_ERROR,
  SWIFTMMKV_LOG_INFO,
  SWIFTMMKV_LOG_NONE,
  SWIFTMMKV_LOG_WARNING,
  type SwiftMMKVRaw,
} from './raw.js';

const LOG_LEVEL_TO_RAW = {
  info: SWIFTMMKV_LOG_INFO,
  warning: SWIFTMMKV_LOG_WARNING,
  error: SWIFTMMKV_LOG_ERROR,
  none: SWIFTMMKV_LOG_NONE,
} as const;

export type LogLevel = keyof typeof LOG_LEVEL_TO_RAW;
export type IntegrityFailureKind = 'checksum' | 'file-length';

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
  minimumLevel: LogLevel;
  setHandler(handler: ((message: LogMessage) => void) | null): void;
}

export interface IntegrityFailure {
  readonly id: string;
  readonly kind: IntegrityFailureKind;
}

export function createLogController(raw: SwiftMMKVRaw): MMKVLogController {
  return {
    get minimumLevel(): LogLevel {
      return RAW_TO_LOG_LEVEL.get(raw.swiftmmkv_log_minimum_level()) ?? 'warning';
    },
    set minimumLevel(level: LogLevel) {
      raw.swiftmmkv_log_set_minimum_level(LOG_LEVEL_TO_RAW[level]);
    },
    setHandler(handler: ((message: LogMessage) => void) | null): void {
      if (handler === null) {
        raw.swiftmmkv_log_set_handler(null);
        return;
      }
      raw.swiftmmkv_log_set_handler((msg) => {
        const level = RAW_TO_LOG_LEVEL.get(msg.level) ?? 'warning';
        handler({
          level: level === 'none' ? 'info' : level,
          text: msg.text,
          file: msg.file,
          functionName: msg.functionName,
          line: msg.line,
        });
      });
    },
  };
}

export function createIntegrityFailureSubscriber(
  raw: SwiftMMKVRaw,
): (listener: (failure: IntegrityFailure) => void) => Subscription {
  return (listener) => {
    const handle = raw.swiftmmkv_subscribe_to_integrity_failures((id, kind) => {
      listener({
        id,
        kind: kind === SWIFTMMKV_INTEGRITY_FAILURE_FILE_LENGTH ? 'file-length' : 'checksum',
      });
    });
    return createSubscription(() => raw.swiftmmkv_subscription_cancel(handle));
  };
}
