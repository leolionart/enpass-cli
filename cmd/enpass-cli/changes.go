package main

import (
	"github.com/leolionart/enpass-cli/pkg/enpass"
)

// The commands that change an entry write the way the app does: the entry keeps its key, so the change
// can be synced, and the vault is backed up first.

type entryChange struct {
	title, login, password, url, notes, category string
}

// saveEntry creates an entry (empty uuid) or changes the parts of one that are given.
func saveEntry(vault *enpass.Vault, uuid string, change entryChange) (string, error) {
	backups, err := backupFolder()
	if err != nil {
		return "", err
	}
	edit := enpass.ItemEdit{UUID: uuid, Title: change.title, Note: change.notes, Category: change.category}
	fields := []enpass.ItemField{}
	if uuid != "" {
		detail, err := vault.ItemDetail(uuid)
		if err != nil {
			return "", err
		}
		edit.Revision, edit.Favorite, fields = detail.Revision, detail.Favorite, detail.Fields
		if edit.Title == "" {
			edit.Title = detail.Title
		}
		if edit.Note == "" {
			edit.Note = detail.Note
		}
	}
	for _, wanted := range []struct {
		kind, label, value string
		secret             bool
	}{
		{"username", "Username", change.login, false},
		{"password", "Password", change.password, true},
		{"url", "Website", change.url, false},
	} {
		if wanted.value == "" {
			continue
		}
		value := wanted.value
		field := enpass.FieldEdit{Type: wanted.kind, Label: wanted.label, Value: &value, Secret: wanted.secret}
		for _, existing := range fields {
			// an entry made by Enpass often has an empty field of each kind first
			if existing.Type == wanted.kind && (field.UID == 0 || existing.HasValue) {
				field.UID, field.Label = existing.UID, existing.Label
				if existing.HasValue {
					break
				}
			}
		}
		edit.Fields = append(edit.Fields, field)
	}
	return vault.SaveItem(backups, edit)
}

func setTrashed(vault *enpass.Vault, uuid string, trashed bool) error {
	backups, err := backupFolder()
	if err != nil {
		return err
	}
	return vault.SetTrashed(backups, uuid, trashed)
}

// purgeEntry deletes an entry for good, from the trash or not.
func purgeEntry(vault *enpass.Vault, uuid string, trashed bool) error {
	backups, err := backupFolder()
	if err != nil {
		return err
	}
	if !trashed {
		if err := vault.SetTrashed(backups, uuid, true); err != nil {
			return err
		}
	}
	return vault.PurgeItem(backups, uuid)
}
