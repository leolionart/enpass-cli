package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestIconsRequest(t *testing.T) {
	directory := t.TempDir()
	write := func(name, content string) string {
		path := filepath.Join(directory, name)
		if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
		return path
	}
	write("a.png", "a")
	write("b.png", "b")
	request, err := iconsRequest(write("ok.json", `[{"uuid":"1","picture":"a.png"},{"uuid":"2","picture":"b.png"},{"uuid":"3","picture":"a.png"}]`))
	if err != nil || len(request.Pictures) != 2 || len(request.Changes) != 3 || request.Changes[2].Picture != 0 {
		t.Errorf("a shared picture is sent once: %+v %v", request, err)
	}
	for name, content := range map[string]string{
		"empty": `[]`, "none": `[{"uuid":"1"}]`, "missing": `[{"uuid":"1","picture":"c.png"}]`, "broken": `{`,
	} {
		if _, err := iconsRequest(write(name+".json", content)); err == nil {
			t.Errorf("%s should be refused", name)
		}
	}
	write("big.png", string(make([]byte, maxPicturesTotal+1)))
	if _, err := iconsRequest(write("big.json", `[{"uuid":"1","picture":"big.png"}]`)); err == nil {
		t.Error("too large for the app")
	}
}
