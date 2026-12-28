package enpass

import (
	"os"
	"reflect"
	"testing"
)

func TestChangeItemsAllOrNone(t *testing.T) {
	v, backups := openCopy(t, false), t.TempDir()
	first := only(t, v).UUID
	second, err := v.SaveItem(t.TempDir(), ItemEdit{Title: "Second"})
	if err != nil {
		t.Fatal(err)
	}
	yes, no := true, false
	count := func(condition string) (count int) {
		if err := v.db.QueryRow("SELECT count(*) FROM item WHERE deleted = 0 AND " + condition).Scan(&count); err != nil {
			t.Fatal(err)
		}
		return count
	}
	for _, wrong := range []BulkEdit{
		{Trashed: &yes}, {UUIDs: []string{first}}, {UUIDs: []string{first, "nobody"}, Trashed: &yes},
		{UUIDs: []string{first}, Trashed: &no}, {UUIDs: []string{first}, AddFolder: "nowhere"},
	} {
		if v.ChangeItems(backups, wrong) == nil {
			t.Errorf("should be refused: %+v", wrong)
		}
	}
	if count("trashed = 1") != 0 {
		t.Error("a failed list must change nothing")
	}

	work, _ := v.AddFolder(backups, "Work")
	home, _ := v.AddFolder(backups, "Home")
	both := []string{first, second}
	fresh := t.TempDir()
	if err := v.ChangeItems(fresh, BulkEdit{UUIDs: both, Favorite: &yes, AddFolder: work}); err != nil {
		t.Fatal(err)
	}
	if files, _ := os.ReadDir(fresh); count("favorite = 1") != 2 || len(files) != 1 {
		t.Errorf("%d favorites with %d backups", count("favorite = 1"), len(files))
	}
	if err := v.ChangeItems(backups, BulkEdit{UUIDs: both, AddFolder: home}); err != nil {
		t.Fatal(err)
	}
	items, _ := v.ListItems()
	for _, item := range items {
		if len(item.Folders) < 2 {
			t.Errorf("a folder was lost: %v", item.Folders)
		}
	}

	if err := v.ChangeItems(backups, BulkEdit{UUIDs: both, Trashed: &yes}); err != nil || count("trashed = 1") != 2 {
		t.Errorf("not trashed: %v", err)
	}
	if v.ChangeItems(backups, BulkEdit{UUIDs: both, Favorite: &no}) == nil {
		t.Error("entries in the trash are left alone")
	}
	if err := v.ChangeItems(backups, BulkEdit{UUIDs: both, Trashed: &no}); err != nil || count("trashed = 0") != 2 {
		t.Errorf("must be restorable: %v", err)
	}
}

func TestSaveItemChangesTheIcon(t *testing.T) {
	v := openCopy(t, false)
	item := only(t, v)
	edit := ItemEdit{UUID: item.UUID, Title: item.Title, Category: item.Category, Favorite: item.Favorite}
	save := func(change func(*ItemEdit)) error {
		detail, err := v.ItemDetail(item.UUID)
		if err != nil {
			t.Fatal(err)
		}
		next := edit
		next.Note, next.Revision = detail.Note, detail.Item.Revision
		change(&next)
		_, err = v.SaveItem(t.TempDir(), next)
		return err
	}
	chosen := `{"fav":"","image":{"file":"misc/bank"},"type":4,"uuid":""}`
	if err := save(func(e *ItemEdit) { e.Icon = chosen }); err != nil {
		t.Fatal(err)
	}
	// callers that do not know the icon leave it
	if err := save(func(e *ItemEdit) { e.Note = "x" }); err != nil {
		t.Fatal(err)
	}
	if icon, _, _ := iconOf(t, v, item.UUID); icon != chosen {
		t.Errorf("unexpected icon %s", icon)
	}
	if save(func(e *ItemEdit) { e.Icon = "{" }) == nil {
		t.Error("a broken icon must be refused")
	}
	if err := save(func(e *ItemEdit) { e.Picture = testPicture(t, 9) }); err == nil {
		t.Error("without a sample the format is unknown")
	}
	if _, err := v.SaveItem(t.TempDir(), ItemEdit{Title: "Sample", Icon: `{"fav":"","image":{"file":""},"type":2,"uuid":"s"}`}); err != nil {
		t.Fatal(err)
	}
	if _, err := v.db.Exec("INSERT INTO custom_icon (uuid, data, updated_at, deleted, type, extra) VALUES ('s', ?, 5, 0, 3, '')", testPicture(t, 1)); err != nil {
		t.Fatal(err)
	}
	if err := save(func(e *ItemEdit) { e.Picture = testPicture(t, 9) }); err != nil {
		t.Fatal(err)
	}
	_, picture, kind := iconOf(t, v, item.UUID)
	if data, err := v.CustomIcon(picture); err != nil || kind != 2 || !reflect.DeepEqual(data, testPicture(t, 9)) {
		t.Errorf("picture not stored: %v", err)
	}
	created, err := v.SaveItem(t.TempDir(), ItemEdit{Title: "New", Picture: testPicture(t, 9)})
	if err != nil {
		t.Fatal(err)
	}
	if _, same, _ := iconOf(t, v, created); same != picture {
		t.Error("the same picture is stored once")
	}
}
