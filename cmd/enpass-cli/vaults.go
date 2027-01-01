package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/leolionart/enpass-cli/pkg/enpass"
	"github.com/pkg/errors"
	"github.com/sirupsen/logrus"
)

// init, join and sync make a vault and keep it the same on several devices without the Enpass app.

func webDAVFrom(logger *logrus.Logger, args *Args) (*enpass.WebDAV, error) {
	remote := &enpass.WebDAV{URL: *args.webDAV, User: *args.webDAVUser, Password: os.Getenv("ENPASS_WEBDAV_PASSWORD")}
	if remote.URL == "" {
		return nil, errors.New("where is the vault? Give -webdav or ENPASS_WEBDAV_URL")
	}
	if command := os.Getenv("ENPASS_WEBDAV_PASSWORD_COMMAND"); remote.Password == "" && command != "" {
		var err error
		if remote.Password, err = getPasswordFromCommand(command, runCommand); err != nil {
			return nil, errors.Wrap(err, "ENPASS_WEBDAV_PASSWORD_COMMAND failed")
		}
	}
	if remote.Password == "" {
		remote.Password = prompt(logger, args, "WebDAV password")
	}
	return remote, nil
}

// syncStoreFrom is the WebDAV address, or the path of a vault.enpassdbsync file on this machine.
func syncStoreFrom(logger *logrus.Logger, args *Args) (enpass.SyncStore, error) {
	if place := *args.webDAV; place != "" && !strings.Contains(place, "://") {
		return enpass.SyncFolderFile(place), nil
	}
	return webDAVFrom(logger, args)
}

func runNewVault(logger *logrus.Logger, out io.Writer, args *Args) error {
	// never the default place: that one belongs to the Enpass app
	folder := *args.vaultPath
	if len(args.filters) > 0 {
		folder = args.filters[0]
	}
	if folder == "" || len(args.filters) > 1 {
		return errors.Errorf("give one folder for the vault: enpass-cli [flags] %s <folder>", args.command)
	}
	if args.command == cmdJoin {
		remote, err := syncStoreFrom(logger, args)
		if err != nil {
			return err
		}
		if err := enpass.JoinVault(folder, remote, assembleVaultCredentials(logger, args, nil).Password); err != nil {
			return err
		}
	} else {
		typed := os.Getenv("ENPASS_MASTER_PASSWORD") == "" && os.Getenv("MASTERPW") == "" &&
			*args.passwordCmd == "" && os.Getenv("ENPASS_PASSWORD_COMMAND") == ""
		password := assembleVaultCredentials(logger, args, nil).Password
		if typed && !*args.nonInteractive && prompt(logger, args, "the same password again") != password {
			return errors.New("the two passwords differ")
		}
		if err := enpass.CreateVault(folder, firstNonEmpty(*args.title, "Primary"), password); err != nil {
			return err
		}
	}
	if absolute, err := filepath.Abs(folder); err == nil {
		folder = absolute
	}
	_, err := fmt.Fprintf(out, "The vault is in %s\nUse it with -vault or ENPASS_VAULT. Nobody can restore a lost master password.\n", folder)
	return err
}

func runSync(logger *logrus.Logger, out io.Writer, vault *enpass.Vault, dbKey []byte, args *Args) error {
	remote, err := syncStoreFrom(logger, args)
	if err != nil {
		return err
	}
	backups, err := backupFolder()
	if err != nil {
		return err
	}
	result, err := vault.Sync(backups, remote, dbKey, enpass.SyncOptions{Preview: *args.dryRun, Confirmed: *args.force})
	if err != nil {
		return err
	}
	if *args.jsonOutput {
		if err := json.NewEncoder(out).Encode(result); err != nil {
			return err
		}
	} else {
		fmt.Fprintln(out, describeSync(result, *args.dryRun))
	}
	if !result.NeedsConfirmation || *args.dryRun {
		return nil
	}
	if result.First {
		return errors.New("nothing was written: there is no vault at this address yet. If the address is right, run again with -force to put this one there")
	}
	return errors.New("nothing was written: many entries would be removed. Run again with -force if that is right")
}

func backupFolder() (string, error) {
	if folder := os.Getenv("ENPASS_BACKUP_DIR"); folder != "" {
		return folder, nil
	}
	config, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(config, "enpass-cli", "backups"), nil
}

func describeSync(r enpass.SyncResult, preview bool) string {
	text := "Received"
	sent := "sent"
	if preview || r.NeedsConfirmation {
		text, sent = "Would receive", "send"
	}
	text = fmt.Sprintf("%s %d and %s %d entries", text, r.Incoming, sent, r.Outgoing)
	if r.RemovedHere+r.RemovedThere > 0 {
		text += fmt.Sprintf(", removing %d here and %d there", r.RemovedHere, r.RemovedThere)
	}
	if r.Attachments > 0 {
		text += fmt.Sprintf("; %d attached files stay behind", r.Attachments)
	}
	return text + "."
}
