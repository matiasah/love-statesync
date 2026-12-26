---
name: sqlite-mcp-setup
description: Configure, enable, or troubleshoot jparkerweb/mcp-sqlite in VS Code for a SQLite database in love-statesync.
---

# SQLite MCP setup

Use this skill when asked to configure or repair the SQLite MCP connection.
The server connects to one database file, not a folder, and exposes write
operations as well as reads.

## Select the database

1. Locate the repository and inspect the requested database path. The current
   local setup uses `C:\Git\love-statesync\database.db`; do not assume that path
   exists on another machine.
2. Ask the user when the target is ambiguous, missing, or empty. SQLite can
   create a database at an incorrect path, so do not silently create a new file.
   Never replace or truncate an existing database.
3. Explain that this server has write access. Do not describe it as read-only
   or enable automatic approval of database writes.

## Configure VS Code

Read the current configuration before editing. Preserve unrelated servers and
inputs. Use the existing configuration scope unless the user requests another:
user-level `mcp.json` applies across workspaces; `.vscode/mcp.json` is
workspace-local. Do not commit machine-specific absolute paths to the project.
On Windows, the default user configuration is
`%APPDATA%\Code\User\mcp.json`; profiles or other VS Code editions may differ.

Verify Node.js and npx are installed. Check the upstream
[setup instructions](https://github.com/jparkerweb/mcp-sqlite#setup) and choose
an explicit package version. The verified local setup uses `mcp-sqlite@1.0.9`:

```json
{
    "servers": {
        "love-statesync-sqlite": {
            "type": "stdio",
            "command": "npx",
            "args": [
                "-y",
                "mcp-sqlite@1.0.9",
                "C:\\Git\\love-statesync\\database.db"
            ]
        }
    }
}
```

Merge the server entry rather than replacing the entire configuration. Use
an absolute database path so the connection is independent of working directory.
The first launch may download the package and its dependencies from npm; this
does not require uploading database contents.

If Windows cannot launch npx directly, use the discovered absolute `node.exe`
path as `command` and prepend the installed `npx-cli.js` path to `args`.
For a standard Node installation, these are
`C:\Program Files\nodejs\node.exe` and
`C:\Program Files\nodejs\node_modules\npm\bin\npx-cli.js`.
Verify both paths instead of assuming they exist.

## Enable and verify

1. Validate the edited JSON. Start or restart the entry through VS Code's
   **MCP: List Servers**, accepting any required user trust prompt.
2. Discover the configured server's tools and call `db_info`. Confirm that
   `dbPath` matches the selected absolute path and `exists` is true.
   Call `list_tables` to check database access. An empty table list is valid
   for an intentionally empty database; do not create test tables or records.
3. If the editor connection is unavailable, test the exact configured command
   with an MCP client: initialize, send the initialized notification, and call
   `db_info`. Close the client and stop only processes started for that check.
   Distinguish a successful command test from an active VS Code connection.
4. On failure, inspect server stderr or VS Code's MCP output. Distinguish first
   installation delays, missing executables, native sqlite3 installation errors,
   invalid paths, permissions, and database errors. Report unresolved failures;
   never substitute a different database or silently discard data.

Report the configuration scope, server name, selected database, and verification
performed. Keep database contents local and avoid exposing records in logs.
