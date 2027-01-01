package enpass

import (
	"crypto/rand"
	"crypto/sha512"
	"database/sql"
	_ "embed"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/pkg/errors"
	"github.com/sirupsen/logrus"
	"golang.org/x/crypto/pbkdf2"
)

// Enpass does not document its vault. A new one is made like those of Enpass 6:
// the same tables, key derivation and database encryption.

const (
	newVaultVersion       = 6
	newVaultKDFIterations = 320000
	// MinPasswordLength keeps out passwords that are guessed in no time.
	MinPasswordLength = 8
)

//go:embed schema.sql
var vaultSchema string

// changes Enpass has made to older vaults, which a new one does not need
var vaultVersions = [][2]interface{}{
	{"itemfield-history", 2}, {"attachment-updated_at", 1}, {"fix-orphaned-templates", 1}, {"fix-wrong-ordered-templates", 1},
}

// CreateVault makes an empty vault in a folder that holds none.
func CreateVault(folder, name, password string) error {
	if utf8.RuneCountInString(password) < MinPasswordLength {
		return errors.Errorf("the master password needs at least %d characters", MinPasswordLength)
	}
	if name = strings.TrimSpace(name); name == "" {
		return errors.New("the vault needs a name")
	}
	now := time.Now().Unix()
	header := map[string]interface{}{
		"creating_device": "enpass-cli", "encryption_algo": dbEncryptionAlgo, "have_keyfile": 0,
		"kdf_algo": keyDerivationAlgo, "kdf_iter": newVaultKDFIterations,
		"last_modified_by_user": "local", "last_modified_device": "enpass-cli", "last_modified_time": now,
		"last_password_changed_by": "local", "last_password_changed_time": now, "last_password_changing_device": "enpass-cli",
		"vault_att_count": 0, "vault_icon": "vault/v3", "vault_items_count": 0,
		"vault_name": name, "vault_uuid": newUUID(), "version": newVaultVersion,
	}
	// it also has to fit in a sync file
	if _, err := joinSyncFile(header, nil); err != nil {
		return errors.New("the name of the vault is too long")
	}
	return placeVault(folder, header, password, func(database string) error { return createDatabase(database, password) })
}

// JoinVault makes a local vault from a cloud copy. From then on the two can be synced.
func JoinVault(folder string, store SyncStore, password string) error {
	content, err := store.Read()
	if err != nil {
		return err
	}
	header, database, err := splitSyncFile(content)
	if err != nil {
		return err
	}
	return placeVault(folder, header, password, func(path string) error { return os.WriteFile(path, database, 0o600) })
}

// placeVault builds a vault next to its folder and moves it there once it opens, so a failure leaves nothing behind.
func placeVault(folder string, header map[string]interface{}, password string, build func(database string) error) (err error) {
	if folder == "" {
		return errors.New("empty vault path provided")
	}
	if folder, err = filepath.Abs(folder); err != nil {
		return err
	}
	for _, name := range []string{vaultFileName, vaultInfoFileName} {
		if _, err := os.Lstat(filepath.Join(folder, name)); err == nil {
			return errors.New("there is a vault in this folder already: " + folder)
		} else if !os.IsNotExist(err) {
			return err
		}
	}
	if err := os.MkdirAll(folder, 0o700); err != nil {
		return err
	}
	building, err := os.MkdirTemp(folder, ".new-vault-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(building)

	database, infoFile := filepath.Join(building, vaultFileName), filepath.Join(building, vaultInfoFileName)
	if err := build(database); err != nil {
		return errors.Wrap(err, "could not make the vault")
	}
	info, err := json.MarshalIndent(header, "", "    ")
	if err != nil {
		return err
	}
	if err := os.WriteFile(infoFile, info, 0o600); err != nil {
		return err
	}
	vault, err := NewVault(building, logrus.ErrorLevel)
	if err != nil {
		return err
	}
	vault.ReadOnly = true
	err = vault.Open(&VaultCredentials{Password: password})
	if err == nil {
		_, err = readSyncData(vault.db)
	}
	vault.Close()
	if err != nil {
		return errors.Wrap(err, "the vault does not open with this master password")
	}

	// a link, unlike a rename, never replaces a vault that appeared meanwhile
	placed := []string{}
	for _, file := range []string{infoFile, database} {
		target := filepath.Join(folder, filepath.Base(file))
		if err := os.Link(file, target); err != nil {
			for _, done := range placed {
				_ = os.Remove(done)
			}
			return errors.Wrap(err, "could not put the vault in its folder")
		}
		placed = append(placed, target)
	}
	return nil
}

func createDatabase(path, password string) error {
	salt := make([]byte, saltLength)
	// 32 bytes of key and 12 of nonce, with which Enpass encrypts values of its own
	vaultKey := make([]byte, 44)
	for _, random := range [][]byte{salt, vaultKey} {
		if _, err := rand.Read(random); err != nil {
			return err
		}
	}
	key := hex.EncodeToString(pbkdf2.Key([]byte(password), salt, newVaultKDFIterations, sha512.Size, sha512.New))[:masterKeyLength]
	// with the salt after the key, SQLCipher writes this salt at the start of the file, where the key is derived from
	db, err := sql.Open("sqlite3", fmt.Sprintf("%s?_pragma_key=x'%s%s'", path, key, hex.EncodeToString(salt)))
	if err != nil {
		return err
	}
	defer db.Close()
	db.SetMaxOpenConns(1)

	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	if _, err := tx.Exec(vaultSchema); err != nil {
		return err
	}
	if _, err := tx.Exec("INSERT INTO Identity (ID, Version, Signature, Sync_UUID, Hash, Info) VALUES (1, ?, 'WalletxDb', ?, '', ?)",
		newVaultVersion, newUUID(), vaultKey); err != nil {
		return err
	}
	for _, version := range vaultVersions {
		if _, err := tx.Exec("INSERT INTO versions (verison_key, verison_value) VALUES (?, ?)", version[0], version[1]); err != nil {
			return err
		}
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	return os.Chmod(path, 0o600)
}
