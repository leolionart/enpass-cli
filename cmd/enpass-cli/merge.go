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
)

// keyMerge asks for the entries "title/key" to become one entry with a field for each key.
type keyMerge struct {
	Title string   `json:"title"`
	Keys  []string `json:"keys"`
	// place in the pictures of the request
	Picture *int `json:"picture,omitempty"`
}

// runMerge goes through the app, which shows the list to the user first. No value passes through here.
func runMerge(out io.Writer, args *Args) error {
	if len(args.filters) != 1 {
		return errors.New(`usage: enpass-cli merge <file.json>, holding [{"title": "service", "keys": ["client-id", "client-secret"], "picture": "file.png"}, ...]`)
	}
	request, err := mergeRequest(args.filters[0])
	if err != nil {
		return err
	}
	value, err := askCompanionFor(request, tidyTimeout)
	if err != nil {
		return err
	}
	_, err = fmt.Fprintln(out, value)
	return err
}

func mergeRequest(file string) (agentRequest, error) {
	request := agentRequest{Field: "merge"}
	content, err := os.ReadFile(file)
	if err != nil {
		return request, err
	}
	var wanted []struct {
		Title   string   `json:"title"`
		Keys    []string `json:"keys"`
		Picture string   `json:"picture"`
	}
	if err := json.Unmarshal(content, &wanted); err != nil {
		return request, errors.Wrap(err, "could not read "+file)
	}
	total := 0
	for _, set := range wanted {
		if set.Title == "" || len(set.Keys) < 2 {
			return request, errors.New("every line needs a title and two keys or more")
		}
		merge := keyMerge{Title: set.Title, Keys: set.Keys}
		if set.Picture != "" {
			path := set.Picture
			if !filepath.IsAbs(path) {
				path = filepath.Join(filepath.Dir(file), path)
			}
			picture, err := os.ReadFile(path)
			if err != nil {
				return request, err
			}
			if total += len(picture); total > maxPicturesTotal {
				return request, errors.New("too many or too large pictures for one request, give them in parts")
			}
			place := len(request.Pictures)
			merge.Picture = &place
			request.Pictures = append(request.Pictures, picture)
		}
		request.Merge = append(request.Merge, merge)
	}
	if len(request.Merge) == 0 {
		return request, errors.New("nothing to change")
	}
	return request, nil
}

// entriesFor is what matches the filters, the keys in key sets included.
func entriesFor(vault *enpass.Vault, args *Args) ([]enpass.Card, error) {
	cards, err := vault.GetEntries(*args.cardType, args.filters)
	if err != nil || (*args.cardType != "" && *args.cardType != "password") {
		return cards, err
	}
	keys, err := vault.KeyCards()
	if err != nil {
		return nil, err
	}
	for _, key := range keys {
		if matchesFilters(args, key.Title, key.Subtitle) {
			cards = append(cards, key)
		}
	}
	return cards, nil
}

// entryFor is the one entry the filters name. "service/name" is also found as a field of the key set "service".
func entryFor(vault *enpass.Vault, args *Args) (*enpass.Card, error) {
	if len(args.filters) == 1 && strings.Contains(args.filters[0], "/") {
		entries, err := vault.GetEntries(*args.cardType, args.filters)
		if err != nil {
			return nil, err
		}
		found := false
		for _, entry := range entries {
			found = found || (!entry.IsTrashed() && strings.EqualFold(entry.Title, args.filters[0]))
		}
		if !found {
			keys, err := vault.KeyCards()
			if err != nil {
				return nil, err
			}
			var match *enpass.Card
			for index := range keys {
				if strings.EqualFold(keys[index].Title, args.filters[0]) {
					if match != nil {
						return nil, errors.New("several fields match that name")
					}
					match = &keys[index]
				}
			}
			if match != nil {
				return match, nil
			}
		}
	}
	return vault.GetEntry(*args.cardType, args.filters, true)
}
