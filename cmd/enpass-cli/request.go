package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"time"

	"github.com/pkg/errors"
)

var errVaultLocked = errors.New("vault is locked")

// long enough for the user to read the approval dialog and answer it
const requestTimeout = 2 * time.Minute

type agentRequest struct {
	Query string `json:"query"`
	Login string `json:"login,omitempty"`
	Field string `json:"field"`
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

	path, err := agentSocketPath()
	if err != nil {
		return err
	}
	conn, err := net.DialTimeout("unix", path, 5*time.Second)
	if err != nil {
		return errors.Wrap(err, "could not reach Enpass Companion, is it running?")
	}
	defer conn.Close()
	if err := conn.SetDeadline(time.Now().Add(requestTimeout)); err != nil {
		return err
	}

	if err := json.NewEncoder(conn).Encode(request); err != nil {
		return errors.Wrap(err, "could not send request")
	}
	var response agentResponse
	if err := json.NewDecoder(bufio.NewReader(conn)).Decode(&response); err != nil {
		return errors.Wrap(err, "no answer from Enpass Companion")
	}
	if !response.OK {
		return errors.New(response.Error)
	}
	_, err = fmt.Fprintln(out, response.Value)
	return err
}
