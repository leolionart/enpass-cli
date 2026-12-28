package enpass

import (
	"strings"
	"time"

	"github.com/pkg/errors"
)

// Rename gives one entry another title.
type Rename struct {
	UUID  string `json:"uuid"`
	Title string `json:"title"`
}

// RenameItems changes titles and nothing else, all or none.
func (v *Vault) RenameItems(backupDir string, renames []Rename) error {
	if len(renames) == 0 {
		return errors.New("nothing to change")
	}
	for _, rename := range renames {
		if strings.TrimSpace(rename.Title) == "" {
			return errors.New("every entry needs a title")
		}
	}
	return v.write(backupDir, func(w writeConn) error {
		now := time.Now().Unix()
		for _, rename := range renames {
			if err := requireItem(w, rename.UUID, " AND trashed = 0"); err != nil {
				return err
			}
			if err := w.exec("UPDATE item SET title = ?, meta_updated_at = ?, updated_at = ? WHERE uuid = ?",
				rename.Title, now, now, rename.UUID); err != nil {
				return errors.Wrap(err, "could not rename")
			}
		}
		return nil
	})
}
