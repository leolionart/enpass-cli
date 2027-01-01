package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/leolionart/enpass-cli/pkg/enpass"
	"github.com/pkg/errors"
)

var errVaultLocked = errors.New("vault is locked")

// long enough for the user to read the approval dialog and answer it
const requestTimeout = 2 * time.Minute

type agentRequest struct {
	Query string `json:"query"`
	Login string `json:"login,omitempty"`
	Field string `json:"field"`
	// for a new entry
	Value string `json:"value,omitempty"`
	URL   string `json:"url,omitempty"`
	Note  string `json:"note,omitempty"`
	// for new pictures
	Changes  []enpass.IconChange `json:"changes,omitempty"`
	Pictures [][]byte            `json:"pictures,omitempty"`
	Replace  bool                `json:"replace,omitempty"`
	// for entries to move to the trash
	Tidy []tidyEntry `json:"tidy,omitempty"`
	// for entries to get another title
	Rename []enpass.Rename `json:"rename,omitempty"`
	// for keys to put into one entry
	Merge []keyMerge `json:"merge,omitempty"`
}

type agentResponse struct {
	OK    bool   `json:"ok"`
	Value string `json:"value,omitempty"`
	Error string `json:"error,omitempty"`
}

func agentSocketPath() (string, error) {
	if path := os.Getenv("ENPASS_AGENT_SOCKET"); path != "" {
		return path, nil
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(home, "Library/Application Support/EnpassCompanion/agent.sock"), nil
}

// runRequest asks the running companion app for one field of one entry
func runRequest(out io.Writer, args *Args) error {
	if len(args.filters) < 1 || len(args.filters) > 2 {
		return errors.New("usage: enpass-cli [-field password|login|totp] request <exact title> [login]")
	}
	request := agentRequest{Query: args.filters[0], Field: *args.field}
	if len(args.filters) == 2 {
		request.Login = args.filters[1]
	}

	value, err := askCompanion(request)
	if err != nil {
		return err
	}
	_, err = fmt.Fprintln(out, value)
	return err
}

func askCompanion(request agentRequest) (string, error) {
	return askCompanionFor(request, requestTimeout)
}

func askCompanionFor(request agentRequest, timeout time.Duration) (string, error) {
	path, err := agentSocketPath()
	if err != nil {
		return "", err
	}
	conn, err := net.DialTimeout("unix", path, 5*time.Second)
	if err != nil {
		return "", errors.Wrap(err, "could not reach Enpass Companion, is it running?")
	}
	defer conn.Close()
	if err := conn.SetDeadline(time.Now().Add(timeout)); err != nil {
		return "", err
	}

	if err := json.NewEncoder(conn).Encode(request); err != nil {
		return "", errors.Wrap(err, "could not send request")
	}
	var response agentResponse
	if err := json.NewDecoder(bufio.NewReader(conn)).Decode(&response); err != nil {
		return "", errors.Wrap(err, "no answer from Enpass Companion")
	}
	if !response.OK {
		return "", errors.New(response.Error)
	}
	return response.Value, nil
}

// useCompanion reports that the running app should answer, so that unlocking it once is enough for the
// command line too. Giving a vault, a master password or a PIN means working alone, as does ENPASS_NO_APP.
func useCompanion(goos string, args *Args) bool {
	if goos != "darwin" || os.Getenv("ENPASS_NO_APP") != "" || *args.vaultPath != "" || *args.pinEnable || *args.keyFilePath != "" {
		return false
	}
	for _, name := range []string{"MASTERPW", "ENPASS_MASTER_PASSWORD", "ENPASS_PASSWORD_COMMAND"} {
		if os.Getenv(name) != "" {
			return false
		}
	}
	if *args.passwordCmd != "" {
		return false
	}
	// only what the app can answer in the same way
	switch args.command {
	case cmdList, cmdSearch, cmdCreate, cmdEdit, cmdTrash, cmdSync:
		if args.command == cmdSync && (*args.webDAV != "" || *args.dryRun || *args.force) {
			return false
		}
	case cmdGet:
		field := strings.ToLower(*args.field)
		if *args.jsonOutput || (field != "password" && field != "login" && field != "totp") {
			return false
		}
	case cmdPass:
		if *args.jsonOutput {
			return false
		}
	default:
		return false
	}
	path, err := agentSocketPath()
	if err != nil {
		return false
	}
	conn, err := net.DialTimeout("unix", path, time.Second)
	if err != nil {
		return false
	}
	conn.Close()
	return true
}

// blockedByMacOS reports a vault that is there but that macOS keeps this program from reading: it goes by the app that
// started the program, so an agent is stopped where a terminal is not
func blockedByMacOS(vaultPath string) bool {
	if vaultPath == "" {
		return false
	}
	file, err := os.Open(filepath.Join(vaultPath, "vault.json"))
	if err == nil {
		file.Close()
	}
	return errors.Is(err, os.ErrPermission)
}

type companionEntry struct {
	Title    string `json:"title"`
	Login    string `json:"login"`
	Category string `json:"category"`
}

// throughCompanion answers a reading command with the help of the running app, which holds the open vault
func throughCompanion(out io.Writer, args *Args) error {
	switch args.command {
	case cmdSearch:
		entries, err := companionEntries(args)
		if err != nil {
			return err
		}
		return json.NewEncoder(out).Encode(entries)
	case cmdSync:
		summary, err := askCompanion(agentRequest{Field: "sync"})
		if err != nil {
			return err
		}
		_, err = fmt.Fprintln(out, summary)
		return err
	case cmdEdit, cmdTrash:
		if len(args.filters) < 1 || len(args.filters) > 2 {
			return errors.Errorf("through Enpass Companion give one exact title: enpass-cli %s <title> [login]", args.command)
		}
		request := agentRequest{Query: args.filters[0], Field: args.command}
		if len(args.filters) == 2 {
			request.Login = args.filters[1]
		}
		if args.command == cmdEdit {
			if *args.title != "" || *args.login != "" || *args.category != "" {
				return errors.New("through Enpass Companion only -password, -url and -notes can be changed")
			}
			request.Value, request.URL, request.Note = *args.password, *args.url, *args.notes
		}
		title, err := askCompanion(request)
		if err != nil {
			return err
		}
		done := "Updated entry"
		if args.command == cmdTrash {
			done = "Moved to trash"
		}
		_, err = fmt.Fprintf(out, "%s: %s\n", done, title)
		return err
	case cmdList:
		entries, err := companionEntries(args)
		if err != nil {
			return err
		}
		if *args.jsonOutput {
			return json.NewEncoder(out).Encode(entries)
		}
		for _, entry := range entries {
			if _, err := fmt.Fprintf(out, "> title: %s  login: %s  cat.: %s\n", entry.Title, entry.Login, entry.Category); err != nil {
				return err
			}
		}
		return nil
	case cmdPass, cmdGet:
		field := "password"
		if args.command == cmdGet {
			field = strings.ToLower(*args.field)
		}
		if *args.jsonOutput || (field != "password" && field != "login" && field != "totp") || len(args.filters) == 0 {
			return errors.New("through Enpass Companion only -field password, login or totp of one entry is available")
		}
		request := agentRequest{Query: args.filters[0], Field: field}
		// the names are only given to those who may have every entry; others have to know the exact title
		if entries, err := companionEntries(args); err == nil {
			switch {
			case len(entries) == 1:
				request.Query, request.Login = entries[0].Title, entries[0].Login
			// the list may hold only some entries: an exact title can still be asked for
			case len(entries) > 1 || len(args.filters) > 1:
				return errors.Errorf("%d entries match, expected one", len(entries))
			}
		} else if len(args.filters) > 1 {
			return errors.Wrap(err, "give one exact title")
		}
		value, err := askCompanion(request)
		if err != nil {
			return err
		}
		_, err = fmt.Fprintln(out, value)
		return err
	}
	if args.command == cmdCreate {
		if *args.title == "" || *args.password == "" {
			return errors.New("to add an entry through Enpass Companion give -title and -password")
		}
		title, err := askCompanion(agentRequest{Query: *args.title, Login: *args.login, Field: "create", Value: *args.password,
			URL: *args.url, Note: *args.notes})
		if err != nil {
			return err
		}
		_, err = fmt.Fprintf(out, "Created entry: %s\n", title)
		return err
	}
	return errors.Errorf("Enpass Companion does not offer %q; give -vault to work on the vault directly", args.command)
}

// companionEntries lists what matches the filters. An exact title wins over entries that only contain it.
func companionEntries(args *Args) ([]companionEntry, error) {
	value, err := askCompanion(agentRequest{Field: "list"})
	if err != nil {
		return nil, err
	}
	var all []companionEntry
	if err := json.Unmarshal([]byte(value), &all); err != nil {
		return nil, errors.Wrap(err, "could not read the answer of Enpass Companion")
	}
	found, exact := []companionEntry{}, []companionEntry{}
	for _, entry := range all {
		if matchesFilters(args, entry.Title, entry.Login) {
			found = append(found, entry)
		}
		if len(args.filters) == 1 && strings.EqualFold(entry.Title, args.filters[0]) {
			exact = append(exact, entry)
		}
	}
	if args.command != cmdList && len(exact) > 0 {
		return exact, nil
	}
	return found, nil
}
