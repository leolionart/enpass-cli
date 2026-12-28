package enpass

import (
	"os"
	"testing"
)

func TestRenameItemsAllOrNone(t *testing.T) {
	v, backups := openCopy(t, false), t.TempDir()
	first := only(t, v)
	before, err := v.LoginPassword(first.UUID)
	if err != nil {
		t.Fatal(err)
	}
	second, err := v.SaveItem(t.TempDir(), ItemEdit{Title: "Second"})
	if err != nil {
		t.Fatal(err)
	}
	titles := func() map[string]string {
		found := map[string]string{}
		items, err := v.ListItems()
		if err != nil {
			t.Fatal(err)
		}
		for _, item := range items {
			found[item.UUID] = item.Title
		}
		return found
	}
	for _, wrong := range [][]Rename{nil, {{first.UUID, "a.b/key"}, {"nobody", "c.d/key"}}, {{first.UUID, "a.b/key"}, {second, " "}}} {
		if v.RenameItems(backups, wrong) == nil {
			t.Errorf("should be refused: %+v", wrong)
		}
	}
	if titles()[first.UUID] != first.Title {
		t.Error("a failed list must change nothing")
	}
	fresh := t.TempDir()
	if err := v.RenameItems(fresh, []Rename{{first.UUID, "a.b/key"}, {second, "c.d/key"}}); err != nil {
		t.Fatal(err)
	}
	now := titles()
	if files, _ := os.ReadDir(fresh); now[first.UUID] != "a.b/key" || now[second] != "c.d/key" || len(files) != 1 {
		t.Errorf("%v with %d backups", now, len(files))
	}
	if after, err := v.LoginPassword(first.UUID); err != nil || after != before {
		t.Errorf("the value changed: %v", err)
	}
}
