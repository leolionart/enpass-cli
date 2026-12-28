package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"

	"github.com/pkg/errors"

	"github.com/leolionart/enpass-cli/pkg/enpass"
)

// runRename gives entries other titles, always through the app, which shows the list to the user first.
func runRename(out io.Writer, args *Args) error {
	if len(args.filters) != 1 {
		return errors.New(`usage: enpass-cli rename <file.json>, holding [{"uuid": "...", "title": "service/key"}, ...]`)
	}
	renames, err := readRenameFile(args.filters[0])
	if err != nil {
		return err
	}
	value, err := askCompanionFor(agentRequest{Field: "rename", Rename: renames}, tidyTimeout)
	if err != nil {
		return err
	}
	_, err = fmt.Fprintln(out, value)
	return err
}

func readRenameFile(file string) ([]enpass.Rename, error) {
	content, err := os.ReadFile(file)
	if err != nil {
		return nil, err
	}
	var renames []enpass.Rename
	if err := json.Unmarshal(content, &renames); err != nil {
		return nil, errors.Wrap(err, "could not read "+file)
	}
	for _, rename := range renames {
		if rename.UUID == "" || rename.Title == "" {
			return nil, errors.New("every line needs a uuid and a title")
		}
	}
	if len(renames) == 0 {
		return nil, errors.New("nothing to change")
	}
	return renames, nil
}
