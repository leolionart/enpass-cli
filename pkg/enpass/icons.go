package enpass

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"time"

	"github.com/google/uuid"
	"github.com/pkg/errors"
)

// IconChange gives one entry a picture, by its place in the list of pictures.
type IconChange struct {
	UUID    string `json:"uuid"`
	Picture int    `json:"picture"`
}

const maxPictureSize = 256 * 1024

// ErrNoIconSample means there is nothing to learn Enpass's own format from.
var ErrNoIconSample = errors.New("set a picture for one entry in Enpass itself first: its format is copied from there")

func isPicture(data []byte) bool {
	kind := http.DetectContentType(data)
	return kind == "image/png" || kind == "image/jpeg"
}

// iconSample is how Enpass stored a picture the user attached to an entry.
type iconSample struct {
	reference json.RawMessage // "type" in the icon of the entry
	kind      interface{}     // the columns of custom_icon
	extra     interface{}
}

func findIconSample(w writeConn) (iconSample, error) {
	rows, err := w.conn.QueryContext(context.Background(), `SELECT icon FROM item WHERE deleted = 0 AND icon LIKE '%"uuid"%' ORDER BY ID`)
	if err != nil {
		return iconSample{}, errors.Wrap(err, "could not read pictures")
	}
	defer rows.Close()
	var references []map[string]json.RawMessage
	for rows.Next() {
		var icon string
		if err := rows.Scan(&icon); err != nil {
			return iconSample{}, errors.Wrap(err, "could not read pictures")
		}
		var reference map[string]json.RawMessage
		if json.Unmarshal([]byte(icon), &reference) == nil && pictureOf(reference) != "" && reference["type"] != nil {
			references = append(references, reference)
		}
	}
	if err := rows.Err(); err != nil {
		return iconSample{}, err
	}
	rows.Close()

	for _, reference := range references {
		var data []byte
		sample := iconSample{reference: reference["type"]}
		err := w.scan("SELECT data, type, extra FROM custom_icon WHERE uuid = ? AND coalesce(deleted, 0) = 0",
			[]interface{}{pictureOf(reference)}, &data, &sample.kind, &sample.extra)
		if err != nil && err != sql.ErrNoRows {
			return iconSample{}, errors.Wrap(err, "could not read pictures")
		}
		if err == nil && isPicture(data) {
			return sample, nil
		}
	}
	return iconSample{}, ErrNoIconSample
}

func pictureOf(reference map[string]json.RawMessage) string {
	var id string
	_ = json.Unmarshal(reference["uuid"], &id)
	return id
}

// SetIcons gives entries their own pictures, all or none. Nothing else in an
// entry changes. How Enpass marks such a picture is not documented, so it is
// copied from one that Enpass stored.
func (v *Vault) SetIcons(backupDir string, changes []IconChange, pictures [][]byte) error {
	if len(changes) == 0 {
		return errors.New("nothing to change")
	}
	for _, change := range changes {
		if change.Picture < 0 || change.Picture >= len(pictures) {
			return errors.New("no such picture")
		}
	}
	if v.db == nil || !v.tableExists("custom_icon") {
		return errors.New("this vault cannot hold pictures")
	}

	return v.write(backupDir, func(w writeConn) error { return givePictures(w, changes, pictures, time.Now().Unix()) })
}

func givePictures(w writeConn, changes []IconChange, pictures [][]byte, now int64) error {
	for _, picture := range pictures {
		if len(picture) > maxPictureSize || !isPicture(picture) {
			return errors.New("a picture must be a PNG or JPEG of at most 256 KB")
		}
	}
	sample, err := findIconSample(w)
	if err != nil {
		return err
	}
	stored := map[int]string{}
	for _, change := range changes {
		id, ok := stored[change.Picture]
		if !ok {
			if id, err = storePicture(w, pictures[change.Picture], sample, now); err != nil {
				return err
			}
			stored[change.Picture] = id
		}

		var icon string
		if err := w.scan("SELECT coalesce(icon, '') FROM item WHERE uuid = ? AND deleted = 0", []interface{}{change.UUID}, &icon); err != nil {
			return errors.Wrap(err, "no such entry")
		}
		reference := map[string]json.RawMessage{}
		if json.Unmarshal([]byte(icon), &reference) != nil || len(reference) == 0 {
			if err := json.Unmarshal([]byte(defaultLoginIcon), &reference); err != nil {
				return err
			}
		}
		quoted, err := json.Marshal(id)
		if err != nil {
			return err
		}
		reference["type"], reference["uuid"] = sample.reference, quoted
		encoded, err := json.Marshal(reference)
		if err != nil {
			return err
		}
		if err := w.exec("UPDATE item SET icon = ?, meta_updated_at = ?, updated_at = ? WHERE uuid = ?",
			string(encoded), now, now, change.UUID); err != nil {
			return errors.Wrap(err, "could not change the picture")
		}
	}
	return nil
}

// storePicture returns the picture's id, that of the same picture if the vault has it already.
func storePicture(w writeConn, picture []byte, sample iconSample, now int64) (string, error) {
	rows, err := w.conn.QueryContext(context.Background(),
		"SELECT uuid, data FROM custom_icon WHERE coalesce(deleted, 0) = 0 AND length(data) = ?", len(picture))
	if err != nil {
		return "", err
	}
	defer rows.Close()
	for rows.Next() {
		var id string
		var data []byte
		if err := rows.Scan(&id, &data); err != nil {
			return "", err
		}
		if bytes.Equal(data, picture) {
			return id, nil
		}
	}
	if err := rows.Err(); err != nil {
		return "", err
	}
	rows.Close()
	id := uuid.New().String()
	return id, errors.Wrap(w.exec("INSERT INTO custom_icon (uuid, data, updated_at, deleted, type, extra) VALUES (?, ?, ?, 0, ?, ?)",
		id, picture, now, sample.kind, sample.extra), "could not store the picture")
}
