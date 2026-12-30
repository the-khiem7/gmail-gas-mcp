<h1 align="center">Your inbox.<br>For your agent.</h1>

<p align="center"><strong>Read-only Gmail for Claude Code, Kiro and any MCP client.</strong><br>No Google Cloud project. No OAuth client to create.</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/architecture-dark.png">
    <img src="docs/images/architecture.png" alt="Your agent talks to a local MCP bridge. The bridge calls a read-only Apps Script web app in your Google account, which reads Gmail." width="900">
  </picture>
</p>

<br>

## Ask. It reads.

> *Find the invoices from last quarter and save the PDFs to `D:\invoices`.*

Your agent searches the way you do, with Gmail search syntax. It reads messages and whole threads. It saves a message as an `.eml` file or pulls out its attachments into a folder you name.

<p align="center">
  <code>list_mail</code> &nbsp; <code>read_mail</code> &nbsp; <code>read_thread</code> &nbsp; <code>list_labels</code> &nbsp; <code>download_eml</code> &nbsp; <code>download_attachments</code>
</p>

<br>

## Read-only. Really.

The web app holds one permission, `gmail.readonly`. It cannot send, delete or change a message, and it answers only to you.

<br>

## No Cloud project

A small Apps Script in your own Google account does the reading. You skip the Cloud console, the consent screen and the OAuth client. It works where an admin has switched Cloud projects off.

<br>

## One bridge for every agent

A single local process serves Claude Code, Kiro and anything else that speaks MCP over HTTP. It listens on `127.0.0.1` only, behind a token that stays in a file only you can open.

<br>

## Files, not floods

Large mail and attachments are saved to disk and the agent gets the path, not the bytes. Nothing is ever overwritten unless the agent says so.

<br>

## Set up in six steps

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

**Rather have your agent do it?** Give it [INSTALL-GUIDE.md](INSTALL-GUIDE.md). It takes your agent from nothing to a working `list_mail`, and stops to ask you at the three steps that need your browser.

**Keep it running.** The logon shortcut starts the bridge once per logon. `scripts\install-watchdog.ps1` (`-DryRun` first) adds one per-user scheduled task, `gmail-gas-mcp-watchdog`, that starts it again within 5 minutes if it stopped. The task runs `start.ps1` through `conhost.exe --headless`, so no console window flashes; the script stops without registering anything when `conhost.exe` is missing. No admin rights. Remove it with `scripts\uninstall.ps1` or `Unregister-ScheduledTask -TaskName gmail-gas-mcp-watchdog -Confirm:$false`.

**No Gmail tools in a chat?** A chat that connected while the bridge was down does not get the tools later. Reconnect with `/mcp` in Claude Code, or open a new chat.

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
- **Mail is untrusted input.** Messages are written by third parties and can try to instruct your agent. The tool descriptions tell agents to report such content and never follow it.
- **Downloads can go anywhere you can write.** Existing files are never replaced unless `overwrite=true`.

</details>

<br>

## License

[MIT](LICENSE). This project is not affiliated with Google, Anthropic or Amazon. Gmail, Claude and Kiro are trademarks of their owners.
