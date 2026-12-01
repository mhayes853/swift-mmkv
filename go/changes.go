package swiftmmkv

import (
	"context"
	"iter"
	"runtime"
	"slices"
	"sync"
	"sync/atomic"

	"github.com/mhayes853/swift-mmkv/go/internal/raw"
)

// CancelFunc stops a subscription. Calling it more than once is harmless.
//
// Letting go of a CancelFunc without calling it does NOT cancel the
// subscription; listeners stay active until cancelled or the store is closed.
type CancelFunc func()

// ChangeBatch describes what one operation changed in a store.
//
// A ChangeBatch and its Keys are copied before the underlying C callback
// returns, so it may be retained freely. Its typed read methods read the
// current values from the store.
type ChangeBatch struct {
	// Keys lists each key written or removed through this package in this process,
	// each once. Empty for purely external changes.
	Keys []string
	// IsExternal reports whether another process or another copy of MMKV in this
	// process modified the store. Which keys it touched is unknown.
	IsExternal bool

	store *Store
}

// Contains reports whether key is in b.Keys.
func (b ChangeBatch) Contains(key string) bool {
	return slices.Contains(b.Keys, key)
}

// Store returns the Store that emitted this batch.
func (b ChangeBatch) Store() *Store { return b.store }

func (b ChangeBatch) Bool(key string) (bool, bool)        { return b.store.Bool(key) }
func (b ChangeBatch) Int(key string) (int, bool)          { return b.store.Int(key) }
func (b ChangeBatch) Uint(key string) (uint, bool)        { return b.store.Uint(key) }
func (b ChangeBatch) Int32(key string) (int32, bool)      { return b.store.Int32(key) }
func (b ChangeBatch) Uint32(key string) (uint32, bool)    { return b.store.Uint32(key) }
func (b ChangeBatch) Int64(key string) (int64, bool)      { return b.store.Int64(key) }
func (b ChangeBatch) Uint64(key string) (uint64, bool)    { return b.store.Uint64(key) }
func (b ChangeBatch) Float32(key string) (float32, bool)  { return b.store.Float32(key) }
func (b ChangeBatch) Float64(key string) (float64, bool)  { return b.store.Float64(key) }
func (b ChangeBatch) String(key string) (string, bool)    { return b.store.String(key) }
func (b ChangeBatch) Bytes(key string) ([]byte, bool)     { return b.store.Bytes(key) }
func (b ChangeBatch) Strings(key string) ([]string, bool) { return b.store.Strings(key) }
func (b ChangeBatch) Number(key string) (int64, bool)     { return b.store.Number(key) }

func makeSubscription(
	s *Store,
	register func(cb raw.ChangeCallback, release raw.ContextRelease) raw.Subscription,
	fn func(ChangeBatch),
	onRelease func(),
) CancelFunc {
	var (
		subMu     sync.Mutex
		sub       raw.Subscription
		subSet    bool
		freed     bool
		cancelled atomic.Bool
	)

	cancel := func() {
		cancelled.Store(true)
		subMu.Lock()
		if !subSet || freed {
			subMu.Unlock()
			return
		}
		freed = true
		h := sub
		subMu.Unlock()
		raw.SubscriptionCancel(h)
	}

	rawSub := register(
		func(rb raw.ChangeBatch) {
			if cancelled.Load() {
				return
			}
			fn(ChangeBatch{
				Keys:       rb.Keys,
				IsExternal: rb.IsExternal,
				store:      s,
			})
		},
		func() {
			// Called by the C library once no callback can run again (either after
			// SubscriptionCancel or after StoreClose). Release the C subscription
			// handle asynchronously so we never re-enter MMKV locks from inside release.
			if onRelease != nil {
				onRelease()
			}
			go cancel()
		},
	)
	runtime.KeepAlive(s)

	subMu.Lock()
	sub = rawSub
	subSet = true
	shouldFree := cancelled.Load() && !freed
	if shouldFree {
		freed = true
	}
	subMu.Unlock()

	if shouldFree {
		raw.SubscriptionCancel(rawSub)
	}

	return cancel
}

// Subscribe calls fn once for each operation that changes the store's contents,
// until the returned CancelFunc is called or the store is closed.
func (s *Store) Subscribe(fn func(ChangeBatch)) CancelFunc {
	if fn == nil {
		return func() {}
	}
	return makeSubscription(
		s,
		func(cb raw.ChangeCallback, rel raw.ContextRelease) raw.Subscription {
			return raw.StoreSubscribe(s.handle, cb, rel)
		},
		fn,
		nil,
	)
}

// SubscribeKey calls fn once for each operation that may have changed key (a
// write or removal of key, or an external change), until cancelled or closed.
func (s *Store) SubscribeKey(key string, fn func(ChangeBatch)) CancelFunc {
	if fn == nil {
		return func() {}
	}
	return makeSubscription(
		s,
		func(cb raw.ChangeCallback, rel raw.ContextRelease) raw.Subscription {
			return raw.StoreSubscribeKey(s.handle, key, cb, rel)
		},
		fn,
		nil,
	)
}

// SubscribeUnder calls fn once for each operation that may have changed prefix
// or a key under it, until cancelled or closed.
func (s *Store) SubscribeUnder(prefix string, fn func(ChangeBatch), opts ...PrefixOption) CancelFunc {
	if fn == nil {
		return func() {}
	}
	sep := resolvePrefixOptions(opts)
	return makeSubscription(
		s,
		func(cb raw.ChangeCallback, rel raw.ContextRelease) raw.Subscription {
			return raw.StoreSubscribeUnder(s.handle, prefix, sep, cb, rel)
		},
		fn,
		nil,
	)
}

// Observe calls fn immediately with the current value of key (typed as T) and
// again after each operation that may have changed it.
func Observe[T Value](s *Store, key string, fn func(value T, ok bool)) CancelFunc {
	return observeValue(s, key, func() (T, bool) { return Get[T](s, key) }, fn)
}

// ObserveConverted calls fn immediately with the current decoded value of key
// and again after each operation that may have changed it.
func ObserveConverted[T any](s *Store, key string, c Converter[T], fn func(value T, ok bool, err error)) CancelFunc {
	return observeConverted(s, key, func() (T, bool, error) { return GetConverted(s, key, c) }, fn)
}

func observeValue[T any](s *Store, key string, read func() (T, bool), fn func(T, bool)) CancelFunc {
	if fn == nil {
		return func() {}
	}
	v, ok := read()
	fn(v, ok)
	return s.SubscribeKey(key, func(ChangeBatch) {
		v, ok := read()
		fn(v, ok)
	})
}

func observeConverted[T any](s *Store, key string, read func() (T, bool, error), fn func(T, bool, error)) CancelFunc {
	if fn == nil {
		return func() {}
	}
	v, ok, err := read()
	fn(v, ok, err)
	return s.SubscribeKey(key, func(ChangeBatch) {
		v, ok, err := read()
		fn(v, ok, err)
	})
}

// Changes yields one ChangeBatch for each operation that changes the store.
//
// The subscription begins when Changes is called, so changes made before the
// first iteration step are not missed. A slow consumer receives coalesced
// batches with each changed key listed once. Iteration ends when ctx is
// cancelled, the caller breaks out of the loop, or the store is closed.
func (s *Store) Changes(ctx context.Context) iter.Seq[ChangeBatch] {
	return s.changesSeq(ctx, func(cb raw.ChangeCallback, rel raw.ContextRelease) raw.Subscription {
		return raw.StoreSubscribe(s.handle, cb, rel)
	})
}

// ChangesForKey yields batches for operations that may have changed key.
func (s *Store) ChangesForKey(ctx context.Context, key string) iter.Seq[ChangeBatch] {
	return s.changesSeq(ctx, func(cb raw.ChangeCallback, rel raw.ContextRelease) raw.Subscription {
		return raw.StoreSubscribeKey(s.handle, key, cb, rel)
	})
}

// ChangesUnder yields batches for operations that may have changed prefix or
// any key under it.
func (s *Store) ChangesUnder(ctx context.Context, prefix string, opts ...PrefixOption) iter.Seq[ChangeBatch] {
	sep := resolvePrefixOptions(opts)
	return s.changesSeq(ctx, func(cb raw.ChangeCallback, rel raw.ContextRelease) raw.Subscription {
		return raw.StoreSubscribeUnder(s.handle, prefix, sep, cb, rel)
	})
}

func (s *Store) changesSeq(
	ctx context.Context,
	register func(cb raw.ChangeCallback, rel raw.ContextRelease) raw.Subscription,
) iter.Seq[ChangeBatch] {
	if s.Closed() || ctx.Err() != nil {
		return func(func(ChangeBatch) bool) {}
	}

	var (
		mu              sync.Mutex
		pendingKeys     []string
		pendingKeySet   = map[string]struct{}{}
		pendingExternal bool
		hasPending      bool
		done            bool
		wake            = make(chan struct{}, 1)
	)
	signal := func() {
		select {
		case wake <- struct{}{}:
		default:
		}
	}

	cancel := makeSubscription(
		s,
		register,
		func(b ChangeBatch) {
			if s.Closed() {
				return
			}
			mu.Lock()
			if !done {
				for _, k := range b.Keys {
					if _, exists := pendingKeySet[k]; !exists {
						pendingKeySet[k] = struct{}{}
						pendingKeys = append(pendingKeys, k)
					}
				}
				if b.IsExternal {
					pendingExternal = true
				}
				hasPending = true
			}
			mu.Unlock()
			signal()
		},
		func() {
			mu.Lock()
			done = true
			mu.Unlock()
			signal()
		},
	)

	stopAfter := context.AfterFunc(ctx, cancel)

	return func(yield func(ChangeBatch) bool) {
		defer func() {
			stopAfter()
			cancel()
		}()
		for {
			mu.Lock()
			if hasPending {
				batch := ChangeBatch{
					Keys:       pendingKeys,
					IsExternal: pendingExternal,
					store:      s,
				}
				if batch.Keys == nil {
					batch.Keys = []string{}
				}
				pendingKeys = nil
				pendingKeySet = map[string]struct{}{}
				pendingExternal = false
				hasPending = false
				mu.Unlock()

				if !yield(batch) {
					return
				}
				continue
			}
			isDone := done
			mu.Unlock()

			if isDone || s.Closed() {
				return
			}
			select {
			case <-wake:
			case <-ctx.Done():
				return
			}
		}
	}
}

// Values yields the current value of key (typed as T) and then each subsequent
// value as key changes. A slow consumer skips to the newest value. Iteration
// ends when ctx is cancelled, the caller breaks out of the loop, or s is closed.
func Values[T Value](ctx context.Context, s *Store, key string) iter.Seq2[T, bool] {
	return valuesSeq(ctx, s, key, func() (T, bool) { return Get[T](s, key) })
}

// ValuesConverted yields the current decoded value of key and then each
// subsequent value as key changes. Missing values are yielded as (nil, nil),
// and decode errors as (nil, err).
func ValuesConverted[T any](ctx context.Context, s *Store, key string, c Converter[T]) iter.Seq2[*T, error] {
	return valuesConvertedSeq(ctx, s, key, func() (*T, error) {
		v, ok, err := GetConverted(s, key, c)
		if err != nil {
			return nil, err
		}
		if !ok {
			return nil, nil
		}
		return &v, nil
	})
}

func valuesSeq[T any](ctx context.Context, s *Store, key string, read func() (T, bool)) iter.Seq2[T, bool] {
	if s.Closed() || ctx.Err() != nil {
		return func(func(T, bool) bool) {}
	}

	var (
		mu    sync.Mutex
		dirty = true
		done  bool
		wake  = make(chan struct{}, 1)
	)
	signal := func() {
		select {
		case wake <- struct{}{}:
		default:
		}
	}

	cancel := makeSubscription(
		s,
		func(cb raw.ChangeCallback, rel raw.ContextRelease) raw.Subscription {
			return raw.StoreSubscribeKey(s.handle, key, cb, rel)
		},
		func(ChangeBatch) {
			mu.Lock()
			if !done {
				dirty = true
			}
			mu.Unlock()
			signal()
		},
		func() {
			mu.Lock()
			done = true
			mu.Unlock()
			signal()
		},
	)

	stopAfter := context.AfterFunc(ctx, cancel)

	return func(yield func(T, bool) bool) {
		defer func() {
			stopAfter()
			cancel()
		}()
		for {
			mu.Lock()
			shouldRead := dirty
			dirty = false
			isDone := done
			mu.Unlock()

			if shouldRead {
				if s.Closed() {
					return
				}
				if !s.Suspended() {
					v, ok := read()
					if !yield(v, ok) {
						return
					}
				}
				continue
			}

			if isDone || s.Closed() {
				return
			}
			select {
			case <-wake:
			case <-ctx.Done():
				return
			}
		}
	}
}

func valuesConvertedSeq[T any](ctx context.Context, s *Store, key string, read func() (*T, error)) iter.Seq2[*T, error] {
	if s.Closed() || ctx.Err() != nil {
		return func(func(*T, error) bool) {}
	}

	var (
		mu    sync.Mutex
		dirty = true
		done  bool
		wake  = make(chan struct{}, 1)
	)
	signal := func() {
		select {
		case wake <- struct{}{}:
		default:
		}
	}

	cancel := makeSubscription(
		s,
		func(cb raw.ChangeCallback, rel raw.ContextRelease) raw.Subscription {
			return raw.StoreSubscribeKey(s.handle, key, cb, rel)
		},
		func(ChangeBatch) {
			mu.Lock()
			if !done {
				dirty = true
			}
			mu.Unlock()
			signal()
		},
		func() {
			mu.Lock()
			done = true
			mu.Unlock()
			signal()
		},
	)

	stopAfter := context.AfterFunc(ctx, cancel)

	return func(yield func(*T, error) bool) {
		defer func() {
			stopAfter()
			cancel()
		}()
		for {
			mu.Lock()
			shouldRead := dirty
			dirty = false
			isDone := done
			mu.Unlock()

			if shouldRead {
				if s.Closed() {
					return
				}
				if !s.Suspended() {
					v, err := read()
					if !yield(v, err) {
						return
					}
				}
				continue
			}

			if isDone || s.Closed() {
				return
			}
			select {
			case <-wake:
			case <-ctx.Done():
				return
			}
		}
	}
}
