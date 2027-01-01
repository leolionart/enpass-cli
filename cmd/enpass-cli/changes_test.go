package main

import (
	"path/filepath"
	"testing"
	"time"

	"github.com/leolionart/enpass-cli/pkg/enpass"
	"github.com/sirupsen/logrus"
)

type memoryStore struct{ content []byte }

func (m *memoryStore) Read() ([]byte, error) {
	if m.content == nil {
		return nil, enpass.ErrNoSyncFile
	}
	return m.content, nil
}

func (m *memoryStore) Write(_, after []byte) error { m.content = after; return nil }

// What one machine changes with the commands must reach the others through the synced copy.
func TestChangesOfTheCommandsSync(t *testing.T) {
	const password = "fake-master-for-test-1"
	root := t.TempDir()
	backups := filepath.Join(root, "backups")
	t.Setenv("ENPASS_BACKUP_DIR", backups)
	store := &memoryStore{}
	keys := map[*enpass.Vault][]byte{}

	open := func(folder string) *enpass.Vault {
		t.Helper()
		vault, err := enpass.NewVault(folder, logrus.ErrorLevel)
		if err != nil {
			t.Fatal(err)
		}
		credentials := &enpass.VaultCredentials{Password: password}
		if err := vault.Open(credentials); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { vault.Close() })
		keys[vault] = credentials.DBKey
		return vault
	}
	merge := func(vault *enpass.Vault) {
		t.Helper()
		result, err := vault.Sync(backups, store, keys[vault], enpass.SyncOptions{Confirmed: true})
		if err != nil || result.NeedsConfirmation {
			t.Fatalf("sync: %+v %v", result, err)
		}
	}
	check := func(vault *enpass.Vault, want string, trashed bool) {
		t.Helper()
		cards, err := vault.GetEntries("password", []string{"svc/one"})
		if err != nil || len(cards) != 1 {
			t.Fatalf("%d entries (%v)", len(cards), err)
		}
		card := cards[0]
		got, err := card.Decrypt()
		if err != nil || got != want || card.IsTrashed() != trashed {
			t.Fatalf("got %q trashed=%v (%v), want %q trashed=%v", got, card.IsTrashed(), err, want, trashed)
		}
	}

	if err := enpass.CreateVault(filepath.Join(root, "a"), "T", password); err != nil {
		t.Fatal(err)
	}
	a := open(filepath.Join(root, "a"))
	id, err := saveEntry(a, "", entryChange{title: "svc/one", login: "acc", password: "v1"})
	if err != nil {
		t.Fatal(err)
	}
	merge(a)
	if err := enpass.JoinVault(filepath.Join(root, "b"), store, password); err != nil {
		t.Fatal(err)
	}
	b := open(filepath.Join(root, "b"))
	check(b, "v1", false)

	// times in a vault are whole seconds, and the newer change wins
	later := func() { time.Sleep(1100 * time.Millisecond) }
	later()
	if _, err := saveEntry(b, id, entryChange{password: "v2"}); err != nil {
		t.Fatal(err)
	}
	merge(b)
	merge(a)
	check(a, "v2", false)

	later()
	if err := setTrashed(b, id, true); err != nil {
		t.Fatal(err)
	}
	merge(b)
	merge(a)
	check(a, "v2", true)

	later()
	if err := purgeEntry(b, id, true); err != nil {
		t.Fatal(err)
	}
	merge(b)
	merge(a)
	if cards, err := a.GetEntries("password", []string{"svc/one"}); err != nil || len(cards) != 0 && !cards[0].IsDeleted() {
		t.Fatal("the deleted entry is still there")
	}
}
