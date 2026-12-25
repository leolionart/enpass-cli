# Release Notes

## Unreleased - 2026-12-25 15:27 +07

Generated before push from commits:

- `70801f4` Give every vault backup its own folder

## v0.2.0 - 2026-12-25

### Enpass Companion, a macOS app for your vault (prototype)

Requires macOS 26 or later. It reads the vault the Enpass app keeps; syncing and mobile stay with Enpass.

- Global shortcut to search and type into the focused field.
- Every entry type with all fields, history, icons and one-time codes; create, edit, trash and delete, with a backup before each write.
- Sorting, and search across titles, accounts, addresses, folders, notes and non-secret fields.
- Quick unlock through the Secure Enclave, and an option to keep the vault unlocked (off by default).
- Missing website icons are downloaded directly from each site over HTTPS (on by default, can be turned off).

### Agent access

- `enpass-cli request` (installed by the app as `enpass-agent`) asks the running app for one field of one entry.
- Permission is given once, for one entry or every entry, and kept until revoked. It is tied to the agent's code signature or script and sealed with the vault key.
- Per-agent statistics and a log of every request made through the app.

### CLI

- New `serve` (JSON helper for the app) and `request` commands.
- Experimental, unverified Argon2id key derivation.

### Known limits

- Entries written by the app have not been verified against the official Enpass app and its sync. Try a throwaway entry first.
- No attachments, passkeys, browser extension or import/export.
- The statistics only cover requests made through the app, not tools that open the vault file themselves.
- Reading the App Store version's vault needs Full Disk Access.
