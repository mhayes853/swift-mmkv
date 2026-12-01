package swiftmmkv

import (
	"context"
	"fmt"
	"log/slog"
	"sync"
	"sync/atomic"

	"github.com/mhayes853/swift-mmkv/go/internal/raw"
)

// LogLevel is the severity of a message logged by MMKV.
type LogLevel int32

const (
	// LogInfo reports routine MMKV activity such as loading or growing a file.
	LogInfo LogLevel = LogLevel(raw.LogInfo)
	// LogWarning reports unexpected conditions that MMKV recovered from.
	LogWarning LogLevel = LogLevel(raw.LogWarning)
	// LogError reports failures such as unreadable files or checksum errors.
	LogError LogLevel = LogLevel(raw.LogError)
	// LogNone disables logging when used as a minimum level.
	LogNone LogLevel = LogLevel(raw.LogNone)
)

// String returns the name of the log level.
func (l LogLevel) String() string {
	switch l {
	case LogInfo:
		return "INFO"
	case LogWarning:
		return "WARNING"
	case LogError:
		return "ERROR"
	case LogNone:
		return "NONE"
	default:
		return fmt.Sprintf("LogLevel(%d)", int32(l))
	}
}

// LogMessage is a single diagnostic message emitted by MMKV.
type LogMessage struct {
	Level    LogLevel
	Text     string
	File     string
	Function string
	Line     int32
}

var (
	customLogger atomic.Pointer[slog.Logger]
	logMu        sync.Mutex
)

func init() {
	installDefaultLogBridge()
}

func installDefaultLogBridge() {
	raw.LogSetHandler(func(level raw.LogLevel, text, file, function string, line int32) {
		logger := customLogger.Load()
		if logger == nil {
			logger = slog.Default()
		}
		var slogLevel slog.Level
		switch LogLevel(level) {
		case LogInfo:
			slogLevel = slog.LevelInfo
		case LogWarning:
			slogLevel = slog.LevelWarn
		case LogError:
			slogLevel = slog.LevelError
		default:
			slogLevel = slog.LevelInfo
		}
		logger.Log(context.Background(), slogLevel, text,
			slog.String("file", file),
			slog.String("function", function),
			slog.Int("line", int(line)),
		)
	}, nil)
}

// LogMinimumLevel returns the least severe level that MMKV currently logs.
// It starts at LogWarning for the process.
func LogMinimumLevel() LogLevel {
	return LogLevel(raw.LogMinimumLevel())
}

// SetLogMinimumLevel sets the least severe level that MMKV logs across all stores
// in the process. Unrecognized values are ignored.
func SetLogMinimumLevel(level LogLevel) {
	raw.LogSetMinimumLevel(raw.LogLevel(level))
}

// SetLogger routes MMKV log messages to l. Passing nil restores slog.Default().
// The logger runs while MMKV holds the store's lock and must not read or write a store.
func SetLogger(l *slog.Logger) {
	logMu.Lock()
	defer logMu.Unlock()
	customLogger.Store(l)
	installDefaultLogBridge()
}

// SetLogHandler sends every MMKV log message to fn instead of the slog logger.
// Passing nil restores routing to the slog logger.
//
// The callback runs while MMKV holds the store's lock and must not read or write a store.
func SetLogHandler(fn func(LogMessage)) {
	logMu.Lock()
	defer logMu.Unlock()
	if fn == nil {
		installDefaultLogBridge()
		return
	}
	raw.LogSetHandler(func(level raw.LogLevel, text, file, function string, line int32) {
		fn(LogMessage{
			Level:    LogLevel(level),
			Text:     text,
			File:     file,
			Function: function,
			Line:     line,
		})
	}, nil)
}

// IntegrityFailureKind identifies which integrity check a store's file failed.
type IntegrityFailureKind int32

const (
	// IntegrityFailureChecksum indicates the file's contents did not match its checksum.
	IntegrityFailureChecksum IntegrityFailureKind = IntegrityFailureKind(raw.IntegrityFailureChecksum)
	// IntegrityFailureFileLength indicates the file was shorter than its recorded length.
	IntegrityFailureFileLength IntegrityFailureKind = IntegrityFailureKind(raw.IntegrityFailureFileLength)
)

// String returns the name of the integrity failure kind.
func (k IntegrityFailureKind) String() string {
	switch k {
	case IntegrityFailureChecksum:
		return "checksum"
	case IntegrityFailureFileLength:
		return "file_length"
	default:
		return fmt.Sprintf("IntegrityFailureKind(%d)", int32(k))
	}
}

// IntegrityFailure describes a store file that failed its integrity check on load.
type IntegrityFailure struct {
	ID   string
	Kind IntegrityFailureKind
}

// SubscribeToIntegrityFailures calls fn whenever any store file in this process
// fails its integrity check, until the returned CancelFunc is called.
//
// The callback runs while MMKV holds the store's lock and must not read or write a store.
func SubscribeToIntegrityFailures(fn func(IntegrityFailure)) CancelFunc {
	if fn == nil {
		return func() {}
	}
	sub := raw.SubscribeToIntegrityFailures(func(id string, kind raw.IntegrityFailureKind) {
		fn(IntegrityFailure{
			ID:   id,
			Kind: IntegrityFailureKind(kind),
		})
	}, nil)
	var once sync.Once
	return func() {
		once.Do(func() {
			raw.SubscriptionCancel(sub)
		})
	}
}

// SetCallbackPanicHandler sets the handler invoked when a user callback panics
// inside a C-invoked callback (change listeners, log handlers, or integrity
// failure listeners). Passing nil restores the default handler, which logs via
// slog.Error.
func SetCallbackPanicHandler(fn func(recovered any)) {
	raw.SetCallbackPanicHandler(fn)
}
