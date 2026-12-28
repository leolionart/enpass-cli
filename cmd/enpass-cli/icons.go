package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/leolionart/enpass-cli/pkg/enpass"
	"github.com/pkg/errors"
)

// the user looks at every picture before answering
const iconsTimeout = 10 * time.Minute

// the app takes requests of up to 4 MB, and base64 makes pictures a third longer
const maxPicturesTotal = 2 * 1024 * 1024

type iconEntry struct {
	UUID     string   `json:"uuid"`
	Title    string   `json:"title"`
	Login    string   `json:"login"`
	Category string   `json:"category"`
	Icon     string   `json:"icon"`
	Hosts    []string `json:"hosts"`
	Own      bool     `json:"own"`
}

// iconAssignment is one line of the file given to "icons set"
type iconAssignment struct {
	UUID    string `json:"uuid"`
	Picture string `json:"picture"`
}

// runIcons shows or changes the pictures of entries. Always through the app, which shows them to the user first.
func runIcons(out io.Writer, args *Args) error {
	if len(args.filters) > 0 && args.filters[0] == "set" {
		if len(args.filters) != 2 {
			return errors.New(`usage: enpass-cli [-replace] icons set <file.json>, holding [{"uuid": "...", "picture": "file.png"}, ...]`)
		}
		request, err := iconsRequest(args.filters[1])
		if err != nil {
			return err
		}
		request.Replace = *args.replace
		value, err := askCompanionFor(request, iconsTimeout)
		if err != nil {
			return err
		}
		_, err = fmt.Fprintln(out, value)
		return err
	}

	value, err := askCompanion(agentRequest{Field: "icons"})
	if err != nil {
		return err
	}
	var all []iconEntry
	if err := json.Unmarshal([]byte(value), &all); err != nil {
		return errors.Wrap(err, "could not read the answer of Enpass Companion")
	}
	found := []iconEntry{}
	for _, entry := range all {
		if matchesFilters(args, entry.Title, entry.Login) {
			found = append(found, entry)
		}
	}
	if *args.jsonOutput {
		return json.NewEncoder(out).Encode(found)
	}
	for _, entry := range found {
		if _, err := fmt.Fprintf(out, "> title: %s  login: %s  uuid: %s  own picture: %t\n", entry.Title, entry.Login, entry.UUID, entry.Own); err != nil {
			return err
		}
	}
	return nil
}

// iconsRequest reads the assignments and their pictures, each picture once
func iconsRequest(file string) (agentRequest, error) {
	request := agentRequest{Field: "set_icons"}
	content, err := os.ReadFile(file)
	if err != nil {
		return request, err
	}
	var wanted []iconAssignment
	if err := json.Unmarshal(content, &wanted); err != nil {
		return request, errors.Wrap(err, "could not read "+file)
	}
	places, total := map[string]int{}, 0
	for _, assignment := range wanted {
		if assignment.UUID == "" || assignment.Picture == "" {
			return request, errors.New("every line needs a uuid and a picture")
		}
		path := assignment.Picture
		if !filepath.IsAbs(path) {
			path = filepath.Join(filepath.Dir(file), path)
		}
		place, known := places[path]
		if !known {
			picture, err := os.ReadFile(path)
			if err != nil {
				return request, err
			}
			if total += len(picture); total > maxPicturesTotal {
				return request, errors.New("too many or too large pictures for one request, give them in parts")
			}
			place = len(request.Pictures)
			places[path] = place
			request.Pictures = append(request.Pictures, picture)
		}
		request.Changes = append(request.Changes, enpass.IconChange{UUID: assignment.UUID, Picture: place})
	}
	if len(request.Changes) == 0 {
		return request, errors.New("nothing to change")
	}
	return request, nil
}

func matchesFilters(args *Args, title, login string) bool {
	hits := 0
	for _, filter := range args.filters {
		filter = strings.ToLower(filter)
		if strings.Contains(strings.ToLower(title), filter) || strings.Contains(strings.ToLower(login), filter) {
			hits++
		}
	}
	return len(args.filters) == 0 || hits == len(args.filters) || (hits > 0 && !*args.and)
}
