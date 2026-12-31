package enpass

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/binary"
	"encoding/pem"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/pkg/errors"
)

// Enpass keeps the private key of a passkey as PKCS8 PEM, sealed with the key of its
// entry like every other secret, and the identifiers as base64url without padding.
// Seen in passkeys made by Enpass 6.12.8 on macOS; other algorithms are refused.

const algorithmES256 = -7

// Authenticator data flags. A synced passkey is one that can be and is backed up.
const (
	flagPresent    = 0x01
	flagVerified   = 0x04
	flagBackup     = 0x08 | 0x10
	flagCredential = 0x40
)

// PasskeyMatch is a passkey that can sign in to a site.
type PasskeyMatch struct {
	UUID       string `json:"uuid"`
	Item       string `json:"item"`
	Title      string `json:"title"`
	User       string `json:"user"`
	Credential string `json:"credential"`
	UserHandle string `json:"user_handle"`
	CreatedAt  int64  `json:"created_at"`
}

// PasskeyRequest asks for a new passkey, or for a signature with the one in UUID.
type PasskeyRequest struct {
	UUID string `json:"uuid"`
	// The entry that gets a new passkey; empty makes one with Title, UserName and URL.
	Item           string `json:"item"`
	Title          string `json:"title"`
	URL            string `json:"url"`
	Site           string `json:"site"`
	SiteName       string `json:"site_name"`
	UserHandle     []byte `json:"user_handle"`
	UserName       string `json:"user_name"`
	DisplayName    string `json:"display_name"`
	Device         string `json:"device"`
	ClientDataHash []byte `json:"client_data_hash"`
	// The person was verified, not only asked.
	Verified bool `json:"verified"`
}

// PasskeyResult is what a website gets. It never holds the private key.
type PasskeyResult struct {
	Item              string `json:"item"`
	Credential        []byte `json:"credential"`
	AuthenticatorData []byte `json:"authenticator_data"`
	Attestation       []byte `json:"attestation,omitempty"`
	PublicKey         []byte `json:"public_key,omitempty"`
	Signature         []byte `json:"signature,omitempty"`
	UserHandle        []byte `json:"user_handle,omitempty"`
}

func decodeID(text string) ([]byte, error) {
	text = strings.NewReplacer("+", "-", "/", "_").Replace(strings.TrimRight(text, "="))
	return base64.RawURLEncoding.DecodeString(text)
}

// PasskeysFor lists the usable passkeys of a site, the last used first.
func (v *Vault) PasskeysFor(site string) ([]PasskeyMatch, error) {
	found := []PasskeyMatch{}
	if v.db == nil {
		return nil, errors.New("vault is not initialized")
	}
	if !v.tableExists("passkeys") || site == "" {
		return found, nil
	}
	rows, err := v.db.Query(`
		SELECT p.uuid, p.item_uuid, coalesce(i.title, ''), coalesce(p.user_display_name, ''), p.credential_id,
		       coalesce(p.user_handle, ''), CAST(coalesce(p.created_at, 0) AS INTEGER)
		FROM passkeys p JOIN item i ON i.uuid = p.item_uuid
		WHERE p.relying_party_id = ? AND p.key_algorithm = ? AND coalesce(p.deleted, 0) = 0 AND coalesce(p.trashed, 0) = 0
		  AND i.deleted = 0 AND coalesce(i.trashed, 0) = 0
		ORDER BY p.last_used_time DESC, p.created_at DESC`, site, algorithmES256)
	if err != nil {
		return nil, errors.Wrap(err, "could not look for passkeys")
	}
	defer rows.Close()
	for rows.Next() {
		var m PasskeyMatch
		if err := rows.Scan(&m.UUID, &m.Item, &m.Title, &m.User, &m.Credential, &m.UserHandle, &m.CreatedAt); err != nil {
			return nil, errors.Wrap(err, "could not read passkey")
		}
		id, err := decodeID(m.Credential)
		if err != nil {
			continue
		}
		m.Credential = base64.RawURLEncoding.EncodeToString(id)
		if handle, err := decodeID(m.UserHandle); err == nil {
			m.UserHandle = base64.RawURLEncoding.EncodeToString(handle)
		} else {
			m.UserHandle = ""
		}
		found = append(found, m)
	}
	return found, errors.Wrap(rows.Err(), "error iterating passkeys")
}

func authenticatorData(site string, verified bool, counter uint32) []byte {
	hash := sha256.Sum256([]byte(site))
	flags := byte(flagPresent | flagBackup)
	if verified {
		flags |= flagVerified
	}
	return binary.BigEndian.AppendUint32(append(hash[:], flags), counter)
}

// SignPasskey answers a sign-in. The vault is only read.
func (v *Vault) SignPasskey(request PasskeyRequest) (*PasskeyResult, error) {
	if v.db == nil {
		return nil, errors.New("vault is not initialized")
	}
	if len(request.ClientDataHash) != sha256.Size {
		return nil, errors.New("client data hash is required")
	}
	var item, credential, handle string
	var sealed, itemKey []byte
	var counter int64
	if err := v.db.QueryRow(`
		SELECT p.item_uuid, p.credential_id, p.user_handle, CAST(p.private_key AS BLOB), coalesce(p.counter, 0), i.key
		FROM passkeys p JOIN item i ON i.uuid = p.item_uuid
		WHERE p.uuid = ? AND p.relying_party_id = ? AND p.key_algorithm = ? AND coalesce(p.deleted, 0) = 0
		  AND coalesce(p.trashed, 0) = 0 AND i.deleted = 0 AND coalesce(i.trashed, 0) = 0`,
		request.UUID, request.Site, algorithmES256).Scan(&item, &credential, &handle, &sealed, &counter, &itemKey); err != nil {
		return nil, errors.Wrap(err, "no such passkey")
	}
	if counter != 0 {
		// it would have to grow with every use, on every device
		return nil, errors.New("this passkey counts its uses, sign in with Enpass")
	}
	key, err := openPasskey(itemKey, item, sealed)
	if err != nil {
		return nil, err
	}
	result := &PasskeyResult{Item: item, AuthenticatorData: authenticatorData(request.Site, request.Verified, 0)}
	if result.Credential, err = decodeID(credential); err != nil {
		return nil, errors.New("unknown credential format")
	}
	if result.UserHandle, err = decodeID(handle); err != nil {
		return nil, errors.New("unknown user handle format")
	}
	digest := sha256.Sum256(append(append([]byte{}, result.AuthenticatorData...), request.ClientDataHash...))
	result.Signature, err = ecdsa.SignASN1(rand.Reader, key, digest[:])
	return result, errors.Wrap(err, "could not sign")
}

func openPasskey(itemKey []byte, itemUUID string, sealed []byte) (*ecdsa.PrivateKey, error) {
	gcm, nonce, aad, err := itemCipher(itemKey, itemUUID)
	if err != nil {
		return nil, err
	}
	plain, err := gcm.Open(nil, nonce, sealed, aad)
	if err != nil {
		return nil, errors.New("could not decrypt the passkey")
	}
	block, _ := pem.Decode(plain)
	if block == nil {
		return nil, errors.New("unknown passkey format")
	}
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return nil, errors.New("unknown passkey format")
	}
	key, ok := parsed.(*ecdsa.PrivateKey)
	if !ok || key.Curve != elliptic.P256() {
		return nil, errors.New("unknown passkey algorithm")
	}
	return key, nil
}

func sealPasskey(itemKey []byte, itemUUID string, key *ecdsa.PrivateKey) ([]byte, error) {
	der, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		return nil, err
	}
	gcm, nonce, aad, err := itemCipher(itemKey, itemUUID)
	if err != nil {
		return nil, err
	}
	return gcm.Seal(nil, nonce, pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der}), aad), nil
}

// CreatePasskey makes a passkey for a site and stores it in an entry.
func (v *Vault) CreatePasskey(backupDir string, request PasskeyRequest) (*PasskeyResult, error) {
	if request.Site == "" || len(request.UserHandle) == 0 || len(request.UserHandle) > 64 || len(request.ClientDataHash) != sha256.Size {
		return nil, errors.New("the request for a passkey is incomplete")
	}
	if !v.tableExists("passkeys") {
		return nil, errors.New("this vault cannot hold passkeys yet, open it in a current Enpass first")
	}
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, err
	}
	credential := make([]byte, 32)
	if _, err := rand.Read(credential); err != nil {
		return nil, err
	}
	point, err := key.PublicKey.ECDH()
	if err != nil {
		return nil, err
	}
	result := &PasskeyResult{Item: request.Item, Credential: credential, AuthenticatorData: registrationData(request, credential, point.Bytes())}
	result.Attestation = noAttestation(result.AuthenticatorData)
	if result.PublicKey, err = x509.MarshalPKIXPublicKey(&key.PublicKey); err != nil {
		return nil, err
	}

	err = v.write(backupDir, func(w writeConn) error {
		now := time.Now().Unix()
		if request.Item == "" {
			result.Item = uuid.New().String()
			edit := ItemEdit{UUID: result.Item, Title: firstOf(strings.TrimSpace(request.Title), request.Site), Fields: []FieldEdit{
				{Type: "username", Label: "Username", Value: &request.UserName},
				{Type: "url", Label: "Website", Value: &request.URL},
			}}
			if err := applyEdit(w, edit, true); err != nil {
				return err
			}
		}
		var itemKey []byte
		if err := w.scan("SELECT key FROM item WHERE uuid = ? AND deleted = 0 AND coalesce(trashed, 0) = 0", []interface{}{result.Item}, &itemKey); err != nil {
			return errors.Wrap(err, "no such entry")
		}
		if len(itemKey) == 0 {
			// an entry that never had a secret has no key yet
			itemKey = make([]byte, itemKeyLength)
			if _, err := rand.Read(itemKey); err != nil {
				return err
			}
			if err := w.exec("UPDATE item SET key = ? WHERE uuid = ?", itemKey, result.Item); err != nil {
				return err
			}
		}
		sealed, err := sealPasskey(itemKey, result.Item, key)
		if err != nil {
			return errors.Wrap(err, "could not encrypt")
		}
		encode := base64.RawURLEncoding.EncodeToString
		if err := w.exec(`
			INSERT INTO passkeys (uuid, item_uuid, label, credential_id, relying_party_id, relying_party_name, user_handle, user_display_name,
			                      private_key, key_algorithm, type, counter, created_platform, created_device, last_used_device,
			                      last_used_time, created_at, updated_at, trashed, deleted)
			VALUES (?, ?, 'Passkey', ?, ?, ?, ?, ?, ?, ?, 'public-key', 0, 'mac', ?, ?, ?, ?, ?, 0, 0)`,
			uuid.New().String(), result.Item, encode(credential), request.Site, firstOf(request.SiteName, request.Site),
			encode(request.UserHandle), firstOf(request.UserName, request.DisplayName), sealed, algorithmES256,
			request.Device, request.Device, now, now, now); err != nil {
			return errors.Wrap(err, "could not store the passkey")
		}
		return w.exec("UPDATE item SET meta_updated_at = ?, updated_at = ? WHERE uuid = ?", now, now, result.Item)
	})
	if err != nil {
		return nil, err
	}
	return result, nil
}

// RemovePasskeys deletes passkeys, all or none. Like purging an entry it leaves tombstones for syncing.
func (v *Vault) RemovePasskeys(backupDir string, uuids []string) error {
	return v.changePasskeys(backupDir, uuids, "deleted = 1")
}

// RenamePasskey changes the account name a passkey is shown with.
func (v *Vault) RenamePasskey(backupDir string, uuid, user string) error {
	if user = strings.TrimSpace(user); user == "" {
		return errors.New("an account name is required")
	}
	return v.changePasskeys(backupDir, []string{uuid}, "user_display_name = ?", user)
}

func (v *Vault) changePasskeys(backupDir string, uuids []string, change string, values ...interface{}) error {
	if len(uuids) == 0 {
		return errors.New("no passkey given")
	}
	if !v.tableExists("passkeys") {
		return errors.New("no such passkey")
	}
	return v.write(backupDir, func(w writeConn) error {
		now := time.Now().Unix()
		for _, id := range uuids {
			var item string
			if err := w.scan("SELECT item_uuid FROM passkeys WHERE uuid = ? AND coalesce(deleted, 0) = 0", []interface{}{id}, &item); err != nil {
				return errors.Wrap(err, "no such passkey")
			}
			if err := w.exec("UPDATE passkeys SET "+change+", updated_at = ? WHERE uuid = ?", append(append([]interface{}{}, values...), now, id)...); err != nil {
				return err
			}
			if err := w.exec("UPDATE item SET meta_updated_at = ?, updated_at = ? WHERE uuid = ?", now, now, item); err != nil {
				return err
			}
		}
		return nil
	})
}

// registrationData adds the credential and its public key, given as 0x04 | x | y.
func registrationData(request PasskeyRequest, credential, point []byte) []byte {
	data := bytes.NewBuffer(authenticatorData(request.Site, request.Verified, 0))
	data.Bytes()[32] |= flagCredential
	data.Write(make([]byte, 16)) // no authenticator model: we are not Enpass
	_ = binary.Write(data, binary.BigEndian, uint16(len(credential)))
	data.Write(credential)
	// COSE key: {1: 2 (EC2), 3: -7 (ES256), -1: 1 (P-256), -2: x, -3: y}
	data.Write([]byte{0xa5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20})
	data.Write(point[1:33])
	data.Write([]byte{0x22, 0x58, 0x20})
	data.Write(point[33:65])
	return data.Bytes()
}

// noAttestation is the CBOR of {"fmt": "none", "attStmt": {}, "authData": data}, for data of 24 to 255 bytes.
func noAttestation(data []byte) []byte {
	object := []byte("\xa3\x63fmt\x64none\x67attStmt\xa0\x68authData\x58")
	return append(append(object, byte(len(data))), data...)
}
