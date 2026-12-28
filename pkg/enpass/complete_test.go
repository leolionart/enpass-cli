package enpass

import (
	"os"
	"strings"
	"testing"
	"time"
)

// noNulls fails when Enpass would read a NULL in a row this program wrote.
func noNulls(t *testing.T, v *Vault, since int64) {
	t.Helper()
	for table, columns := range textColumns {
		for _, column := range columns {
			var count int
			if err := v.db.QueryRow("SELECT count(*) FROM "+table+" WHERE "+column+" IS NULL AND updated_at >= ?", since).Scan(&count); err != nil {
				t.Fatal(err)
			}
			if count > 0 {
				t.Errorf("%d rows of %s have no %s", count, table, column)
			}
		}
	}
}

// As in a real vault: the picture made by Enpass has a NULL that Enpass itself never reads again.
func withNullSample(t *testing.T, v *Vault) string {
	t.Helper()
	id := only(t, v).UUID
	if _, err := v.db.Exec(`UPDATE item SET note = NULL, updated_at = 1780000000, meta_updated_at = 1780000000, icon = '{"fav":"","image":{"file":""},"type":2,"uuid":"s"}'`); err != nil {
		t.Fatal(err)
	}
	if _, err := v.db.Exec("INSERT INTO custom_icon (uuid, data, updated_at, deleted, type, extra) VALUES ('s', ?, 5, 0, 1, NULL)", testPicture(t, 1)); err != nil {
		t.Fatal(err)
	}
	return id
}

func TestWrittenRowsHaveNoNull(t *testing.T) {
	start := time.Now().Unix()
	v, backups := openCopy(t, false), t.TempDir()
	id := withNullSample(t, v)
	if err := v.SetIcons(backups, []IconChange{{id, 0}}, [][]byte{testPicture(t, 7)}); err != nil {
		t.Fatal(err)
	}
	if _, err := v.SaveItem(backups, ItemEdit{Title: "New", Picture: testPicture(t, 8)}); err != nil {
		t.Fatal(err)
	}
	if _, err := v.AddFolder(backups, "Folder"); err != nil {
		t.Fatal(err)
	}
	if err := v.SetTrashed(backups, id, true); err != nil {
		t.Fatal(err)
	}
	noNulls(t, v, start)
	var untouched int
	if err := v.db.QueryRow("SELECT count(*) FROM custom_icon WHERE uuid = 's' AND extra IS NULL AND updated_at = 5").Scan(&untouched); err != nil || untouched != 1 {
		t.Errorf("a row nobody changed was rewritten: %v", err)
	}
}

func TestRepairPictures(t *testing.T) {
	p := newSyncPair(t)
	withNullSample(t, p.a)
	// what 0.6.0 wrote
	if _, err := p.a.db.Exec("INSERT INTO custom_icon (uuid, data, updated_at, deleted, type, extra) VALUES ('bad', ?, 1790000000, 0, 1, NULL)", testPicture(t, 2)); err != nil {
		t.Fatal(err)
	}
	p.settle() // the broken row reaches the other side
	if _, err := p.a.RepairPictures(""); err == nil {
		t.Error("wrote without a backup folder")
	}
	backups := t.TempDir()
	if n, err := p.a.RepairPictures(backups); err != nil || n != 2 {
		t.Fatalf("%d %v", n, err)
	}
	if entries, _ := os.ReadDir(backups); len(entries) != 1 {
		t.Error("no backup")
	}
	var broken int
	if err := p.a.db.QueryRow("SELECT count(*) FROM custom_icon WHERE extra IS NULL").Scan(&broken); err != nil || broken != 0 {
		t.Errorf("%d pictures still broken: %v", broken, err)
	}
	if n, err := p.a.RepairPictures(backups); err != nil || n != 0 {
		t.Errorf("a second repair: %d %v", n, err)
	}
	if entries, _ := os.ReadDir(backups); len(entries) != 1 {
		t.Error("a backup for nothing")
	}
	p.settle()
	var left int
	if err := p.b.db.QueryRow("SELECT count(*) FROM custom_icon WHERE extra IS NULL").Scan(&left); err != nil || left != 0 {
		t.Errorf("%d broken pictures left on the other side: %v", left, err)
	}
	if data, err := p.a.CustomIcon("bad"); err != nil || len(data) == 0 || strings.HasPrefix(string(data), "X'") {
		t.Errorf("the picture itself changed: %v", err)
	}
}
