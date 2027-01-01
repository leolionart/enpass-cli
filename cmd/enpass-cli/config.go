package main

import (
	"bufio"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"github.com/leolionart/enpass-cli/pkg/enpass"
	"github.com/pkg/errors"
	"github.com/sirupsen/logrus"
)

// A machine that only reads keys, such as a server, keeps its settings in a file and stays up to date by itself.

const syncStampFile = ".last-sync"

// configPath is ENPASS_CONFIG, or enpass-cli/config in the configuration folder of the account.
func configPath() string {
	if path := os.Getenv("ENPASS_CONFIG"); path != "" {
		return path
	}
	folder, err := os.UserConfigDir()
	if err != nil {
		return ""
	}
	return filepath.Join(folder, "enpass-cli", "config")
}

// loadConfig sets the ENPASS_ variables written in the file, unless the environment already has them.
func loadConfig(path string) error {
	file, err := os.Open(path)
	if os.IsNotExist(err) || path == "" {
		return nil
	}
	if err != nil {
		return errors.Wrap(err, "could not read the config file")
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return err
	}
	// it holds commands that are run, so nobody else may change it
	if runtime.GOOS != "windows" && info.Mode().Perm()&0o022 != 0 {
		return errors.Errorf("others can write to %s, run: chmod 600 %s", path, path)
	}
	lines := bufio.NewScanner(file)
	for number := 1; lines.Scan(); number++ {
		line := strings.TrimSpace(lines.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		name, value, found := strings.Cut(line, "=")
		name = strings.TrimSpace(name)
		if !found || !strings.HasPrefix(name, "ENPASS_") {
			return errors.Errorf("%s line %d: expected ENPASS_NAME=value", path, number)
		}
		value = strings.TrimSpace(value)
		if len(value) > 1 && (value[0] == '"' || value[0] == '\'') && value[len(value)-1] == value[0] {
			value = value[1 : len(value)-1]
		}
		if _, set := os.LookupEnv(name); !set {
			if err := os.Setenv(name, value); err != nil {
				return err
			}
		}
	}
	return lines.Err()
}

// autoSync merges with the synced copy when ENPASS_SYNC_MAX_AGE is set and the last time is older than that,
// or at once when forced, around a change. A problem is only a warning: the copy on this machine still works.
func autoSync(logger *logrus.Logger, vault *enpass.Vault, dbKey []byte, args *Args, forced bool) {
	setting := os.Getenv("ENPASS_SYNC_MAX_AGE")
	if setting == "" {
		return
	}
	maxAge, err := time.ParseDuration(setting)
	if err != nil {
		logger.Warnf("not synced: ENPASS_SYNC_MAX_AGE is not a duration such as 5m: %q", setting)
		return
	}
	stamp := filepath.Join(*args.vaultPath, syncStampFile)
	if info, err := os.Stat(stamp); !forced && err == nil && time.Since(info.ModTime()) < maxAge {
		return
	}
	// never ask for the WebDAV password in the middle of another command
	quiet := *args
	silent := true
	quiet.nonInteractive = &silent
	remote, err := syncStoreFrom(logger, &quiet)
	if err == nil {
		var backups string
		if backups, err = backupFolder(); err == nil {
			var result enpass.SyncResult
			if result, err = vault.Sync(backups, remote, dbKey, enpass.SyncOptions{}); err == nil && result.NeedsConfirmation {
				err = errors.New("the sync needs your confirmation, run: enpass-cli sync")
			}
		}
	}
	if err != nil {
		logger.Warnf("not synced, only the copy on this machine is used: %v", err)
		return
	}
	if err := os.WriteFile(stamp, nil, 0o600); err != nil {
		logger.Warnf("could not note the time of the sync: %v", err)
	}
}
