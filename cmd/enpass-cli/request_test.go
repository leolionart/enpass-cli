package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// fakeCompanion answers like the app. Without `open` it refuses to list.
func fakeCompanion(t *testing.T, open bool) {
	t.Helper()
	directory, err := os.MkdirTemp("/tmp", "enpass")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(directory) })
	socket := filepath.Join(directory, "a.sock")
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	t.Setenv("ENPASS_AGENT_SOCKET", socket)
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			var request agentRequest
			_ = json.NewDecoder(bufio.NewReader(conn)).Decode(&request)
			response := agentResponse{OK: true, Value: request.Field + " of " + request.Query + "|" + request.Login}
			if request.Field == "list" {
				response = agentResponse{OK: open, Error: "no", Value: `[{"title":"slack/key","login":"key"},{"title":"omni.slack/key","login":"key"},{"title":"GitHub","login":"an"}]`}
			}
			_ = json.NewEncoder(conn).Encode(response)
			conn.Close()
		}
	}()
}

func TestReadingThroughCompanion(t *testing.T) {
	run := func(command, field string, filters ...string) (string, error) {
		no := false
		args := &Args{command: command, field: &field, filters: filters, jsonOutput: &no, and: &no}
		var out bytes.Buffer
		err := throughCompanion(&out, args)
		return strings.TrimSpace(out.String()), err
	}

	fakeCompanion(t, true)
	if got, err := run(cmdPass, "", "slack/key"); err != nil || got != "password of slack/key|key" {
		t.Errorf("an exact title should win: %q, %v", got, err)
	}
	if got, err := run(cmdGet, "login", "gith"); err != nil || got != "login of GitHub|an" {
		t.Errorf("part of a title should do when it is unique: %q, %v", got, err)
	}
	if _, err := run(cmdPass, "", "slack"); err == nil {
		t.Error("two matches should give nothing")
	}
	if got, err := run(cmdList, "", "slack"); err != nil || strings.Count(got, "title:") != 2 {
		t.Errorf("list: %q, %v", got, err)
	}
	if _, err := run(cmdShow, ""); err == nil {
		t.Error("show is not offered")
	}

	title, value, empty := "n8n/key", "s", ""
	create := &Args{command: cmdCreate, title: &title, login: &empty, password: &value, url: &empty, notes: &empty}
	var out bytes.Buffer
	if err := throughCompanion(&out, create); err != nil || !strings.Contains(out.String(), "create of n8n/key") {
		t.Errorf("create: %q, %v", out.String(), err)
	}
	create.password = &empty
	if err := throughCompanion(&out, create); err == nil {
		t.Error("an entry without a password should be refused")
	}

	fakeCompanion(t, false)
	if got, err := run(cmdPass, "", "GitHub"); err != nil || got != "password of GitHub|" {
		t.Errorf("an exact title should do without the list: %q, %v", got, err)
	}
}

func TestBlockedVault(t *testing.T) {
	directory := t.TempDir()
	file := filepath.Join(directory, "vault.json")
	if blockedByMacOS(directory) {
		t.Error("a missing vault is not a blocked one")
	}
	if err := os.WriteFile(file, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if blockedByMacOS(directory) {
		t.Error("a readable vault is not blocked")
	}
	if err := os.Chmod(file, 0); err != nil {
		t.Fatal(err)
	}
	if os.Getuid() != 0 && !blockedByMacOS(directory) {
		t.Error("an unreadable vault is blocked")
	}
}
