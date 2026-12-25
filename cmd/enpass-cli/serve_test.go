package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/sirupsen/logrus"
)

func runHelper(t *testing.T, lines ...string) []helperResponse {
	t.Helper()
	server := &helperServer{vaultPath: "../../test/", logLevel: logrus.PanicLevel}
	var out bytes.Buffer
	if err := server.serve(strings.NewReader(strings.Join(lines, "\n")+"\n"), &out); err != nil {
		t.Fatal(err)
	}
	responses := []helperResponse{}
	decoder := json.NewDecoder(&out)
	for decoder.More() {
		var r helperResponse
		if err := decoder.Decode(&r); err != nil {
			t.Fatal(err)
		}
		responses = append(responses, r)
	}
	return responses
}

func TestHelperUnlockListSecret(t *testing.T) {
	unlock := `{"id":1,"method":"unlock","password":"absolutely-No-clue"}`
	first := runHelper(t, unlock, `{"id":2,"method":"list"}`)
	if !first[0].OK || !first[1].OK || len(first[1].Items) != 1 {
		t.Fatalf("unexpected responses: %+v", first)
	}

	uuid := first[1].Items[0].UUID
	second := runHelper(t, unlock, `{"id":3,"method":"secret","uuid":"`+uuid+`"}`)
	if !second[1].OK || second[1].Secret == nil || *second[1].Secret == "" {
		t.Fatalf("no secret returned: %+v", second[1].Error)
	}
}

func TestHelperStaysLockedOnWrongPassword(t *testing.T) {
	r := runHelper(t,
		`{"id":1,"method":"unlock","password":"wrong"}`,
		`{"id":2,"method":"list"}`,
		`{"id":3,"method":"secret","uuid":"x"}`,
		`not json`,
	)
	for _, response := range r {
		if response.OK || response.Error == "" || response.Secret != nil || response.Items != nil {
			t.Fatalf("expected an error, got %+v", response)
		}
	}
}

func TestHelperWritesOnlyWithABackupFolder(t *testing.T) {
	dir := t.TempDir()
	for _, name := range []string{"vault.enpassdb", "vault.json"} {
		data, err := os.ReadFile(filepath.Join("../../test", name))
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, name), data, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	lines := strings.Join([]string{
		`{"id":1,"method":"unlock","password":"absolutely-No-clue"}`,
		`{"id":2,"method":"save","item":{"title":"New","fields":[{"uid":11,"type":"password","value":"p"}]}}`,
		`{"id":3,"method":"list"}`,
	}, "\n") + "\n"

	for _, backups := range []string{"", t.TempDir()} {
		server := &helperServer{vaultPath: dir, backupDir: backups, logLevel: logrus.PanicLevel}
		var out bytes.Buffer
		if err := server.serve(strings.NewReader(lines), &out); err != nil {
			t.Fatal(err)
		}
		decoder := json.NewDecoder(&out)
		var unlock, save, list helperResponse
		for _, r := range []*helperResponse{&unlock, &save, &list} {
			if err := decoder.Decode(r); err != nil {
				t.Fatal(err)
			}
		}
		if backups == "" && (save.OK || len(list.Items) != 1) {
			t.Fatalf("wrote without a backup: %+v", save)
		}
		if backups != "" && (!save.OK || len(list.Items) != 2) {
			t.Fatalf("save failed: %+v", save)
		}
	}
}
