package swiftmmkv_test

import (
	"errors"
	"net/netip"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	swiftmmkv "github.com/mhayes853/swift-mmkv/go"
)

type theme string

const (
	themeLight theme = "light"
	themeDark  theme = "dark"
)

type settings struct {
	Theme    string  `json:"theme"`
	FontSize float64 `json:"fontSize"`
}

type point struct {
	X, Y float64
}

type pointConverter struct{}

func (pointConverter) Read(r *swiftmmkv.Reader) (point, bool, error) {
	s, ok := r.String()
	if !ok {
		return point{}, false, nil
	}
	parts := strings.Split(s, ",")
	if len(parts) != 2 {
		return point{}, false, errors.New("invalid point")
	}
	x, err := strconv.ParseFloat(parts[0], 64)
	if err != nil {
		return point{}, false, err
	}
	y, err := strconv.ParseFloat(parts[1], 64)
	if err != nil {
		return point{}, false, err
	}
	return point{X: x, Y: y}, true, nil
}

func (pointConverter) Write(w *swiftmmkv.Writer, p point) (bool, error) {
	return w.SetString(strconv.FormatFloat(p.X, 'f', -1, 64) + "," + strconv.FormatFloat(p.Y, 'f', -1, 64)), nil
}

func TestKeysPrefixRemovalAndImport(t *testing.T) {
	store := openTestStore(t)

	store.SetString("settings", "root")
	store.SetString("settings.theme", "dark")
	store.SetString("settings.sync.enabled", "yes")
	store.SetString("settingsTheme", "unrelated")
	store.SetString("path/a", "1")
	store.SetString("path/b", "2")

	if !store.Contains("settings.theme") || store.Contains("nope") {
		t.Fatal("Contains mismatch")
	}
	if store.Count() != 6 {
		t.Fatalf("Count = %d, want 6", store.Count())
	}

	underDot := store.KeysUnder("settings")
	slices.Sort(underDot)
	wantDot := []string{"settings", "settings.sync.enabled", "settings.theme"}
	if !slices.Equal(underDot, wantDot) {
		t.Fatalf("KeysUnder(settings) = %v, want %v", underDot, wantDot)
	}

	underSlash := store.KeysUnder("path", swiftmmkv.WithSeparator("/"))
	slices.Sort(underSlash)
	if !slices.Equal(underSlash, []string{"path/a", "path/b"}) {
		t.Fatalf("KeysUnder(path, /) = %v", underSlash)
	}

	// Empty separator matches raw string prefix.
	underEmpty := store.KeysUnder("settings", swiftmmkv.WithSeparator(""))
	if !slices.Contains(underEmpty, "settingsTheme") {
		t.Fatalf("KeysUnder with empty separator should include settingsTheme: %v", underEmpty)
	}

	store.RemoveUnder("settings")
	if store.Contains("settings.theme") || !store.Contains("settingsTheme") {
		t.Fatal("RemoveUnder removed wrong keys")
	}

	if !store.Remove("settingsTheme") || store.Remove("settingsTheme") {
		t.Fatal("Remove return value mismatch")
	}

	store.RemoveMany([]string{"path/a", "path/b"})
	if store.Count() != 0 {
		t.Fatalf("Count after RemoveMany = %d, want 0", store.Count())
	}

	// ImportAll across stores.
	src := openTestStore(t)
	src.SetString("a", "1")
	src.SetInt64("b", 2)
	if n := store.ImportAll(src); n != 2 {
		t.Fatalf("ImportAll = %d, want 2", n)
	}
	if v, ok := store.String("a"); !ok || v != "1" {
		t.Fatalf("imported a = (%q, %v)", v, ok)
	}
	if v, ok := store.Int64("b"); !ok || v != 2 {
		t.Fatalf("imported b = (%d, %v)", v, ok)
	}

	store.RemoveAllKeepingCapacity()
	if store.Count() != 0 {
		t.Fatal("RemoveAllKeepingCapacity left keys")
	}
	store.SetString("x", "y")
	store.RemoveAll()
	if store.Count() != 0 {
		t.Fatal("RemoveAll left keys")
	}
}

func TestGenericsAndTypedKeys(t *testing.T) {
	store := openTestStore(t)

	// Generic Get/Set with defined underlying type.
	if !swiftmmkv.Set(store, "theme", themeDark) {
		t.Fatal("Set defined type failed")
	}
	if v, ok := swiftmmkv.Get[theme](store, "theme"); !ok || v != themeDark {
		t.Fatalf("Get[theme] = (%q, %v), want (%q, true)", v, ok, themeDark)
	}

	// GetMany / SetMany.
	if !swiftmmkv.SetMany(store, map[string]float64{"s1": 1.5, "s2": 2.5}) {
		t.Fatal("SetMany failed")
	}
	gotMany := swiftmmkv.GetMany[float64](store, []string{"s1", "s2", "missing"})
	if len(gotMany) != 2 || gotMany["s1"] != 1.5 || gotMany["s2"] != 2.5 {
		t.Fatalf("GetMany = %v", gotMany)
	}

	// Typed Key[T] without and with default.
	keyUser := swiftmmkv.NewKey[string]("username")
	keyVol := swiftmmkv.NewKey[float64]("volume").WithDefault(0.5)
	keyTheme := swiftmmkv.NewKey[theme]("themeKey").WithDefault(themeLight)

	if v, ok := keyUser.Get(store); ok || v != "" {
		t.Fatalf("missing keyUser = (%q, %v)", v, ok)
	}
	if v, ok := keyVol.Get(store); ok || v != 0.5 {
		t.Fatalf("missing keyVol.Get = (%v, %v)", v, ok)
	}
	if v := keyVol.Value(store); v != 0.5 {
		t.Fatalf("missing keyVol.Value = %v, want 0.5", v)
	}
	if v := keyTheme.Value(store); v != themeLight {
		t.Fatalf("missing keyTheme.Value = %q, want %q", v, themeLight)
	}

	if !keyVol.Set(store, 0.8) {
		t.Fatal("keyVol.Set failed")
	}
	if v, ok := keyVol.Get(store); !ok || v != 0.8 {
		t.Fatalf("set keyVol.Get = (%v, %v)", v, ok)
	}
	if !keyVol.Contains(store) {
		t.Fatal("keyVol.Contains should be true")
	}
	if !keyVol.Remove(store) || keyVol.Contains(store) {
		t.Fatal("keyVol.Remove failed")
	}
}

func TestConvertersAndConvertedKeys(t *testing.T) {
	store := openTestStore(t)

	// Custom Reader/Writer converter.
	if ok, err := swiftmmkv.SetConverted(store, "origin", point{X: 3.5, Y: -2}, pointConverter{}); err != nil || !ok {
		t.Fatalf("SetConverted point = (%v, %v)", ok, err)
	}
	if p, ok, err := swiftmmkv.GetConverted(store, "origin", pointConverter{}); err != nil || !ok || p != (point{X: 3.5, Y: -2}) {
		t.Fatalf("GetConverted point = (%+v, %v, %v)", p, ok, err)
	}

	// JSON converter + ConvertedKey with default.
	keySettings := swiftmmkv.NewConvertedKey("settings", swiftmmkv.JSON[settings]()).WithDefault(settings{Theme: "light", FontSize: 14})
	if v, ok, err := keySettings.Get(store); err != nil || ok || v.Theme != "light" {
		t.Fatalf("missing keySettings = (%+v, %v, %v)", v, ok, err)
	}
	if ok, err := keySettings.Set(store, settings{Theme: "dark", FontSize: 16}); err != nil || !ok {
		t.Fatalf("keySettings.Set = (%v, %v)", ok, err)
	}
	if v, err := keySettings.Value(store); err != nil || v.Theme != "dark" || v.FontSize != 16 {
		t.Fatalf("keySettings.Value = (%+v, %v)", v, err)
	}

	// Corrupt JSON still returns error even when key has a default.
	store.SetString("settings", "{not valid json")
	if _, err := keySettings.Value(store); err == nil {
		t.Fatal("expected JSON decode error")
	}

	// TextMarshalerConverter (netip.Addr) and BinaryMarshalerConverter (time.Time).
	addrKey := swiftmmkv.NewConvertedKey("addr", swiftmmkv.TextMarshalerConverter[netip.Addr]())
	wantAddr := netip.MustParseAddr("192.0.2.42")
	if ok, err := addrKey.Set(store, wantAddr); err != nil || !ok {
		t.Fatalf("addrKey.Set = (%v, %v)", ok, err)
	}
	if gotAddr, ok, err := addrKey.Get(store); err != nil || !ok || gotAddr != wantAddr {
		t.Fatalf("addrKey.Get = (%v, %v, %v)", gotAddr, ok, err)
	}

	timeKey := swiftmmkv.NewConvertedKey("ts", swiftmmkv.BinaryMarshalerConverter[time.Time]())
	wantTime := time.Date(2026, 11, 30, 12, 34, 56, 0, time.UTC)
	if ok, err := timeKey.Set(store, wantTime); err != nil || !ok {
		t.Fatalf("timeKey.Set = (%v, %v)", ok, err)
	}
	if gotTime, ok, err := timeKey.Get(store); err != nil || !ok || !gotTime.Equal(wantTime) {
		t.Fatalf("timeKey.Get = (%v, %v, %v)", gotTime, ok, err)
	}

	// NumberConverter.
	numKey := swiftmmkv.NewConvertedKey("jsCount", swiftmmkv.NumberConverter())
	if ok, err := numKey.Set(store, 123); err != nil || !ok {
		t.Fatalf("numKey.Set = (%v, %v)", ok, err)
	}
	if n, ok, err := numKey.Get(store); err != nil || !ok || n != 123 {
		t.Fatalf("numKey.Get = (%d, %v, %v)", n, ok, err)
	}

	// SetManyConverted encodes all before writing any: an error writes nothing.
	badConv := swiftmmkv.TextConverter(
		func(v int) (string, error) {
			if v < 0 {
				return "", errors.New("negative")
			}
			return strconv.Itoa(v), nil
		},
		strconv.Atoi,
	)
	if _, err := swiftmmkv.SetManyConverted(store, map[string]int{"good": 1, "bad": -1}, badConv); err == nil {
		t.Fatal("expected encode error")
	}
	if store.Contains("good") {
		t.Fatal("SetManyConverted should write nothing when any value fails to encode")
	}
	if ok, err := swiftmmkv.SetManyConverted(store, map[string]int{"m1": 10, "m2": 20}, badConv); err != nil || !ok {
		t.Fatalf("SetManyConverted = (%v, %v)", ok, err)
	}
	got, err := swiftmmkv.GetManyConverted(store, []string{"m1", "m2", "m3"}, badConv)
	if err != nil || len(got) != 2 || got["m1"] != 10 || got["m2"] != 20 {
		t.Fatalf("GetManyConverted = (%v, %v)", got, err)
	}
}
