package enpass

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/sirupsen/logrus"
)

// openCopy works on a throwaway copy of the test vault.
func openCopy(t *testing.T, readOnly bool) *Vault {
	t.Helper()
	dir := t.TempDir()
	for _, name := range []string{vaultFileName, vaultInfoFileName} {
		if err := copyFile(filepath.Join(vaultPath, name), filepath.Join(dir, name)); err != nil {
			t.Fatal(err)
		}
	}
	vault, err := NewVault(dir, logrus.PanicLevel)
	if err != nil {
		t.Fatal(err)
	}
	vault.ReadOnly = readOnly
	if err := vault.Open(&VaultCredentials{Password: testPassword}); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(vault.Close)
	return vault
}

func only(t *testing.T, v *Vault) *ItemDetail {
	t.Helper()
	items, err := v.ListItems()
	if err != nil || len(items) != 1 {
		t.Fatalf("items: %v %v", items, err)
	}
	detail, err := v.ItemDetail(items[0].UUID)
	if err != nil {
		t.Fatal(err)
	}
	return detail
}

func fieldsOf(d *ItemDetail, kind string) []ItemField {
	found := []ItemField{}
	for _, f := range d.Fields {
		if f.Type == kind {
			found = append(found, f)
		}
	}
	return found
}

func text(s string) *string { return &s }

func editOf(d *ItemDetail, fields ...FieldEdit) ItemEdit {
	return ItemEdit{UUID: d.UUID, Revision: d.Revision, Title: d.Title, Note: d.Note, Category: d.Category, Favorite: d.Favorite, Fields: fields}
}

func TestReadOnlyVaultRejectsWrites(t *testing.T) {
	vault := openCopy(t, true)
	if _, err := vault.db.Exec("UPDATE item SET title = title"); err == nil {
		t.Fatal("write succeeded on a read-only vault")
	}
	if err := vault.SetTrashed(t.TempDir(), only(t, vault).UUID, true); err == nil {
		t.Fatal("write succeeded on a read-only vault")
	}
}

func TestDetailHidesSecrets(t *testing.T) {
	vault := openCopy(t, true)
	for _, f := range only(t, vault).Fields {
		if f.Secret && f.Value != "" {
			t.Fatalf("secret leaked from field %d", f.UID)
		}
	}
}

func TestChangingOnePasswordLeavesTheRestAlone(t *testing.T) {
	vault := openCopy(t, false)
	backups := t.TempDir()
	before := only(t, vault)
	passwords := fieldsOf(before, "password")
	if len(passwords) != 2 {
		t.Fatalf("expected two password fields, got %d", len(passwords))
	}
	target, other := passwords[0], passwords[1]
	old, err := vault.Reveal(before.UUID, target.UID)
	if err != nil {
		t.Fatal(err)
	}
	keyBefore, _ := vault.itemKey(before.UUID)
	otherHistory, _ := vault.History(before.UUID, other.UID)

	edit := editOf(before, FieldEdit{UID: target.UID, Type: "password", Label: target.Label, Value: text("N€w pässword"), Secret: true})
	if _, err := vault.SaveItem(backups, edit); err != nil {
		t.Fatal(err)
	}

	if got, _ := vault.Reveal(before.UUID, target.UID); got != "N€w pässword" {
		t.Fatal("new password not stored")
	}
	if got, _ := vault.Reveal(before.UUID, other.UID); got != old {
		t.Fatal("the other password field was overwritten")
	}
	keyAfter, _ := vault.itemKey(before.UUID)
	if string(keyBefore) != string(keyAfter) {
		t.Fatal("item key changed")
	}
	history, err := vault.History(before.UUID, target.UID)
	if err != nil || len(history) != target.HistoryCount+1 || history[0].Value != old {
		t.Fatalf("old value not kept in history: %d %v", len(history), err)
	}
	if after, _ := vault.History(before.UUID, other.UID); len(after) != len(otherHistory) {
		t.Fatal("history of another field changed")
	}
	// the older CLI reader still decrypts it
	if got, err := vault.LoginPassword(before.UUID); err != nil || got != "N€w pässword" {
		t.Fatalf("legacy read: %v", err)
	}

	saved, _ := os.ReadDir(backups)
	if len(saved) != 1 {
		t.Fatalf("expected one backup, got %d", len(saved))
	}
	copyOfOld, _ := NewVault(filepath.Join(backups, saved[0].Name()), logrus.PanicLevel)
	if err := copyOfOld.Open(&VaultCredentials{Password: testPassword}); err != nil {
		t.Fatal(err)
	}
	defer copyOfOld.Close()
	if got, _ := copyOfOld.Reveal(before.UUID, target.UID); got != old {
		t.Fatal("backup does not hold the old value")
	}
}

func TestSaveRefusesStaleEditsAndMissingBackup(t *testing.T) {
	vault := openCopy(t, false)
	before := only(t, vault)
	stale := editOf(before)
	stale.Revision--
	stale.Title = "Other"
	if _, err := vault.SaveItem(t.TempDir(), stale); err == nil {
		t.Fatal("stale edit accepted")
	}
	fresh := editOf(before)
	fresh.Title = "Other"
	if _, err := vault.SaveItem("", fresh); err == nil {
		t.Fatal("write without a backup accepted")
	}
	if only(t, vault).Title != before.Title {
		t.Fatal("title changed")
	}
}

func TestCreateTrashAndPurge(t *testing.T) {
	vault := openCopy(t, false)
	backups := t.TempDir()
	folder, err := vault.AddFolder(backups, "Work")
	if err != nil {
		t.Fatal(err)
	}
	id, err := vault.SaveItem(backups, ItemEdit{Title: "New", Category: "login", Folders: []string{folder}, Fields: []FieldEdit{
		{UID: 10, Type: "username", Value: text("me")},
		{UID: 11, Type: "password", Value: text("secret-1"), Secret: true},
		{UID: 102, Type: "totp", Value: text("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ")},
		{Type: "text", Label: "Recovery", Value: text("abc"), Secret: true},
	}})
	if err != nil {
		t.Fatal(err)
	}
	detail, err := vault.ItemDetail(id)
	if err != nil {
		t.Fatal(err)
	}
	if detail.Login != "me" || !detail.HasPassword || !detail.HasTOTP || len(detail.Folders) != 1 || len(detail.Fields) != 4 {
		t.Fatalf("unexpected entry: %+v", detail)
	}
	if got, _ := vault.LoginPassword(id); got != "secret-1" {
		t.Fatal("password not readable")
	}
	if code, err := vault.OneTimeCode(id, time.Unix(59, 0)); err != nil || code.Code != "287082" {
		t.Fatalf("totp: %v %v", code, err)
	}

	if err := vault.PurgeItem(backups, id); err == nil {
		t.Fatal("purged an entry that was not in the trash")
	}
	if err := vault.SetTrashed(backups, id, true); err != nil {
		t.Fatal(err)
	}
	if _, err := vault.LoginPassword(id); err == nil {
		t.Fatal("trashed entry still gives its password")
	}
	if err := vault.PurgeItem(backups, id); err != nil {
		t.Fatal(err)
	}
	items, _ := vault.ListItems()
	var rows, deleted int
	vault.db.QueryRow("SELECT count(*), sum(deleted) FROM item WHERE uuid = ?", id).Scan(&rows, &deleted)
	if len(items) != 1 || rows != 1 || deleted != 1 {
		t.Fatalf("expected a tombstone: %d %d %d", len(items), rows, deleted)
	}
}

func TestReusedPasswordsAreFlagged(t *testing.T) {
	vault := openCopy(t, false)
	for _, title := range []string{"A", "B"} {
		if _, err := vault.SaveItem(t.TempDir(), ItemEdit{Title: title, Fields: []FieldEdit{{UID: 11, Type: "password", Value: text("same")}}}); err != nil {
			t.Fatal(err)
		}
	}
	items, _ := vault.ListItems()
	for _, item := range items {
		if (item.Title == "A" || item.Title == "B") && !item.Reused {
			t.Fatalf("%s not flagged", item.Title)
		}
	}
}

// Test vectors of RFC 6238, appendix B.
func TestTOTPVectors(t *testing.T) {
	sha1Secret := "otpauth://totp/x?digits=8&secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
	sha256Secret := "otpauth://totp/x?digits=8&algorithm=SHA256&secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA"
	for _, c := range []struct {
		secret string
		at     int64
		code   string
	}{{sha1Secret, 59, "94287082"}, {sha1Secret, 1111111109, "07081804"}, {sha1Secret, 2000000000, "69279037"}, {sha256Secret, 59, "46119246"}} {
		got, err := GenerateTOTP(c.secret, time.Unix(c.at, 0))
		if err != nil || got.Code != c.code {
			t.Errorf("at %d: got %s %v, want %s", c.at, got.Code, err, c.code)
		}
	}
	if _, err := GenerateTOTP("not base32 !!", time.Unix(0, 0)); err == nil {
		t.Error("accepted an invalid secret")
	}
}

// Only checks our own assumption about the layout: there is no real Argon2id
// Enpass vault to verify it against.
func TestArgon2idProducesCandidates(t *testing.T) {
	vault := &Vault{vaultInfo: VaultInfo{KDFAlgo: "argon2id", EncryptionAlgo: dbEncryptionAlgo}}
	candidates, err := vault.deriveKeyCandidates([]byte("pw"), make([]byte, saltLength))
	if err != nil {
		t.Fatal(err)
	}
	if len(candidates) != 2 || len(candidates[0]) != 64 || len(candidates[1]) != 32 {
		t.Fatalf("unexpected candidates: %d", len(candidates))
	}
}

func TestKeywordsCoverNotesButNoSecrets(t *testing.T) {
	vault := openCopy(t, false)
	before := only(t, vault)
	edit := editOf(before, FieldEdit{Type: "text", Label: "Plan", Value: text("visible-word")},
		FieldEdit{Type: "text", Label: "Recovery", Value: text("hidden-word"), Secret: true})
	edit.Note = "note-word"
	if _, err := vault.SaveItem(t.TempDir(), edit); err != nil {
		t.Fatal(err)
	}
	words := only(t, vault).Keywords
	for _, expected := range []string{"visible-word", "note-word"} {
		if !strings.Contains(words, expected) {
			t.Fatalf("%q is not searchable", expected)
		}
	}
	password, err := vault.LoginPassword(before.UUID)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(words, "hidden-word") || strings.Contains(words, password) {
		t.Fatal("a secret is searchable")
	}
}

func TestBackToBackBackupsDoNotCollide(t *testing.T) {
	vault := openCopy(t, false)
	backups := t.TempDir()
	for i := 0; i < 20; i++ {
		if err := vault.backup(backups); err != nil {
			t.Fatal(err)
		}
	}
	entries, err := os.ReadDir(backups)
	if err != nil || len(entries) != 20 {
		t.Fatalf("expected 20 backups, got %d %v", len(entries), err)
	}
}

func TestLoginComesFromTheFieldsNotTheSubtitle(t *testing.T) {
	v := openCopy(t, false)
	uuid := only(t, v).UUID
	set := func(query string, args ...interface{}) {
		t.Helper()
		if _, err := v.db.Exec(query, args...); err != nil {
			t.Fatal(err)
		}
	}
	set("UPDATE itemfield SET value = '' WHERE item_uuid = ? AND type IN ('username', 'email')", uuid)
	set("UPDATE item SET subtitle = 'me@example.com (2026-12-21 10:32:16)' WHERE uuid = ?", uuid)
	if got := only(t, v).Login; got != "me@example.com (2026-12-21 10:32:16)" {
		t.Fatalf("without a field the subtitle is all there is: %q", got)
	}
	insert := `INSERT INTO itemfield (item_uuid, item_field_uid, label, value, deleted, sensitive, type, updated_at, value_updated_at, orde)
		VALUES (?, ?, 'x', ?, 0, ?, ?, 1, 1, ?)`
	set(insert, uuid, 901, "me@example.com", 0, "email", 901)
	if got := only(t, v).Login; got != "me@example.com" {
		t.Fatalf("login: %q", got)
	}
	set(insert, uuid, 902, "hidden", 1, "username", 902)
	set(insert, uuid, 903, "me", 0, "username", 903)
	if got := only(t, v); got.Login != "me" || !strings.Contains(got.Keywords, "2026-12-21") {
		t.Fatalf("login: %q, keywords: %q", got.Login, got.Keywords)
	}
}
