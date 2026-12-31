package enpass

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/pem"
	"testing"
)

func passkeyRequest(item string) PasskeyRequest {
	hash := sha256.Sum256([]byte("client data"))
	return PasskeyRequest{Item: item, Title: "Example", URL: "https://login.example.com", Site: "example.com", SiteName: "Example Inc",
		UserHandle: []byte{0xfb, 0xff, 1, 2}, UserName: "me@example.com", DisplayName: "Me", Device: "Máy thử", ClientDataHash: hash[:], Verified: true}
}

func TestPasskeyIsStoredAsEnpassDoesAndSigns(t *testing.T) {
	v := openCopy(t, false)
	item := only(t, v).UUID
	request := passkeyRequest(item)
	made, err := v.CreatePasskey(t.TempDir(), request)
	if err != nil {
		t.Fatal(err)
	}
	if len(made.Attestation) != 30+len(made.AuthenticatorData) || made.AuthenticatorData[32] != 0x5d {
		t.Fatalf("attestation %d, data %d, flags %x", len(made.Attestation), len(made.AuthenticatorData), made.AuthenticatorData[32])
	}

	// what a passkey made by Enpass looks like
	var kind, credential, handle, how string
	var sealed, itemKey []byte
	var algorithm int
	if err := v.db.QueryRow(`SELECT typeof(p.private_key), p.credential_id, p.user_handle, p.type, p.private_key, p.key_algorithm, i.key
		FROM passkeys p JOIN item i ON i.uuid = p.item_uuid`).Scan(&kind, &credential, &handle, &how, &sealed, &algorithm, &itemKey); err != nil {
		t.Fatal(err)
	}
	if kind != "blob" || len(sealed) != 257 || len(credential) != 43 || handle != "-_8BAg" || how != "public-key" || algorithm != -7 {
		t.Fatalf("stored as %s of %d bytes, id %d, handle %q, %s, %d", kind, len(sealed), len(credential), handle, how, algorithm)
	}
	gcm, nonce, aad, _ := itemCipher(itemKey, item)
	plain, err := gcm.Open(nil, nonce, sealed, aad)
	if block, _ := pem.Decode(plain); err != nil || block == nil || block.Type != "PRIVATE KEY" || len(block.Bytes) != 138 {
		t.Fatalf("not the PEM Enpass writes: %v", err)
	}

	found, err := v.PasskeysFor("example.com")
	if err != nil || len(found) != 1 || found[0].User != "me@example.com" || found[0].Credential != base64.RawURLEncoding.EncodeToString(made.Credential) {
		t.Fatalf("found: %+v %v", found, err)
	}
	if other, _ := v.PasskeysFor("login.example.com"); len(other) != 0 {
		t.Fatal("offered to another site")
	}
	request.UUID = found[0].UUID
	signed, err := v.SignPasskey(request)
	if err != nil {
		t.Fatal(err)
	}
	public, err := x509.ParsePKIXPublicKey(made.PublicKey)
	if err != nil {
		t.Fatal(err)
	}
	digest := sha256.Sum256(append(append([]byte{}, signed.AuthenticatorData...), request.ClientDataHash...))
	if !ecdsa.VerifyASN1(public.(*ecdsa.PublicKey), digest[:], signed.Signature) {
		t.Fatal("the site would refuse the signature")
	}
	if signed.AuthenticatorData[32] != 0x1d || !bytes.Equal(signed.UserHandle, request.UserHandle) || !bytes.Equal(signed.Credential, made.Credential) {
		t.Fatalf("signed: %+v", signed)
	}
	request.Verified = false
	if signed, err = v.SignPasskey(request); err != nil || signed.AuthenticatorData[32] != 0x19 {
		t.Fatal("claims a verification that did not happen")
	}
	request.Site = "evil.example"
	if _, err := v.SignPasskey(request); err == nil {
		t.Fatal("signed for another site")
	}
	if err := v.SetTrashed(t.TempDir(), item, true); err != nil {
		t.Fatal(err)
	}
	if found, _ := v.PasskeysFor("example.com"); len(found) != 0 {
		t.Fatal("a trashed entry signs in")
	}
}

func TestPasskeyMakesItsOwnEntryOrNothing(t *testing.T) {
	v := openCopy(t, false)
	if _, err := v.CreatePasskey("", passkeyRequest("")); err == nil {
		t.Fatal("wrote without a backup")
	}
	if _, err := v.CreatePasskey(t.TempDir(), passkeyRequest("no-such-entry")); err == nil {
		t.Fatal("stored a passkey nowhere")
	}
	only(t, v) // still one entry
	made, err := v.CreatePasskey(t.TempDir(), passkeyRequest(""))
	if err != nil {
		t.Fatal(err)
	}
	detail, err := v.ItemDetail(made.Item)
	if err != nil || detail.Title != "Example" || detail.Login != "me@example.com" || len(detail.Passkeys) != 1 || len(detail.URLs) != 1 {
		t.Fatalf("entry: %+v %v", detail, err)
	}
	if err := v.SetTrashed(t.TempDir(), made.Item, true); err != nil {
		t.Fatal(err)
	}
	if err := v.PurgeItem(t.TempDir(), made.Item); err != nil {
		t.Fatal(err)
	}
	var left int
	if err := v.db.QueryRow("SELECT count(*) FROM passkeys WHERE deleted = 0").Scan(&left); err != nil || left != 0 {
		t.Fatalf("passkeys left after purging: %d %v", left, err)
	}
}

func TestPasskeysAreRenamedAndRemovedOneByOne(t *testing.T) {
	v := openCopy(t, false)
	item := only(t, v).UUID
	backups := t.TempDir()
	for i := 0; i < 2; i++ {
		if _, err := v.CreatePasskey(backups, passkeyRequest(item)); err != nil {
			t.Fatal(err)
		}
	}
	shown := only(t, v).Passkeys
	if len(shown) != 2 || shown[0].UUID == "" || shown[0].UUID == shown[1].UUID {
		t.Fatalf("shown: %+v", shown)
	}
	gone, kept := shown[0].UUID, shown[1].UUID
	if err := v.RenamePasskey(backups, kept, " new@example.com "); err != nil {
		t.Fatal(err)
	}
	if v.RenamePasskey(backups, kept, " ") == nil || v.RemovePasskeys(backups, nil) == nil {
		t.Fatal("an empty change was accepted")
	}
	// all or none
	if v.RemovePasskeys(backups, []string{kept, "unknown"}) == nil || len(only(t, v).Passkeys) != 2 {
		t.Fatal("half a change was made")
	}
	if err := v.RemovePasskeys(backups, []string{gone}); err != nil {
		t.Fatal(err)
	}
	found, err := v.PasskeysFor("example.com")
	if err != nil || len(found) != 1 || found[0].UUID != kept || found[0].User != "new@example.com" || found[0].UserHandle != "-_8BAg" || found[0].CreatedAt == 0 {
		t.Fatalf("left: %+v %v", found, err)
	}
	request := passkeyRequest(item)
	request.UUID = kept
	if _, err := v.SignPasskey(request); err != nil {
		t.Fatal("the one left does not sign in: ", err)
	}
	request.UUID = gone
	if _, err := v.SignPasskey(request); err == nil {
		t.Fatal("a removed passkey signs in")
	}
	if v.RemovePasskeys(backups, []string{gone}) == nil {
		t.Fatal("removed twice")
	}
}
