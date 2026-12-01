package swiftmmkv

import (
	"time"

	"github.com/mhayes853/swift-mmkv/go/internal/raw"
)

type writeOptions struct {
	expiry raw.Expiry
}

// WriteOption configures a single write operation.
// Expiry implements WriteOption directly.
type WriteOption interface {
	applyWrite(*writeOptions)
}

func resolveWriteOptions(opts []WriteOption) raw.Expiry {
	var wo writeOptions
	for _, opt := range opts {
		if opt != nil {
			opt.applyWrite(&wo)
		}
	}
	return wo.expiry
}

// Expiry controls how long a store keeps a written value.
//
// Its zero value uses the store's configured DefaultExpiry (which is never
// unless overridden in Config). Expiry is a plain value that can be copied and
// reused from any goroutine.
//
// MMKV rounds durations up to whole seconds (minimum one second) and stores
// expiration timestamps in 32 bits according to the system clock. Moments past
// 2106 never expire.
type Expiry struct {
	raw raw.Expiry
}

func (e Expiry) applyWrite(wo *writeOptions) {
	wo.expiry = e.raw
}

// ExpireNever keeps the value until it is explicitly removed.
func ExpireNever() Expiry {
	return Expiry{raw: raw.ExpiryNever()}
}

// ExpireAfter keeps the value for d from the moment it is written.
func ExpireAfter(d time.Duration) Expiry {
	return Expiry{raw: raw.ExpiryAfter(d.Seconds())}
}

// ExpireAt keeps the value until t. A moment in the past keeps the value for
// one second; a moment past 2106 keeps it indefinitely.
func ExpireAt(t time.Time) Expiry {
	sec := float64(t.Unix()) + float64(t.Nanosecond())/1e9
	return Expiry{raw: raw.ExpiryAt(sec)}
}

type prefixOptions struct {
	separator *string
}

// PrefixOption configures prefix-based key operations (KeysUnder, RemoveUnder,
// SubscribeUnder, ChangesUnder).
type PrefixOption interface {
	applyPrefix(*prefixOptions)
}

type separatorOption struct {
	sep string
}

func (o separatorOption) applyPrefix(po *prefixOptions) {
	s := o.sep
	po.separator = &s
}

// WithSeparator sets the separator between a prefix and keys under it.
// When omitted, the separator defaults to ".".
func WithSeparator(sep string) PrefixOption {
	return separatorOption{sep: sep}
}

func resolvePrefixOptions(opts []PrefixOption) *string {
	var po prefixOptions
	for _, opt := range opts {
		if opt != nil {
			opt.applyPrefix(&po)
		}
	}
	return po.separator
}
