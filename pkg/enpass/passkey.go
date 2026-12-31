package enpass

import (
	"fmt"
	"strings"

	"github.com/pkg/errors"
)

// Passkey describes a passkey stored in an entry, without its private key.
type Passkey struct {
	// Empty when stored in a way that is only read here.
	UUID      string `json:"uuid"`
	Site      string `json:"site"`
	User      string `json:"user"`
	CreatedAt int64  `json:"created_at"`
	LastUsed  int64  `json:"last_used"`
}

// passkeyTable finds where the vault keeps passkeys. Enpass does not document
// this and older vaults have no such table, so it is recognised by its columns.
func (v *Vault) passkeyTable() (string, map[string]bool, error) {
	rows, err := v.db.Query(`
		SELECT m.name, lower(c.name) FROM sqlite_master m, pragma_table_info(m.name) c
		WHERE m.type = 'table' AND lower(m.name) LIKE '%passkey%'
		ORDER BY m.name`)
	if err != nil {
		return "", nil, errors.Wrap(err, "could not look for passkeys")
	}
	defer rows.Close()
	tables := map[string]map[string]bool{}
	names := []string{}
	for rows.Next() {
		var table, column string
		if err := rows.Scan(&table, &column); err != nil {
			return "", nil, errors.Wrap(err, "could not look for passkeys")
		}
		if tables[table] == nil {
			tables[table] = map[string]bool{}
			names = append(names, table)
		}
		tables[table][column] = true
	}
	if err := rows.Err(); err != nil {
		return "", nil, errors.Wrap(err, "could not look for passkeys")
	}
	for _, name := range names {
		if tables[name]["item_uuid"] && tables[name]["relying_party_id"] {
			return name, tables[name], nil
		}
	}
	if len(names) > 0 {
		v.logger.Warnf("passkeys are stored in an unknown way: %v", tables)
	}
	return "", nil, nil
}

// passkeys returns the passkeys by entry, of one entry when only is set.
func (v *Vault) passkeys(only string) (map[string][]Passkey, error) {
	found := map[string][]Passkey{}
	table, columns, err := v.passkeyTable()
	if err != nil || table == "" {
		return found, err
	}
	text := func(names ...string) string {
		parts := []string{}
		for _, name := range names {
			if columns[name] {
				parts = append(parts, fmt.Sprintf("nullif(CAST(%s AS TEXT), '')", name))
			}
		}
		return "coalesce(" + strings.Join(append(parts, "''", "''"), ", ") + ")"
	}
	number := func(name string) string {
		if columns[name] {
			return "CAST(coalesce(" + name + ", 0) AS INTEGER)"
		}
		return "0"
	}
	id := "''"
	if table == "passkeys" {
		id = text("uuid")
	}
	query := fmt.Sprintf(`SELECT item_uuid, %s, %s, %s, %s, %s FROM "%s" WHERE (? = '' OR item_uuid = ?)`, id,
		text("relying_party_id", "relying_party_name"), text("user_name", "username", "user_display_name"),
		number("created_at"), number("last_used_time"), strings.ReplaceAll(table, `"`, `""`))
	for _, gone := range []string{"deleted", "trashed"} {
		if columns[gone] {
			query += " AND coalesce(" + gone + ", 0) = 0"
		}
	}
	rows, err := v.db.Query(query+" ORDER BY 5", only, only)
	if err != nil {
		return nil, errors.Wrap(err, "could not read passkeys")
	}
	defer rows.Close()
	for rows.Next() {
		var item string
		var p Passkey
		if err := rows.Scan(&item, &p.UUID, &p.Site, &p.User, &p.CreatedAt, &p.LastUsed); err != nil {
			return nil, errors.Wrap(err, "could not read passkey")
		}
		found[item] = append(found[item], p)
	}
	return found, errors.Wrap(rows.Err(), "error iterating passkeys")
}
