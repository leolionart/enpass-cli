package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestReadTidyFile(t *testing.T) {
	path := filepath.Join(t.TempDir(), "tidy.json")
	read := func(content string) ([]tidyEntry, error) {
		if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
		return readTidyFile(path)
	}
	entries, err := read(`[{"uuid":"1","same_as":"2"},{"uuid":"3"}]`)
	if err != nil || len(entries) != 2 || entries[0].SameAs != "2" || entries[1].SameAs != "" {
		t.Errorf("unexpected: %+v %v", entries, err)
	}
	for _, content := range []string{`[]`, `[{"same_as":"1"}]`, `{`} {
		if _, err := read(content); err == nil {
			t.Errorf("%s should be refused", content)
		}
	}
}
