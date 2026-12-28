package enpass

import (
	"crypto/aes"
	"crypto/cipher"
	"encoding/hex"
	"encoding/json"
	"strings"
	"time"

	"github.com/pkg/errors"
)

// itemKeyLength is the 32-byte AES key followed by the 12-byte GCM nonce
const itemKeyLength = 44

// Item describes an entry without any secret in it.
type Item struct {
	UUID        string   `json:"uuid"`
	Title       string   `json:"title"`
	Login       string   `json:"login"`
	Category    string   `json:"category"`
	Template    string   `json:"template"`
	Icon        string   `json:"icon"`
	Favorite    bool     `json:"favorite"`
	Trashed     bool     `json:"trashed"`
	Revision    int64    `json:"revision"`
	CreatedAt   int64    `json:"created_at"`
	UsageCount  int64    `json:"usage_count"`
	LastUsed    int64    `json:"last_used"`
	URLs        []string `json:"urls"`
	Folders     []string `json:"folders"`
	HasPassword bool     `json:"has_password"`
	HasTOTP     bool     `json:"has_totp"`
	HasPasskey  bool     `json:"has_passkey"`
	Reused      bool     `json:"reused"`
	// Keywords is the other plain text worth searching: note, folder names and
	// fields that are not secret.
	Keywords string `json:"keywords"`
	// KeyFields are the script keys in it, when it is a key set.
	KeyFields []KeyField `json:"key_fields,omitempty"`
}

// ItemField is one field of an entry. Value is left out for secrets.
type ItemField struct {
	UID          int64  `json:"uid"`
	Type         string `json:"type"`
	Label        string `json:"label"`
	Value        string `json:"value"`
	Secret       bool   `json:"secret"`
	HasValue     bool   `json:"has_value"`
	Order        int64  `json:"order"`
	HistoryCount int    `json:"history_count"`
}

// ItemDetail is everything needed to show or edit one entry.
type ItemDetail struct {
	Item
	Note     string      `json:"note"`
	Fields   []ItemField `json:"fields"`
	Passkeys []Passkey   `json:"passkeys"`
}

// OldValue is a previous value of a field.
type OldValue struct {
	UpdatedAt int64  `json:"updated_at"`
	Value     string `json:"value"`
}

type historyEntry struct {
	Encrypted bool   `json:"encrypted"`
	UpdatedAt int64  `json:"updated_at"`
	Value     string `json:"value"`
}

var secretTypes = map[string]bool{"password": true, "totp": true, "pin": true, "ccCvc": true, "ccPin": true, "ccTxnpassword": true}

func itemCipher(itemKey []byte, uuid string) (cipher.AEAD, []byte, []byte, error) {
	if len(itemKey) != itemKeyLength {
		return nil, nil, nil, errors.New("unexpected item key length")
	}
	aad, err := hex.DecodeString(strings.ReplaceAll(uuid, "-", ""))
	if err != nil {
		return nil, nil, nil, errors.Wrap(err, "could not decode item uuid")
	}
	block, err := aes.NewCipher(itemKey[:32])
	if err != nil {
		return nil, nil, nil, err
	}
	gcm, err := cipher.NewGCM(block)
	return gcm, itemKey[32:], aad, err
}

// openValue decrypts a stored value if it is encrypted with the item key. GCM
// authenticates, so plain text is never mistaken for a ciphertext.
func openValue(itemKey []byte, uuid string, stored string) (string, bool) {
	data, err := hex.DecodeString(stored)
	if err != nil || len(data) < 16 {
		return stored, false
	}
	gcm, nonce, aad, err := itemCipher(itemKey, uuid)
	if err != nil {
		return stored, false
	}
	plain, err := gcm.Open(nil, nonce, data, aad)
	if err != nil {
		return stored, false
	}
	return string(plain), true
}

// sealValue encrypts with the key every value of an entry shares, as Enpass does.
func sealValue(itemKey []byte, uuid string, plain string) (string, error) {
	gcm, nonce, aad, err := itemCipher(itemKey, uuid)
	if err != nil {
		return "", err
	}
	return hex.EncodeToString(gcm.Seal(nil, nonce, []byte(plain), aad)), nil
}

// ListItems returns every entry that is not deleted, trashed ones included.
func (v *Vault) ListItems() ([]Item, error) {
	return v.listItems("")
}

func (v *Vault) listItems(only string) ([]Item, error) {
	if v.db == nil {
		return nil, errors.New("vault is not initialized")
	}

	type fieldFacts struct {
		urls        []string
		hasPassword bool
		hasTOTP     bool
		hashes      []string
		words       []string
		username    string
		email       string
		keys        []KeyField
	}
	facts := map[string]*fieldFacts{}
	rows, err := v.db.Query(`
		SELECT item_uuid, type, coalesce(value, ''), coalesce(hash, ''), coalesce(sensitive, 0),
		       item_field_uid, coalesce(label, '') FROM itemfield
		WHERE deleted = 0 AND coalesce(value, '') != '' AND (? = '' OR item_uuid = ?)
		ORDER BY orde
	`, only, only)
	if err != nil {
		return nil, errors.Wrap(err, "could not read fields")
	}
	defer rows.Close()
	for rows.Next() {
		var uuid, kind, value, digest, label string
		var sensitive, uid int64
		if err := rows.Scan(&uuid, &kind, &value, &digest, &sensitive, &uid, &label); err != nil {
			return nil, errors.Wrap(err, "could not read field")
		}
		f := facts[uuid]
		if f == nil {
			f = &fieldFacts{}
			facts[uuid] = f
		}
		if sensitive == 0 && !secretTypes[kind] && kind != "url" && kind != "section" {
			f.words = append(f.words, value)
		}
		if isKeyField(label, kind) {
			f.keys = append(f.keys, KeyField{UID: uid, Label: label})
		}
		switch kind {
		case "username":
			if sensitive == 0 && f.username == "" {
				f.username = value
			}
		case "email":
			if sensitive == 0 && f.email == "" {
				f.email = value
			}
		case "url":
			f.urls = append(f.urls, value)
		case "totp":
			f.hasTOTP = true
		case "password":
			f.hasPassword = true
			if digest != "" {
				f.hashes = append(f.hashes, digest)
			}
		}
	}
	if err := rows.Err(); err != nil {
		return nil, errors.Wrap(err, "error iterating fields")
	}

	passkeys, err := v.passkeys(only)
	if err != nil {
		// the format is not documented: the rest of the vault must stay readable
		v.logger.WithError(err).Warn("passkeys are not shown")
	}

	folders := map[string][]string{}
	folderNames := map[string][]string{}
	if v.tableExists("folder_items") {
		links, err := v.db.Query(`
			SELECT i.item_uuid, i.folder_uuid, coalesce(f.title, '') FROM folder_items i
			LEFT JOIN folder f ON f.uuid = i.folder_uuid WHERE i.deleted = 0 AND (? = '' OR i.item_uuid = ?)
		`, only, only)
		if err != nil {
			return nil, errors.Wrap(err, "could not read folders")
		}
		defer links.Close()
		for links.Next() {
			var item, folder, name string
			if err := links.Scan(&item, &folder, &name); err != nil {
				return nil, errors.Wrap(err, "could not read folder link")
			}
			folders[item] = append(folders[item], folder)
			folderNames[item] = append(folderNames[item], name)
		}
		if err := links.Err(); err != nil {
			return nil, errors.Wrap(err, "error iterating folders")
		}
	}

	query := `
		SELECT uuid, coalesce(title, ''), coalesce(subtitle, ''), coalesce(category, ''), coalesce(template, ''),
		       coalesce(icon, ''), coalesce(favorite, 0), coalesce(trashed, 0),
		       max(coalesce(updated_at, 0), coalesce(field_updated_at, 0), coalesce(meta_updated_at, 0)),
		       coalesce(usage_count, 0), coalesce(last_used, 0), coalesce(created_at, 0), coalesce(note, '')
		FROM item WHERE deleted = 0`
	args := []interface{}{}
	if only != "" {
		query += " AND uuid = ?"
		args = append(args, only)
	}
	list, err := v.db.Query(query+" ORDER BY lower(title), lower(subtitle)", args...)
	if err != nil {
		return nil, errors.Wrap(err, "could not list entries")
	}
	defer list.Close()

	items := []Item{}
	users := map[string]map[string]bool{}
	for list.Next() {
		var i Item
		var favorite, trashed int64
		var note string
		if err := list.Scan(&i.UUID, &i.Title, &i.Login, &i.Category, &i.Template, &i.Icon, &favorite, &trashed,
			&i.Revision, &i.UsageCount, &i.LastUsed, &i.CreatedAt, &note); err != nil {
			return nil, errors.Wrap(err, "could not read entry")
		}
		i.Favorite, i.Trashed = favorite != 0, trashed != 0
		i.HasPasskey = len(passkeys[i.UUID]) > 0
		i.URLs, i.Folders = []string{}, folders[i.UUID]
		if i.Folders == nil {
			i.Folders = []string{}
		}
		words := append([]string{note}, folderNames[i.UUID]...)
		if f := facts[i.UUID]; f != nil {
			words = append(words, f.words...)
			// the subtitle is only what Enpass shows under the title, and can hold more than the account
			if account := firstOf(f.username, f.email); account != "" && account != i.Login {
				words = append(words, i.Login)
				i.Login = account
			}
			i.URLs = append(i.URLs, f.urls...)
			i.HasPassword, i.HasTOTP = f.hasPassword, f.hasTOTP
			if isKeySet(i.Title, i.Category) {
				i.KeyFields = f.keys
				for _, key := range f.keys {
					words = append(words, i.Title+"/"+key.Label)
				}
			}
			if !i.Trashed {
				for _, digest := range f.hashes {
					if users[digest] == nil {
						users[digest] = map[string]bool{}
					}
					users[digest][i.UUID] = true
				}
			}
		}
		i.Keywords = strings.TrimSpace(strings.Join(words, " "))
		items = append(items, i)
	}
	if err := list.Err(); err != nil {
		return nil, errors.Wrap(err, "error iterating entries")
	}

	reused := map[string]bool{}
	for _, uuids := range users {
		if len(uuids) > 1 {
			for uuid := range uuids {
				reused[uuid] = true
			}
		}
	}
	for index := range items {
		items[index].Reused = reused[items[index].UUID]
	}
	return items, nil
}

func (v *Vault) itemKey(uuid string) ([]byte, error) {
	var key []byte
	if err := v.db.QueryRow("SELECT key FROM item WHERE uuid = ? AND deleted = 0", uuid).Scan(&key); err != nil {
		return nil, errors.Wrap(err, "no such entry")
	}
	return key, nil
}

// ItemDetail returns one entry with its fields, secrets left out.
func (v *Vault) ItemDetail(uuid string) (*ItemDetail, error) {
	items, err := v.listItems(uuid)
	if err != nil {
		return nil, err
	}
	if len(items) != 1 {
		return nil, errors.New("no such entry")
	}
	detail := &ItemDetail{Item: items[0], Fields: []ItemField{}, Passkeys: []Passkey{}}
	if detail.HasPasskey {
		passkeys, err := v.passkeys(uuid)
		if err != nil {
			return nil, err
		}
		detail.Passkeys = passkeys[uuid]
	}
	if err := v.db.QueryRow("SELECT coalesce(note, '') FROM item WHERE uuid = ?", uuid).Scan(&detail.Note); err != nil {
		return nil, errors.Wrap(err, "could not read note")
	}
	key, err := v.itemKey(uuid)
	if err != nil {
		return nil, err
	}

	rows, err := v.db.Query(`
		SELECT item_field_uid, type, coalesce(label, ''), coalesce(value, ''), coalesce(sensitive, 0),
		       coalesce(orde, 0), coalesce(history, '')
		FROM itemfield WHERE item_uuid = ? AND deleted = 0 ORDER BY orde, item_field_uid
	`, uuid)
	if err != nil {
		return nil, errors.Wrap(err, "could not read fields")
	}
	defer rows.Close()
	for rows.Next() {
		var f ItemField
		var stored, history string
		var sensitive int64
		if err := rows.Scan(&f.UID, &f.Type, &f.Label, &stored, &sensitive, &f.Order, &history); err != nil {
			return nil, errors.Wrap(err, "could not read field")
		}
		value, encrypted := openValue(key, uuid, stored)
		f.Secret = encrypted || sensitive != 0 && f.Type != "section" || secretTypes[f.Type]
		f.HasValue = value != ""
		if !f.Secret {
			f.Value = value
		}
		entries := []historyEntry{}
		if json.Unmarshal([]byte(history), &entries) == nil {
			f.HistoryCount = len(entries)
		}
		detail.Fields = append(detail.Fields, f)
	}
	return detail, errors.Wrap(rows.Err(), "error iterating fields")
}

// Reveal returns the plain value of one field.
func (v *Vault) Reveal(uuid string, field int64) (string, error) {
	if v.db == nil {
		return "", errors.New("vault is not initialized")
	}
	key, err := v.itemKey(uuid)
	if err != nil {
		return "", err
	}
	var stored string
	err = v.db.QueryRow("SELECT coalesce(value, '') FROM itemfield WHERE item_uuid = ? AND item_field_uid = ? AND deleted = 0",
		uuid, field).Scan(&stored)
	if err != nil {
		return "", errors.Wrap(err, "no such field")
	}
	value, _ := openValue(key, uuid, stored)
	return value, nil
}

// LoginPassword decrypts the first password of one live entry.
func (v *Vault) LoginPassword(uuid string) (string, error) {
	field, err := v.firstField(uuid, "password")
	if err != nil {
		return "", err
	}
	return v.Reveal(uuid, field)
}

// OneTimeCode computes the current code of the entry's first TOTP field.
func (v *Vault) OneTimeCode(uuid string, at time.Time) (TOTP, error) {
	field, err := v.firstField(uuid, "totp")
	if err != nil {
		return TOTP{}, err
	}
	secret, err := v.Reveal(uuid, field)
	if err != nil {
		return TOTP{}, err
	}
	return GenerateTOTP(secret, at)
}

func (v *Vault) firstField(uuid string, kind string) (int64, error) {
	if v.db == nil {
		return 0, errors.New("vault is not initialized")
	}
	var field int64
	err := v.db.QueryRow(`
		SELECT f.item_field_uid FROM itemfield f INNER JOIN item i ON i.uuid = f.item_uuid
		WHERE i.uuid = ? AND i.deleted = 0 AND i.trashed = 0 AND f.type = ? AND f.deleted = 0 AND coalesce(f.value, '') != ''
		ORDER BY f.orde LIMIT 1
	`, uuid, kind).Scan(&field)
	return field, errors.Wrapf(err, "no %s for this entry", kind)
}

// History returns the previous values of a field, newest first.
func (v *Vault) History(uuid string, field int64) ([]OldValue, error) {
	key, err := v.itemKey(uuid)
	if err != nil {
		return nil, err
	}
	var stored string
	err = v.db.QueryRow("SELECT coalesce(history, '') FROM itemfield WHERE item_uuid = ? AND item_field_uid = ?",
		uuid, field).Scan(&stored)
	if err != nil {
		return nil, errors.Wrap(err, "no such field")
	}
	entries := []historyEntry{}
	if stored != "" {
		if err := json.Unmarshal([]byte(stored), &entries); err != nil {
			return nil, errors.Wrap(err, "could not read history")
		}
	}
	old := []OldValue{}
	for index := len(entries) - 1; index >= 0; index-- {
		value := entries[index].Value
		if entries[index].Encrypted {
			value, _ = openValue(key, uuid, value)
		}
		old = append(old, OldValue{UpdatedAt: entries[index].UpdatedAt, Value: value})
	}
	return old, nil
}

// CustomIcon returns the image the user attached to an entry.
func (v *Vault) CustomIcon(uuid string) ([]byte, error) {
	if v.db == nil || !v.tableExists("custom_icon") {
		return nil, errors.New("no custom icons")
	}
	var data []byte
	err := v.db.QueryRow("SELECT data FROM custom_icon WHERE uuid = ? AND coalesce(deleted, 0) = 0", uuid).Scan(&data)
	return data, errors.Wrap(err, "no such icon")
}
