# Enpass CLI

Use your local Enpass vault from the terminal, from a macOS app, and right inside
the sign-in fields of your browser.

![Choosing an account from the vault, right under a sign-in field](store/images/1-fill.png)

| Part | What it does |
| --- | --- |
| **[Command line](#quick-start)** | Search, read and edit entries, with text or JSON output for scripts |
| **[Enpass Companion](#enpass-companion-for-macos-prototype)** | macOS app to browse, edit and fill from anywhere; approves what scripts and agents may read |
| **[Browser extension](#browser-extension)** | Fills, saves and updates accounts in Chrome, Arc, Dia, Brave and Edge |
| **[Raycast extension](#raycast-extension)** | Finds an entry in Raycast; the app types or copies it |

On macOS, the normal setup is simple: install the CLI, run a command, let it
find your Enpass vault, then enter your Enpass master password when asked.

This project is a fork of `github.com/hazcod/enpass-cli`. It is not affiliated
with, endorsed by, or supported by Enpass.

## Quick Start

### 1. Install

If you use Homebrew:

```shell
brew tap leolionart/enpass-cli https://github.com/leolionart/enpass-cli
brew install leolionart/enpass-cli/enpass-cli
```

Update later with `brew update && brew upgrade enpass-cli`. Use the full name when installing: plain
`brew install enpass-cli` gives you the original project by hazcod, which lacks what this fork adds.

If you do not use Homebrew, run this to install and again to update:

```shell
go install github.com/leolionart/enpass-cli/cmd/enpass-cli@latest
```

If you installed earlier with `GOBIN=/opt/homebrew/bin go install …`, run that same command again to update,
or remove `/opt/homebrew/bin/enpass-cli` first and switch to the Homebrew commands above.

### 2. Check that it works

```shell
enpass-cli version
```

### 3. Search your Enpass vault

```shell
enpass-cli search github
```

What happens:

1. `enpass-cli` tries to find your default macOS Enpass vault.
2. It asks for your Enpass master password.
3. It prints matching entries as JSON.

### 4. Get one password

```shell
enpass-cli get github
```

Use a more specific search if more than one entry matches:

```shell
enpass-cli get github user@example.com
```

## Enpass Companion for macOS (prototype)

With the app installed you do not need Homebrew on the Mac: it puts `enpass-cli` on the path, and while it runs the
command works through it, with one unlock for both.

`macos/` holds a companion app: browse and edit entries, see one-time codes, or
press ⌥⌘\ anywhere, search, and press Return to type the password into the field
you were in. The vault is backed up before every change.
New to Enpass? On its first run the app walks you through making a vault in Enpass, which it needs.
It requires macOS 26 or later, and by default downloads missing website icons
directly from each site (can be turned off).
See [macos/README.md](macos/README.md) (in Vietnamese).

Download it from the [latest release](https://github.com/leolionart/enpass-cli/releases/latest)
(Apple silicon, not notarized), or build it yourself:

```shell
./macos/build-app.sh --install
open /Applications/EnpassCompanion.app
```

Scripts and agents can then ask the app for one entry, and you approve each
request on screen (or choose in Settings → Agent what they get without asking):

```shell
enpass-cli request "service/account"
enpass-cli -field login request "service/account"
```

### Browser extension

"Companion for Enpass" brings the vault into your browser through the app on the same
Mac. It has no server and no tracking; see [PRIVACY.md](PRIVACY.md). Its interface is in Vietnamese.

| Strong passwords for new accounts | Offers to save after you sign in |
| :---: | :---: |
| ![Suggesting a strong password in a sign-up form](store/images/2-strong-password.png) | ![Asking to save a new account](store/images/3-save.png) |
| **Search, fill and copy from the toolbar** | **Talks only to the app on your Mac** |
| ![The toolbar window with accounts and their fields](store/images/4-popup.png) | ![The browser and the app, connected on the same Mac](store/images/5-private.png) |

**[Install from the Chrome Web Store](https://chromewebstore.google.com/detail/companion-for-enpass/fopjonnicgpcfcadmknnkapkkakegfpp)**

To set it up, install the extension. It opens a page that starts the app and asks for the six-digit code the app shows.
The steps, including loading the extension from its folder instead, are in [macos/README.md](macos/README.md#trình-duyệt).

### Raycast extension

Find an entry in Raycast and have Enpass Companion type the account, password or one-time code into the field you
were in. Raycast itself never receives a password or code. It needs Raycast 2 and the app; its interface is in Vietnamese.

```shell
cd raycast && npm install && npm run dev   # stop with Ctrl-C once it is built; the commands stay in Raycast
```

How it works is in [macos/README.md](macos/README.md#raycast).

## Vaults and WebDAV Sync Without Enpass

The CLI can make a vault by itself and sync it through WebDAV, in the place the Enpass app uses
(`<address>/Enpass/vault.enpassdbsync`). The folder in the address must exist on the server, and every vault needs an
address of its own.

```shell
export ENPASS_WEBDAV_URL=https://dav.example.com/my-vault
export ENPASS_WEBDAV_USER=me      # the password is asked for, or comes from
                                  # ENPASS_WEBDAV_PASSWORD or ENPASS_WEBDAV_PASSWORD_COMMAND

enpass-cli -title "Personal" init ~/Vaults/personal       # a new, empty vault
enpass-cli -vault ~/Vaults/personal -dry-run sync         # only shows what would change
enpass-cli -vault ~/Vaults/personal -force sync           # the first time: puts this vault there
enpass-cli -vault ~/Vaults/personal sync                  # from then on: merges both sides

enpass-cli join ~/Vaults/personal                         # on another computer
```

Both sides are backed up before they change, to `ENPASS_BACKUP_DIR` or `enpass-cli/backups` in the configuration folder
of your account. `sync` writes nothing and asks for `-force` when there is no vault at the address yet or when more than
five entries would be removed. Attached files are not transferred. Only `https://` addresses are accepted.

Enpass does not document its vault format. New vaults have the same structure as one made by Enpass 6, but opening
them in the Enpass app has not been verified yet.

### On a Linux server

Install the release binary, no Go needed. The Linux builds are static and run on any distribution:

```shell
curl -fsSL https://raw.githubusercontent.com/leolionart/enpass-cli/main/install.sh | sh
```

Get the vault once, then keep the settings in `~/.config/enpass-cli/config` (mode `600`):

```shell
enpass-cli join /root/enpass/primary      # with ENPASS_WEBDAV_URL set as above
```

```ini
ENPASS_VAULT=/root/enpass/primary
ENPASS_PASSWORD_COMMAND=cat /root/secrets/enpass.pw
ENPASS_WEBDAV_URL=https://dav.example.com/my-vault
ENPASS_WEBDAV_USER=me
ENPASS_WEBDAV_PASSWORD_COMMAND=cat /root/secrets/webdav.pw
ENPASS_SYNC_MAX_AGE=5m
```

From then on `enpass-cli -nonInteractive get "service/account"` is all a script needs. With `ENPASS_SYNC_MAX_AGE` set,
reading commands sync first when the last sync is older than that, and `create`, `edit`, `trash`, `restore` and
`delete` sync before and after. When the server cannot be reached, the local copy is used and a warning is printed.
Variables in the environment win over the file.

On the machine that holds the WebDAV data, `ENPASS_WEBDAV_URL` can be the path of the `vault.enpassdbsync` file itself,
and no WebDAV password is needed.

## Default Vault Detection

When `-vault` and `ENPASS_VAULT` are not set, macOS checks these paths:

- `~/Library/Containers/in.sinew.Enpass-Desktop/Data/Documents/Vaults/primary`
- `~/Documents/Enpass/Vaults/primary`

The selected folder must contain `vault.enpassdb`.

<details>
<summary>Use a custom vault path</summary>

If your vault is somewhere else, pass the path directly:

```shell
enpass-cli -vault="/path/to/vault-folder" search github
```

Or set it for the current terminal session:

```shell
export ENPASS_VAULT="/path/to/vault-folder"
enpass-cli search github
```

To keep it permanently on macOS zsh:

```shell
echo 'export ENPASS_VAULT="/path/to/vault-folder"' >> ~/.zshrc
source ~/.zshrc
```

</details>

<details>
<summary>If the install command says Go is missing</summary>

Install Go first:

```shell
brew install go
```

Or download the official installer from:

https://go.dev/dl/

Then run the install command again.

</details>

<details>
<summary>If enpass-cli is not found after install</summary>

If you installed with `GOBIN=/opt/homebrew/bin`, make sure Homebrew's binary
folder is in your shell path:

```shell
echo 'export PATH="/opt/homebrew/bin:$PATH"' >> ~/.zshrc
source ~/.zshrc
```

If you installed with plain `go install`, add Go's default binary folder:

```shell
echo 'export PATH="$HOME/go/bin:$PATH"' >> ~/.zshrc
source ~/.zshrc
```

</details>

## Common Commands

```shell
enpass-cli search github
enpass-cli get github
enpass-cli -field login get github
enpass-cli -json get github
enpass-cli -details search 172.16.0
enpass-cli -and get github user@example.com
```

`search` does not print passwords. `get` prints the selected field, which is
`password` by default.

<details>
<summary>Password input options</summary>

Manual use:

```shell
enpass-cli search github
```

The CLI asks for your master password in a hidden terminal prompt.

Automation with macOS Keychain or another password command:

```shell
enpass-cli \
  -password-command="security find-generic-password -w -s 'Enpass Master Password'" \
  -nonInteractive \
  get github
```

Or through an environment variable:

```shell
ENPASS_PASSWORD_COMMAND="security find-generic-password -w -s 'Enpass Master Password'" \
  enpass-cli -nonInteractive get github
```

The command runs through `sh -c`. Its stdout is trimmed and used as the vault
password.

Simple local scripts can also use:

```shell
ENPASS_MASTER_PASSWORD="your-master-password" enpass-cli -nonInteractive get github
```

`MASTERPW` is still supported, but `ENPASS_MASTER_PASSWORD` is preferred.

</details>

<details>
<summary>Categories and infrastructure cleanup</summary>

List categories:

```shell
enpass-cli -json categories
```

Create a custom category:

```shell
enpass-cli -json categories create "Home Lab"
```

Delete a custom category after moving its items elsewhere:

```shell
enpass-cli -json categories delete "Home Lab"
```

Use a category name or UUID when creating or editing an entry:

```shell
enpass-cli -category SSH -title "SSH Web Server" create
```

Preview infrastructure categorization:

```shell
enpass-cli -json -dry-run categorize-infra > infra-dry-run.json
```

Apply the reviewed dry-run result:

```shell
enpass-cli -json -apply -from-dry-run infra-dry-run.json categorize-infra
```

`categorize-infra` backs up the vault directory before live changes.

</details>

<details>
<summary>Sorting and legacy commands</summary>

Sort examples:

```shell
enpass-cli -sort=updated search github
enpass-cli -sort=created search
enpass-cli -sort=used list
enpass-cli -sort=usage list
```

Supported sort keys: `title`, `login`, `created`, `updated`, `used`, `usage`.

Legacy commands are still available:

| Command | Description |
| --- | --- |
| `list FILTER` | List entries without passwords |
| `show FILTER` | List entries with passwords |
| `copy FILTER` | Copy the password to the clipboard |
| `pass FILTER` | Print the password |
| `ui` | Open the terminal UI |
| `create` | Create a vault entry |
| `edit FILTER` | Edit a vault entry |
| `trash FILTER` | Move an entry to trash |
| `restore FILTER` | Restore a trashed entry |
| `delete FILTER` | Permanently delete an entry |
| `init FOLDER` | Make a new, empty vault |
| `join FOLDER` | Get a vault from WebDAV into a new folder |
| `sync` | Merge the vault with its copy on WebDAV |
| `dryrun` | Open the vault without reading entries |
| `version` | Print the CLI version |
| `help` | Print help |

</details>

<details>
<summary>Security notes</summary>

- Do not put the actual vault password directly in a command argument.
- Prefer a password manager or macOS Keychain for automation.
- Use `search` before `get` so scripts can identify the right entry without
  exposing passwords.
- Test write operations on a disposable vault before using a real vault.
- Never commit vault files, exports, passwords, or screenshots containing
  secrets.

</details>

<details>
<summary>Development</summary>

Build from source:

```shell
git clone https://github.com/leolionart/enpass-cli.git
cd enpass-cli
make build
```

Run tests:

```shell
go test ./...
```

Smoke test with the bundled fixture vault:

```shell
ENPASS_MASTER_PASSWORD="absolutely-No-clue" ./enpass-cli -vault=./test -nonInteractive search Whatever
ENPASS_MASTER_PASSWORD="absolutely-No-clue" ./enpass-cli -vault=./test -nonInteractive get Whatever
```

</details>

## License

MIT. See [LICENSE](LICENSE).
