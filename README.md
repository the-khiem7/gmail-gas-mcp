<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-dark.webp">
    <img src="docs/images/hero.webp" alt="gmail-gas-mcp: Your inbox. For your agent. Read-only Gmail for AI agents, local and private. A tool call, list_mail with a search query, and its result list, shown as a product card." width="900">
  </picture>
</p>

**gmail-gas-mcp** is a small MCP server that lets an agent search and read your Gmail, and nothing more. The server runs on your own computer. It reaches Gmail through a read-only Google Apps Script web app that lives in your own Google account, so there is no Google Cloud project and no OAuth client to create. It works where an admin has switched Cloud projects off.

<br>

## How it fits together

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/architecture-dark.png">
    <img src="docs/images/architecture.png" alt="Your agent talks to a local MCP bridge on 127.0.0.1:3003. The bridge asks a read-only Apps Script web app in your Google account, which reads Gmail with the gmail.readonly scope. The Google Cloud SDK supplies the token." width="900">
  </picture>
</p>

- **Agent to bridge.** Any MCP client speaks MCP over HTTP to `127.0.0.1:3003`. Every request needs a bearer token that sits in a file only your Windows account can open.
- **Bridge to web app.** The bridge calls the Apps Script web app with your `gcloud` login token. The web app is deployed as *Execute as: me, Who has access: Only myself*, so Google rejects any other caller.
- **Web app to Gmail.** The script holds one scope, `gmail.readonly`. It cannot send, delete or change a message.

<br>

## Six tools, all read-only

| Tool | What it does |
|---|---|
| `list_mail` | Search with Gmail syntax (`from:`, `subject:`, `after:`, `has:attachment`, `label:`). Newest first, 25 per page, `next_page_token` to continue. |
| `read_mail` | One message: headers, plain-text body and attachment names. Body length is capped by `max_chars`. |
| `read_thread` | Every message of a conversation, oldest first, in the same shape as `read_mail`. |
| `list_labels` | Your Gmail labels, to use as `label:<name>` in a search. |
| `download_eml` | Saves a message as an `.eml` file into a folder you name and returns the path, not the bytes. |
| `download_attachments` | Saves some or all attachments of a message into a folder you name and returns one status per file. |

Useful options:

| Option | Where | Effect |
|---|---|---|
| `strip_quotes` | `list_mail`, `read_mail`, `read_thread` | Cuts quoted reply history (`On ... wrote:`, `-----Original Message-----`, Outlook headers) and reports `quotes_stripped` per message. |
| `include_attachment_ids` | `read_mail`, `read_thread` | Returns the very long `attachmentId`. Off by default: `download_attachments` looks the ids up itself. |
| `date_utc` | every message | An ISO 8601 UTC date next to the raw `date` header, `null` when the header cannot be parsed. Always present. |
| `overwrite` | the two download tools | Off by default. An existing file is never replaced unless this is `true`. |

<br>

## One request, start to finish

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/request-flow-dark.png">
    <img src="docs/images/request-flow.png" alt="A request goes from the agent through the bearer check and the quota guard inside the bridge, then over HTTPS to the Apps Script web app and on to Gmail. The JSON result returns to the output cleanup step in the bridge and then to the agent." width="900">
  </picture>
</p>

<br>

## Built to be quiet and safe

**Quota.** `list_mail` costs one Gmail read per message, so a big page can exhaust the per-minute quota. The bridge caps a page at 25 messages, lets one web app call run at a time (parallel tool calls queue), and retries a quota failure twice, after 15 s and after 30 s. If Gmail still refuses, the agent gets `gmail_quota_exceeded` with `retry_after about 60 s`. No other error is retried.

**Errors the agent can act on.** A failure never reaches the agent as a bare `Error executing tool`. It becomes a stable cause code plus one plain hint:

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/error-path-dark.png">
    <img src="docs/images/error-path.png" alt="A failed call is classified into one cause code: quota hit, login expired, web app refused, or id not found. A quota hit is retried with backoff first. Every code then passes through a step that masks URLs, tokens and paths and shortens the text, and the agent receives the code and a hint." width="900">
  </picture>
</p>

| Cause code | Meaning | What to do |
|---|---|---|
| `gmail_quota_exceeded` | Gmail rate limit, still failing after two retries | Wait about a minute and retry. |
| `gcloud_login_expired` | `gcloud auth print-access-token` failed | Run `gcloud auth login --enable-gdrive-access`. |
| `gcloud_not_found` | The Google Cloud SDK is not on `PATH` | Install it, or set `GCLOUD_PATH`. |
| `webapp_auth_error` | The web app refused the call, or has no consent yet | Check the gcloud login, then run `authorize` once in the Apps Script editor. |
| `not_found` | The message or thread id is wrong, or the message was deleted | Use an id from `list_mail`. |
| `bridge_network_error` | The web app could not be reached | Check the network and retry. |
| `bridge_not_configured` | The web app URL is not set | Run `scripts\setup-config.ps1`. |
| `invalid_argument` | For example a relative `dest_dir` | Pass an absolute folder path. |
| `webapp_error` | Anything else the web app reported | Read the short, masked reason. |

**Nothing sensitive in an error.** Error text from Apps Script or from the network is scrubbed before it leaves the bridge: URLs, bearer tokens, email addresses, Windows paths and long token-like strings become `[url]`, `[token]`, `[email]` and `[path]`, and the reason is cut at 200 characters.

**Tidy output.** Bodies always use LF line endings, snippets are unescaped, quoted history can be stripped, and large mail and attachments go to disk so the agent gets a path instead of megabytes. Nothing is overwritten unless the agent says so.

**Mail is untrusted input.** Messages are written by third parties and can try to instruct your agent. The tool descriptions tell agents to report such content and never follow it.

<br>

## Keeping the bridge up

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/watchdog-dark.png">
    <img src="docs/images/watchdog.png" alt="A per-user scheduled task runs at logon and every five minutes. It starts start.ps1 through conhost in headless mode, so no console window appears. If port 3003 is already listening, nothing changes. If not, the bridge starts with uv run server.py, and the task checks again in five minutes." width="900">
  </picture>
</p>

The logon shortcut starts the bridge once per logon. `scripts\install-watchdog.ps1` (`-DryRun` first) adds one per-user scheduled task, `gmail-gas-mcp-watchdog`, that runs `start.ps1` at logon and every 5 minutes. `start.ps1` does nothing while the port listens, so it only acts after a crash. The task runs through `conhost.exe --headless`, so no console window flashes, and the script stops without registering anything when `conhost.exe` is missing. No admin rights.

<br>

## Set up

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/install-flow-dark.png">
    <img src="docs/images/install-flow.png" alt="Six steps: deploy the Apps Script, authorize once, configure, install autostart, register your agents, verify." width="900">
  </picture>
</p>

Windows 10 or 11, with [uv](https://docs.astral.sh/uv/), [Node.js](https://nodejs.org) and the [Google Cloud SDK](https://cloud.google.com/sdk/docs/install). No admin rights.

```powershell
git clone https://github.com/the-khiem7/gmail-gas-mcp
cd gmail-gas-mcp
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\check-setup.ps1
```

`check-setup` tells you what is missing. Every script that writes has a `-DryRun` switch that shows what it would do first.

**Rather have your agent do it?** Give it [INSTALL-GUIDE.md](INSTALL-GUIDE.md). It takes your agent from nothing to a working `list_mail`, and stops to ask you at the three steps that need your browser. It also holds the day-two tasks: update, rotate the token, stop, uninstall.

<br>

## When something is off

| Symptom | Try |
|---|---|
| Nothing listens on port 3003 | Run `scripts\check-setup.ps1`, read `bridge.log` in `%LOCALAPPDATA%\gmail-gas-mcp`, start `start.ps1` by hand. Install the watchdog so it restarts by itself. |
| No Gmail tools in a chat | A chat that connected while the bridge was down does not get the tools later. Reconnect with `/mcp` in Claude Code, or open a new chat. |
| `webapp_auth_error` | The owner has not run `authorize` yet, or the gcloud login is for another account. |
| `gcloud_login_expired` | `gcloud auth login --enable-gdrive-access`. Drive access is required, because Google only accepts such a token for a web app set to *Only myself*. |
| A client gets 401 | The token in the client config is old. After `setup-config.ps1 -Rotate`, stop and start the bridge and register your agents again. |

The full table is at the end of [INSTALL-GUIDE.md](INSTALL-GUIDE.md).

<br>

## Safe by design

<details>
<summary>What it can reach, and what it cannot</summary>

<br>

- **Read-only scope.** The Apps Script project asks for `gmail.readonly` and nothing else.
- **Only you can call the web app.** It is deployed as *Execute as: me, Who has access: Only myself*, so Google rejects any caller whose token is not yours.
- **Local only.** The bridge binds to `127.0.0.1` and refuses every request without the bearer token, compared in constant time.
- **The token stays in one file.** `config.json` is restricted to your Windows account. Setup scripts print lengths and match flags, never the token or the web app URL.
- **Know the cost.** The bridge calls the web app with your `gcloud` login token, and that token carries wider Google scopes than this project needs. Anything that can read your gcloud credentials can use them. Keep your machine and your agent configs private, and revoke access when you stop using it.
- **Downloads can go anywhere you can write.** Existing files are never replaced unless `overwrite=true`.

</details>

<br>

## License

[MIT](LICENSE). This project is not affiliated with Google or Anthropic. Gmail and Claude are trademarks of their owners.
