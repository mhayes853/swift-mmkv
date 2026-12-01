package raw_test

import (
	"go/ast"
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"

	"github.com/mhayes853/swift-mmkv/go/internal/raw"
)

func readHeaderWithoutComments(t *testing.T) string {
	t.Helper()
	path := filepath.Join("..", "..", "..", "Sources", "CSwiftMMKV", "include", "swiftmmkv.h")
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read swiftmmkv.h: %v", err)
	}
	var lines []string
	for _, line := range strings.Split(string(data), "\n") {
		if strings.HasPrefix(strings.TrimSpace(line), "//") {
			continue
		}
		lines = append(lines, line)
	}
	return strings.Join(lines, "\n")
}

func cIdentToGo(cName string) string {
	trimmed := strings.TrimPrefix(cName, "swiftmmkv_")
	trimmed = strings.TrimPrefix(trimmed, "SWIFTMMKV_")
	if trimmed == "ABI_VERSION" {
		return "ABI_VERSION"
	}
	acronyms := map[string]string{
		"abi":    "ABI",
		"id":     "ID",
		"ok":     "OK",
		"aes128": "AES128",
		"aes256": "AES256",
		"uint32": "Uint32",
		"uint64": "Uint64",
		"int32":  "Int32",
		"int64":  "Int64",
	}
	parts := strings.Split(strings.ToLower(trimmed), "_")
	var b strings.Builder
	for _, p := range parts {
		if p == "" {
			continue
		}
		if mapped, ok := acronyms[p]; ok {
			b.WriteString(mapped)
		} else {
			b.WriteString(strings.ToUpper(p[:1]) + p[1:])
		}
	}
	return b.String()
}

func parseRawExports(t *testing.T) (funcs, consts, types map[string]bool) {
	t.Helper()
	funcs = map[string]bool{}
	consts = map[string]bool{}
	types = map[string]bool{}

	fset := token.NewFileSet()
	entries, err := os.ReadDir(".")
	if err != nil {
		t.Fatalf("read raw package dir: %v", err)
	}
	for _, entry := range entries {
		name := entry.Name()
		if !strings.HasSuffix(name, ".go") || strings.HasSuffix(name, "_test.go") {
			continue
		}
		file, err := parser.ParseFile(fset, name, nil, 0)
		if err != nil {
			t.Fatalf("parse %s: %v", name, err)
		}
		for _, decl := range file.Decls {
			switch d := decl.(type) {
			case *ast.FuncDecl:
				if d.Recv == nil && d.Name.IsExported() {
					funcs[d.Name.Name] = true
				}
			case *ast.GenDecl:
				for _, spec := range d.Specs {
					switch s := spec.(type) {
					case *ast.ValueSpec:
						if d.Tok == token.CONST {
							for _, id := range s.Names {
								if id.IsExported() {
									consts[id.Name] = true
								}
							}
						}
					case *ast.TypeSpec:
						if s.Name.IsExported() {
							types[s.Name.Name] = true
						}
					}
				}
			}
		}
	}
	return funcs, consts, types
}

func TestHeaderParity(t *testing.T) {
	header := readHeaderWithoutComments(t)
	funcs, consts, types := parseRawExports(t)

	// 1. Every swiftmmkv_* function in swiftmmkv.h must be wrapped in raw.
	funcRe := regexp.MustCompile(`(?ms)^[A-Za-z_][A-Za-z0-9_ ]*?[ *]+(?:_Nonnull |_Nullable )?(swiftmmkv_[a-z0-9_]+)\([^;{]*?\);`)
	funcMatches := funcRe.FindAllStringSubmatch(header, -1)
	if len(funcMatches) < 80 {
		t.Fatalf("expected >80 functions in swiftmmkv.h, parsed %d", len(funcMatches))
	}
	for _, m := range funcMatches {
		cName := m[1]
		goName := cIdentToGo(cName)
		if !funcs[goName] {
			t.Errorf("header declares function %s, expected raw.%s", cName, goName)
		}
	}

	// 2. Every #define SWIFTMMKV_* constant (with a value, skipping header guards) must be exposed in raw.
	constRe := regexp.MustCompile(`(?m)^#define (SWIFTMMKV_[A-Z0-9_]+)[ \t]+\S`)
	constMatches := constRe.FindAllStringSubmatch(header, -1)
	if len(constMatches) < 30 {
		t.Fatalf("expected >30 constants in swiftmmkv.h, parsed %d", len(constMatches))
	}
	for _, m := range constMatches {
		cName := m[1]
		goName := cIdentToGo(cName)
		if !consts[goName] && !consts["Status"+goName] {
			t.Errorf("header declares constant %s, expected raw.%s (or raw.Status%s)", cName, goName, goName)
		}
	}

	// 3. Every typedef swiftmmkv_* (scalars, structs, callbacks) must be exposed in raw.
	typedefRe := regexp.MustCompile(`(?m)\b(swiftmmkv_[a-z0-9_]+)\s*;`)
	callbackRe := regexp.MustCompile(`(?ms)typedef [a-z_ ]+? ?\(\*(swiftmmkv_[a-z0-9_]+)\)\([^;]*?\);`)
	seenTypes := map[string]bool{}
	for _, m := range typedefRe.FindAllStringSubmatch(header, -1) {
		seenTypes[m[1]] = true
	}
	for _, m := range callbackRe.FindAllStringSubmatch(header, -1) {
		seenTypes[m[1]] = true
	}
	if len(seenTypes) < 14 {
		t.Fatalf("expected >=14 typedefs in swiftmmkv.h, parsed %d", len(seenTypes))
	}
	for cName := range seenTypes {
		goName := cIdentToGo(cName)
		if !types[goName] {
			t.Errorf("header declares type %s, expected raw.%s", cName, goName)
		}
	}
}

func TestABIVersionMatches(t *testing.T) {
	if got := raw.ABIVersion(); got != raw.ABI_VERSION {
		t.Fatalf("ABIVersion() = %d, want %d", got, raw.ABI_VERSION)
	}
}
