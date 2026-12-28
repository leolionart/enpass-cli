package enpass

import (
	"strings"
	"time"

	"github.com/pkg/errors"
)

// textColumns are read by Enpass (seen in 6.12.8 for macOS) without a check for
// NULL: when it syncs a row with a NULL in one of them, it crashes.
var textColumns = map[string][]string{
	"item":        {"title", "subtitle", "note", "icon", "form_data", "category", "template", "extra"},
	"itemfield":   {"label", "value", "type", "form_id", "history", "initial", "hash", "extra"},
	"folder":      {"title", "icon", "parent_uuid", "extra"},
	"custom_icon": {"extra"},
}

// completeRows fills the empty text of the rows changed since then. Enpass
// leaves rows alone that did not change, so an old NULL only starts to matter
// once this program touches the row.
func completeRows(w writeConn, since int64) error {
	for table, wanted := range textColumns {
		columns, err := queryStrings(w.conn, "SELECT name FROM pragma_table_info('"+table+"')")
		if err != nil {
			return err
		}
		has := map[string]bool{}
		for _, column := range columns {
			has[column] = true
		}
		if !has["updated_at"] {
			continue
		}
		sets, missing := []string{}, []string{}
		for _, column := range wanted {
			if has[column] {
				sets = append(sets, column+" = coalesce("+column+", '')")
				missing = append(missing, column+" IS NULL")
			}
		}
		if err := w.exec("UPDATE "+table+" SET "+strings.Join(sets, ", ")+
			" WHERE updated_at >= ? AND ("+strings.Join(missing, " OR ")+")", since); err != nil {
			return errors.Wrap(err, "could not complete "+table)
		}
	}
	return nil
}

// RepairPictures makes the pictures stored by version 0.6.0 readable for Enpass
// again and returns how many there were. They could have a NULL in "extra",
// which crashes Enpass while it syncs. They count as changed, so the repaired
// row also replaces a broken one on the other side of a sync.
func (v *Vault) RepairPictures(backupDir string) (int, error) {
	if v.db == nil || !v.tableExists("custom_icon") {
		return 0, nil
	}
	var broken int
	if err := v.db.QueryRow("SELECT count(*) FROM custom_icon WHERE extra IS NULL").Scan(&broken); err != nil || broken == 0 {
		return 0, err
	}
	return broken, v.write(backupDir, func(w writeConn) error {
		return w.exec("UPDATE custom_icon SET extra = '', updated_at = max(?, coalesce(updated_at, 0) + 1) WHERE extra IS NULL", time.Now().Unix())
	})
}
