package main

import (
	"bufio"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"time"

	"github.com/leolionart/enpass-cli/pkg/enpass"
	"github.com/pkg/errors"
	"github.com/sirupsen/logrus"
)

// The helper protocol is one JSON object per line in each direction. It keeps
// the master password off argv and the environment.

type helperRequest struct {
	ID       int                    `json:"id"`
	Method   string                 `json:"method"`
	Password string                 `json:"password,omitempty"`
	UUID     string                 `json:"uuid,omitempty"`
	Field    int64                  `json:"field,omitempty"`
	Title    string                 `json:"title,omitempty"`
	Trashed  bool                   `json:"trashed,omitempty"`
	Item     *enpass.ItemEdit       `json:"item,omitempty"`
	Payload  []byte                 `json:"payload,omitempty"`
	Passkey  *enpass.PasskeyRequest `json:"passkey,omitempty"`
	// sync: the cloud copy, and whether to only look or to accept many removals
	File      string `json:"file,omitempty"`
	Preview   bool   `json:"preview,omitempty"`
	Confirmed bool   `json:"confirmed,omitempty"`
	// init and join: the vault goes to the folder the helper was started with. join and seal_remote: the sign-in.
	Remote *enpass.WebDAV `json:"remote,omitempty"`
	// sync: what seal_remote gave, in place of File
	SealedRemote []byte `json:"sealed_remote,omitempty"`
	// set_icons
	Changes  []enpass.IconChange `json:"changes,omitempty"`
	Pictures [][]byte            `json:"pictures,omitempty"`
	Bulk     *enpass.BulkEdit    `json:"bulk,omitempty"`
	Sets     []enpass.KeySet     `json:"sets,omitempty"`
	Renames  []enpass.Rename     `json:"renames,omitempty"`
	// remove_passkeys; merge_items: the entry that stays, then the one that goes
	UUIDs []string `json:"uuids,omitempty"`
}

type helperResponse struct {
	Repaired int                   `json:"repaired,omitempty"`
	ID       int                   `json:"id"`
	OK       bool                  `json:"ok"`
	Error    string                `json:"error,omitempty"`
	Items    []enpass.Item         `json:"items,omitempty"`
	Detail   *enpass.ItemDetail    `json:"detail,omitempty"`
	Secret   *string               `json:"secret,omitempty"`
	TOTP     *enpass.TOTP          `json:"totp,omitempty"`
	History  []enpass.OldValue     `json:"history,omitempty"`
	Folders  []enpass.Folder       `json:"folders,omitempty"`
	UUID     string                `json:"uuid,omitempty"`
	Data     []byte                `json:"data,omitempty"`
	Passkeys []enpass.PasskeyMatch `json:"passkeys,omitempty"`
	Passkey  *enpass.PasskeyResult `json:"passkey,omitempty"`
	Sync     *enpass.SyncResult    `json:"sync,omitempty"`
}

type helperServer struct {
	vaultPath   string
	keyfilePath string
	// writes are refused without a folder to back the vault up into
	backupDir string
	logLevel  logrus.Level

	vault *enpass.Vault
	dbKey []byte
}

func (s *helperServer) serve(in io.Reader, out io.Writer) error {
	defer s.close()

	scanner := bufio.NewScanner(in)
	scanner.Buffer(make([]byte, 64*1024), 4*1024*1024) // long notes
	encoder := json.NewEncoder(out)
	for scanner.Scan() {
		var request helperRequest
		var response helperResponse
		if err := json.Unmarshal(scanner.Bytes(), &request); err != nil {
			response.Error = "malformed request"
		} else {
			response = s.handle(request)
		}
		if err := encoder.Encode(response); err != nil {
			return err
		}
	}
	return scanner.Err()
}

func (s *helperServer) handle(request helperRequest) helperResponse {
	response := helperResponse{ID: request.ID}
	if err := s.dispatch(request, &response); err != nil {
		return helperResponse{ID: request.ID, Error: err.Error()}
	}
	response.OK = true
	return response
}

func (s *helperServer) dispatch(request helperRequest, response *helperResponse) (err error) {
	if request.Method == "unlock" {
		s.dbKey = nil
		return s.open(&enpass.VaultCredentials{Password: request.Password, KeyfilePath: s.keyfilePath})
	}
	if request.Method == "init" || request.Method == "join" {
		return s.newVault(request, response)
	}
	if request.Method == "list" {
		// reopen so a vault file replaced by Enpass sync is picked up
		if err = s.reopen(); err != nil {
			return err
		}
	}
	if s.vault == nil {
		return errVaultLocked
	}

	switch request.Method {
	case "seal":
		// lets the app tell its own saved permissions from an edited file
		mac := hmac.New(sha256.New, s.dbKey)
		mac.Write([]byte("enpass-companion seal\x00"))
		mac.Write(request.Payload)
		sealed := hex.EncodeToString(mac.Sum(nil))
		response.Secret = &sealed
	case "seal_remote":
		if request.Remote == nil {
			return errors.New("no address given")
		}
		response.Data, err = request.Remote.Seal(s.dbKey)
	case "list":
		response.Items, err = s.vault.ListItems()
	case "detail":
		response.Detail, err = s.vault.ItemDetail(request.UUID)
	case "secret":
		var secret string
		if secret, err = s.vault.LoginPassword(request.UUID); err == nil {
			response.Secret = &secret
		}
	case "reveal":
		var secret string
		if secret, err = s.vault.Reveal(request.UUID, request.Field); err == nil {
			response.Secret = &secret
		}
	case "totp":
		var code enpass.TOTP
		if code, err = s.vault.OneTimeCode(request.UUID, time.Now()); err == nil {
			response.TOTP = &code
		}
	case "passkey_format":
		var format string
		if format, err = s.vault.PasskeyFormat(request.UUID); err == nil {
			response.Secret = &format
		}
	case "history":
		response.History, err = s.vault.History(request.UUID, request.Field)
	case "folders":
		var all []enpass.Folder
		if all, err = s.vault.ListFolders(); err == nil {
			for _, folder := range all {
				if !folder.Deleted {
					response.Folders = append(response.Folders, folder)
				}
			}
		}
	case "passkeys":
		response.Passkeys, err = s.vault.PasskeysFor(request.Title)
	case "sign_passkey":
		if request.Passkey == nil {
			return errors.New("nothing to sign")
		}
		response.Passkey, err = s.vault.SignPasskey(*request.Passkey)
	case "custom_icon":
		response.Data, err = s.vault.CustomIcon(request.UUID)
	case "save", "trash", "purge", "add_folder", "sync", "create_passkey", "remove_passkeys", "rename_passkey", "merge_items", "set_icons", "change_items", "merge_keys", "rename", "repair":
		err = s.write(request, response)
	default:
		err = errors.New("unknown method")
	}
	return err
}

// write uses its own short-lived connection; the one used for reading stays read-only
func (s *helperServer) write(request helperRequest, response *helperResponse) error {
	vault, err := enpass.NewVault(s.vaultPath, s.logLevel)
	if err != nil {
		return err
	}
	if err := vault.Open(&enpass.VaultCredentials{DBKey: s.dbKey}); err != nil {
		return err
	}
	defer vault.Close()

	switch request.Method {
	case "save":
		if request.Item == nil {
			return errors.New("nothing to save")
		}
		response.UUID, err = vault.SaveItem(s.backupDir, *request.Item)
	case "create_passkey":
		if request.Passkey == nil {
			return errors.New("nothing to save")
		}
		response.Passkey, err = vault.CreatePasskey(s.backupDir, *request.Passkey)
	case "remove_passkeys":
		err = vault.RemovePasskeys(s.backupDir, request.UUIDs)
	case "rename_passkey":
		err = vault.RenamePasskey(s.backupDir, request.UUID, request.Title)
	case "merge_items":
		if len(request.UUIDs) != 2 {
			return errors.New("two entries are needed")
		}
		err = vault.MergeItems(s.backupDir, request.UUIDs[0], request.UUIDs[1])
	case "set_icons":
		err = vault.SetIcons(s.backupDir, request.Changes, request.Pictures)
	case "trash":
		err = vault.SetTrashed(s.backupDir, request.UUID, request.Trashed)
	case "change_items":
		if request.Bulk == nil {
			return errors.New("nothing to change")
		}
		err = vault.ChangeItems(s.backupDir, *request.Bulk)
	case "rename":
		err = vault.RenameItems(s.backupDir, request.Renames)
	case "merge_keys":
		var created []string
		if created, err = vault.MergeKeys(s.backupDir, request.Sets); err == nil {
			response.UUID = created[0]
		}
	case "repair":
		response.Repaired, err = vault.RepairPictures(s.backupDir)
	case "purge":
		err = vault.PurgeItem(s.backupDir, request.UUID)
	case "add_folder":
		response.UUID, err = vault.AddFolder(s.backupDir, request.Title)
	case "sync":
		var store enpass.SyncStore = enpass.SyncFolderFile(request.File)
		if request.SealedRemote != nil {
			if store, err = enpass.OpenWebDAV(request.SealedRemote, s.dbKey); err != nil {
				return err
			}
		}
		var result enpass.SyncResult
		result, err = vault.Sync(s.backupDir, store, s.dbKey, enpass.SyncOptions{Preview: request.Preview, Confirmed: request.Confirmed})
		response.Sync = &result
	}
	return err
}

// newVault makes a vault and opens it. A joined one also gives the sealed sign-in back.
func (s *helperServer) newVault(request helperRequest, response *helperResponse) error {
	if s.vaultPath == "" || s.vault != nil {
		return errors.New("a new vault needs a folder of its own")
	}
	var err error
	if request.Method == "init" {
		err = enpass.CreateVault(s.vaultPath, request.Title, request.Password)
	} else if request.Remote == nil {
		err = errors.New("no address given")
	} else {
		err = enpass.JoinVault(s.vaultPath, request.Remote, request.Password)
	}
	if err != nil {
		return err
	}
	if err := s.open(&enpass.VaultCredentials{Password: request.Password}); err != nil {
		return err
	}
	if request.Remote != nil {
		response.Data, err = request.Remote.Seal(s.dbKey)
	}
	return err
}

func (s *helperServer) open(credentials *enpass.VaultCredentials) error {
	s.close()

	vault, err := enpass.NewVault(s.vaultPath, s.logLevel)
	if err != nil {
		return err
	}
	vault.ReadOnly = true
	if err := vault.Open(credentials); err != nil {
		vault.Close()
		return err
	}

	s.vault = vault
	s.dbKey = credentials.DBKey
	return nil
}

func (s *helperServer) reopen() error {
	if s.dbKey == nil {
		return errVaultLocked
	}
	return s.open(&enpass.VaultCredentials{DBKey: s.dbKey})
}

func (s *helperServer) close() {
	if s.vault != nil {
		s.vault.Close()
		s.vault = nil
	}
}
