package swiftmmkv

import (
	"context"
	"iter"
)

// Key pairs a key name with a built-in Value type and an optional default value.
//
// A Key reads and writes the same underlying key as the string methods on Store,
// so both can be mixed freely.
type Key[T Value] struct {
	name       string
	defaultVal T
	hasDefault bool
}

// NewKey creates a typed Key for name with no default value.
func NewKey[T Value](name string) Key[T] {
	return Key[T]{name: name}
}

// WithDefault returns a copy of k that supplies defaultValue when the key is missing.
func (k Key[T]) WithDefault(defaultValue T) Key[T] {
	k.defaultVal = defaultValue
	k.hasDefault = true
	return k
}

// Name returns the underlying string key name.
func (k Key[T]) Name() string { return k.name }

// Get reads k from s. When the key is present it returns (value, true).
// When missing it returns (defaultValue, false) if a default was set, or
// (zero, false) otherwise.
func (k Key[T]) Get(s *Store) (T, bool) {
	if v, ok := Get[T](s, k.name); ok {
		return v, true
	}
	return k.defaultVal, false
}

// Value reads k from s, returning the key's default (or zero value) when missing.
func (k Key[T]) Value(s *Store) T {
	v, _ := k.Get(s)
	return v
}

// Set writes value under k and reports whether the store accepted it.
func (k Key[T]) Set(s *Store, value T, opts ...WriteOption) bool {
	return Set(s, k.name, value, opts...)
}

// Remove deletes k from s and reports whether a value was removed.
func (k Key[T]) Remove(s *Store) bool { return s.Remove(k.name) }

// Contains reports whether k currently has a value in s.
func (k Key[T]) Contains(s *Store) bool { return s.Contains(k.name) }

// ValueSize returns the stored byte size of k without reading its value.
func (k Key[T]) ValueSize(s *Store) (int, bool) { return s.ValueSize(k.name) }

// Observe calls fn immediately with k's current value and again after each
// operation that may have changed k. When k is missing, ok is false and value
// is k's default (or zero value).
func (k Key[T]) Observe(s *Store, fn func(value T, ok bool)) CancelFunc {
	if fn == nil {
		return func() {}
	}
	return observeKey(s, k.name, func() { fn(k.Get(s)) })
}

// Values yields k's current value and then each subsequent value as k changes.
// A slow consumer skips to the newest value. Iteration ends when ctx is
// cancelled, the caller breaks out of the loop, or s is closed. While s is
// suspended, no values are yielded.
func (k Key[T]) Values(ctx context.Context, s *Store) iter.Seq2[T, bool] {
	return valuesSeq2(ctx, s, k.name, func() (T, bool) { return k.Get(s) })
}

// ConvertedKey pairs a key name with a Converter[T] and an optional default value.
type ConvertedKey[T any] struct {
	name       string
	converter  Converter[T]
	defaultVal T
	hasDefault bool
}

// NewConvertedKey creates a typed key backed by c.
func NewConvertedKey[T any](name string, c Converter[T]) ConvertedKey[T] {
	return ConvertedKey[T]{name: name, converter: c}
}

// WithDefault returns a copy of k that supplies defaultValue when the key is missing.
// A stored value that fails to decode still returns an error.
func (k ConvertedKey[T]) WithDefault(defaultValue T) ConvertedKey[T] {
	k.defaultVal = defaultValue
	k.hasDefault = true
	return k
}

// Name returns the underlying string key name.
func (k ConvertedKey[T]) Name() string { return k.name }

// Get reads and decodes k from s.
// Returns (value, true, nil) when present, (defaultValue, false, nil) when
// missing, and (zero, false, err) when decoding fails.
func (k ConvertedKey[T]) Get(s *Store) (T, bool, error) {
	v, ok, err := GetConverted(s, k.name, k.converter)
	if err != nil {
		var zero T
		return zero, false, err
	}
	if !ok {
		return k.defaultVal, false, nil
	}
	return v, true, nil
}

// Value reads and decodes k from s, returning the key's default (or zero value)
// when missing and any decode error when a stored value cannot be decoded.
func (k ConvertedKey[T]) Value(s *Store) (T, error) {
	v, _, err := k.Get(s)
	return v, err
}

// Set encodes and writes value under k.
func (k ConvertedKey[T]) Set(s *Store, value T, opts ...WriteOption) (bool, error) {
	return SetConverted(s, k.name, value, k.converter, opts...)
}

// Remove deletes k from s and reports whether a value was removed.
func (k ConvertedKey[T]) Remove(s *Store) bool { return s.Remove(k.name) }

// Contains reports whether k currently has a value in s.
func (k ConvertedKey[T]) Contains(s *Store) bool { return s.Contains(k.name) }

// ValueSize returns the stored byte size of k without reading its value.
func (k ConvertedKey[T]) ValueSize(s *Store) (int, bool) { return s.ValueSize(k.name) }

// Observe calls fn immediately with k's current value and again after each
// operation that may have changed k.
func (k ConvertedKey[T]) Observe(s *Store, fn func(value T, ok bool, err error)) CancelFunc {
	if fn == nil {
		return func() {}
	}
	return observeKey(s, k.name, func() { fn(k.Get(s)) })
}

// Values yields k's current value and then each subsequent value as k changes.
// A nil *T with a nil error means the key is missing (and has no default). When
// a default is configured and the key is missing, a pointer to a copy of the
// default is yielded. Decode errors are yielded as (nil, err).
func (k ConvertedKey[T]) Values(ctx context.Context, s *Store) iter.Seq2[*T, error] {
	return valuesSeq2(ctx, s, k.name, func() (*T, error) {
		v, ok, err := k.Get(s)
		if err != nil {
			return nil, err
		}
		if !ok && !k.hasDefault {
			return nil, nil
		}
		return &v, nil
	})
}
