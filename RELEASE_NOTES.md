# Release Notes

## Unreleased

- **One command line with the app.** `enpass-cli` is now installed with Enpass Companion and updated with it. While the app is running it answers `get`, `pass`, `list`, `search`, `create`, `edit`, `trash` and `sync`, so unlocking the app once is enough; the app still asks before an agent gets anything, and always asks before a change. Give `-vault`, a master password or a PIN, or set `ENPASS_NO_APP=1`, to work on the vault without the app.
- **Fixed: a master or WebDAV password made only of spaces was rejected as empty** when it came from `ENPASS_PASSWORD_COMMAND` or `ENPASS_WEBDAV_PASSWORD_COMMAND`.

## v0.7.0 - 2027-01-01

- Homebrew installs 0.7.0.
- **Made for servers.** Settings can be kept in `enpass-cli/config`, and with `ENPASS_SYNC_MAX_AGE` the vault syncs by itself before reading and around changes. `install.sh` installs the release binary in one line.
- `sync` and `join` also take the path of a `vault.enpassdbsync` file on this machine.
- **Fixed: the Linux release did not start on Debian 12 or Ubuntu 22.04** (`GLIBC_2.38 not found`). The Linux builds are static now.
- **Fixed: entries changed with `create`, `edit`, `trash`, `restore` and `delete` could not be synced.** These commands now write like the app does: the entry keeps its key, and the vault is backed up first. A deleted entry stays deleted on the other devices.
- **Sync through WebDAV, without the Enpass app on the Mac.** Settings → Sync takes the same address, user name and password as Enpass and uses the same file, so it can be shared with Enpass on a phone. The app shows what would change before the first sync. The WebDAV password is encrypted to the vault and works only while that is open. On the command line: `enpass-cli sync`.
- **A vault can be made without Enpass**, or fetched from WebDAV: in Settings → Vault, on the first run, or with `enpass-cli init` and `enpass-cli join`. Opening such a vault in the Enpass app is not verified yet.
- The Sync page no longer says that Enpass keeps a file in Google Drive: it is in a hidden area only Enpass can open.
- **Fixed: a password could be typed into the email field.** On web pages, Enpass Companion now finds the account and password fields by itself, wherever the caret is. In Raycast, Return is now *Sign in*: it fills both fields, or the one that is there when a site asks in two steps. If the page has no sign-in field, nothing is typed.
- **Fixed: the browser extension did not show up on the password step** of sites that ask for the email first: when the field fades in or is locked for a moment, when the step comes right after filling the email, and when the site turns the email field into the password field. (Browser extension 0.5.2)
- **Fixed: signing in to GitHub with a passkey from the vault said "Authentication failed".** GitHub adds something of its own to the answer, and the extension did not let it. The passkeys themselves were fine. (Browser extension 0.5.3)
- Passkeys in the menu under a sign-in field: on sites that support it, those in the vault are listed above the accounts. The app still confirms each use once. The browser's own suggestions keep working beside it. (Browser extension 0.5.3)
- Passkeys inside embedded pages, when the surrounding site allows it and you have clicked in the frame. The question names the site around it. (Browser extension 0.5.3)
- Passkeys follow the website: when a site says that it no longer accepts a passkey, or that the account has another name, the app asks and then removes or renames the one in the vault. *Keep* is not asked again until the app is restarted. Nothing changes without your answer. (Browser extension 0.5.3)
- Two entries can be merged, such as a passkey that was saved apart from its password: right-click an entry and choose *Merge with*, or mark two. You choose which one stays; it loses nothing, and gets the passkeys, one-time code, fields and note it lacks. The other goes to the trash as it was.
- One passkey can be removed from an entry, in the main window. The rest of the entry stays.
- When an account has several passkeys, the question on signing in shows when each was made.
- The one-time code copied after filling a password, from the panel or Raycast, is now made once the typing is done, so it is no longer about to run out. If it cannot be made, the app says why.
- **Fixed: using a passkey asked for the password of the Mac although the vault was open.** On a Mac without Touch ID, the open vault and your answer in the app are now enough. With Touch ID, a touch is still asked for.
- Google passkeys are always verified, as Enpass does. Sites that hide their passkey button on a Mac without Touch ID now show it while the app is connected. (Browser extension 0.5.3)
- Raycast extension (in `raycast/`): find an entry in Raycast, and Enpass Companion types the account, password or one-time code into the field you were in, or copies it. The app asks once before Raycast may do this, and Raycast itself never receives a password or code. Needs Raycast 2 and this version of the app.
- An entry with a passkey has a button that copies how Enpass stores it (types, lengths and encodings, never a key, site or account), to compare when Enpass changes its format.
- A long web address in an entry stays on one line, on the left, instead of wrapping in the middle. Point at it to see all of it.
- **Fixed: sorting looked as if it did nothing.** Changing the pictures of many entries at once gives them all the same date, and they were then listed by name. Entries with the same date now go newest first. The chosen order also applies while searching (by name still puts the best match on top), and *recently used* no longer puts an entry you just made at the end.
- After you save an entry, the list scrolls to where it is now.

## v0.6.2 - 2026-12-28

- Browser extension 0.5.1: updating a saved password is offered more reliably. It now also works after the password was shown with the eye button, when the page takes longer to let you in, for entries without an account name, and when you typed another name for the same account. A wrong password is no longer offered when the page draws its form again.
- Agents can propose better titles for script keys with `enpass-agent rename <file>`. The app shows every old and new title and asks each time.
- `enpass-agent merge` also takes keys that have an account name: the account of the first key stays, any other goes into the note.

## v0.6.1 - 2026-12-28

- **Fixed: Enpass could crash after this app gave entries their own pictures (0.6.0).** The pictures could be stored with an empty value that Enpass cannot read while it syncs. New pictures are stored correctly, and on the next unlock the app repairs those already in the vault, after a backup. If Enpass crashes for you, update, unlock the vault in Enpass Companion, then open Enpass.
- The app greets new users: it leads them to install Enpass and make a vault there, notices the vault by itself, then goes on to the permissions, unlocking and the browser extension. Those who already use the app do not see it.
- The command line can be installed and updated with Homebrew: see the README.

## v0.6.0 - 2026-12-28

### Enpass Companion

- The app can change the icon of an entry: take it from the website, choose one that comes with Enpass, use a picture that is in the vault already, or upload one of any size. Icons chosen in Enpass are now shown as chosen. Whether Enpass itself shows and syncs icons written by the app is not verified yet.
- Right click entries in the list to copy, edit, change the icon, mark as favorite, add to a folder or move to the trash. Mark several with ⌘ or ⇧ to do it at once, with one backup.
- The trash is now near the top of the sidebar, and several entries can be restored at once.
- ⌘K and ⌘F go to the search field. The note that an entry was saved now goes away by itself.

### Keys for scripts and agents

- Keys of one service can live in one entry with a field for each: scripts still ask for `google/client-id`, and find it as the field `client-id` of the entry `google`. `enpass-agent merge <file.json>` puts existing entries together after asking you; the old entries go to the trash. **Update `enpass-cli` everywhere before you merge:** older versions do not find keys kept this way.
- `enpass-cli tidy <file.json>` moves a list of entries to the trash through the app, which always shows the list and asks. For an entry said to repeat another one, the app compares the two values itself and refuses when they differ. Nothing is deleted for good.
- An agent can no longer add a key of 20 characters or more that another `service/account` entry holds already.
- `enpass-cli icons` lists entries with their icons, and `enpass-cli icons set <file.json>` gives entries their own pictures through the app, which always shows the new pictures and asks. Entries that already have their own picture are kept unless `-replace` is given. The vault must hold one picture set in Enpass itself, whose format is copied.

## v0.5.3 - 2026-12-28

### Enpass Companion

- The settings window is redesigned: a sidebar with one page per subject, each starting with how things stand and what to do next. Pages that need you are marked. New there: lock now, turn on quick unlock, pause syncing without forgetting the file, a missing Google Drive file, macOS holding back "open at login", the number and date of backups, and an About page.
- Settings → Agent chooses what happens when agents ask: ask each time (the default), hand out script keys (entries titled `service/account`) without asking, hand out every entry without asking, or block all. The automatic choices apply to every program on this Mac while the vault is open and never to browsers; every read is still in the log.
- When an agent needs the locked vault, the app asks you to unlock and the agent waits up to 75 seconds. Can be switched off.
- Agents can add new entries through the app, after a question or without one if you allow it. They cannot change or delete entries through it.
- The buttons of a question opened from a button in the app (deleting for good, a new folder, the first write) answer to the mouse again. Since 0.5.1 only Return and Escape worked there.

### Command line

- `list`, `pass`, `get` (password or login) and `create` go through the open app when macOS keeps the program from reading the vault. Before, they stopped with "operation not permitted".

## v0.5.2 - 2026-12-28

### Enpass Companion

- Website icons no longer vanish from the list. With large vector icons the app kept dropping pictures and loading them again without end, which also kept the processor busy.

## v0.5.1 - 2026-12-28

### Enpass Companion

- The app's questions (passkeys, access for agents and browsers, folders, deleting) have their own look instead of the plain macOS alert: accounts and entries are listed with their icons and chosen with a click or the arrow keys. For agents, "only this time" or "always" is chosen in the list before allowing; Return still refuses.
- Settings → General shows the version of the app, with a link to newer ones and what changed.

## v0.5.0 - 2026-12-28

### Enpass Companion

- Passkeys in the browser: when a website asks to create one, the app asks which entry it goes into and stores it in the vault; when a website asks to sign in with one from the vault, the app asks and signs. The private key never reaches the browser. Needs extension 0.5.0. The stored format matches a passkey made by Enpass 6.12.8; using these passkeys in Enpass on other devices is not yet verified. Passkeys inside embedded pages and suggestions under the sign-in field are not covered.

## v0.4.0 - 2026-12-28

### Enpass Companion

- Connecting a browser no longer starts in the app's settings. After installing, the extension opens a page that starts the app, asks you to unlock and requests a six-digit code; type the code the app shows and it is connected. The app sets up the browsers on this Mac by itself, except those you disconnected. Needs extension 0.4.0; earlier ones keep the permission dialog.
- One button asks for every macOS permission that is missing. The app opens the right page of System Settings, shows what to switch on with an icon to drag into the list, and goes on by itself once it is done.
- Settings → Browsers no longer calls an extension from the Chrome Web Store outdated and asks to reload it; the store updates it.
- The app and the extension fill the username field of an entry (or its e-mail field), not the line Enpass shows under the title, which can hold other text such as a date.
- The README introduces the command line, the app and the browser extension, with pictures.
- The extension is published: [Companion for Enpass on the Chrome Web Store](https://chromewebstore.google.com/detail/companion-for-enpass/fopjonnicgpcfcadmknnkapkkakegfpp).

## v0.3.0 - 2026-12-26

### Enpass Companion

- Sync through Google Drive: Settings → Sync merges the vault with the `vault.enpassdbsync` file Enpass keeps there. The first sync shows what will change and waits for your yes, both sides are backed up before every write, and it stops when anything looks wrong. Not yet verified against Enpass on another device. iCloud, attachments and secondary vaults are not covered.
- New extension for Chrome, Arc, Dia, Brave and Edge. Click a sign-in field and the accounts for the page appear under it; choose with the mouse or the arrow keys. The toolbar button shows the same accounts with fill and copy, ⇧⌘L fills at once, and a switch stops the browser from offering to save passwords. Settings → Browsers shows whether the extension has reached the app; each browser needs your permission once.
- When the right entry is not offered, search the whole vault from the list in the sign-in field or from the toolbar button. Choosing an entry of another site shows the address first, then adds the page to the entry, so it is offered there next time.
- The extension offers to save a new account or update a changed password after you sign in, sign up or change it, and suggests a strong password on sign-up forms. The app holds the password until you decide and writes only when you press save. While the vault is locked it offers to unlock and save in one step.
- The extension is prepared for the Chrome Web Store as "Companion for Enpass" (unofficial, waiting for submission and review). The app accepts both that copy and the one loaded from its folder, and completes existing browser connections by itself. What the extension reads and where it goes is described in [PRIVACY.md](https://github.com/leolionart/enpass-cli/blob/main/PRIVACY.md).
- Entries with a passkey are marked, can be filtered, and show its site, account and dates. Signing in with a passkey still needs Enpass.
- Prepared, not yet tried on a real system: an AutoFill extension for passwords and one-time codes in Safari and other apps. It is only built when provisioning profiles from a paid Apple Developer account are present; without them nothing changes. Passkeys still need Enpass.
- Every shortcut can be changed in Settings → Shortcuts, not only the global one: filling, copying, one-time codes and editing. Keys already in use are refused, and each one can be reset.
- Every copy is confirmed by a short on-screen message with the entry and when the clipboard clears. When nothing can be copied, the panel stays open and says why.
- ⌘C and ⇧⌘C now also copy the password and one-time code of the selected entry in the main window. ⌃C works like ⌘C in the quick panel.
- Smoother searching, sorting and opening of the quick panel in large vaults: the vault is read in the background, search text is prepared once, and the main list waits for a short pause in typing.
- Less memory and disk use: icons are shrunk and kept in memory instead of being read again on every redraw.
- Less background work: permissions are only polled while the settings window is open, and one-time codes are computed once per period.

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
