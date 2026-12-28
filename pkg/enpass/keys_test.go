package enpass

import (
	"os"
	"testing"
)

func TestMergeKeys(t *testing.T) {
	v, backups := openCopy(t, false), t.TempDir()
	text := func(s string) *string { return &s }
	add := func(title, value string, more ...FieldEdit) string {
		id, err := v.SaveItem(t.TempDir(), ItemEdit{Title: title, Category: "password", Note: "for scripts",
			Fields: append([]FieldEdit{{Type: "password", Value: &value}, {Type: "username", Value: text(title[len("google/"):])}}, more...)})
		if err != nil {
			t.Fatal(err)
		}
		return id
	}
	id := add("google/client-id", "one", FieldEdit{Type: "url", Value: text("https://g.example")})
	secret := add("google/client-secret", "two", FieldEdit{Type: "url", Value: text("https://g.example")})
	extra := add("google/refresh", "three", FieldEdit{Type: "text", Label: "scope", Value: text("mail")})
	other := add("other1/refresh", "four")
	personal := add("google/password", "five")

	live := func() (titles map[string]Item) {
		titles = map[string]Item{}
		items, err := v.ListItems()
		if err != nil {
			t.Fatal(err)
		}
		for _, item := range items {
			if !item.Trashed {
				titles[item.Title] = item
			}
		}
		return titles
	}
	before := len(live())
	for _, wrong := range [][]KeySet{
		nil, {{Title: "google", UUIDs: []string{id}}}, {{Title: "google", UUIDs: []string{id, id}}}, {{Title: "google", UUIDs: []string{id, "nobody"}}},
		{{Title: "google", UUIDs: []string{id, extra}}}, {{Title: "google", UUIDs: []string{id, other}}}, {{Title: "google", UUIDs: []string{id, personal}}},
		{{Title: "My Google", UUIDs: []string{id, secret}}},
		{{Title: "google", UUIDs: []string{id, secret}}, {Title: "google", UUIDs: []string{id, secret}}},
	} {
		if _, err := v.MergeKeys(backups, wrong); err == nil {
			t.Errorf("should be refused: %+v", wrong)
		}
	}
	if len(live()) != before {
		t.Fatal("a refused merge must change nothing")
	}

	fresh := t.TempDir()
	created, err := v.MergeKeys(fresh, []KeySet{{Title: "google", UUIDs: []string{id, secret}}})
	if err != nil {
		t.Fatal(err)
	}
	if files, _ := os.ReadDir(fresh); len(files) != 1 {
		t.Errorf("%d backups", len(files))
	}
	now := live()
	set := now["google"]
	if len(now) != before-1 || set.UUID != created[0] || len(set.KeyFields) != 2 || len(set.URLs) != 1 {
		t.Fatalf("unexpected set: %+v", set)
	}
	if detail, _ := v.ItemDetail(set.UUID); detail.Note != "for scripts" {
		t.Errorf("note: %q", detail.Note)
	}
	cards, err := v.KeyCards()
	if err != nil || len(cards) != 2 {
		t.Fatalf("%d cards, %v", len(cards), err)
	}
	for index, want := range []struct{ title, value string }{{"google/client-id", "one"}, {"google/client-secret", "two"}} {
		if value, err := cards[index].Decrypt(); err != nil || cards[index].Title != want.title || value != want.value {
			t.Errorf("%s: %v", cards[index].Title, err)
		}
	}
	// the old entries can come back
	yes := false
	if err := v.ChangeItems(backups, BulkEdit{UUIDs: []string{id, secret}, Trashed: &yes}); err != nil {
		t.Error(err)
	}
}

func TestMergeKeysKeepsAccounts(t *testing.T) {
	v, backups := openCopy(t, false), t.TempDir()
	add := func(title, login string) string {
		value := "value of " + title
		id, err := v.SaveItem(t.TempDir(), ItemEdit{Title: title, Category: "password",
			Fields: []FieldEdit{{Type: "password", Value: &value}, {Type: "username", Value: &login}}})
		if err != nil {
			t.Fatal(err)
		}
		return id
	}
	token, url, other, plain := add("erp/api-token", "admin"), add("erp/base-url", "admin"), add("erp/organization", "someone"), add("erp/lan-url", "lan-url")
	created, err := v.MergeKeys(backups, []KeySet{{Title: "erp", UUIDs: []string{token, plain, url, other}}})
	if err != nil {
		t.Fatal(err)
	}
	detail, err := v.ItemDetail(created[0])
	if err != nil || detail.Login != "admin" || len(detail.KeyFields) != 4 || detail.Note != "organization: someone" {
		t.Errorf("login %q, %d keys, note %q, %v", detail.Login, len(detail.KeyFields), detail.Note, err)
	}
}

func TestPersonalEntriesAreNoKeySets(t *testing.T) {
	for _, c := range []struct {
		title, category, label, kind string
		want                         bool
	}{
		{"google", "password", "client-id", "password", true}, {"cloudflare.r2", "password", "access-key-id", "text", true},
		{"google", "login", "client-id", "password", false}, {"Google", "password", "client-id", "password", false},
		{"google", "password", "Password", "password", false}, {"google", "password", "password", "password", false},
		{"google", "password", "", "password", false}, {"google", "password", "seed", "totp", false}, {"my wifi", "password", "key", "password", false},
	} {
		if got := isKeySet(c.title, c.category) && isKeyField(c.label, c.kind); got != c.want {
			t.Errorf("%+v: %t", c, got)
		}
	}
}
