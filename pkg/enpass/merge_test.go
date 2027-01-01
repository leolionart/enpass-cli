package enpass

import (
	"crypto/ecdsa"
	"crypto/sha256"
	"crypto/x509"
	"os"
	"strings"
	"testing"
)

func TestMergeBringsThePasskeyToThePassword(t *testing.T) {
	v, backups := openCopy(t, false), t.TempDir()
	text := func(s string) *string { return &s }
	save := func(edit ItemEdit) string {
		id, err := v.SaveItem(t.TempDir(), edit)
		if err != nil {
			t.Fatal(err)
		}
		return id
	}
	folder, err := v.AddFolder(t.TempDir(), "Work")
	if err != nil {
		t.Fatal(err)
	}
	into := save(ItemEdit{Title: "Example", Note: "mine", Fields: []FieldEdit{
		{Type: "username", Label: "Username", Value: text("")}, {Type: "email", Label: "E-mail", Value: text("me@example.com")},
		{Type: "password", Label: "Password", Value: text("right")}, {Type: "url", Label: "Website", Value: text("https://login.example.com/")}}})
	request := passkeyRequest("")
	made, err := v.CreatePasskey(t.TempDir(), request)
	if err != nil {
		t.Fatal(err)
	}
	from := made.Item
	detail, err := v.ItemDetail(from)
	if err != nil {
		t.Fatal(err)
	}
	save(ItemEdit{UUID: from, Revision: detail.Revision, Title: detail.Title, Note: "recovery: ask", Favorite: true, Folders: []string{folder}, Fields: []FieldEdit{
		{Type: "password", Label: "Password", Value: text("older")}, {Type: "totp", Label: "OTP", Value: text("JBSWY3DPEHPK3PXP")},
		{Type: "text", Label: "Plan", Value: text("free")}}})

	for _, wrong := range [][2]string{{into, into}, {into, "nobody"}, {"nobody", from}} {
		if err := v.MergeItems(backups, wrong[0], wrong[1]); err == nil {
			t.Fatalf("merged %v", wrong)
		}
	}
	if err := v.MergeItems("", into, from); err == nil {
		t.Fatal("merged without a backup")
	}
	if err := v.MergeItems(backups, into, from); err != nil {
		t.Fatal(err)
	}
	if kept, _ := os.ReadDir(backups); len(kept) == 0 {
		t.Fatal("no backup")
	}

	merged, err := v.ItemDetail(into)
	if err != nil {
		t.Fatal(err)
	}
	if merged.Title != "Example" || merged.Note != "mine\n\nrecovery: ask" || !merged.Favorite || len(merged.Folders) != 1 || !merged.HasTOTP || len(merged.Passkeys) != 1 {
		t.Fatalf("merged: %+v", merged)
	}
	fields := []string{}
	for _, field := range merged.Fields {
		value, _ := v.Reveal(into, field.UID)
		fields = append(fields, field.Type+"/"+field.Label+"="+value)
	}
	// the account is there as the address, and the page once
	if got := strings.Join(fields, "|"); got != "username/Username=|email/E-mail=me@example.com|password/Password=right|url/Website=https://login.example.com/"+
		"|password/Password (Example)=older|totp/OTP=JBSWY3DPEHPK3PXP|text/Plan=free" {
		t.Fatal(got)
	}
	if password, err := v.LoginPassword(into); err != nil || password != "right" {
		t.Fatalf("fills %q %v", password, err)
	}

	// the site accepts what the merged entry signs, and is offered it once
	signs := func(item string) {
		t.Helper()
		found, err := v.PasskeysFor("example.com")
		if err != nil || len(found) != 1 || found[0].Item != item {
			t.Fatalf("found: %+v %v", found, err)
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
		if !ecdsa.VerifyASN1(public.(*ecdsa.PublicKey), digest[:], signed.Signature) || string(signed.Credential) != string(made.Credential) {
			t.Fatal("the site would refuse it")
		}
	}
	signs(into)
	if err := v.MergeItems(backups, into, from); err == nil {
		t.Fatal("merged from the trash")
	}

	// the other one comes back whole, and merging again adds nothing
	if err := v.SetTrashed(backups, from, false); err != nil {
		t.Fatal(err)
	}
	if err := v.MergeItems(backups, into, from); err != nil {
		t.Fatal(err)
	}
	if again, err := v.ItemDetail(into); err != nil || len(again.Fields) != len(merged.Fields) || len(again.Passkeys) != 1 || again.Note != merged.Note {
		t.Fatalf("merged twice: %+v %v", again, err)
	}
	if err := v.SetTrashed(backups, from, false); err != nil {
		t.Fatal(err)
	}
	if err := v.SetTrashed(backups, into, true); err != nil {
		t.Fatal(err)
	}
	signs(from)
}

func TestMergeLeavesNothingBehind(t *testing.T) {
	v := openCopy(t, false)
	text := "x"
	into, err := v.SaveItem(t.TempDir(), ItemEdit{Title: "A", Fields: []FieldEdit{{Type: "username", Label: "User", Value: &text}}})
	if err != nil {
		t.Fatal(err)
	}
	made, err := v.CreatePasskey(t.TempDir(), passkeyRequest(""))
	if err != nil {
		t.Fatal(err)
	}
	unchanged := func(why string) {
		t.Helper()
		if err := v.MergeItems(t.TempDir(), into, made.Item); err == nil {
			t.Fatal(why)
		}
		a, err := v.ItemDetail(into)
		if err != nil || len(a.Fields) != 1 || a.HasPasskey {
			t.Fatalf("%s: %+v %v", why, a, err)
		}
		if b, err := v.ItemDetail(made.Item); err != nil || b.Trashed {
			t.Fatalf("%s: %+v %v", why, b, err)
		}
	}
	if _, err := v.db.Exec("INSERT INTO attachment (uuid, item_uuid, name, deleted) VALUES ('f', ?, 'scan.pdf', 0)", made.Item); err != nil {
		t.Fatal(err)
	}
	unchanged("lost a file")
	if _, err := v.db.Exec("DELETE FROM attachment"); err != nil {
		t.Fatal(err)
	}
	if _, err := v.db.Exec("UPDATE passkeys SET private_key = x'00112233445566778899aabbccddeeff0011'"); err != nil {
		t.Fatal(err)
	}
	unchanged("lost a passkey")
}
