package enpass

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/json"
	"fmt"
	"io"
	"math/big"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/pkg/errors"
)

// The writer changes only what it is told to, field by field, keeps the key an
// entry already has (every value and every old value depends on it), leaves
// tombstones instead of removing rows, and copies the vault before touching it.

const backupsKept = 30

// FieldEdit changes one field. A nil Value keeps the stored one.
type FieldEdit struct {
	UID     int64   `json:"uid"`
	Type    string  `json:"type"`
	Label   string  `json:"label"`
	Value   *string `json:"value,omitempty"`
	Secret  bool    `json:"secret"`
	Deleted bool    `json:"deleted"`
}

// ItemEdit creates (empty UUID) or changes an entry. Fields that are not listed
// stay as they are; a nil Folders leaves folder membership alone.
type ItemEdit struct {
	UUID     string      `json:"uuid"`
	Revision int64       `json:"revision"`
	Title    string      `json:"title"`
	Note     string      `json:"note"`
	Category string      `json:"category"`
	Template string      `json:"template"`
	Icon     string      `json:"icon"`
	Favorite bool        `json:"favorite"`
	Fields   []FieldEdit `json:"fields"`
	Folders  []string    `json:"folders"`
	// Picture is a PNG or JPEG the entry gets as its own icon, in place of Icon.
	Picture []byte `json:"picture"`
}

type writeConn struct {
	conn *sql.Conn
}

func (w writeConn) exec(query string, args ...interface{}) error {
	_, err := w.conn.ExecContext(context.Background(), query, args...)
	return err
}

func (w writeConn) scan(query string, args []interface{}, into ...interface{}) error {
	return w.conn.QueryRowContext(context.Background(), query, args...).Scan(into...)
}

// write holds the database write lock while it backs the vault up and applies
// the change, so the copy is exactly the state being changed.
func (v *Vault) write(backupDir string, change func(writeConn) error) (err error) {
	if v.db == nil || v.ReadOnly {
		return errors.New("vault is not open for writing")
	}
	if backupDir == "" {
		return errors.New("refusing to write without a backup folder")
	}
	conn, err := v.db.Conn(context.Background())
	if err != nil {
		return err
	}
	defer conn.Close()
	w := writeConn{conn}

	if err := w.exec("BEGIN IMMEDIATE"); err != nil {
		return errors.Wrap(err, "the vault is busy, try again")
	}
	defer func() {
		if err != nil {
			_ = w.exec("ROLLBACK")
		}
	}()
	if err = v.backup(backupDir); err != nil {
		return errors.Wrap(err, "could not back up the vault, nothing was changed")
	}
	since := time.Now().Unix()
	if err = change(w); err != nil {
		return err
	}
	if err = completeRows(w, since); err != nil {
		return err
	}
	return errors.Wrap(w.exec("COMMIT"), "could not save")
}

func (v *Vault) backup(directory string) error {
	if err := os.MkdirAll(directory, 0o700); err != nil {
		return err
	}
	// two writes can fall in the same millisecond: each still gets its own folder
	var target string
	for stamp := time.Now(); ; stamp = stamp.Add(time.Millisecond) {
		target = filepath.Join(directory, stamp.Format("20060102-150405.000"))
		err := os.Mkdir(target, 0o700)
		if err == nil {
			break
		}
		if !os.IsExist(err) {
			return err
		}
	}
	for _, source := range []string{v.databaseFilename, v.vaultInfoFilename} {
		if err := copyFile(source, filepath.Join(target, filepath.Base(source))); err != nil {
			return err
		}
	}

	entries, err := os.ReadDir(directory)
	if err != nil {
		return err
	}
	names := []string{}
	for _, entry := range entries {
		// only folders this function made are ever pruned
		if _, err := time.Parse("20060102-150405.000", entry.Name()); err == nil && entry.IsDir() {
			names = append(names, entry.Name())
		}
	}
	sort.Strings(names)
	for len(names) > backupsKept {
		if err := os.RemoveAll(filepath.Join(directory, names[0])); err != nil {
			return err
		}
		names = names[1:]
	}
	return nil
}

func copyFile(source, target string) error {
	in, err := os.Open(source)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.OpenFile(target, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		_ = out.Close()
		return err
	}
	if err := out.Sync(); err != nil {
		_ = out.Close()
		return err
	}
	return out.Close()
}

func subtitleOf(w writeConn, itemUUID string) string {
	var subtitle string
	_ = w.scan(`
		SELECT value FROM itemfield
		WHERE item_uuid = ? AND deleted = 0 AND type IN ('username', 'email') AND coalesce(value, '') != ''
		  AND coalesce(sensitive, 0) = 0
		ORDER BY CASE type WHEN 'username' THEN 0 ELSE 1 END, orde LIMIT 1
	`, []interface{}{itemUUID}, &subtitle)
	return subtitle
}

func newUUID() string { return uuid.New().String() }

// SaveItem applies an edit and returns the entry's uuid.
func (v *Vault) SaveItem(backupDir string, edit ItemEdit) (string, error) {
	edit.Title = strings.TrimSpace(edit.Title)
	if edit.Title == "" {
		return "", errors.New("title is required")
	}
	if len(edit.Picture) > 0 && !v.tableExists("custom_icon") {
		return "", errors.New("this vault cannot hold pictures")
	}
	creating := edit.UUID == ""
	if creating {
		edit.UUID = newUUID()
	}
	err := v.write(backupDir, func(w writeConn) error { return applyEdit(w, edit, creating) })
	return edit.UUID, err
}

func applyEdit(w writeConn, edit ItemEdit, creating bool) error {
	now := time.Now().Unix()
	var key []byte
	if creating {
		key = make([]byte, itemKeyLength)
		if _, err := rand.Read(key); err != nil {
			return err
		}
		category := firstOf(edit.Category, "login")
		icon := firstOf(edit.Icon, defaultLoginIcon)
		if err := w.exec(`
				INSERT INTO item (uuid, created_at, meta_updated_at, field_updated_at, title, subtitle, note, icon,
				                  favorite, trashed, deleted, category, template, last_used, key, updated_at)
				VALUES (?, ?, ?, ?, ?, '', ?, ?, ?, 0, 0, ?, ?, 0, ?, ?)`,
			edit.UUID, now, now, now, edit.Title, edit.Note, icon, flag(edit.Favorite), category,
			firstOf(edit.Template, category+".default"), key, now); err != nil {
			return errors.Wrap(err, "could not create entry")
		}
	} else {
		var revision, favorite int64
		var title, note, category, icon string
		if err := w.scan(`
				SELECT key, max(coalesce(updated_at, 0), coalesce(field_updated_at, 0), coalesce(meta_updated_at, 0)),
				       coalesce(title, ''), coalesce(note, ''), coalesce(category, ''), coalesce(favorite, 0), coalesce(icon, '')
				FROM item WHERE uuid = ? AND deleted = 0`, []interface{}{edit.UUID},
			&key, &revision, &title, &note, &category, &favorite, &icon); err != nil {
			return errors.Wrap(err, "no such entry")
		}
		if revision != edit.Revision {
			return errors.New("the entry changed since it was opened, reload it and try again")
		}
		edit.Category = firstOf(edit.Category, category)
		if title != edit.Title || note != edit.Note || category != edit.Category || favorite != flag(edit.Favorite) {
			if err := w.exec("UPDATE item SET title = ?, note = ?, category = ?, favorite = ?, meta_updated_at = ?, updated_at = ? WHERE uuid = ?",
				edit.Title, edit.Note, edit.Category, flag(edit.Favorite), now, now, edit.UUID); err != nil {
				return errors.Wrap(err, "could not update entry")
			}
		}
		if edit.Icon != "" && edit.Icon != icon && len(edit.Picture) == 0 {
			if !json.Valid([]byte(edit.Icon)) {
				return errors.New("malformed icon")
			}
			if err := w.exec("UPDATE item SET icon = ?, meta_updated_at = ?, updated_at = ? WHERE uuid = ?", edit.Icon, now, now, edit.UUID); err != nil {
				return errors.Wrap(err, "could not change the icon")
			}
		}
	}
	if len(edit.Picture) > 0 {
		if err := givePictures(w, []IconChange{{UUID: edit.UUID}}, [][]byte{edit.Picture}, now); err != nil {
			return err
		}
	}

	changed := false
	for _, field := range edit.Fields {
		fieldChanged, newKey, err := saveField(w, edit.UUID, key, field, now)
		if err != nil {
			return err
		}
		key = newKey
		changed = changed || fieldChanged
	}
	if changed {
		if err := w.exec("UPDATE item SET field_updated_at = ?, updated_at = ? WHERE uuid = ?", now, now, edit.UUID); err != nil {
			return err
		}
		if subtitle := subtitleOf(w, edit.UUID); subtitle != "" {
			if err := w.exec("UPDATE item SET subtitle = ? WHERE uuid = ?", subtitle, edit.UUID); err != nil {
				return err
			}
		}
	}

	if edit.Folders != nil {
		return saveFolders(w, edit.UUID, edit.Folders, now)
	}
	return nil
}

func saveField(w writeConn, itemUUID string, key []byte, edit FieldEdit, now int64) (bool, []byte, error) {
	var stored, history, label, kind string
	var sensitive, historical, valueUpdated int64
	exists := false
	if edit.UID != 0 {
		err := w.scan(`
			SELECT coalesce(value, ''), coalesce(history, ''), coalesce(label, ''), type, coalesce(sensitive, 0),
			       coalesce(historical, 0), coalesce(value_updated_at, 0)
			FROM itemfield WHERE item_uuid = ? AND item_field_uid = ? AND deleted = 0`,
			[]interface{}{itemUUID, edit.UID}, &stored, &history, &label, &kind, &sensitive, &historical, &valueUpdated)
		switch {
		case err == nil:
			exists = true
		case err != sql.ErrNoRows:
			return false, key, errors.Wrap(err, "could not read field")
		}
	}

	if edit.Deleted {
		if !exists {
			return false, key, nil
		}
		err := w.exec("UPDATE itemfield SET deleted = 1, value = '', hash = '', history = '', initial = '', updated_at = ? WHERE item_uuid = ? AND item_field_uid = ?",
			now, itemUUID, edit.UID)
		return true, key, errors.Wrap(err, "could not remove field")
	}

	if edit.Type == "" {
		return false, key, errors.New("field type is required")
	}
	old, wasEncrypted := openValue(key, itemUUID, stored)
	plain := old
	if edit.Value != nil {
		plain = *edit.Value
	}
	encrypt := wasEncrypted || edit.Type == "password"
	secret := flag(edit.Secret || edit.Type == "password")

	if exists && plain == old && edit.Label == label && edit.Type == kind && secret == sensitive && (wasEncrypted == encrypt || plain == "") {
		return false, key, nil
	}
	if encrypt && plain != "" && len(key) != itemKeyLength {
		// an entry that never had a secret has no key yet
		key = make([]byte, itemKeyLength)
		if _, err := rand.Read(key); err != nil {
			return false, key, err
		}
		if err := w.exec("UPDATE item SET key = ? WHERE uuid = ?", key, itemUUID); err != nil {
			return false, key, err
		}
	}

	value, initial := plain, ""
	if encrypt && plain != "" {
		sealed, err := sealValue(key, itemUUID, plain)
		if err != nil {
			return false, key, errors.Wrap(err, "could not encrypt")
		}
		value = sealed
		// Enpass keeps the first two characters next to the hash for its audit
		if runes := []rune(plain); len(runes) >= 2 {
			initial = string(runes[:2])
		}
	}

	valueChanged := !exists || plain != old
	if exists && plain != old && old != "" && historical != 0 && len(key) == itemKeyLength {
		entries := []historyEntry{}
		if history != "" {
			if err := json.Unmarshal([]byte(history), &entries); err != nil {
				return false, key, errors.Wrap(err, "could not read history, nothing was changed")
			}
		}
		sealed, err := sealValue(key, itemUUID, old)
		if err != nil {
			return false, key, err
		}
		entries = append(entries, historyEntry{Encrypted: true, UpdatedAt: valueUpdated, Value: sealed})
		encoded, err := json.Marshal(entries)
		if err != nil {
			return false, key, err
		}
		history = string(encoded)
	}
	if valueChanged {
		valueUpdated = now
	}

	if exists {
		err := w.exec(`
			UPDATE itemfield SET label = ?, type = ?, value = ?, sensitive = ?, history = ?, hash = ?, initial = ?,
			       updated_at = ?, value_updated_at = ?, pwned_check_time = CASE WHEN ? THEN 0 ELSE pwned_check_time END,
			       strength = CASE WHEN ? THEN -1 ELSE strength END
			WHERE item_uuid = ? AND item_field_uid = ?`,
			edit.Label, edit.Type, value, secret, history, sha1Hex(plain), initial, now, valueUpdated,
			flag(valueChanged), flag(valueChanged), itemUUID, edit.UID)
		return true, key, errors.Wrap(err, "could not update field")
	}

	uid := edit.UID
	if uid == 0 {
		var err error
		if uid, err = freeFieldUID(w, itemUUID); err != nil {
			return false, key, err
		}
	}
	err := w.exec(`
		INSERT INTO itemfield (item_uuid, item_field_uid, label, value, deleted, sensitive, historical, type, form_id,
		                       updated_at, value_updated_at, orde, wearable, history, initial, hash, strength,
		                       algo_version, expiry, excluded, pwned_check_time, extra)
		VALUES (?, ?, ?, ?, 0, ?, 1, ?, '', ?, ?,
		        (SELECT coalesce(max(orde), 0) + 1 FROM itemfield WHERE item_uuid = ?),
		        0, '', ?, ?, -1, 1, 0, 0, 0, '')`,
		itemUUID, uid, edit.Label, value, secret, edit.Type, now, now, itemUUID, initial, sha1Hex(plain))
	return true, key, errors.Wrap(err, "could not add field")
}

// freeFieldUID picks an unused id in the range Enpass gives to custom fields.
func freeFieldUID(w writeConn, itemUUID string) (int64, error) {
	for attempt := 0; attempt < 100; attempt++ {
		n, err := rand.Int(rand.Reader, big.NewInt(9000))
		if err != nil {
			return 0, err
		}
		uid := n.Int64() + 1000
		var count int
		if err := w.scan("SELECT count(*) FROM itemfield WHERE item_uuid = ? AND item_field_uid = ?",
			[]interface{}{itemUUID, uid}, &count); err != nil {
			return 0, err
		}
		if count == 0 {
			return uid, nil
		}
	}
	return 0, errors.New("no free field id")
}

func foldersOf(w writeConn, itemUUID string) ([]string, error) {
	rows, err := w.conn.QueryContext(context.Background(), "SELECT folder_uuid FROM folder_items WHERE item_uuid = ? AND deleted = 0", itemUUID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	current := []string{}
	for rows.Next() {
		var folder string
		if err := rows.Scan(&folder); err != nil {
			return nil, err
		}
		current = append(current, folder)
	}
	return current, rows.Err()
}

func saveFolders(w writeConn, itemUUID string, wanted []string, now int64) error {
	keep := map[string]bool{}
	for _, folder := range wanted {
		keep[folder] = true
	}
	current, err := foldersOf(w, itemUUID)
	if err != nil {
		return err
	}

	changed := false
	for _, folder := range current {
		if keep[folder] {
			delete(keep, folder)
			continue
		}
		changed = true
		if err := w.exec("UPDATE folder_items SET deleted = 1, updated_at = ? WHERE folder_uuid = ? AND item_uuid = ?", now, folder, itemUUID); err != nil {
			return err
		}
	}
	for folder := range keep {
		changed = true
		if err := w.exec("INSERT OR REPLACE INTO folder_items (folder_uuid, item_uuid, updated_at, deleted, extra) VALUES (?, ?, ?, 0, '')",
			folder, itemUUID, now); err != nil {
			return err
		}
	}
	if changed {
		return w.exec("UPDATE item SET meta_updated_at = ?, updated_at = ? WHERE uuid = ?", now, now, itemUUID)
	}
	return nil
}

// SetTrashed moves an entry to the trash or back.
func (v *Vault) SetTrashed(backupDir string, itemUUID string, trashed bool) error {
	return v.write(backupDir, func(w writeConn) error {
		if err := requireItem(w, itemUUID, ""); err != nil {
			return err
		}
		now := time.Now().Unix()
		return w.exec("UPDATE item SET trashed = ?, meta_updated_at = ?, updated_at = ? WHERE uuid = ?",
			flag(trashed), now, now, itemUUID)
	})
}

// BulkEdit is one change for several entries; nil and empty parts are left alone.
type BulkEdit struct {
	UUIDs    []string `json:"uuids"`
	Trashed  *bool    `json:"trashed"`
	Favorite *bool    `json:"favorite"`
	// AddFolder is the folder to put the entries in, besides those they are in.
	AddFolder string `json:"add_folder"`
}

// ChangeItems applies one change to several entries, all or none.
func (v *Vault) ChangeItems(backupDir string, edit BulkEdit) error {
	if len(edit.UUIDs) == 0 || (edit.Trashed == nil && edit.Favorite == nil && edit.AddFolder == "") {
		return errors.New("nothing to change")
	}
	return v.write(backupDir, func(w writeConn) error {
		now := time.Now().Unix()
		if edit.AddFolder != "" {
			var count int
			if err := w.scan("SELECT count(*) FROM folder WHERE uuid = ? AND deleted = 0", []interface{}{edit.AddFolder}, &count); err != nil {
				return err
			}
			if count != 1 {
				return errors.New("no such folder")
			}
		}
		for _, itemUUID := range edit.UUIDs {
			// only entries in the trash are taken out of it, and only the others are changed
			condition := " AND trashed = 0"
			if edit.Trashed != nil && !*edit.Trashed {
				condition = " AND trashed = 1"
			}
			if err := requireItem(w, itemUUID, condition); err != nil {
				return err
			}
			if edit.Trashed != nil {
				if err := w.exec("UPDATE item SET trashed = ?, meta_updated_at = ?, updated_at = ? WHERE uuid = ?",
					flag(*edit.Trashed), now, now, itemUUID); err != nil {
					return err
				}
			}
			if edit.Favorite != nil {
				if err := w.exec("UPDATE item SET favorite = ?, meta_updated_at = ?, updated_at = ? WHERE uuid = ? AND coalesce(favorite, 0) <> ?",
					flag(*edit.Favorite), now, now, itemUUID, flag(*edit.Favorite)); err != nil {
					return err
				}
			}
			if edit.AddFolder != "" {
				folders, err := foldersOf(w, itemUUID)
				if err != nil {
					return err
				}
				if err := saveFolders(w, itemUUID, append(folders, edit.AddFolder), now); err != nil {
					return err
				}
			}
		}
		return nil
	})
}

// PurgeItem permanently deletes a trashed entry. The rows stay as empty
// tombstones so that syncing does not bring the entry back.
func (v *Vault) PurgeItem(backupDir string, itemUUID string) error {
	return v.write(backupDir, func(w writeConn) error {
		if err := requireItem(w, itemUUID, " AND trashed = 1"); err != nil {
			return errors.Wrap(err, "only entries in the trash can be deleted")
		}
		now := time.Now().Unix()
		if err := w.exec("UPDATE itemfield SET deleted = 1, value = '', hash = '', history = '', initial = '', updated_at = ? WHERE item_uuid = ?",
			now, itemUUID); err != nil {
			return err
		}
		if v.tableExists("passkeys") {
			if err := w.exec("UPDATE passkeys SET deleted = 1, updated_at = ? WHERE item_uuid = ?", now, itemUUID); err != nil {
				return err
			}
		}
		return w.exec("UPDATE item SET deleted = 1, subtitle = '', note = '', key = x'', meta_updated_at = ?, field_updated_at = ?, updated_at = ? WHERE uuid = ?",
			now, now, now, itemUUID)
	})
}

// AddFolder creates a folder, or returns the one with the same name.
func (v *Vault) AddFolder(backupDir string, title string) (string, error) {
	title = strings.TrimSpace(title)
	if title == "" {
		return "", errors.New("folder title is required")
	}
	id := uuid.New().String()
	err := v.write(backupDir, func(w writeConn) error {
		var existing string
		if w.scan("SELECT uuid FROM folder WHERE deleted = 0 AND lower(title) = lower(?)", []interface{}{title}, &existing) == nil {
			id = existing
			return nil
		}
		return w.exec("INSERT INTO folder (uuid, title, icon, updated_at, deleted, parent_uuid, extra) VALUES (?, ?, '1008', ?, 0, '', '')",
			id, title, time.Now().Unix())
	})
	return id, err
}

func requireItem(w writeConn, itemUUID string, condition string) error {
	var count int
	query := fmt.Sprintf("SELECT count(*) FROM item WHERE uuid = ? AND deleted = 0%s", condition)
	if err := w.scan(query, []interface{}{itemUUID}, &count); err != nil {
		return err
	}
	if count != 1 {
		return errors.New("no such entry")
	}
	return nil
}

func firstOf(values ...string) string {
	for _, value := range values {
		if value != "" {
			return value
		}
	}
	return ""
}

func flag(on bool) int64 {
	if on {
		return 1
	}
	return 0
}
