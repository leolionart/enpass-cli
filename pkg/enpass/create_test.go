package enpass

import (
	"bytes"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	"github.com/sirupsen/logrus"
)

const newPassword = "mật khẩu đủ dài"

func openNew(t *testing.T, folder, password string) (*Vault, []byte) {
	t.Helper()
	v, err := NewVault(folder, logrus.ErrorLevel)
	if err != nil {
		t.Fatal(err)
	}
	credentials := &VaultCredentials{Password: password}
	if err := v.Open(credentials); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(v.Close)
	return v, credentials.DBKey
}

func newVaultFolder(t *testing.T) string {
	t.Helper()
	folder := filepath.Join(t.TempDir(), "Vaults", "primary")
	if err := CreateVault(folder, "Thử", newPassword); err != nil {
		t.Fatal(err)
	}
	return folder
}

func TestCreateMatchesEnpass(t *testing.T) {
	made, _ := openNew(t, newVaultFolder(t), newPassword)
	real := openCopy(t, true)
	for _, query := range []string{
		"SELECT type || name || coalesce(sql, '') FROM sqlite_master ORDER BY name",
		"SELECT verison_key || verison_value FROM versions ORDER BY 1",
		"SELECT ID || Version || Signature || Hash || typeof(Signature) || typeof(Hash) || typeof(Info) || length(Info) || length(Sync_UUID) FROM Identity",
		"PRAGMA page_size", "PRAGMA auto_vacuum", "PRAGMA encoding", "PRAGMA user_version", "PRAGMA journal_mode",
	} {
		a, err := queryStrings(made.db, query)
		if err != nil {
			t.Fatal(err)
		}
		b, err := queryStrings(real.db, query)
		if err != nil {
			t.Fatal(err)
		}
		if len(a) == 0 || strings.Join(a, "\n") != strings.Join(b, "\n") {
			t.Errorf("%s:\n%v\n%v", query, a, b)
		}
	}
	if made.vaultInfo.KDFIterations != real.vaultInfo.KDFIterations || made.vaultInfo.VaultVersion != real.vaultInfo.VaultVersion {
		t.Errorf("headers differ: %+v %+v", made.vaultInfo, real.vaultInfo)
	}
}

func TestCreatedVaultHoldsEntries(t *testing.T) {
	folder := newVaultFolder(t)
	v, _ := openNew(t, folder, newPassword)
	id := addLogin(t, v, "GitHub", "bí mật")
	if got, err := v.LoginPassword(id); err != nil || got != "bí mật" {
		t.Fatalf("%q %v", got, err)
	}
	v.Close()
	wrong, _ := NewVault(folder, logrus.ErrorLevel)
	if wrong.Open(&VaultCredentials{Password: newPassword + "x"}) == nil {
		t.Fatal("opens with a wrong password")
	}
	content, _ := os.ReadFile(filepath.Join(folder, vaultFileName))
	if bytes.Contains(content, []byte("GitHub")) || bytes.Contains(content, []byte("SQLite format")) {
		t.Fatal("the database is not encrypted")
	}
}

func TestCreateRefuses(t *testing.T) {
	folder := newVaultFolder(t)
	before, _ := os.ReadFile(filepath.Join(folder, vaultFileName))
	if CreateVault(folder, "B", newPassword) == nil {
		t.Fatal("replaced a vault")
	}
	if after, _ := os.ReadFile(filepath.Join(folder, vaultFileName)); !bytes.Equal(before, after) {
		t.Fatal("the vault changed")
	}
	for _, try := range [][2]string{{"A", "short"}, {" ", newPassword}, {strings.Repeat("x", 1000), newPassword}} {
		other := filepath.Join(t.TempDir(), "x")
		if CreateVault(other, try[0], try[1]) == nil {
			t.Fatalf("accepted %q", try)
		}
		if _, err := os.Stat(other); !os.IsNotExist(err) {
			t.Fatal("left something behind")
		}
	}
}

// davServer is a WebDAV server as small as the client needs, which like many ignores conditions.
type davServer struct {
	sync.Mutex
	files    map[string][]byte
	folders  map[string]bool
	redirect bool
}

func (d *davServer) ServeHTTP(out http.ResponseWriter, in *http.Request) {
	d.Lock()
	defer d.Unlock()
	if user, password, _ := in.BasicAuth(); user != "admin" || password != "dav" {
		out.WriteHeader(http.StatusUnauthorized)
		return
	}
	if d.redirect {
		http.Redirect(out, in, "https://example.com/", http.StatusFound)
		return
	}
	switch in.Method {
	case http.MethodGet:
		content, ok := d.files[in.URL.Path]
		if !ok {
			out.WriteHeader(http.StatusNotFound)
			return
		}
		_, _ = out.Write(content)
	case "MKCOL":
		parent := in.URL.Path[:strings.LastIndex(strings.TrimSuffix(in.URL.Path, "/"), "/")+1]
		switch {
		case !d.folders[parent]:
			out.WriteHeader(http.StatusConflict)
		case d.folders[in.URL.Path]:
			out.WriteHeader(http.StatusMethodNotAllowed)
		default:
			d.folders[in.URL.Path] = true
			out.WriteHeader(http.StatusCreated)
		}
	case http.MethodPut:
		d.files[in.URL.Path], _ = io.ReadAll(in.Body)
		out.WriteHeader(http.StatusCreated)
	}
}

func startDAV(t *testing.T) (*davServer, *WebDAV) {
	server := &davServer{files: map[string][]byte{}, folders: map[string]bool{"/": true, "/vault-2/": true}}
	listening := httptest.NewServer(server)
	t.Cleanup(listening.Close)
	return server, &WebDAV{URL: listening.URL, User: "admin", Password: "dav"}
}

func TestVaultTravelsThroughWebDAV(t *testing.T) {
	server, remote := startDAV(t)
	a, key := openNew(t, newVaultFolder(t), newPassword)
	fromA := addLogin(t, a, "A", "một")
	backups := t.TempDir()

	if err := JoinVault(filepath.Join(t.TempDir(), "b"), remote, newPassword); err == nil {
		t.Fatal("joined a vault that is not there")
	}
	for _, options := range []SyncOptions{{}, {Preview: true}, {Preview: true, Confirmed: true}} {
		r, err := a.Sync(backups, remote, key, options)
		if err != nil || !r.First || !r.NeedsConfirmation || r.Outgoing != 1 || len(server.files) != 0 {
			t.Fatalf("%+v %v", r, err)
		}
	}
	if r, err := a.Sync(backups, remote, key, SyncOptions{Confirmed: true}); err != nil || !r.First || r.NeedsConfirmation {
		t.Fatalf("%+v %v", r, err)
	}
	if len(server.files["/Enpass/vault.enpassdbsync"]) == 0 {
		t.Fatal("not where Enpass looks for it")
	}

	folder := filepath.Join(t.TempDir(), "b")
	if err := JoinVault(folder, remote, "sai mật khẩu"); err == nil {
		t.Fatal("joined with a wrong password")
	}
	if err := JoinVault(folder, remote, newPassword); err != nil {
		t.Fatal(err)
	}
	b, keyB := openNew(t, folder, newPassword)
	if got, err := b.LoginPassword(fromA); err != nil || got != "một" {
		t.Fatalf("%q %v", got, err)
	}
	fromB := addLogin(t, b, "B", "hai")
	for _, step := range []struct {
		v   *Vault
		key []byte
	}{{b, keyB}, {a, key}, {b, keyB}} {
		if _, err := step.v.Sync(backups, remote, step.key, SyncOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	if got, err := a.LoginPassword(fromB); err != nil || got != "hai" {
		t.Fatalf("%q %v", got, err)
	}
	if r, err := a.Sync(backups, remote, key, SyncOptions{Preview: true}); err != nil || r != (SyncResult{}) {
		t.Fatalf("did not settle: %+v %v", r, err)
	}

	// another new vault, even with the same password, is not merged in
	other, otherKey := openNew(t, newVaultFolder(t), newPassword)
	if _, err := other.Sync(backups, remote, otherKey, SyncOptions{Confirmed: true}); err == nil {
		t.Fatal("merged two vaults")
	}
	// but has room in a folder of its own
	second := &WebDAV{URL: remote.URL + "/vault-2/", User: "admin", Password: "dav"}
	if _, err := other.Sync(backups, second, otherKey, SyncOptions{Confirmed: true}); err != nil || len(server.files["/vault-2/Enpass/vault.enpassdbsync"]) == 0 {
		t.Fatal(err)
	}
	missing := &WebDAV{URL: remote.URL + "/typo", User: "admin", Password: "dav"}
	if _, err := other.Sync(backups, missing, otherKey, SyncOptions{Confirmed: true}); err == nil || len(server.files) != 2 {
		t.Fatal("wrote to a folder that does not exist")
	}
}

func TestFirstCopyLeavesOutWhatIsLocal(t *testing.T) {
	_, remote := startDAV(t)
	v := openCopy(t, false)
	credentials := &VaultCredentials{Password: testPassword}
	if err := v.generateAndSetDBKey(credentials); err != nil {
		t.Fatal(err)
	}
	if _, err := v.Sync(t.TempDir(), remote, credentials.DBKey, SyncOptions{Confirmed: true}); err != nil {
		t.Fatal(err)
	}
	folder := filepath.Join(t.TempDir(), "b")
	if err := JoinVault(folder, remote, testPassword); err != nil {
		t.Fatal(err)
	}
	joined, _ := openNew(t, folder, testPassword)
	for _, table := range []string{"vault_info", "preferences"} {
		if left, _ := queryStrings(joined.db, "SELECT count(*) FROM "+table); left[0] != "0" {
			t.Errorf("%s went along", table)
		}
		if here, _ := queryStrings(v.db, "SELECT count(*) FROM "+table); here[0] == "0" {
			t.Errorf("%s was emptied here", table)
		}
	}
}

func TestWebDAVStopsWhenInDoubt(t *testing.T) {
	server, remote := startDAV(t)
	if err := remote.Write(nil, []byte("one")); err != nil {
		t.Fatal(err)
	}
	if remote.Write(nil, []byte("two")) == nil || remote.Write([]byte("zero"), []byte("two")) == nil {
		t.Fatal("replaced a copy it had not seen")
	}
	if err := remote.Write([]byte("one"), []byte("two")); err != nil {
		t.Fatal(err)
	}
	if got, err := remote.Read(); err != nil || string(got) != "two" {
		t.Fatalf("%q %v", got, err)
	}
	wrong := &WebDAV{URL: remote.URL, User: "admin", Password: "x"}
	if _, err := wrong.Read(); err == nil || !strings.Contains(err.Error(), "user name or password") {
		t.Fatal(err)
	}
	server.redirect = true
	if _, err := remote.Read(); err == nil || !strings.Contains(err.Error(), "another address") {
		t.Fatal(err)
	}
	for _, address := range []string{"", "dav.example.com", "http://dav.example.com", "https://a:b@dav.example.com", "ftp://localhost"} {
		if _, err := (&WebDAV{URL: address}).file(); err == nil {
			t.Errorf("accepted %q", address)
		}
	}
	for address, want := range map[string]string{
		"https://d.x":            "https://d.x/Enpass/vault.enpassdbsync",
		" https://d.x/vault-2/ ": "https://d.x/vault-2/Enpass/vault.enpassdbsync",
		"https://d.x/a%20b/Enpass/vault.enpassdbsync": "https://d.x/a%20b/Enpass/vault.enpassdbsync",
	} {
		if got, err := (&WebDAV{URL: address}).file(); err != nil || got.String() != want {
			t.Errorf("%q: %v %v", address, got, err)
		}
	}
}

func TestWebDAVSignInIsSealed(t *testing.T) {
	key := bytes.Repeat([]byte{1}, 64)
	sealed, err := WebDAV{URL: "https://d.x", User: "admin", Password: "dav-secret"}.Seal(key)
	if err != nil || bytes.Contains(sealed, []byte("dav-secret")) {
		t.Fatal("not sealed", err)
	}
	if got, err := OpenWebDAV(sealed, key); err != nil || got.Password != "dav-secret" {
		t.Fatalf("%+v %v", got, err)
	}
	if _, err := OpenWebDAV(sealed, bytes.Repeat([]byte{2}, 64)); err == nil {
		t.Fatal("opens with another vault")
	}
}
