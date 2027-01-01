package enpass

import (
	"bytes"
	"crypto/rand"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/pkg/errors"
)

// MergeItems puts what the entry `from` holds into the entry `into`, and moves `from` to the trash, unchanged, so that
// it can be brought back. Nothing in `into` is replaced: a value that differs is added beside it, named after its entry.
func (v *Vault) MergeItems(backupDir, into, from string) error {
	if into == from {
		return errors.New("two different entries are needed")
	}
	return v.write(backupDir, func(w writeConn) error {
		target, err := v.ItemDetail(into)
		if err != nil {
			return err
		}
		source, err := v.ItemDetail(from)
		if err != nil {
			return err
		}
		if target.Trashed || source.Trashed {
			return errors.New("an entry in the trash cannot be merged")
		}
		if v.tableExists("attachment") {
			var count int
			if err := w.scan("SELECT count(*) FROM attachment WHERE item_uuid = ? AND coalesce(deleted, 0) = 0", []interface{}{from}, &count); err != nil {
				return err
			}
			if count > 0 {
				return errors.Errorf("“%s” has attached files, which would be left behind", source.Title)
			}
		}

		// passkeys first: they may give the entry its key
		if err := v.copyPasskeys(w, target, source); err != nil {
			return err
		}
		fields, err := v.missingFields(target, source)
		if err != nil {
			return err
		}
		edit := ItemEdit{UUID: into, Revision: target.Revision, Title: target.Title, Note: target.Note, Category: target.Category,
			Favorite: target.Favorite || source.Favorite, Fields: fields, Folders: append(append([]string{}, target.Folders...), source.Folders...)}
		if note := strings.TrimSpace(source.Note); note != "" && !strings.Contains(target.Note, note) {
			edit.Note = strings.TrimSpace(target.Note + "\n\n" + note)
		}
		if err := applyEdit(w, edit, false); err != nil {
			return err
		}
		if err := checkFields(w, into, fields); err != nil {
			return err
		}
		now := time.Now().Unix()
		if err := w.exec("UPDATE item SET meta_updated_at = ?, updated_at = ? WHERE uuid = ?", now, now, into); err != nil {
			return err
		}
		return w.exec("UPDATE item SET trashed = 1, meta_updated_at = ?, updated_at = ? WHERE uuid = ?", now, now, from)
	})
}

// kinds of which an entry has one that counts, whatever it is called
var singleTypes = map[string]bool{"username": true, "email": true, "password": true, "totp": true}

// missingFields is what has to be added for target to hold every value of source.
func (v *Vault) missingFields(target, source *ItemDetail) ([]FieldEdit, error) {
	kindOf := func(field ItemField) string {
		if singleTypes[field.Type] {
			return field.Type
		}
		return field.Type + "\x00" + strings.ToLower(field.Label)
	}
	// the account is often the address, under either name
	valueOf := func(field ItemField, value string) string {
		switch field.Type {
		case "username", "email":
			return "account\x00" + strings.ToLower(value)
		case "url":
			return "url\x00" + strings.TrimRight(value, "/")
		}
		return kindOf(field) + "\x00" + value
	}
	held, taken, empty := map[string]bool{}, map[string]bool{}, map[string]ItemField{}
	for _, field := range target.Fields {
		if field.Type == "section" {
			continue
		}
		kind := kindOf(field)
		if !field.HasValue {
			if _, known := empty[kind]; !known {
				empty[kind] = field
			}
			continue
		}
		value, err := v.Reveal(target.UUID, field.UID)
		if err != nil {
			return nil, err
		}
		held[valueOf(field, value)], taken[kind] = true, true
	}
	edits := []FieldEdit{}
	for _, field := range source.Fields {
		if !field.HasValue || field.Type == "section" {
			continue
		}
		value, err := v.Reveal(source.UUID, field.UID)
		if err != nil {
			return nil, err
		}
		if held[valueOf(field, value)] {
			continue
		}
		kind := kindOf(field)
		edit := FieldEdit{Type: field.Type, Label: field.Label, Value: &value, Secret: field.Secret}
		if free, ok := empty[kind]; ok && !taken[kind] {
			edit.UID, edit.Label, edit.Secret = free.UID, free.Label, field.Secret || free.Secret
		} else if taken[kind] && field.Type != "url" {
			edit.Label = firstOf(field.Label, field.Type) + " (" + source.Title + ")"
		}
		held[valueOf(field, value)], taken[kind] = true, true
		edits = append(edits, edit)
	}
	return edits, nil
}

// checkFields reads back what was written, before the entry it came from leaves.
func checkFields(w writeConn, itemUUID string, wanted []FieldEdit) error {
	var key []byte
	if err := w.scan("SELECT key FROM item WHERE uuid = ?", []interface{}{itemUUID}, &key); err != nil {
		return err
	}
	values, err := queryStrings(w.conn, "SELECT coalesce(value, '') FROM itemfield WHERE deleted = 0 AND item_uuid = '"+strings.ReplaceAll(itemUUID, "'", "''")+"'")
	if err != nil {
		return err
	}
	stored := map[string]bool{}
	for _, value := range values {
		plain, _ := openValue(key, itemUUID, value)
		stored[plain] = true
	}
	for _, field := range wanted {
		if !stored[*field.Value] {
			return errors.Errorf("“%s” could not be read back, nothing was changed", firstOf(field.Label, field.Type))
		}
	}
	return nil
}

// copyPasskeys gives target its own copies, sealed with its key. Every other column stays as Enpass wrote it.
func (v *Vault) copyPasskeys(w writeConn, target, source *ItemDetail) error {
	if !source.HasPasskey {
		return nil
	}
	if !v.tableExists("passkeys") {
		return errors.Errorf("“%s” has a passkey stored in an unknown way", source.Title)
	}
	ids, err := queryStrings(w.conn, "SELECT uuid FROM passkeys WHERE coalesce(deleted, 0) = 0 AND coalesce(trashed, 0) = 0 AND item_uuid = '"+
		strings.ReplaceAll(source.UUID, "'", "''")+"'")
	if err != nil {
		return err
	}
	columns, err := queryStrings(w.conn, "SELECT name FROM pragma_table_info('passkeys')")
	if err != nil {
		return err
	}
	rest := []string{}
	for _, column := range columns {
		switch strings.ToLower(column) {
		case "id", "uuid", "item_uuid", "private_key", "updated_at":
		default:
			rest = append(rest, column)
		}
	}
	var sourceKey []byte
	if err := w.scan("SELECT key FROM item WHERE uuid = ?", []interface{}{source.UUID}, &sourceKey); err != nil {
		return err
	}
	targetKey, err := keyOf(w, target.UUID)
	if err != nil {
		return err
	}
	opener, openNonce, openAAD, err := itemCipher(sourceKey, source.UUID)
	if err != nil {
		return err
	}
	sealer, sealNonce, sealAAD, err := itemCipher(targetKey, target.UUID)
	if err != nil {
		return err
	}
	now := time.Now().Unix()
	for _, id := range ids {
		var there int
		if err := w.scan(`SELECT count(*) FROM passkeys WHERE item_uuid = ? AND coalesce(deleted, 0) = 0 AND coalesce(trashed, 0) = 0
			AND credential_id = (SELECT credential_id FROM passkeys WHERE uuid = ?)`, []interface{}{target.UUID, id}, &there); err != nil {
			return err
		}
		if there > 0 {
			continue
		}
		var sealed, written []byte
		if err := w.scan("SELECT CAST(private_key AS BLOB) FROM passkeys WHERE uuid = ?", []interface{}{id}, &sealed); err != nil {
			return err
		}
		plain, err := opener.Open(nil, openNonce, sealed, openAAD)
		if err != nil {
			return errors.New("could not decrypt the passkey, nothing was changed")
		}
		copied, names := uuid.New().String(), strings.Join(rest, ", ")
		if err := w.exec("INSERT INTO passkeys (uuid, item_uuid, private_key, updated_at, "+names+") SELECT ?, ?, ?, ?, "+names+" FROM passkeys WHERE uuid = ?",
			copied, target.UUID, sealer.Seal(nil, sealNonce, plain, sealAAD), now, id); err != nil {
			return errors.Wrap(err, "could not store the passkey")
		}
		if err := w.scan("SELECT private_key FROM passkeys WHERE uuid = ? AND item_uuid = ?", []interface{}{copied, target.UUID}, &written); err != nil {
			return err
		}
		if again, err := sealer.Open(nil, sealNonce, written, sealAAD); err != nil || !bytes.Equal(again, plain) {
			return errors.New("the passkey could not be read back, nothing was changed")
		}
	}
	return nil
}

// keyOf returns the key of an entry, which one that never had a secret only gets now.
func keyOf(w writeConn, itemUUID string) ([]byte, error) {
	var key []byte
	if err := w.scan("SELECT key FROM item WHERE uuid = ? AND deleted = 0 AND coalesce(trashed, 0) = 0", []interface{}{itemUUID}, &key); err != nil {
		return nil, errors.Wrap(err, "no such entry")
	}
	if len(key) > 0 {
		return key, nil
	}
	key = make([]byte, itemKeyLength)
	if _, err := rand.Read(key); err != nil {
		return nil, err
	}
	return key, w.exec("UPDATE item SET key = ? WHERE uuid = ?", key, itemUUID)
}
