package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestLoadConfig(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config")
	write := func(text string) {
		t.Helper()
		if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("ENPASS_VAULT", "from-environment")
	t.Setenv("ENPASS_PASSWORD_COMMAND", "")
	os.Unsetenv("ENPASS_PASSWORD_COMMAND")

	write("# server\n\nENPASS_VAULT=/from/file\nENPASS_PASSWORD_COMMAND=\"cat '/root/a b'\"\n")
	if err := loadConfig(path); err != nil {
		t.Fatal(err)
	}
	if got := os.Getenv("ENPASS_VAULT"); got != "from-environment" {
		t.Errorf("the environment must win, got %q", got)
	}
	if got := os.Getenv("ENPASS_PASSWORD_COMMAND"); got != "cat '/root/a b'" {
		t.Errorf("command = %q", got)
	}

	write("PATH=/tmp\n")
	if loadConfig(path) == nil {
		t.Error("only ENPASS_ names may be set")
	}
	write("ENPASS_VAULT=/x\n")
	if err := os.Chmod(path, 0o666); err != nil {
		t.Fatal(err)
	}
	if loadConfig(path) == nil {
		t.Error("a file others can write to must be refused")
	}
	if err := loadConfig(path + ".missing"); err != nil {
		t.Error(err)
	}
}
