package main

import (
	"net"
	"os"
	"path/filepath"
	"testing"
)

func TestUseCompanion(t *testing.T) {
	// a socket path must be short
	folder, err := os.MkdirTemp("/tmp", "enp")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(folder)
	socket := filepath.Join(folder, "agent.sock")
	t.Setenv("ENPASS_AGENT_SOCKET", socket)
	for _, name := range []string{"ENPASS_NO_APP", "MASTERPW", "ENPASS_MASTER_PASSWORD", "ENPASS_PASSWORD_COMMAND"} {
		t.Setenv(name, "")
	}
	args := func(command, vault string) *Args {
		empty, field, off := "", "password", false
		return &Args{command: command, vaultPath: &vault, field: &field, jsonOutput: &off, pinEnable: &off,
			keyFilePath: &empty, passwordCmd: &empty, webDAV: &empty, dryRun: &off, force: &off}
	}
	if useCompanion("darwin", args(cmdGet, "")) {
		t.Error("the app is not running")
	}
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	for _, command := range []string{cmdGet, cmdList, cmdSearch, cmdPass, cmdCreate, cmdEdit, cmdTrash, cmdSync} {
		if !useCompanion("darwin", args(command, "")) {
			t.Errorf("%s should go to the app", command)
		}
	}
	if useCompanion("linux", args(cmdGet, "")) || useCompanion("darwin", args(cmdGet, "/a/vault")) || useCompanion("darwin", args(cmdShow, "")) {
		t.Error("should work on the vault itself")
	}
	t.Setenv("ENPASS_PASSWORD_COMMAND", "true")
	if useCompanion("darwin", args(cmdGet, "")) {
		t.Error("a given password means working alone")
	}
}
