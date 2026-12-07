import { createSubscription, type Subscription } from './changes.js';
import {
  SWIFTMMKV_INTEGRITY_FAILURE_CHECKSUM,
  SWIFTMMKV_INTEGRITY_FAILURE_FILE_LENGTH,
  SWIFTMMKV_LOG_ERROR,
  SWIFTMMKV_LOG_INFO,
  SWIFTMMKV_LOG_NONE,
  SWIFTMMKV_LOG_WARNING,
  type SwiftMMKVRaw,
} from './raw.js';

export type LogLevel = 'info' | 'warning' | 'error' | 'none';
export type IntegrityFailureKind = 'checksum' | 'file-length';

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

function logLevelToRaw(level: LogLevel): number {
  switch (level) {
    case 'info':
      return SWIFTMMKV_LOG_INFO;
    case 'warning':
      return SWIFTMMKV_LOG_WARNING;
    case 'error':
      return SWIFTMMKV_LOG_ERROR;
    case 'none':
      return SWIFTMMKV_LOG_NONE;
  }
}

function logLevelFromRaw(rawLevel: number): LogLevel {
  switch (rawLevel) {
    case SWIFTMMKV_LOG_INFO:
      return 'info';
    case SWIFTMMKV_LOG_WARNING:
      return 'warning';
    case SWIFTMMKV_LOG_ERROR:
      return 'error';
    case SWIFTMMKV_LOG_NONE:
      return 'none';
    default:
      return 'warning';
  }
}

function integrityFailureKindFromRaw(rawKind: number): IntegrityFailureKind {
  switch (rawKind) {
    case SWIFTMMKV_INTEGRITY_FAILURE_FILE_LENGTH:
      return 'file-length';
    case SWIFTMMKV_INTEGRITY_FAILURE_CHECKSUM:
    default:
      return 'checksum';
  }
}

export function createLogController(raw: SwiftMMKVRaw): MMKVLogController {
  return {
    get minimumLevel(): LogLevel {
      return logLevelFromRaw(raw.swiftmmkv_log_minimum_level());
    },
    set minimumLevel(level: LogLevel) {
      raw.swiftmmkv_log_set_minimum_level(logLevelToRaw(level));
    },
    setHandler(handler: ((message: LogMessage) => void) | null): void {
      if (handler === null) {
        raw.swiftmmkv_log_set_handler(null);
        return;
      }
      raw.swiftmmkv_log_set_handler((msg) => {
        const level = logLevelFromRaw(msg.level);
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
      listener({ id, kind: integrityFailureKindFromRaw(kind) });
    });
    return createSubscription(() => {
      raw.swiftmmkv_subscription_cancel(handle);
    });
  };
}
