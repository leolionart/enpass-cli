package enpass

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdsa"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"regexp"
	"sort"
	"strings"

	"github.com/pkg/errors"
)

// columns that say how a passkey was made, and nothing about whose it is
var passkeyFormatColumns = map[string]bool{"key_algorithm": true, "type": true, "counter": true,
	"created_platform": true, "created_app_version": true, "trashed": true, "deleted": true}

var (
	uuidText   = regexp.MustCompile(`^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$`)
	plainWord  = regexp.MustCompile(`^[A-Za-z0-9 ._-]{1,32}$`)
	fieldName  = regexp.MustCompile(`^[A-Za-z_]{1,24}$`)
	pemHeading = regexp.MustCompile(`^[A-Z ]{1,40}$`)
)

// PasskeyFormat tells how Enpass stores the passkeys of an entry: types, lengths and
// encodings. It never returns a key, an identifier, a site or an account.
func (v *Vault) PasskeyFormat(itemUUID string) (string, error) {
	if v.db == nil {
		return "", errors.New("vault is not initialized")
	}
	table, columns, err := v.passkeyTable()
	if err != nil {
		return "", err
	}
	if table == "" {
		return "", errors.New("no passkey table")
	}
	var itemKey []byte
	if err := v.db.QueryRow("SELECT key FROM item WHERE uuid = ?", itemUUID).Scan(&itemKey); err != nil {
		return "", errors.Wrap(err, "could not read entry")
	}
	names := []string{}
	for name := range columns {
		names = append(names, name)
	}
	sort.Strings(names)
	quote := func(name string) string { return `"` + strings.ReplaceAll(name, `"`, `""`) + `"` }
	selected := []string{}
	for _, name := range names {
		selected = append(selected, "typeof("+quote(name)+")", "CAST("+quote(name)+" AS BLOB)")
	}
	rows, err := v.db.Query("SELECT "+strings.Join(selected, ", ")+" FROM "+quote(table)+" WHERE item_uuid = ?", itemUUID)
	if err != nil {
		return "", errors.Wrap(err, "could not read passkeys")
	}
	defer rows.Close()

	lines := []string{fmt.Sprintf("item key: %d bytes", len(itemKey))}
	for count := 1; rows.Next(); count++ {
		kinds, values := make([]string, len(names)), make([][]byte, len(names))
		targets := []interface{}{}
		for i := range names {
			targets = append(targets, &kinds[i], &values[i])
		}
		if err := rows.Scan(targets...); err != nil {
			return "", errors.Wrap(err, "could not read passkey")
		}
		uuids := []string{itemUUID}
		for i, name := range names {
			if name == "uuid" {
				uuids = append(uuids, string(values[i]))
			}
		}
		lines = append(lines, fmt.Sprintf("passkey %d", count))
		for i, name := range names {
			shape := describeFormat(values[i], itemKey, uuids, 0)
			if passkeyFormatColumns[name] && plainWord.Match(values[i]) {
				shape = "= " + string(values[i])
			}
			lines = append(lines, "  "+name+" ("+kinds[i]+"): "+shape)
		}
	}
	return strings.Join(lines, "\n"), errors.Wrap(rows.Err(), "error iterating passkeys")
}

func describeFormat(data, itemKey []byte, uuids []string, depth int) string {
	if len(data) == 0 {
		return "empty"
	}
	inner := func(decoded []byte) string { return describeFormat(decoded, itemKey, uuids, depth+1) }
	size := fmt.Sprintf("%d bytes", len(data))
	if depth > 5 {
		return size
	}

	if key, err := x509.ParsePKCS8PrivateKey(data); err == nil {
		return "PKCS8 DER, " + curveOf(key) + ", " + size
	}
	if key, err := x509.ParseECPrivateKey(data); err == nil {
		return "SEC1 DER, " + curveOf(key) + ", " + size
	}
	if _, err := x509.ParsePKCS1PrivateKey(data); err == nil {
		return "PKCS1 DER, " + size
	}
	if _, err := x509.ParsePKIXPublicKey(data); err == nil {
		return "public key DER, " + size
	}
	if block, _ := pem.Decode(data); block != nil && pemHeading.MatchString(block.Type) {
		return "PEM " + block.Type + " -> " + inner(block.Bytes)
	}
	var object map[string]json.RawMessage
	if json.Unmarshal(data, &object) == nil && object != nil {
		parts := []string{}
		for name, value := range object {
			if !fieldName.MatchString(name) {
				name = "?"
			}
			var text string
			if json.Unmarshal(value, &text) == nil {
				value = []byte(text)
			}
			parts = append(parts, name+": "+inner(value))
		}
		sort.Strings(parts)
		return "JSON {" + strings.Join(parts, "; ") + "}"
	}

	text := string(data)
	if uuidText.MatchString(text) {
		return "uuid text"
	}
	if printable(data) {
		if decoded, err := hex.DecodeString(text); err == nil && len(decoded) >= 8 {
			letters := "lower"
			if strings.ToLower(text) != text {
				letters = "upper"
			}
			return "hex text (" + letters + "), " + size + " -> " + inner(decoded)
		}
		for _, encoding := range []struct {
			name string
			*base64.Encoding
		}{{"base64", base64.StdEncoding}, {"base64 unpadded", base64.RawStdEncoding}, {"base64url", base64.URLEncoding}, {"base64url unpadded", base64.RawURLEncoding}} {
			// short words are valid base64 too
			if decoded, err := encoding.DecodeString(text); err == nil && len(decoded) >= 12 {
				if !strings.ContainsAny(text, "+/-_") {
					encoding.name += " (or url variant)"
				}
				return encoding.name + ", " + size + " -> " + inner(decoded)
			}
		}
		return "text, " + size
	}
	if plain, how, ok := openAny(data, itemKey, uuids); ok {
		return "encrypted with the item key (" + how + "), " + size + " -> " + inner(plain)
	}
	return "binary, " + size
}

func curveOf(key interface{}) string {
	if ec, ok := key.(*ecdsa.PrivateKey); ok {
		return "EC " + ec.Curve.Params().Name
	}
	return fmt.Sprintf("%T", key)
}

func printable(data []byte) bool {
	return bytes.IndexFunc(data, func(r rune) bool { return r < 0x20 || r > 0x7e }) < 0
}

// openAny tries the ways a value could be sealed with the key of its entry. GCM
// authenticates, so only the right one opens.
func openAny(data, itemKey []byte, uuids []string) ([]byte, string, bool) {
	if len(itemKey) != itemKeyLength || len(data) < 17 {
		return nil, "", false
	}
	block, err := aes.NewCipher(itemKey[:32])
	if err != nil {
		return nil, "", false
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return nil, "", false
	}
	extras := map[string][]byte{"no aad": nil}
	for i, uuid := range uuids {
		if raw, err := hex.DecodeString(strings.ReplaceAll(uuid, "-", "")); err == nil {
			extras[[]string{"aad item uuid", "aad passkey uuid"}[i%2]] = raw
		}
	}
	for name, aad := range extras {
		if plain, err := gcm.Open(nil, itemKey[32:], data, aad); err == nil {
			return plain, "shared nonce, " + name, true
		}
		if len(data) >= 28 {
			if plain, err := gcm.Open(nil, data[:12], data[12:], aad); err == nil {
				return plain, "own nonce in front, " + name, true
			}
		}
	}
	return nil, "", false
}
