package enpass

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type syncPair struct {
	t       *testing.T
	a, b    *Vault // two devices
	key     []byte
	file    string
	backups string
}

func newSyncPair(t *testing.T) *syncPair {
	t.Helper()
	p := &syncPair{t: t, a: openCopy(t, false), b: openCopy(t, false), file: filepath.Join(t.TempDir(), "vault.enpassdbsync"), backups: t.TempDir()}
	credentials := &VaultCredentials{Password: testPassword}
	if err := p.a.generateAndSetDBKey(credentials); err != nil {
		t.Fatal(err)
	}
	p.key = credentials.DBKey
	header := map[string]interface{}{}
	info, _ := os.ReadFile(p.a.vaultInfoFilename)
	if err := json.Unmarshal(info, &header); err != nil {
		t.Fatal(err)
	}
	header["vault_uuid"] = "sync"
	database, _ := os.ReadFile(p.a.databaseFilename)
	content, err := joinSyncFile(header, database)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p.file, content, 0o600); err != nil {
		t.Fatal(err)
	}
	return p
}

func (p *syncPair) sync(v *Vault, options SyncOptions) SyncResult {
	p.t.Helper()
	result, err := v.Sync(p.backups, SyncFolderFile(p.file), p.key, options)
	if err != nil {
		p.t.Fatal(err)
	}
	return result
}

func (p *syncPair) settle() {
	p.t.Helper()
	p.sync(p.a, SyncOptions{})
	p.sync(p.b, SyncOptions{})
	p.sync(p.a, SyncOptions{})
	for _, v := range []*Vault{p.a, p.b} {
		if r := p.sync(v, SyncOptions{Preview: true}); r != (SyncResult{}) {
			p.t.Fatalf("did not settle: %+v", r)
		}
	}
	a, _ := readSyncData(p.a.db)
	b, _ := readSyncData(p.b.db)
	if plan, err := planSync(a, b); err != nil || len(plan.here)+len(plan.there) > 0 {
		p.t.Fatalf("devices differ: %+v %v", plan.result, err)
	}
}

func (p *syncPair) must(err error) {
	p.t.Helper()
	if err != nil {
		p.t.Fatal(err)
	}
}

func addLogin(t *testing.T, v *Vault, title, password string) string {
	t.Helper()
	id, err := v.SaveItem(t.TempDir(), ItemEdit{Title: title, Fields: []FieldEdit{
		{UID: 10, Type: "username", Value: text("mé")}, {UID: 11, Type: "password", Value: text(password)}}})
	if err != nil {
		t.Fatal(err)
	}
	return id
}

func TestSyncJoinsEditsFromTwoDevices(t *testing.T) {
	p := newSyncPair(t)
	fromA, fromB := addLogin(t, p.a, "It's A", "pa'ss"), addLogin(t, p.b, "B", "other")
	both := only(t, openCopy(t, true)).UUID
	// a new title on one device, a new password on the other
	_, err := p.a.db.Exec("UPDATE item SET title = 'Renamed', meta_updated_at = 4000000000, updated_at = 4000000000 WHERE uuid = ?", both)
	p.must(err)
	detail, err := p.b.ItemDetail(both)
	p.must(err)
	for _, f := range detail.Fields {
		if f.Type == "password" {
			_, err = p.b.SaveItem(t.TempDir(), ItemEdit{UUID: both, Revision: detail.Revision, Title: detail.Title, Note: detail.Note,
				Category: detail.Category, Favorite: detail.Favorite, Fields: []FieldEdit{{UID: f.UID, Type: f.Type, Label: f.Label, Secret: true, Value: text("changed on B")}}})
			p.must(err)
			break
		}
	}
	before, _ := os.ReadFile(p.file)
	if r := p.sync(p.a, SyncOptions{Preview: true}); r.Outgoing != 2 || r.Incoming != 0 {
		t.Fatalf("preview: %+v", r)
	}
	if after, _ := os.ReadFile(p.file); !bytes.Equal(before, after) {
		t.Fatal("a preview wrote the file")
	}
	p.settle()
	for _, v := range []*Vault{p.a, p.b} {
		for id, want := range map[string]string{fromA: "pa'ss", fromB: "other", both: "changed on B"} {
			if got, err := v.LoginPassword(id); err != nil || got != want {
				t.Fatalf("password of %s: %q %v", id, got, err)
			}
		}
		if d, _ := v.ItemDetail(both); d.Title != "Renamed" {
			t.Fatalf("title lost: %q", d.Title)
		}
	}
	if saved, _ := filepath.Glob(filepath.Join(p.backups, "cloud", "*")); len(saved) == 0 {
		t.Fatal("cloud copy not backed up")
	}
	// the result opens as a vault of its own
	content, _ := os.ReadFile(p.file)
	header, database, err := splitSyncFile(content)
	p.must(err)
	if header["vault_uuid"] != "sync" || header["vault_items_count"].(float64) != 3 || len(content) != syncHeaderLength+len(database) {
		t.Fatalf("header: %v", header)
	}
}

func TestSyncDeletionIsFinalAndTypesSurvive(t *testing.T) {
	p := newSyncPair(t)
	id := addLogin(t, p.a, "Gone", "x")
	large := bytes.Repeat([]byte{0, 1, 255}, 700_000)
	_, err := p.a.db.Exec("INSERT INTO custom_icon (uuid, data, updated_at, deleted, type, extra) VALUES ('i', ?, 5, 0, 1, NULL), ('z', x'', 5, 0, 1, ?)", large, "a\x00b")
	p.must(err)
	p.settle()
	var data []byte
	var kinds string
	p.must(p.b.db.QueryRow("SELECT data FROM custom_icon WHERE uuid = 'i'").Scan(&data))
	p.must(p.b.db.QueryRow("SELECT group_concat(typeof(data) || typeof(extra) || length(CAST(extra AS BLOB)), ',') FROM custom_icon WHERE uuid = 'z'").Scan(&kinds))
	if !bytes.Equal(data, large) || kinds != "blobtext3" {
		t.Fatalf("values changed: %d bytes, %s", len(data), kinds)
	}
	p.must(p.a.SetTrashed(t.TempDir(), id, true))
	p.must(p.a.PurgeItem(t.TempDir(), id))
	// touched later on the other device: still deleted
	_, err = p.b.db.Exec("UPDATE item SET title = 'back', meta_updated_at = 4000000000, updated_at = 4000000000 WHERE uuid = ?", id)
	p.must(err)
	p.settle()
	for _, v := range []*Vault{p.a, p.b} {
		var live int
		p.must(v.db.QueryRow("SELECT (SELECT count(*) FROM item WHERE uuid = ? AND deleted = 0) + (SELECT count(*) FROM itemfield WHERE item_uuid = ? AND deleted = 0)", id, id).Scan(&live))
		if live != 0 {
			t.Fatal("deleted entry came back")
		}
	}
}

func TestSyncStopsWhenInDoubt(t *testing.T) {
	refuse := func(name string, change func(p *syncPair), want string) {
		p := newSyncPair(t)
		addLogin(t, p.a, "New", "x")
		change(p)
		cloud, _ := os.ReadFile(p.file)
		_, err := p.a.Sync(p.backups, SyncFolderFile(p.file), p.key, SyncOptions{})
		if err == nil || !strings.Contains(err.Error(), want) {
			t.Fatalf("%s: %v", name, err)
		}
		if now, _ := os.ReadFile(p.file); !bytes.Equal(cloud, now) {
			t.Fatalf("%s: the cloud copy changed", name)
		}
	}
	edit := func(p *syncPair, change func([]byte) []byte) {
		content, _ := os.ReadFile(p.file)
		p.must(os.WriteFile(p.file, change(content), 0o600))
	}
	refuse("half downloaded", func(p *syncPair) { edit(p, func(c []byte) []byte { return c[:900] }) }, "not completely")
	refuse("truncated", func(p *syncPair) { edit(p, func(c []byte) []byte { return c[:len(c)-5000] }) }, "")
	refuse("something else", func(p *syncPair) { edit(p, func(c []byte) []byte { return bytes.Repeat([]byte("x"), 5000) }) }, "not an Enpass")
	refuse("other password", func(p *syncPair) { edit(p, func(c []byte) []byte { c[syncHeaderLength]++; return c }) }, "master password")
	refuse("newer Enpass", func(p *syncPair) {
		edit(p, func(c []byte) []byte { return bytes.Replace(c, []byte(`"version": 6`), []byte(`"version": 7`), 1) })
	}, "another version")
	refuse("other vault", func(p *syncPair) {
		_, err := p.a.db.Exec("INSERT OR REPLACE INTO Identity (ID, Version, Sync_UUID) VALUES (1, 6, 'someone-else')")
		p.must(err)
	}, "another vault")
	refuse("other structure", func(p *syncPair) {
		_, err := p.a.db.Exec("ALTER TABLE item ADD COLUMN novel TEXT")
		p.must(err)
	}, "different structure")
	refuse("different keys", func(p *syncPair) {
		_, err := p.a.db.Exec("UPDATE item SET key = randomblob(44)")
		p.must(err)
	}, "different key")
	refuse("no backup folder", func(p *syncPair) { p.backups = "" }, "backup")
}

func TestSyncAsksBeforeRemovingMany(t *testing.T) {
	p := newSyncPair(t)
	for i := 0; i < 7; i++ {
		addLogin(t, p.a, "E", "x")
	}
	p.settle()
	_, err := p.b.db.Exec("UPDATE item SET trashed = 1, meta_updated_at = 4000000000, updated_at = 4000000000")
	p.must(err)
	before, _ := os.ReadFile(p.file)
	if r := p.sync(p.b, SyncOptions{}); !r.NeedsConfirmation || r.RemovedThere != 8 {
		t.Fatalf("%+v", r)
	}
	if after, _ := os.ReadFile(p.file); !bytes.Equal(before, after) {
		t.Fatal("written without confirmation")
	}
	if r := p.sync(p.b, SyncOptions{Confirmed: true}); r.NeedsConfirmation {
		t.Fatalf("%+v", r)
	}
	if r := p.sync(p.a, SyncOptions{Preview: true}); r.RemovedHere != 8 {
		t.Fatalf("%+v", r)
	}
}

func TestSyncLeavesAttachmentFilesAlone(t *testing.T) {
	p := newSyncPair(t)
	_, err := p.a.db.Exec("INSERT INTO attachment (uuid, item_uuid, name, updated_at, deleted, internal) VALUES ('f', 'x', 'scan.pdf', 5, 0, 0)")
	p.must(err)
	if r := p.sync(p.a, SyncOptions{}); r.Attachments != 1 || r.Outgoing != 0 {
		t.Fatalf("%+v", r)
	}
}
