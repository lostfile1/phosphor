package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestMapCodes(t *testing.T) {
	files, _ := filepath.Glob("maps/*.map")
	for _, f := range files {
		text, _ := os.ReadFile(f)
		code := EncodeMapCode(string(text))
		if !strings.HasPrefix(code, MapCodePrefix) || strings.ContainsAny(code, "+/= \n") {
			t.Fatalf("%s: code is not paste-safe", f)
		}
		// wrapped by a chat program, with stray spaces
		wrapped := code[:20] + "\n  " + code[20:40] + " " + code[40:]
		back, err := DecodeMapCode(wrapped)
		if err != nil || back != string(text) {
			t.Fatalf("%s: round trip failed: %v", f, err)
		}
		m, err := loadMap(code)
		if err != nil {
			t.Fatalf("%s: loading the code: %v", f, err)
		}
		if mapLabel(code) == "shared-map" || m.Name == "" {
			t.Fatalf("%s: label %q", f, mapLabel(code))
		}
		t.Logf("%-18s %5d bytes of map -> %4d character code", f, len(text), len(code))
	}
	for _, bad := range []string{"", "hello", "PHM1:", "PHM1:!!!!", "PHM1:aGVsbG8", EncodeMapCode("box 0 0 0")[:30]} {
		if _, err := DecodeMapCode(bad); err == nil && bad != "PHM1:" {
			if _, err := loadMap(bad); err == nil {
				t.Fatalf("%q should not load", bad)
			}
		}
	}
	// a gzip bomb is cut off at the map size limit
	huge := EncodeMapCode(strings.Repeat("# padding\n", MaxMapSize/5))
	if _, err := DecodeMapCode(huge); err == nil {
		t.Fatal("an oversized map should be refused")
	}
}
