package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"time"

	"github.com/pkg/errors"
)

// the user reads the whole list before answering
const tidyTimeout = 10 * time.Minute

// tidyEntry is one entry for the trash. SameAs names the entry that stays and
// holds the same value; the app compares the two itself.
type tidyEntry struct {
	UUID   string `json:"uuid"`
	SameAs string `json:"same_as,omitempty"`
}

// runTidy moves entries to the trash, always through the app, which shows the list to the user first.
func runTidy(out io.Writer, args *Args) error {
	if len(args.filters) != 1 {
		return errors.New(`usage: enpass-cli tidy <file.json>, holding [{"uuid": "...", "same_as": "uuid of the entry that stays"}, ...]`)
	}
	entries, err := readTidyFile(args.filters[0])
	if err != nil {
		return err
	}
	value, err := askCompanionFor(agentRequest{Field: "tidy", Tidy: entries}, tidyTimeout)
	if err != nil {
		return err
	}
	_, err = fmt.Fprintln(out, value)
	return err
}

func readTidyFile(file string) ([]tidyEntry, error) {
	content, err := os.ReadFile(file)
	if err != nil {
		return nil, err
	}
	var entries []tidyEntry
	if err := json.Unmarshal(content, &entries); err != nil {
		return nil, errors.Wrap(err, "could not read "+file)
	}
	for _, entry := range entries {
		if entry.UUID == "" {
			return nil, errors.New("every line needs a uuid")
		}
	}
	if len(entries) == 0 {
		return nil, errors.New("nothing to change")
	}
	return entries, nil
}
