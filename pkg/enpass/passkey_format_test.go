package enpass

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"strings"
	"testing"
)

// The result is meant to be shown to others: it may tell the encoding, never the value.
func TestPasskeyFormatTellsTheEncodingOnly(t *testing.T) {
	v := openCopy(t, false)
	item := only(t, v).UUID
	var itemKey []byte
	if err := v.db.QueryRow("SELECT key FROM item WHERE uuid = ?", item).Scan(&itemKey); err != nil {
		t.Fatal(err)
	}
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	pkcs8, _ := x509.MarshalPKCS8PrivateKey(key)
	sec1, _ := x509.MarshalECPrivateKey(key)
	scalar := key.D.FillBytes(make([]byte, 32))
	sealed, err := sealValue(itemKey, item, string(pkcs8))
	if err != nil {
		t.Fatal(err)
	}
	jwk, _ := json.Marshal(map[string]string{"kty": "EC", "d": base64.RawURLEncoding.EncodeToString(scalar)})

	const credential, handle = "c2VjcmV0LWNyZWRlbnRpYWwtaWQtMDE", "aGFuZGxlLW9mLXRoZS11c2Vy"
	for want, stored := range map[string]interface{}{
		"PKCS8 DER, EC P-256":                                       pkcs8,
		"SEC1 DER, EC P-256":                                        sec1,
		"PEM PRIVATE KEY -> PKCS8 DER, EC P-256":                    string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: pkcs8})),
		"encrypted with the item key (shared nonce, aad item uuid)": sealed,
		"JSON {d: base64url unpadded":                               jwk,
		"binary, 32 bytes":                                          append([]byte{0}, scalar[1:]...),
	} {
		if _, err := v.db.Exec("DELETE FROM passkeys"); err != nil {
			t.Fatal(err)
		}
		if _, err := v.db.Exec(`INSERT INTO passkeys (uuid, item_uuid, credential_id, relying_party_id, user_handle, user_display_name,
			private_key, key_algorithm, type, created_platform, created_device)
			VALUES ('11111111-2222-3333-4444-555555555555', ?, ?, 'private-site.example', ?, 'someone@example.com', ?, -7, 'public-key', 'mac', 'device-of-someone')`,
			item, credential, handle, stored); err != nil {
			t.Fatal(err)
		}
		got, err := v.PasskeyFormat(item)
		if err != nil {
			t.Fatal(err)
		}
		// base64 without + / - _ reads the same in both alphabets
		if !strings.Contains(strings.ReplaceAll(got, "base64 unpadded", "base64url unpadded"), want) {
			t.Errorf("want %q in:\n%s", want, got)
		}
		if !strings.Contains(got, "key_algorithm (integer): = -7") || !strings.Contains(got, "created_platform (text): = mac") {
			t.Errorf("the way it was made is missing:\n%s", got)
		}
		secrets := []string{credential, handle, "private-site", "someone", "device-of", item, "11111111-2222"}
		for _, raw := range [][]byte{scalar, pkcs8, sec1, itemKey} {
			for _, text := range []string{hex.EncodeToString(raw), base64.StdEncoding.EncodeToString(raw), base64.RawURLEncoding.EncodeToString(raw), string(raw)} {
				for i := 0; i+8 <= len(text); i += 4 {
					secrets = append(secrets, text[i:i+8])
				}
			}
		}
		for _, secret := range secrets {
			if strings.Contains(got, secret) {
				t.Fatalf("a stored value is shown for %q", want)
			}
		}
	}
}
