package enpass

import (
	"regexp"
	"strings"
	"time"

	"github.com/pkg/errors"
)

// Keys for scripts are asked for as "service/name". They are entries of that
// title, or fields called "name" of one entry called "service": a key set.

// KeyField is a field of a key set. It holds no value.
type KeyField struct {
	UID   int64  `json:"uid"`
	Label string `json:"label"`
}

// KeySet names the entries to put into one, titled "Title/name" each.
type KeySet struct {
	Title string   `json:"title"`
	UUIDs []string `json:"uuids"`
	// Picture is optional, a PNG or JPEG.
	Picture []byte `json:"picture"`
}

var (
	keySetTitle = regexp.MustCompile(`^[a-z0-9-]+(\.[a-z0-9-]+)*$`)
	keyLabel    = regexp.MustCompile(`^[a-z0-9]+([-_][a-z0-9]+)*$`)
	// what a person's own entry may hold is never taken for a script's key
	personalLabels = map[string]bool{"password": true, "pin": true, "username": true, "login": true, "email": true, "url": true,
		"website": true, "note": true, "notes": true, "phone": true}
	personalTypes = map[string]bool{"section": true, "totp": true, "pin": true}
)

func isKeySet(title, category string) bool {
	return category == "password" && keySetTitle.MatchString(title)
}

func isKeyField(label, kind string) bool {
	return keyLabel.MatchString(label) && !personalLabels[label] && !personalTypes[kind]
}

// KeyCards returns every key that is a field of a key set as an entry of its own, titled "service/name".
func (v *Vault) KeyCards() ([]Card, error) {
	items, err := v.ListItems()
	if err != nil {
		return nil, err
	}
	cards := []Card{}
	for _, item := range items {
		if item.Trashed {
			continue
		}
		for _, field := range item.KeyFields {
			value, err := v.Reveal(item.UUID, field.UID)
			if err != nil {
				return nil, err
			}
			cards = append(cards, Card{UUID: item.UUID, Title: item.Title + "/" + field.Label, Subtitle: field.Label, Label: field.Label,
				Type: "password", Category: item.Category, CreatedAt: item.CreatedAt, UpdatedAt: item.Revision, LastUsed: item.LastUsed,
				UsageCount: item.UsageCount, Sensitive: true, Icon: item.Icon, value: value, opened: true})
		}
	}
	return cards, nil
}

// MergeKeys puts entries titled "service/name" into one entry "service" with a
// field for each, and moves them to the trash, all or none. Anything that would
// be left behind is refused. Old values stay with the entries in the trash.
func (v *Vault) MergeKeys(backupDir string, sets []KeySet) ([]string, error) {
	if len(sets) == 0 {
		return nil, errors.New("nothing to change")
	}
	created := []string{}
	err := v.write(backupDir, func(w writeConn) error {
		items, err := v.ListItems()
		if err != nil {
			return err
		}
		taken, used := map[string]bool{}, map[string]bool{}
		for _, item := range items {
			taken[item.Title] = taken[item.Title] || !item.Trashed
		}
		for _, set := range sets {
			if !isKeySet(set.Title, "password") {
				return errors.Errorf("“%s” is no name for a set of keys", set.Title)
			}
			if taken[set.Title] {
				return errors.Errorf("an entry “%s” exists already", set.Title)
			}
			taken[set.Title] = true
			if len(set.UUIDs) < 2 {
				return errors.Errorf("“%s” needs two entries or more", set.Title)
			}
			id, err := v.mergeSet(w, set, used)
			if err != nil {
				return err
			}
			created = append(created, id)
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return created, nil
}

func (v *Vault) mergeSet(w writeConn, set KeySet, used map[string]bool) (string, error) {
	edit := ItemEdit{UUID: newUUID(), Title: set.Title, Category: "password", Picture: set.Picture, Folders: []string{}}
	urls, notes, labels, values := []FieldEdit{}, []string{}, map[string]bool{}, map[string]string{}
	account := ""
	seen := map[string]bool{}
	once := func(kind, value string) bool {
		first := !seen[kind+value]
		seen[kind+value] = true
		return first
	}
	for index, itemUUID := range set.UUIDs {
		detail, err := v.ItemDetail(itemUUID)
		if err != nil {
			return "", err
		}
		label := strings.TrimPrefix(detail.Title, set.Title+"/")
		if detail.Trashed || used[itemUUID] || labels[label] || label == detail.Title || !isKeyField(label, "password") {
			return "", errors.Errorf("“%s” cannot be part of “%s”", detail.Title, set.Title)
		}
		used[itemUUID], labels[label] = true, true
		attachments := 0
		if v.tableExists("attachment") {
			if err := w.scan("SELECT count(*) FROM attachment WHERE item_uuid = ? AND coalesce(deleted, 0) = 0", []interface{}{itemUUID}, &attachments); err != nil {
				return "", err
			}
		}
		if detail.HasPasskey || attachments > 0 {
			return "", errors.Errorf("“%s” has a passkey or a file, which would be left behind", detail.Title)
		}
		for _, field := range detail.Fields {
			if !field.HasValue || field.Type == "section" {
				continue
			}
			value, err := v.Reveal(itemUUID, field.UID)
			if err != nil {
				return "", err
			}
			switch {
			case field.Type == "password" && values[label] == "":
				values[label] = value
				edit.Fields = append(edit.Fields, FieldEdit{Type: "password", Label: label, Value: &value, Secret: true})
			case field.Type == "url":
				if once("url", value) {
					urls = append(urls, FieldEdit{Type: "url", Value: &value})
				}
			case field.Type == "username" && value == label:
			case field.Type == "username" && (index == 0 || account == value):
				account = value
			case field.Type == "username":
				// an entry has one account, another one is kept in the note
				notes = append(notes, label+": "+value)
			default:
				return "", errors.Errorf("“%s” has another field, “%s”, which would be left behind", detail.Title, firstOf(field.Label, field.Type))
			}
		}
		if values[label] == "" {
			return "", errors.Errorf("“%s” holds no value", detail.Title)
		}
		if note := strings.TrimSpace(detail.Note); note != "" && once("note", note) {
			notes = append(notes, note)
		}
		for _, folder := range detail.Folders {
			if once("folder", folder) {
				edit.Folders = append(edit.Folders, folder)
			}
		}
		edit.Favorite = edit.Favorite || detail.Favorite
		if edit.Icon == "" {
			edit.Icon = detail.Icon
		}
	}
	if account != "" {
		edit.Fields = append(edit.Fields, FieldEdit{Type: "username", Value: &account})
	}
	edit.Fields, edit.Note = append(edit.Fields, urls...), strings.Join(notes, "\n\n")
	if err := applyEdit(w, edit, true); err != nil {
		return "", err
	}
	// what was written is read back before anything leaves
	var key []byte
	if err := w.scan("SELECT key FROM item WHERE uuid = ?", []interface{}{edit.UUID}, &key); err != nil {
		return "", err
	}
	for label, value := range values {
		var stored string
		if err := w.scan("SELECT value FROM itemfield WHERE item_uuid = ? AND label = ? AND deleted = 0", []interface{}{edit.UUID, label}, &stored); err != nil {
			return "", err
		}
		if plain, sealed := openValue(key, edit.UUID, stored); !sealed || plain != value {
			return "", errors.Errorf("“%s/%s” could not be read back, nothing was changed", set.Title, label)
		}
	}
	now := time.Now().Unix()
	for _, itemUUID := range set.UUIDs {
		if err := w.exec("UPDATE item SET trashed = 1, meta_updated_at = ?, updated_at = ? WHERE uuid = ?", now, now, itemUUID); err != nil {
			return "", err
		}
	}
	return edit.UUID, nil
}
