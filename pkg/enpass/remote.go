package enpass

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"path"
	"strings"
	"time"

	"github.com/pkg/errors"
)

const (
	syncFileName   = "vault.enpassdbsync"
	syncFolderName = "Enpass"
	// far above any vault, attachments are not in this file
	syncFileLimit = 256 << 20
)

// ErrNoSyncFile means the place can be reached, but no vault was put there yet.
var ErrNoSyncFile = errors.New("there is no vault at this address yet")

// SyncStore is where the cloud copy lives.
type SyncStore interface {
	// Read returns ErrNoSyncFile when there is no copy yet.
	Read() ([]byte, error)
	// Write replaces the copy, which must still be `before`. A nil `before` means there must be none.
	Write(before, after []byte) error
}

var errSyncChanged = errors.New("the cloud copy changed during the sync, it will be merged next time")

// SyncFolderFile is a copy in a folder on this computer.
type SyncFolderFile string

func (f SyncFolderFile) Read() ([]byte, error) {
	content, err := os.ReadFile(string(f))
	return content, errors.Wrap(err, "could not read the sync file")
}

func (f SyncFolderFile) Write(before, after []byte) error {
	current, err := os.ReadFile(string(f))
	if err != nil {
		return err
	}
	if !bytes.Equal(current, before) {
		return errSyncChanged
	}
	// written in place: replacing the file could give it a new identity in the cloud, and Enpass would lose it
	out, err := os.OpenFile(string(f), os.O_WRONLY|os.O_TRUNC, 0)
	if err != nil {
		return err
	}
	_, err = out.Write(after)
	if err == nil {
		err = out.Sync()
	}
	if closing := out.Close(); err == nil {
		err = closing
	}
	if err == nil {
		if current, err = os.ReadFile(string(f)); err == nil && !bytes.Equal(current, after) {
			err = errors.New("the written file does not match")
		}
	}
	return err
}

// WebDAV is a copy on a WebDAV server, in the place Enpass uses: <URL>/Enpass/vault.enpassdbsync.
type WebDAV struct {
	URL      string `json:"url"`
	User     string `json:"user"`
	Password string `json:"password"`

	etag string
}

var webDAVClient = &http.Client{
	Timeout: 90 * time.Second,
	// following one could send the password elsewhere, or turn a PUT into a GET
	CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
}

// file is the address of the sync file. The URL is the one typed into Enpass; that of the file itself works too.
func (w *WebDAV) file() (*url.URL, error) {
	address, err := url.Parse(strings.TrimSpace(w.URL))
	if err != nil || address.Host == "" {
		return nil, errors.New("this is not a web address")
	}
	if address.User != nil || address.RawQuery != "" || address.Fragment != "" {
		return nil, errors.New("the web address must hold neither a password nor a query")
	}
	local := address.Hostname() == "localhost"
	if ip := net.ParseIP(address.Hostname()); ip != nil {
		local = ip.IsLoopback()
	}
	if address.Scheme != "https" && !(address.Scheme == "http" && local) {
		return nil, errors.New("the web address must start with https://, or the password could be read on the way")
	}
	if path.Base(address.Path) != syncFileName {
		address = address.JoinPath(syncFolderName, syncFileName)
	}
	return address, nil
}

func (w *WebDAV) do(method string, address *url.URL, content []byte, headers map[string]string) (int, http.Header, []byte, error) {
	var body io.Reader
	if content != nil {
		body = bytes.NewReader(content)
	}
	request, err := http.NewRequest(method, address.String(), body)
	if err != nil {
		return 0, nil, nil, err
	}
	request.SetBasicAuth(w.User, w.Password)
	request.Header.Set("User-Agent", "enpass-cli")
	// a proxy must not answer with an old copy
	request.Header.Set("Cache-Control", "no-cache")
	for name, value := range headers {
		request.Header.Set(name, value)
	}
	response, err := webDAVClient.Do(request)
	if err != nil {
		return 0, nil, nil, errors.Wrap(err, "could not reach the WebDAV server")
	}
	defer response.Body.Close()
	answer, err := io.ReadAll(io.LimitReader(response.Body, syncFileLimit+1))
	if err != nil {
		return 0, nil, nil, errors.Wrap(err, "the WebDAV server broke off")
	}
	if len(answer) > syncFileLimit {
		return 0, nil, nil, errors.New("the file on the WebDAV server is too large")
	}
	switch status := response.StatusCode; {
	case status == http.StatusUnauthorized:
		return status, nil, nil, errors.New("the WebDAV server does not accept this user name or password")
	case status >= 300 && status < 400:
		return status, nil, nil, errors.New("the WebDAV server sends to another address, use that one: " + response.Header.Get("Location"))
	}
	return response.StatusCode, response.Header, answer, nil
}

func webDAVError(action string, status int) error {
	return errors.Errorf("the WebDAV server did not %s: %d %s", action, status, http.StatusText(status))
}

func (w *WebDAV) Read() ([]byte, error) {
	address, err := w.file()
	if err != nil {
		return nil, err
	}
	status, header, content, err := w.do(http.MethodGet, address, nil, nil)
	if err != nil {
		return nil, err
	}
	switch status {
	case http.StatusOK:
		w.etag = header.Get("ETag")
		return content, nil
	case http.StatusNotFound:
		return nil, ErrNoSyncFile
	}
	return nil, webDAVError("hand over the vault", status)
}

func (w *WebDAV) Write(before, after []byte) error {
	address, err := w.file()
	if err != nil {
		return err
	}
	// not every server checks the condition sent along, so look again right before writing
	condition := map[string]string{"Content-Type": "application/octet-stream"}
	switch current, err := w.Read(); {
	case errors.Is(err, ErrNoSyncFile) && before == nil:
		condition["If-None-Match"] = "*"
		if err := w.makeFolder(address); err != nil {
			return err
		}
	case err != nil:
		return err
	case before == nil || !bytes.Equal(current, before):
		return errSyncChanged
	case strings.HasPrefix(w.etag, `"`):
		condition["If-Match"] = w.etag
	}
	status, _, _, err := w.do(http.MethodPut, address, after, condition)
	if err != nil {
		return err
	}
	switch status {
	case http.StatusOK, http.StatusCreated, http.StatusNoContent:
	case http.StatusPreconditionFailed, http.StatusLocked:
		return errSyncChanged
	default:
		return webDAVError("take the vault", status)
	}
	written, err := w.Read()
	if err != nil {
		return err
	}
	if !bytes.Equal(written, after) {
		return errors.New("the written file does not match")
	}
	return nil
}

// makeFolder makes the folder of the file, not the ones above: a wrong address should be noticed.
func (w *WebDAV) makeFolder(file *url.URL) error {
	folder := file.JoinPath("..")
	folder.Path = strings.TrimSuffix(folder.Path, "/") + "/"
	if folder.Path == "/" {
		return nil
	}
	status, _, _, err := w.do("MKCOL", folder, nil, nil)
	if err != nil {
		return err
	}
	switch status {
	case http.StatusCreated, http.StatusOK, http.StatusMethodNotAllowed: // the last one: it is there already
		return nil
	case http.StatusConflict, http.StatusNotFound:
		return errors.New("the folder in this web address does not exist on the WebDAV server")
	}
	return webDAVError("make the folder", status)
}

// Seal encrypts the sign-in to a key only the open vault gives, so it can be kept in a plain file.
func (w WebDAV) Seal(dbKey []byte) ([]byte, error) {
	if _, err := w.file(); err != nil {
		return nil, err
	}
	box, err := remoteBox(dbKey)
	if err != nil {
		return nil, err
	}
	text, err := json.Marshal(w)
	if err != nil {
		return nil, err
	}
	nonce := make([]byte, box.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		return nil, err
	}
	return box.Seal(nonce, nonce, text, nil), nil
}

// OpenWebDAV is the reverse of Seal.
func OpenWebDAV(sealed, dbKey []byte) (*WebDAV, error) {
	box, err := remoteBox(dbKey)
	if err != nil {
		return nil, err
	}
	problem := errors.New("the saved WebDAV sign-in does not belong to this vault, connect again")
	if len(sealed) < box.NonceSize() {
		return nil, problem
	}
	text, err := box.Open(nil, sealed[:box.NonceSize()], sealed[box.NonceSize():], nil)
	if err != nil {
		return nil, problem
	}
	remote := &WebDAV{}
	return remote, json.Unmarshal(text, remote)
}

func remoteBox(dbKey []byte) (cipher.AEAD, error) {
	if len(dbKey) == 0 {
		return nil, errors.New("vault is locked")
	}
	mac := hmac.New(sha256.New, dbKey)
	mac.Write([]byte("enpass-cli webdav sign-in\x00"))
	block, err := aes.NewCipher(mac.Sum(nil))
	if err != nil {
		return nil, err
	}
	return cipher.NewGCM(block)
}
