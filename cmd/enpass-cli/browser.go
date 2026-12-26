package main

import (
	"bufio"
	"encoding/binary"
	"encoding/json"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/pkg/errors"
)

// Chrome starts the native messaging host with the extension's origin as its
// first argument and offers no way to pass a command.
const extensionScheme = "chrome-extension://"

const maxBrowserMessage = 16 * 1024

func browserSocketPath() (string, error) {
	if path := os.Getenv("ENPASS_BROWSER_SOCKET"); path != "" {
		return path, nil
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(home, "Library/Application Support/EnpassCompanion/browser.sock"), nil
}

// runBrowserHost passes messages between the browser and the running app. It
// decides nothing: the app checks who is asking and what they may have.
func runBrowserHost(in io.Reader, out io.Writer, socket string, launch func() error) error {
	for {
		var size uint32
		if err := binary.Read(in, binary.LittleEndian, &size); err != nil {
			if err == io.EOF {
				return nil
			}
			return errors.Wrap(err, "could not read message size")
		}
		if size > maxBrowserMessage {
			return errors.New("message is too long")
		}
		message := make([]byte, size)
		if _, err := io.ReadFull(in, message); err != nil {
			return errors.Wrap(err, "could not read message")
		}
		reply := relay(message, socket, launch)
		if err := binary.Write(out, binary.LittleEndian, uint32(len(reply))); err != nil {
			return err
		}
		if _, err := out.Write(reply); err != nil {
			return err
		}
	}
}

func relay(message []byte, socket string, launch func() error) []byte {
	refuse := func(code string, err error) []byte {
		reply, _ := json.Marshal(map[string]interface{}{"ok": false, "code": code, "error": err.Error()})
		return reply
	}
	var request map[string]interface{}
	if err := json.Unmarshal(message, &request); err != nil {
		return refuse("failed", errors.New("malformed request"))
	}
	conn, err := net.DialTimeout("unix", socket, 5*time.Second)
	if err != nil {
		if request["action"] == "open" {
			if err := launch(); err != nil {
				return refuse("not_running", err)
			}
			return []byte(`{"ok":true}`)
		}
		return refuse("not_running", errors.New("Enpass Companion is not running"))
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(requestTimeout))
	// one line per request: encoding again removes any line break
	if err := json.NewEncoder(conn).Encode(request); err != nil {
		return refuse("failed", err)
	}
	reply, err := bufio.NewReader(conn).ReadBytes('\n')
	if err != nil || !json.Valid(reply) {
		return refuse("failed", errors.New("no answer from Enpass Companion"))
	}
	return reply
}

// launchApp opens the app this helper is part of.
func launchApp() error {
	self, err := os.Executable()
	if err != nil {
		return err
	}
	app := filepath.Dir(filepath.Dir(filepath.Dir(self)))
	if !strings.HasSuffix(app, ".app") {
		return errors.New("this helper is not inside the app")
	}
	return exec.Command("/usr/bin/open", app).Run()
}
