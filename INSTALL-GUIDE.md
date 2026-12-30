# Install guide for an agent

This guide takes you, the agent, from nothing to a working `list_mail` call for your user. Follow the steps in order. Three steps need your user's browser: say so, wait, and carry on when they confirm.

## Rules

- **Never print or read these:** `config.json`, the bearer token, the web app URL or its deployment id, the output of `gcloud auth print-access-token`. The scripts print only lengths and match flags. Do not work around that.
- **Dry run first.** Every script that writes has `-DryRun`. Run it, show the output to your user, then run the same command without `-DryRun`.
- **Run commands from the repository root** in Windows PowerShell, in this form:

  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts\<script>.ps1 <arguments>
  ```

- **No admin rights.** If a step seems to need them, stop and tell your user.
- **Stop on a failure.** Read the message, use the troubleshooting table at the end, and ask your user when it does not cover the case.

## What you are installing

| Part | What it is | Where it lives |
|---|---|---|
| Web app | `apps-script/`: a read-only Gmail reader, deployed into the user's own Google account as *Execute as: me, Who has access: Only myself* | Google |
| Bridge | `mcp-bridge/`: a local MCP server on `127.0.0.1:3003` | the user's PC, started at logon |
| Config | `config.json`: the web app URL and the bearer token, readable only by the user | `%LOCALAPPDATA%\gmail-gas-mcp\` |

## Step 0 - Check the machine

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\check-setup.ps1
```

It is read-only. Read each line. At this point the `config`, `start.ps1`, `bridge` and agent-entry lines are expected to fail or warn: they are fixed by the later steps. These must be OK before you go on:

| Line | If it fails |
|---|---|
| `uv` | `winget install --scope user astral-sh.uv`, then open a new terminal |
| `node` | Ask your user to install Node.js (LTS). Stop until they have |
| `clasp` | `npm i -g @google/clasp@3`, then open a new terminal |
| `gcloud` | Install the Google Cloud SDK for the user, without admin rights: see below |

**Google Cloud SDK without admin rights.** Run in PowerShell:

```powershell
$zip = "$env:TEMP\google-cloud-cli.zip"
Invoke-WebRequest -UseBasicParsing -Uri "https://dl.google.com/dl/cloudsdk/channels/rapid/downloads/google-cloud-cli-windows-x86_64-bundled-python.zip" -OutFile $zip
New-Item -ItemType Directory -Force "$env:LOCALAPPDATA\Google" | Out-Null
tar.exe -xf $zip -C "$env:LOCALAPPDATA\Google"
$sdk = "$env:LOCALAPPDATA\Google\google-cloud-sdk"
[Environment]::SetEnvironmentVariable("CLOUDSDK_PYTHON", "$sdk\platform\bundledpython\python.exe", "User")
$p = [Environment]::GetEnvironmentVariable("Path", "User")
if (($p -split ";") -notcontains "$sdk\bin") { [Environment]::SetEnvironmentVariable("Path", "$p;$sdk\bin", "User") }
```

Use `tar.exe`, not `Expand-Archive`: the package has about 34,000 files and `Expand-Archive` is very slow with Windows Defender. A symlink error from the `gsutil` test folder is harmless. Open a new terminal afterwards and run `gcloud --version`.

## Step 1 - Sign in to gcloud (your user clicks)

The bridge calls the web app with the user's gcloud login. Drive access is required, because Google only accepts such a token for a web app set to *Only myself*.

```powershell
gcloud auth login --enable-gdrive-access
```

Tell your user a browser page opens: pick their Google account, read the consent page, and choose Allow. The consent page lists wide permissions. That is how the Google Cloud SDK works and it cannot be narrowed. Run `check-setup.ps1` again: the `gcloud login` line must be OK.

## Step 2 - Switch on the Apps Script API and sign in to clasp (your user clicks)

1. Ask your user to open https://script.google.com/home/usersettings and set **Google Apps Script API** to **On**.
2. Run `clasp login`. A browser page opens: they choose their account and Continue.

## Step 3 - Deploy the web app

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\deploy-apps-script.ps1 -DryRun
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\deploy-apps-script.ps1
```

It creates a standalone script in the user's account, pushes `apps-script/`, restores `appsscript.json` (clasp replaces it with a default manifest that is not *Only myself*), deploys, and saves the web app URL into `config.json` without printing it. Success: `deployed version 1` and `readback match: ... True`.

## Step 4 - Authorize once (your user clicks)

Until the owner consents, the web app answers "Authorization needed".

1. Run `clasp open-script`. The script editor opens.
2. Tell your user to pick the function **authorize** in the function list next to Run and press **Run**.
3. In the dialog: **Review permissions**, choose their account, **Advanced**, **Go to gmail-gas-mcp (unsafe)**, **Allow**. The warning appears because the script is theirs and unverified.
4. The execution log shows "Execution completed".

## Step 5 - Configure

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\setup-config.ps1 -DryRun
```

Step 3 already saved the URL and generated the token, so the expected answer is `nothing to change`. If your user deployed by hand, pass `-GasUrl <the /exec URL>` once, without printing it back.

## Step 6 - Start the bridge at logon, and now

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install-autostart.ps1 -DryRun
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install-autostart.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\gmail-gas-mcp\start.ps1"
```

The first start downloads Python and the libraries and can take a minute. Then check:

```powershell
Get-NetTCPConnection -LocalAddress 127.0.0.1 -LocalPort 3003 -State Listen
```

One row means the bridge is up. If not, see the troubleshooting table.

The logon shortcut starts the bridge only at logon. To restart it when it stops later, offer your user the watchdog: one per-user scheduled task named `gmail-gas-mcp-watchdog` that runs `start.ps1` at logon and every 5 minutes (`start.ps1` does nothing while the port listens). The action is `conhost.exe --headless powershell.exe ... -File start.ps1`, so no console window flashes; the script stops without registering anything when `conhost.exe` is missing. It needs no admin rights.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install-watchdog.ps1 -DryRun
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install-watchdog.ps1
```

## Step 7 - Register your user's agents

Ask which agents they use. Then, for example:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\register.ps1 -Agents claude,kiro -DryRun
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\register.ps1 -Agents claude,kiro
```

| Agent | What it writes | Notes |
|---|---|---|
| `claude` | `gmail-gas` in `~/.claude.json` | Uses a `headersHelper`: the token is not stored in the file. Open a new Claude Code session afterwards |
| `kiro` | `gmail-gas` in `~/.kiro/settings/mcp.json` | Kiro has no header helper, so the token is written as a literal header and the file is restricted to the user. Run this again after every token rotation |
| `generic` | nothing | Prints a config template with a token placeholder for any other MCP client. Fill the token in yourself from `config.json` without echoing it |

An existing file is copied to `<name>.bak-gmail-gas-<timestamp>` first, and only the `gmail-gas` entry changes. Running the script again changes nothing.

## Step 8 - Verify

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\verify.ps1
```

Every line must say `PASS`: the bridge refuses a request without the token, initializes, lists six tools, and returns one message through the web app. `-Full` also reads a thread and saves a test `.eml` and attachment into a temporary folder it deletes afterwards.

Then, in a **new** agent session, call `list_mail` with `max_results` set to 1. Success is a result with `count` 1. Report only that, not the mail.

Setup is complete when `check-setup.ps1` prints `no FAIL items`.

## Day two

| Task | What to run |
|---|---|
| Update the code (`git pull`) | If `apps-script/` changed: `deploy-apps-script.ps1 -Update`, which keeps the same URL. Then `stop-bridge.ps1` and start the bridge again, because the running process still holds the old code |
| Rotate the token | `setup-config.ps1 -Rotate`, then `stop-bridge.ps1`, then `start.ps1`, then `register.ps1 -Agents kiro`. Claude Code reads the new token on its own. Run `verify.ps1` |
| Stop the bridge | `stop-bridge.ps1` (`-DryRun` first). It refuses to stop a process it cannot show to be the bridge. While the watchdog task exists it starts the bridge again within 5 minutes: remove the task first with `Unregister-ScheduledTask -TaskName gmail-gas-mcp-watchdog -Confirm:$false` |
| Remove the watchdog only | `Unregister-ScheduledTask -TaskName gmail-gas-mcp-watchdog -Confirm:$false`, or `uninstall.ps1`, which removes that one task (by exact name) together with everything else || Remove everything | `uninstall.ps1 -DryRun`, then `uninstall.ps1`. Its closing lines list what is left to do by hand: Google access, the Apps Script project, clasp sign-out |
| Remove everything | `uninstall.ps1 -DryRun`, then `uninstall.ps1`. Its closing lines list what is left to do by hand: Google access, the Apps Script project, clasp sign-out |

## Troubleshooting

| Symptom | Cause | What to do |
|---|---|---|
| Nothing listens on port 3003 | `uv` not on PATH, `config.json` missing, `gas_url` or token missing, Python download blocked, or the logon start has not run yet | Read `server.log`, `server.err.log` and `bridge.log` in `%LOCALAPPDATA%\gmail-gas-mcp`. Run `check-setup.ps1`. Start the bridge by hand with `start.ps1` |
| `port 3003 ... is already in use` | Another program holds the port | `check-setup.ps1` shows whether it is the bridge. `stop-bridge.ps1` leaves foreign processes alone unless `-Force` is given |
| Tool says "Authorization needed" / "web app has no consent yet" | The owner has not run `authorize` | Repeat step 4. Do it again after any change to the scopes in `appsscript.json` |
| Tool says gcloud failed, or `gcloud not found` | Not signed in, session expired, wrong account, or gcloud not on PATH | `gcloud auth login --enable-gdrive-access` with the account that owns the script. `gcloud auth list` shows which account is active. Set `GCLOUD_PATH` to `gcloud.cmd` if it lives off PATH |
| "non-JSON body" from the web app | Token expired, token from a different account, token without Drive access, or the deployment id is wrong | Sign in again as in step 1. Check that `config.json` points at a deployment with a version number, not `@HEAD` |
| A client gets 401 | The token in the client config is old, or the old bridge is still running | After a rotation run `stop-bridge.ps1`, start the bridge, and register Kiro again |
| A chat that was open while the bridge was down has no Gmail tools, even after the bridge is back | The agent loads the tools once, when the chat connects. A chat that connected while nothing listened does not get them later | Reconnect with `/mcp` (Claude Code), or open a new chat. To keep the bridge up, install the watchdog (step 6) |
| Bridge stopped and stays down until the next logon | Only the logon shortcut starts it | `install-watchdog.ps1` registers the `gmail-gas-mcp-watchdog` task that restarts it within 5 minutes. `check-setup.ps1` shows whether the task exists |
| `check-setup.ps1` says the bridge folder in `start.ps1` is missing | The repository moved or was deleted after `install-autostart.ps1` wrote `start.ps1` | Run `install-autostart.ps1` again from the current repository folder |
| Scripts are blocked | Execution policy | Keep `-ExecutionPolicy Bypass` in the command. If policy still blocks it, ask the user's IT |
| Large messages fail | Each web app call may run for six minutes | Retry. The bridge fetches in 6 MB parts |

## Limits

The web app allows 6 minutes per call, 30 calls at once and about 50,000 mail reads a day on Workspace. The web app answers from `script.googleusercontent.com` after a redirect, so a proxy must allow that host.
