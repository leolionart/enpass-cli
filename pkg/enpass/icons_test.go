package enpass

import (
	"bytes"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"os"
	"testing"
)

func testPicture(t *testing.T, shade uint8) []byte {
	t.Helper()
	picture := image.NewGray(image.Rect(0, 0, 8, 8))
	picture.SetGray(1, 1, color.Gray{Y: shade})
	var out bytes.Buffer
	if err := png.Encode(&out, picture); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

func iconOf(t *testing.T, v *Vault, item string) (icon, picture string, kind int) {
	t.Helper()
	var reference struct {
		UUID string
		Type int
	}
	if err := v.db.QueryRow("SELECT icon FROM item WHERE uuid = ?", item).Scan(&icon); err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal([]byte(icon), &reference); err != nil {
		t.Fatal(err)
	}
	return icon, reference.UUID, reference.Type
}

func TestSetIcons(t *testing.T) {
	v, backups := openCopy(t, false), t.TempDir()
	first := only(t, v).UUID
	second, err := v.SaveItem(t.TempDir(), ItemEdit{Title: "Second"})
	if err != nil {
		t.Fatal(err)
	}
	password, _ := v.LoginPassword(first)
	red, blue := testPicture(t, 100), testPicture(t, 200)

	// without a picture made by Enpass its format is unknown
	if err := v.SetIcons(backups, []IconChange{{first, 0}}, [][]byte{red}); err != ErrNoIconSample {
		t.Fatalf("expected a refusal, got %v", err)
	}

	sample, err := v.SaveItem(t.TempDir(), ItemEdit{Title: "Sample", Icon: `{"fav":"","image":{"file":""},"type":7,"uuid":"s"}`})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := v.db.Exec("INSERT INTO custom_icon (uuid, data, updated_at, deleted, type, extra) VALUES ('s', ?, 5, 0, 3, '')", testPicture(t, 1)); err != nil {
		t.Fatal(err)
	}

	if err := v.SetIcons(backups, []IconChange{{first, 0}, {second, 0}, {sample, 1}}, [][]byte{red, blue}); err != nil {
		t.Fatal(err)
	}
	var count, kind int
	if err := v.db.QueryRow("SELECT count(*), min(type) FROM custom_icon").Scan(&count, &kind); err != nil || count != 3 || kind != 3 {
		t.Errorf("one row for each different picture, marked like the sample: %d %d %v", count, kind, err)
	}
	icon, id, reference := iconOf(t, v, first)
	if reference != 7 {
		t.Errorf("icon %s", icon)
	}
	if data, err := v.CustomIcon(id); err != nil || !bytes.Equal(data, red) {
		t.Errorf("the picture does not come back: %v", err)
	}
	if after, err := v.LoginPassword(first); err != nil || after != password {
		t.Error("the password changed")
	}
	if entries, _ := os.ReadDir(backups); len(entries) == 0 {
		t.Error("no backup")
	}

	// the same picture again is not stored twice, and a bad entry undoes everything
	if err := v.SetIcons(backups, []IconChange{{second, 0}}, [][]byte{blue}); err != nil {
		t.Fatal(err)
	}
	if err := v.SetIcons(backups, []IconChange{{first, 0}, {"nobody", 0}}, [][]byte{testPicture(t, 50)}); err == nil {
		t.Error("an unknown entry should fail")
	}
	_ = v.db.QueryRow("SELECT count(*) FROM custom_icon").Scan(&count)
	now, _, _ := iconOf(t, v, first)
	if count != 3 || now != icon {
		t.Errorf("%d pictures, icon %s", count, now)
	}
	for _, bad := range [][]byte{nil, []byte("<svg/>"), append(testPicture(t, 1), make([]byte, maxPictureSize)...)} {
		if v.SetIcons(backups, []IconChange{{first, 0}}, [][]byte{bad}) == nil {
			t.Error("not a picture, or too large")
		}
	}
	if v.SetIcons("", []IconChange{{first, 0}}, [][]byte{red}) == nil {
		t.Error("wrote without a backup folder")
	}
}

func TestIconsSync(t *testing.T) {
	p := newSyncPair(t)
	id := only(t, p.a).UUID
	if _, err := p.a.db.Exec(`UPDATE item SET icon = '{"fav":"","image":{"file":""},"type":7,"uuid":"s"}'`); err != nil {
		t.Fatal(err)
	}
	if _, err := p.a.db.Exec("INSERT INTO custom_icon (uuid, data, updated_at, deleted, type, extra) VALUES ('s', ?, 5, 0, 3, '')", testPicture(t, 1)); err != nil {
		t.Fatal(err)
	}
	picture := testPicture(t, 9)
	if err := p.a.SetIcons(p.backups, []IconChange{{id, 0}}, [][]byte{picture}); err != nil {
		t.Fatal(err)
	}
	p.settle()
	_, icon, _ := iconOf(t, p.b, id)
	if data, err := p.b.CustomIcon(icon); err != nil || !bytes.Equal(data, picture) {
		t.Errorf("the other device has no picture: %v", err)
	}
}
