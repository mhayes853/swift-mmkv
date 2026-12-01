package swiftmmkv

import (
	"errors"
	"reflect"
)

// Value constrains the built-in types (and defined types backed by them) that
// MMKV stores natively.
type Value interface {
	~bool |
		~int | ~uint | ~int32 | ~uint32 | ~int64 | ~uint64 |
		~float32 | ~float64 |
		~string | ~[]byte | ~[]string
}

// Get reads a value of type T stored under key.
func Get[T Value](s *Store, key string) (T, bool) {
	var zero T
	switch any(zero).(type) {
	case bool:
		v, ok := s.Bool(key)
		return any(v).(T), ok
	case int:
		v, ok := s.Int(key)
		return any(v).(T), ok
	case uint:
		v, ok := s.Uint(key)
		return any(v).(T), ok
	case int32:
		v, ok := s.Int32(key)
		return any(v).(T), ok
	case uint32:
		v, ok := s.Uint32(key)
		return any(v).(T), ok
	case int64:
		v, ok := s.Int64(key)
		return any(v).(T), ok
	case uint64:
		v, ok := s.Uint64(key)
		return any(v).(T), ok
	case float32:
		v, ok := s.Float32(key)
		return any(v).(T), ok
	case float64:
		v, ok := s.Float64(key)
		return any(v).(T), ok
	case string:
		v, ok := s.String(key)
		return any(v).(T), ok
	case []byte:
		v, ok := s.Bytes(key)
		return any(v).(T), ok
	case []string:
		v, ok := s.Strings(key)
		return any(v).(T), ok
	}

	// Defined types backed by one of the Value primitives (e.g. type Theme string).
	rv := reflect.New(reflect.TypeOf(zero)).Elem()
	switch rv.Kind() {
	case reflect.Bool:
		v, ok := s.Bool(key)
		if !ok {
			return zero, false
		}
		rv.SetBool(v)
	case reflect.Int:
		v, ok := s.Int(key)
		if !ok {
			return zero, false
		}
		rv.SetInt(int64(v))
	case reflect.Uint:
		v, ok := s.Uint(key)
		if !ok {
			return zero, false
		}
		rv.SetUint(uint64(v))
	case reflect.Int32:
		v, ok := s.Int32(key)
		if !ok {
			return zero, false
		}
		rv.SetInt(int64(v))
	case reflect.Uint32:
		v, ok := s.Uint32(key)
		if !ok {
			return zero, false
		}
		rv.SetUint(uint64(v))
	case reflect.Int64:
		v, ok := s.Int64(key)
		if !ok {
			return zero, false
		}
		rv.SetInt(v)
	case reflect.Uint64:
		v, ok := s.Uint64(key)
		if !ok {
			return zero, false
		}
		rv.SetUint(v)
	case reflect.Float32:
		v, ok := s.Float32(key)
		if !ok {
			return zero, false
		}
		rv.SetFloat(float64(v))
	case reflect.Float64:
		v, ok := s.Float64(key)
		if !ok {
			return zero, false
		}
		rv.SetFloat(v)
	case reflect.String:
		v, ok := s.String(key)
		if !ok {
			return zero, false
		}
		rv.SetString(v)
	case reflect.Slice:
		switch rv.Type().Elem().Kind() {
		case reflect.Uint8:
			v, ok := s.Bytes(key)
			if !ok {
				return zero, false
			}
			rv.SetBytes(v)
		case reflect.String:
			v, ok := s.Strings(key)
			if !ok {
				return zero, false
			}
			rv.Set(reflect.ValueOf(v).Convert(rv.Type()))
		}
	}
	return rv.Interface().(T), true
}

// Set stores value under key and reports whether the store accepted it.
func Set[T Value](s *Store, key string, value T, opts ...WriteOption) bool {
	switch v := any(value).(type) {
	case bool:
		return s.SetBool(key, v, opts...)
	case int:
		return s.SetInt(key, v, opts...)
	case uint:
		return s.SetUint(key, v, opts...)
	case int32:
		return s.SetInt32(key, v, opts...)
	case uint32:
		return s.SetUint32(key, v, opts...)
	case int64:
		return s.SetInt64(key, v, opts...)
	case uint64:
		return s.SetUint64(key, v, opts...)
	case float32:
		return s.SetFloat32(key, v, opts...)
	case float64:
		return s.SetFloat64(key, v, opts...)
	case string:
		return s.SetString(key, v, opts...)
	case []byte:
		return s.SetBytes(key, v, opts...)
	case []string:
		return s.SetStrings(key, v, opts...)
	}

	rv := reflect.ValueOf(value)
	switch rv.Kind() {
	case reflect.Bool:
		return s.SetBool(key, rv.Bool(), opts...)
	case reflect.Int:
		return s.SetInt(key, int(rv.Int()), opts...)
	case reflect.Uint:
		return s.SetUint(key, uint(rv.Uint()), opts...)
	case reflect.Int32:
		return s.SetInt32(key, int32(rv.Int()), opts...)
	case reflect.Uint32:
		return s.SetUint32(key, uint32(rv.Uint()), opts...)
	case reflect.Int64:
		return s.SetInt64(key, rv.Int(), opts...)
	case reflect.Uint64:
		return s.SetUint64(key, rv.Uint(), opts...)
	case reflect.Float32:
		return s.SetFloat32(key, float32(rv.Float()), opts...)
	case reflect.Float64:
		return s.SetFloat64(key, rv.Float(), opts...)
	case reflect.String:
		return s.SetString(key, rv.String(), opts...)
	case reflect.Slice:
		switch rv.Type().Elem().Kind() {
		case reflect.Uint8:
			return s.SetBytes(key, rv.Bytes(), opts...)
		case reflect.String:
			return s.SetStrings(key, rv.Convert(reflect.TypeOf([]string(nil))).Interface().([]string), opts...)
		}
	}
	return false
}

// GetMany reads multiple keys of type T under one exclusive lock.
// Keys without values are omitted from the returned map.
func GetMany[T Value](s *Store, keys []string) map[string]T {
	result := make(map[string]T, len(keys))
	_, _ = s.Exclusive(func() error {
		for _, k := range keys {
			if v, ok := Get[T](s, k); ok {
				result[k] = v
			}
		}
		return nil
	})
	return result
}

// SetMany writes multiple values of type T under one exclusive lock and reports
// whether all writes were accepted.
func SetMany[T Value](s *Store, values map[string]T, opts ...WriteOption) bool {
	if len(values) == 0 {
		return !s.Closed() && !s.Suspended()
	}
	allOK := true
	locked, _ := s.Exclusive(func() error {
		for k, v := range values {
			if !Set(s, k, v, opts...) {
				allOK = false
			}
		}
		return nil
	})
	return locked && allOK
}

// GetConverted reads and decodes a value using c.
// Returns (zero, false, nil) when the key has no value.
func GetConverted[T any](s *Store, key string, c Converter[T]) (T, bool, error) {
	var zero T
	if c == nil {
		return zero, false, errors.New("swiftmmkv: nil Converter")
	}
	return c.Read(&Reader{store: s, key: key})
}

// SetConverted encodes and writes value using c.
func SetConverted[T any](s *Store, key string, value T, c Converter[T], opts ...WriteOption) (bool, error) {
	if c == nil {
		return false, errors.New("swiftmmkv: nil Converter")
	}
	return c.Write(&Writer{store: s, key: key, opts: opts}, value)
}

// GetManyConverted reads and decodes multiple keys under one exclusive lock.
// Missing keys are omitted; the first decode error aborts and is returned.
func GetManyConverted[T any](s *Store, keys []string, c Converter[T]) (map[string]T, error) {
	if c == nil {
		return nil, errors.New("swiftmmkv: nil Converter")
	}
	result := make(map[string]T, len(keys))
	_, err := s.Exclusive(func() error {
		for _, k := range keys {
			v, ok, err := c.Read(&Reader{store: s, key: k})
			if err != nil {
				return err
			}
			if ok {
				result[k] = v
			}
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return result, nil
}

// SetManyConverted encodes every value before writing anything, then writes all
// encoded entries under one exclusive lock. If any value fails to encode,
// nothing is written.
func SetManyConverted[T any](s *Store, values map[string]T, c Converter[T], opts ...WriteOption) (bool, error) {
	if c == nil {
		return false, errors.New("swiftmmkv: nil Converter")
	}
	if len(values) == 0 {
		return !s.Closed() && !s.Suspended(), nil
	}
	type entry struct {
		key   string
		apply func(s *Store, key string, opts []WriteOption) bool
	}
	staged := make([]entry, 0, len(values))
	for k, v := range values {
		sw := &stagedWrite{}
		ok, err := c.Write(&Writer{staged: sw}, v)
		if err != nil {
			return false, err
		}
		if !ok || sw.apply == nil {
			staged = append(staged, entry{key: k, apply: nil})
		} else {
			staged = append(staged, entry{key: k, apply: sw.apply})
		}
	}
	allOK := true
	locked, err := s.Exclusive(func() error {
		for _, e := range staged {
			if e.apply == nil || !e.apply(s, e.key, opts) {
				allOK = false
			}
		}
		return nil
	})
	if err != nil {
		return false, err
	}
	return locked && allOK, nil
}
