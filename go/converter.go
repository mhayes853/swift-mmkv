package swiftmmkv

import (
	"encoding"
	"encoding/json"
	"errors"
)

// Reader reads a single key's stored representation inside a Converter.
type Reader struct {
	store *Store
	key   string
}

func (r *Reader) Bool() (bool, bool)         { return r.store.Bool(r.key) }
func (r *Reader) Int() (int, bool)           { return r.store.Int(r.key) }
func (r *Reader) Uint() (uint, bool)         { return r.store.Uint(r.key) }
func (r *Reader) Int32() (int32, bool)       { return r.store.Int32(r.key) }
func (r *Reader) Uint32() (uint32, bool)     { return r.store.Uint32(r.key) }
func (r *Reader) Int64() (int64, bool)       { return r.store.Int64(r.key) }
func (r *Reader) Uint64() (uint64, bool)     { return r.store.Uint64(r.key) }
func (r *Reader) Float32() (float32, bool)   { return r.store.Float32(r.key) }
func (r *Reader) Float64() (float64, bool)   { return r.store.Float64(r.key) }
func (r *Reader) String() (string, bool)     { return r.store.String(r.key) }
func (r *Reader) Bytes() ([]byte, bool)      { return r.store.Bytes(r.key) }
func (r *Reader) Strings() ([]string, bool)  { return r.store.Strings(r.key) }
func (r *Reader) Number() (int64, bool)      { return r.store.Number(r.key) }
func (r *Reader) ValueSize() (int, bool)     { return r.store.ValueSize(r.key) }

// Writer writes a single key's representation inside a Converter, carrying the
// write's Expiry options automatically.
type Writer struct {
	store  *Store
	key    string
	opts   []WriteOption
	staged *stagedWrite
}

type stagedWrite struct {
	apply func(s *Store, key string, opts []WriteOption) bool
}

func (w *Writer) writeOrStage(apply func(s *Store, key string, opts []WriteOption) bool) bool {
	if w.staged != nil {
		w.staged.apply = apply
		return true
	}
	return apply(w.store, w.key, w.opts)
}

func (w *Writer) SetBool(v bool) bool {
	return w.writeOrStage(func(s *Store, k string, opts []WriteOption) bool { return s.SetBool(k, v, opts...) })
}

func (w *Writer) SetInt(v int) bool {
	return w.writeOrStage(func(s *Store, k string, opts []WriteOption) bool { return s.SetInt(k, v, opts...) })
}

func (w *Writer) SetUint(v uint) bool {
	return w.writeOrStage(func(s *Store, k string, opts []WriteOption) bool { return s.SetUint(k, v, opts...) })
}

func (w *Writer) SetInt32(v int32) bool {
	return w.writeOrStage(func(s *Store, k string, opts []WriteOption) bool { return s.SetInt32(k, v, opts...) })
}

func (w *Writer) SetUint32(v uint32) bool {
	return w.writeOrStage(func(s *Store, k string, opts []WriteOption) bool { return s.SetUint32(k, v, opts...) })
}

func (w *Writer) SetInt64(v int64) bool {
	return w.writeOrStage(func(s *Store, k string, opts []WriteOption) bool { return s.SetInt64(k, v, opts...) })
}

func (w *Writer) SetUint64(v uint64) bool {
	return w.writeOrStage(func(s *Store, k string, opts []WriteOption) bool { return s.SetUint64(k, v, opts...) })
}

func (w *Writer) SetFloat32(v float32) bool {
	return w.writeOrStage(func(s *Store, k string, opts []WriteOption) bool { return s.SetFloat32(k, v, opts...) })
}

func (w *Writer) SetFloat64(v float64) bool {
	return w.writeOrStage(func(s *Store, k string, opts []WriteOption) bool { return s.SetFloat64(k, v, opts...) })
}

func (w *Writer) SetString(v string) bool {
	return w.writeOrStage(func(s *Store, k string, opts []WriteOption) bool { return s.SetString(k, v, opts...) })
}

func (w *Writer) SetBytes(v []byte) bool {
	cp := make([]byte, len(v))
	copy(cp, v)
	return w.writeOrStage(func(s *Store, k string, opts []WriteOption) bool { return s.SetBytes(k, cp, opts...) })
}

func (w *Writer) SetStrings(v []string) bool {
	cp := make([]string, len(v))
	copy(cp, v)
	return w.writeOrStage(func(s *Store, k string, opts []WriteOption) bool { return s.SetStrings(k, cp, opts...) })
}

func (w *Writer) SetNumber(v int64) bool {
	return w.writeOrStage(func(s *Store, k string, opts []WriteOption) bool { return s.SetNumber(k, v, opts...) })
}

// Converter encodes and decodes values of type T using a Reader and Writer.
type Converter[T any] interface {
	Read(r *Reader) (T, bool, error)
	Write(w *Writer, value T) (bool, error)
}

type funcConverter[T any] struct {
	read  func(r *Reader) (T, bool, error)
	write func(w *Writer, value T) (bool, error)
}

func (c funcConverter[T]) Read(r *Reader) (T, bool, error)      { return c.read(r) }
func (c funcConverter[T]) Write(w *Writer, value T) (bool, error) { return c.write(w, value) }

// JSON returns a Converter that stores values as UTF-8 JSON strings using
// encoding/json, compatible with Swift's Codable JSON coder, Python's JSON
// converter, and react-native-mmkv.
func JSON[T any]() Converter[T] {
	return TextConverter(
		func(v T) (string, error) {
			b, err := json.Marshal(v)
			if err != nil {
				return "", err
			}
			return string(b), nil
		},
		func(s string) (T, error) {
			var v T
			err := json.Unmarshal([]byte(s), &v)
			return v, err
		},
	)
}

// NumberConverter returns a Converter that stores int64 values as exact
// 64-bit floating-point numbers (compatible with JavaScript / react-native-mmkv).
func NumberConverter() Converter[int64] {
	return funcConverter[int64]{
		read: func(r *Reader) (int64, bool, error) {
			v, ok := r.Number()
			return v, ok, nil
		},
		write: func(w *Writer, v int64) (bool, error) {
			return w.SetNumber(v), nil
		},
	}
}

// TextConverter builds a Converter from encode and decode functions over strings.
func TextConverter[T any](encode func(T) (string, error), decode func(string) (T, error)) Converter[T] {
	return funcConverter[T]{
		read: func(r *Reader) (T, bool, error) {
			var zero T
			if decode == nil {
				return zero, false, errors.New("swiftmmkv: nil decode function in TextConverter")
			}
			text, ok := r.String()
			if !ok {
				return zero, false, nil
			}
			v, err := decode(text)
			if err != nil {
				return zero, false, err
			}
			return v, true, nil
		},
		write: func(w *Writer, value T) (bool, error) {
			if encode == nil {
				return false, errors.New("swiftmmkv: nil encode function in TextConverter")
			}
			text, err := encode(value)
			if err != nil {
				return false, err
			}
			return w.SetString(text), nil
		},
	}
}

// BytesConverter builds a Converter from encode and decode functions over byte slices.
func BytesConverter[T any](encode func(T) ([]byte, error), decode func([]byte) (T, error)) Converter[T] {
	return funcConverter[T]{
		read: func(r *Reader) (T, bool, error) {
			var zero T
			if decode == nil {
				return zero, false, errors.New("swiftmmkv: nil decode function in BytesConverter")
			}
			data, ok := r.Bytes()
			if !ok {
				return zero, false, nil
			}
			v, err := decode(data)
			if err != nil {
				return zero, false, err
			}
			return v, true, nil
		},
		write: func(w *Writer, value T) (bool, error) {
			if encode == nil {
				return false, errors.New("swiftmmkv: nil encode function in BytesConverter")
			}
			data, err := encode(value)
			if err != nil {
				return false, err
			}
			return w.SetBytes(data), nil
		},
	}
}

// TextMarshalerConverter returns a Converter for types whose pointer implements
// encoding.TextMarshaler and encoding.TextUnmarshaler (such as time.Time or netip.Addr).
func TextMarshalerConverter[T any, PT interface {
	*T
	encoding.TextMarshaler
	encoding.TextUnmarshaler
}]() Converter[T] {
	return TextConverter(
		func(v T) (string, error) {
			b, err := PT(&v).MarshalText()
			if err != nil {
				return "", err
			}
			return string(b), nil
		},
		func(s string) (T, error) {
			var v T
			err := PT(&v).UnmarshalText([]byte(s))
			return v, err
		},
	)
}

// BinaryMarshalerConverter returns a Converter for types whose pointer implements
// encoding.BinaryMarshaler and encoding.BinaryUnmarshaler.
func BinaryMarshalerConverter[T any, PT interface {
	*T
	encoding.BinaryMarshaler
	encoding.BinaryUnmarshaler
}]() Converter[T] {
	return BytesConverter(
		func(v T) ([]byte, error) {
			return PT(&v).MarshalBinary()
		},
		func(b []byte) (T, error) {
			var v T
			err := PT(&v).UnmarshalBinary(b)
			return v, err
		},
	)
}
