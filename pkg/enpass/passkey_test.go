package enpass

import "testing"

func TestPasskeysAreListedWithoutTheirKey(t *testing.T) {
	v := openCopy(t, false)
	before := only(t, v)
	if before.HasPasskey || len(before.Passkeys) != 0 {
		t.Fatalf("a vault without the table has no passkeys: %+v", before.Passkeys)
	}
	for _, query := range []string{
		`CREATE TABLE passkey (uuid TEXT, item_uuid TEXT, relying_party_id TEXT, relying_party_name TEXT, user_display_name TEXT,
			private_key BLOB, created_at INTEGER, last_used_time INTEGER, trashed INTEGER, deleted INTEGER)`,
		`INSERT INTO passkey VALUES ('a', '` + before.UUID + `', 'example.com', 'Example', 'me', x'00ff', 100, 200, 0, 0),
			('b', '` + before.UUID + `', '', '', '', x'', 50, 0, 0, 1), ('c', '` + before.UUID + `', 'old.example', '', '', x'', 50, 0, 1, 0),
			('d', 'another', 'other.example', '', '', x'', 50, NULL, 0, 0)`,
	} {
		if _, err := v.db.Exec(query); err != nil {
			t.Fatal(err)
		}
	}
	after := only(t, v)
	if !after.HasPasskey || len(after.Passkeys) != 1 || after.Passkeys[0] != (Passkey{"", "example.com", "me", 100, 200}) {
		t.Fatalf("passkeys: %+v", after.Passkeys)
	}
}

func TestUnknownPasskeyTableIsIgnored(t *testing.T) {
	v := openCopy(t, false)
	if _, err := v.db.Exec("CREATE TABLE passkey_v9 (id TEXT, data BLOB)"); err != nil {
		t.Fatal(err)
	}
	if only(t, v).HasPasskey {
		t.Fatal("made up a passkey")
	}
}
