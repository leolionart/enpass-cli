package enpass

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/pkg/errors"
	"github.com/sirupsen/logrus"
)

// Syncing merges the vault with the copy Enpass keeps in a cloud folder,
// vault.enpassdbsync: vault.json padded with zeros to 1 KiB, then the encrypted
// database. How Enpass merges is not documented. Here every row carries the time
// it was changed and the newer one wins, on both sides. Anything unexpected
// stops the sync before a byte is written.

const (
	syncHeaderLength = 1024
	// more removals than this in one run need a person to agree
	syncRemovalLimit = 5
)

// SyncResult counts entries, not rows.
type SyncResult struct {
	// entries that change here and in the cloud copy
	Incoming int `json:"incoming"`
	Outgoing int `json:"outgoing"`
	// of those, entries that move to the trash or disappear
	RemovedHere  int `json:"removed_here"`
	RemovedThere int `json:"removed_there"`
	// folders, icons, passkeys and other rows outside entries
	Other int `json:"other"`
	// attachments whose file is not transferred by this sync
	Attachments int `json:"attachments"`
	// the removals were too many to go ahead without being told to, or there is no cloud copy yet
	NeedsConfirmation bool `json:"needs_confirmation"`
	// there is no cloud copy yet, this vault becomes the first
	First bool `json:"first,omitempty"`
}

type SyncOptions struct {
	Preview   bool
	Confirmed bool
}

type syncTable struct {
	name string
	keys []string
	// column with the entry a row belongs to
	item string
}

var syncTables = []syncTable{
	{"template", []string{"uuid"}, ""},
	{"category", []string{"uuid"}, ""},
	{"item", []string{"uuid"}, "uuid"},
	{"itemfield", []string{"item_uuid", "item_field_uid"}, "item_uuid"},
	{"folder", []string{"uuid"}, ""},
	{"folder_items", []string{"folder_uuid", "item_uuid"}, "item_uuid"},
	{"custom_icon", []string{"uuid"}, ""},
	{"attachment", []string{"uuid"}, "item_uuid"},
	{"password_history", []string{"uuid"}, ""},
	{"passkeys", []string{"uuid"}, "item_uuid"},
	{"share_info", []string{"uuid"}, ""},
}

// syncRow holds SQL literals, which keep the exact type of every value.
type syncRow map[string]string

func (r syncRow) number(column string) int64 {
	n, _ := strconv.ParseInt(r[column], 10, 64)
	return n
}

func (r syncRow) id(keys []string) string {
	parts := []string{}
	for _, key := range keys {
		parts = append(parts, r[key])
	}
	return strings.Join(parts, "|")
}

func (r syncRow) equal(other syncRow) bool {
	for column, value := range r {
		if other[column] != value {
			return false
		}
	}
	return true
}

func (r syncRow) gone() bool { return r.number("deleted") != 0 || r.number("trashed") != 0 }

type syncData struct {
	columns map[string][]string
	rows    map[string]map[string]syncRow
}

type syncQuerier interface {
	QueryContext(ctx context.Context, query string, args ...interface{}) (*sql.Rows, error)
}

func readSyncData(db syncQuerier) (syncData, error) {
	data := syncData{map[string][]string{}, map[string]map[string]syncRow{}}
	for _, table := range syncTables {
		columns, err := queryStrings(db, "SELECT name FROM pragma_table_info('"+table.name+"') WHERE name != 'ID'")
		if err != nil {
			return data, err
		}
		if len(columns) == 0 {
			continue
		}
		sort.Strings(columns)
		data.columns[table.name] = columns
		data.rows[table.name] = map[string]syncRow{}

		selected := []string{}
		for _, c := range columns {
			// quote() stops at a zero byte
			selected = append(selected, fmt.Sprintf(
				"CASE WHEN typeof(%[1]s) = 'text' AND instr(%[1]s, char(0)) > 0 THEN 'CAST(' || quote(CAST(%[1]s AS BLOB)) || ' AS TEXT)' ELSE quote(%[1]s) END", c))
		}
		rows, err := db.QueryContext(context.Background(), "SELECT "+strings.Join(selected, ", ")+" FROM "+table.name)
		if err != nil {
			return data, err
		}
		values := make([]string, len(columns))
		into := make([]interface{}, len(columns))
		for i := range values {
			into[i] = &values[i]
		}
		for rows.Next() {
			if err := rows.Scan(into...); err != nil {
				rows.Close()
				return data, err
			}
			row := syncRow{}
			for i, column := range columns {
				row[column] = values[i]
			}
			id := row.id(table.keys)
			if known, ok := data.rows[table.name][id]; !ok || row.number("updated_at") > known.number("updated_at") {
				data.rows[table.name][id] = row
			}
		}
		err = rows.Err()
		rows.Close()
		if err != nil {
			return data, err
		}
	}
	if len(data.columns["item"]) == 0 || len(data.columns["itemfield"]) == 0 {
		return data, errors.New("not an Enpass vault")
	}
	return data, nil
}

func queryStrings(db syncQuerier, query string) ([]string, error) {
	rows, err := db.QueryContext(context.Background(), query)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	found := []string{}
	for rows.Next() {
		var value sql.NullString
		if err := rows.Scan(&value); err != nil {
			return nil, err
		}
		found = append(found, value.String)
	}
	return found, rows.Err()
}

type syncChange struct {
	table syncTable
	row   syncRow
}

type syncPlan struct {
	here, there []syncChange
	result      SyncResult
}

func newest(a, b syncRow, column string) syncRow {
	if b.number(column) > a.number(column) {
		return b
	}
	return a
}

// mergeItem joins details and fields separately, so a new title on one device
// and a new password on another both survive.
func mergeItem(here, there syncRow) (syncRow, error) {
	base := newest(here, there, "meta_updated_at")
	if here.number("meta_updated_at") == there.number("meta_updated_at") {
		base = newest(here, there, "updated_at")
	}
	// a permanent deletion is final: the contents are already gone on that side
	if here.number("deleted") != there.number("deleted") {
		if base = here; there.number("deleted") != 0 {
			base = there
		}
	}
	merged := syncRow{}
	for column, value := range base {
		merged[column] = value
	}
	for _, column := range []string{"meta_updated_at", "field_updated_at", "updated_at", "last_used", "usage_count"} {
		if _, ok := merged[column]; ok {
			merged[column] = newest(here, there, column)[column]
		}
	}
	if base.number("deleted") != 0 {
		return merged, nil
	}
	merged["subtitle"] = newest(here, there, "field_updated_at")["subtitle"]
	empty := func(key string) bool { return key == "NULL" || key == "X''" || key == "''" }
	switch a, b := here["key"], there["key"]; {
	case a == b || empty(b):
		merged["key"] = a
	case empty(a):
		merged["key"] = b
	default:
		// every secret of the entry depends on its key, so rows cannot be mixed
		return nil, errors.New("an entry has a different key on each side: " + here["title"])
	}
	return merged, nil
}

func planSync(here, there syncData) (syncPlan, error) {
	plan := syncPlan{}
	entries := [2]map[string]bool{{}, {}}
	for _, table := range syncTables {
		if strings.Join(here.columns[table.name], ",") != strings.Join(there.columns[table.name], ",") {
			return plan, errors.New("the two vaults have a different structure (" + table.name + "), update Enpass on every device first")
		}
		ids := map[string]bool{}
		for id := range here.rows[table.name] {
			ids[id] = true
		}
		for id := range there.rows[table.name] {
			ids[id] = true
		}
		for id := range ids {
			a, inHere := here.rows[table.name][id]
			b, inThere := there.rows[table.name][id]
			merged := a
			if table.name == "attachment" && (inHere != inThere) {
				row := a
				if inThere {
					row = b
				}
				if row.number("internal") == 0 && row.number("deleted") == 0 {
					plan.result.Attachments++
					// the file would be missing for every other device
					if inHere {
						continue
					}
				}
			}
			switch {
			case !inHere:
				merged = b
			case inThere && table.name == "item":
				var err error
				if merged, err = mergeItem(a, b); err != nil {
					return plan, err
				}
			case inThere:
				merged = newest(a, b, "updated_at")
				if a.number("updated_at") == b.number("updated_at") && b.number("deleted") > a.number("deleted") {
					merged = b
				}
			}
			for side, old := range []syncRow{a, b} {
				if old != nil && merged.equal(old) {
					continue
				}
				change := syncChange{table, merged}
				if side == 0 {
					plan.here = append(plan.here, change)
				} else {
					plan.there = append(plan.there, change)
				}
				if table.item == "" {
					plan.result.Other++
				} else {
					entries[side][merged[table.item]] = true
				}
				if table.name == "item" && old != nil && merged.gone() && !old.gone() {
					if side == 0 {
						plan.result.RemovedHere++
					} else {
						plan.result.RemovedThere++
					}
				}
			}
		}
	}
	plan.result.Incoming, plan.result.Outgoing = len(entries[0]), len(entries[1])
	plan.result.NeedsConfirmation = plan.result.RemovedHere > syncRemovalLimit || plan.result.RemovedThere > syncRemovalLimit
	return plan, nil
}

// literal splits a SQL literal into query text and a bound value, because a
// statement has a length limit that icons and attachments exceed.
func literal(value string) (string, []interface{}, error) {
	switch {
	case strings.HasPrefix(value, "X'") && len(value) > 3:
		data, err := hex.DecodeString(value[2 : len(value)-1])
		return "?", []interface{}{data}, err
	case strings.HasPrefix(value, "'"):
		return "?", []interface{}{strings.ReplaceAll(value[1:len(value)-1], "''", "'")}, nil
	}
	return value, nil, nil
}

func applySync(conn *sql.Conn, columns map[string][]string, changes []syncChange) error {
	for _, change := range changes {
		names, marks, sets := []string{}, []string{}, []string{}
		values := []interface{}{}
		for _, column := range columns[change.table.name] {
			mark, bound, err := literal(change.row[column])
			if err != nil {
				return err
			}
			names, marks, sets = append(names, column), append(marks, mark), append(sets, column+" = "+mark)
			values = append(values, bound...)
		}
		where, keys := []string{}, []interface{}{}
		for _, key := range change.table.keys {
			mark, bound, err := literal(change.row[key])
			if err != nil {
				return err
			}
			where = append(where, key+" = "+mark)
			keys = append(keys, bound...)
		}
		done, err := conn.ExecContext(context.Background(), "UPDATE "+change.table.name+" SET "+strings.Join(sets, ", ")+
			" WHERE "+strings.Join(where, " AND "), append(append([]interface{}{}, values...), keys...)...)
		if err != nil {
			return errors.Wrap(err, "could not update "+change.table.name)
		}
		if count, err := done.RowsAffected(); err != nil {
			return err
		} else if count > 0 {
			continue
		}
		if _, err := conn.ExecContext(context.Background(), "INSERT INTO "+change.table.name+" ("+strings.Join(names, ", ")+
			") VALUES ("+strings.Join(marks, ", ")+")", values...); err != nil {
			return errors.Wrap(err, "could not add to "+change.table.name)
		}
	}
	return nil
}

func splitSyncFile(content []byte) (map[string]interface{}, []byte, error) {
	if len(content) <= syncHeaderLength {
		return nil, nil, errors.New("the sync file is empty or not completely downloaded")
	}
	header := map[string]interface{}{}
	if err := json.Unmarshal(bytes.TrimRight(content[:syncHeaderLength], "\x00"), &header); err != nil {
		return nil, nil, errors.New("this is not an Enpass sync file")
	}
	return header, content[syncHeaderLength:], nil
}

func joinSyncFile(header map[string]interface{}, database []byte) ([]byte, error) {
	var text bytes.Buffer
	encoder := json.NewEncoder(&text)
	encoder.SetEscapeHTML(false)
	encoder.SetIndent("", "    ")
	if err := encoder.Encode(header); err != nil {
		return nil, err
	}
	if text.Len() >= syncHeaderLength {
		return nil, errors.New("the sync file header is too long")
	}
	return append(append(text.Bytes(), make([]byte, syncHeaderLength-text.Len())...), database...), nil
}

func syncIdentity(db syncQuerier) string {
	found, err := queryStrings(db, "SELECT Sync_UUID FROM Identity")
	if err != nil || len(found) == 0 {
		return ""
	}
	return found[0]
}

// Sync merges the open vault with a cloud copy. Both sides are backed up before
// they change, and the copy is written only if nobody else changed it meanwhile.
func (v *Vault) Sync(backupDir string, store SyncStore, dbKey []byte, options SyncOptions) (SyncResult, error) {
	content, err := store.Read()
	if errors.Is(err, ErrNoSyncFile) {
		return v.firstSync(store, dbKey, options)
	}
	if err != nil {
		return SyncResult{}, err
	}
	header, database, err := splitSyncFile(content)
	if err != nil {
		return SyncResult{}, err
	}
	if version, _ := header["version"].(float64); int(version) != v.vaultInfo.VaultVersion {
		return SyncResult{}, errors.New("the cloud copy was written by another version of Enpass, update Enpass on every device first")
	}

	directory, err := os.MkdirTemp("", "enpass-sync")
	if err != nil {
		return SyncResult{}, err
	}
	defer os.RemoveAll(directory)
	copied := filepath.Join(directory, vaultFileName)
	if err := os.WriteFile(copied, database, 0o600); err != nil {
		return SyncResult{}, err
	}
	cloud := Vault{logger: *logrus.New()}
	cloud.logger.SetLevel(v.logger.GetLevel())
	if err := cloud.openEncryptedDatabase(copied, dbKey); err != nil {
		return SyncResult{}, errors.New("the cloud copy does not open with this vault's master password: it belongs to another vault, or the password was changed on another device")
	}
	defer func() { cloud.Close() }()
	if a, b := syncIdentity(v.db), syncIdentity(cloud.db); a != "" && b != "" && a != b {
		return SyncResult{}, errors.New("the sync file belongs to another vault")
	}

	there, err := readSyncData(cloud.db)
	if err != nil {
		return SyncResult{}, errors.Wrap(err, "could not read the cloud copy")
	}
	here, err := readSyncData(v.db)
	if err != nil {
		return SyncResult{}, errors.Wrap(err, "could not read the vault")
	}
	plan, err := planSync(here, there)
	if err != nil || options.Preview || (plan.result.NeedsConfirmation && !options.Confirmed) {
		return plan.result, err
	}
	plan.result.NeedsConfirmation = false

	if len(plan.here) > 0 {
		err := v.write(backupDir, func(w writeConn) error {
			// again under the write lock: the vault may have changed since
			current, err := readSyncData(w.conn)
			if err != nil {
				return err
			}
			latest, err := planSync(current, there)
			if err != nil {
				return err
			}
			return applySync(w.conn, current.columns, latest.here)
		})
		if err != nil {
			return plan.result, err
		}
	}
	if len(plan.there) == 0 {
		return plan.result, nil
	}

	if err := cloud.applyToCopy(there.columns, plan.there); err != nil {
		return plan.result, errors.Wrap(err, "could not prepare the cloud copy, it was not changed")
	}
	var count int
	if err := cloud.db.QueryRow("SELECT count(*) FROM item WHERE deleted = 0").Scan(&count); err != nil {
		return plan.result, err
	}
	cloud.Close()
	cloud.db = nil
	if database, err = os.ReadFile(copied); err != nil {
		return plan.result, err
	}
	header["last_modified_time"] = time.Now().Unix()
	header["vault_items_count"] = count
	updated, err := joinSyncFile(header, database)
	if err != nil {
		return plan.result, err
	}
	return plan.result, replaceSyncFile(backupDir, store, content, updated)
}

// firstSync puts a copy of the vault where there is none. A wrong address looks the same, so it always asks.
func (v *Vault) firstSync(store SyncStore, dbKey []byte, options SyncOptions) (SyncResult, error) {
	result := SyncResult{First: true, NeedsConfirmation: true}
	if v.db == nil {
		return result, errors.New("vault is not initialized")
	}
	if err := v.db.QueryRow("SELECT count(*) FROM item WHERE deleted = 0").Scan(&result.Outgoing); err != nil {
		return result, err
	}
	data, err := readSyncData(v.db)
	if err != nil {
		return result, err
	}
	for _, row := range data.rows["attachment"] {
		if row.number("internal") == 0 && row.number("deleted") == 0 {
			result.Attachments++
		}
	}
	if options.Preview || !options.Confirmed {
		return result, nil
	}
	result.NeedsConfirmation = false

	directory, err := os.MkdirTemp("", "enpass-sync")
	if err != nil {
		return result, err
	}
	defer os.RemoveAll(directory)
	copied := filepath.Join(directory, vaultFileName)
	if err := v.snapshot(copied); err != nil {
		return result, errors.Wrap(err, "could not copy the vault")
	}
	copyOfVault := Vault{logger: *logrus.New()}
	copyOfVault.logger.SetLevel(v.logger.GetLevel())
	if err := copyOfVault.openEncryptedDatabase(copied, dbKey); err != nil {
		return result, err
	}
	defer func() { copyOfVault.Close() }()
	if err := copyOfVault.leaveOutLocalData(); err != nil {
		return result, errors.Wrap(err, "could not prepare the cloud copy")
	}
	copyOfVault.Close()
	copyOfVault.db = nil
	database, err := os.ReadFile(copied)
	if err != nil {
		return result, err
	}
	info, err := os.ReadFile(v.vaultInfoFilename)
	if err != nil {
		return result, err
	}
	header := map[string]interface{}{}
	if err := json.Unmarshal(info, &header); err != nil {
		return result, errors.Wrap(err, "could not parse vault info")
	}
	header["last_modified_time"] = time.Now().Unix()
	header["vault_items_count"] = result.Outgoing
	content, err := joinSyncFile(header, database)
	if err != nil {
		return result, err
	}
	return result, errors.Wrap(store.Write(nil, content), "could not write the cloud copy")
}

// snapshot copies the database file while nothing can write to it.
func (v *Vault) snapshot(target string) error {
	conn, err := v.db.Conn(context.Background())
	if err != nil {
		return err
	}
	defer conn.Close()
	w := writeConn{conn}
	if err := w.exec("BEGIN IMMEDIATE"); err != nil {
		return errors.Wrap(err, "the vault is busy, try again")
	}
	defer func() { _ = w.exec("ROLLBACK") }()
	var mode string
	if err := w.scan("PRAGMA journal_mode", nil, &mode); err != nil {
		return err
	}
	if strings.EqualFold(mode, "wal") {
		return errors.New("the vault has changes outside its file, close Enpass and try again")
	}
	return copyFile(v.databaseFilename, target)
}

// leaveOutLocalData empties what belongs to this computer, above all the passwords Enpass keeps of other vaults.
func (v *Vault) leaveOutLocalData() error {
	conn, err := v.db.Conn(context.Background())
	if err != nil {
		return err
	}
	defer conn.Close()
	w := writeConn{conn}
	for _, table := range []string{"vault_info", "shared_vault_info", "identical_passwords", "preferences"} {
		if v.tableExists(table) {
			if err := w.exec("DELETE FROM " + table); err != nil {
				return err
			}
		}
	}
	if v.tableExists("attachment") {
		if err := w.exec("DELETE FROM attachment WHERE coalesce(internal, 0) = 0"); err != nil {
			return err
		}
	}
	// deleted rows would otherwise stay readable in free pages
	if err := w.exec("VACUUM"); err != nil {
		return err
	}
	var check string
	if err := w.scan("PRAGMA integrity_check", nil, &check); err != nil {
		return err
	}
	if check != "ok" {
		return errors.New("integrity check failed: " + check)
	}
	return nil
}

func (v *Vault) applyToCopy(columns map[string][]string, changes []syncChange) (err error) {
	conn, err := v.db.Conn(context.Background())
	if err != nil {
		return err
	}
	defer conn.Close()
	w := writeConn{conn}
	// everything has to end up in the one file that is uploaded
	var mode string
	if err := w.scan("PRAGMA journal_mode = DELETE", nil, &mode); err != nil {
		return err
	}
	if err := w.exec("BEGIN IMMEDIATE"); err != nil {
		return err
	}
	if err := applySync(conn, columns, changes); err != nil {
		_ = w.exec("ROLLBACK")
		return err
	}
	if err := w.exec("COMMIT"); err != nil {
		return err
	}
	var check string
	if err := w.scan("PRAGMA integrity_check", nil, &check); err != nil {
		return err
	}
	if check != "ok" {
		return errors.New("integrity check failed: " + check)
	}
	return nil
}

func replaceSyncFile(backupDir string, store SyncStore, before, after []byte) error {
	if backupDir == "" {
		return errors.New("refusing to write without a backup folder")
	}
	backups := filepath.Join(backupDir, "cloud")
	if err := os.MkdirAll(backups, 0o700); err != nil {
		return err
	}
	const suffix = ".enpassdbsync"
	backup := filepath.Join(backups, time.Now().Format("20060102-150405.000")+suffix)
	if err := os.WriteFile(backup, before, 0o600); err != nil {
		return errors.Wrap(err, "could not back up the cloud copy, it was not changed")
	}
	if names, err := filepath.Glob(filepath.Join(backups, "2*"+suffix)); err == nil {
		sort.Strings(names)
		for ; len(names) > backupsKept; names = names[1:] {
			_ = os.Remove(names[0])
		}
	}

	return errors.Wrap(store.Write(before, after), "could not write the cloud copy, its backup is "+backup)
}
