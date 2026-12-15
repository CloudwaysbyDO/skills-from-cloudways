# Access Checklist

Ask these before any migration work. Report the result as a table with Ready, Missing or Optional skipped.

Run the four connection checks below first. Each one is a real call with a pass or fail result, so report what
the call returned. Don't report what the user said or what you expect. Several of these connections often
already exist on a Cloudways account, so check before asking the user to set anything up.

Never write site URLs, IDs, usernames or credentials into this skill. Find them at run time and keep them in
the runtime's credential store (Hermes `~/.hermes/.env`, OpenClaw `skills.entries.<key>.env`, see
`runtime-compat.md`) or the project.

## Step 0: ask the user about the two MCP connections (prompt box, always)

Ask with `clarify` (Hermes) or the runtime's ask-user tool (OpenClaw, see `runtime-compat.md`) before the connection checks:

> Have you added the Cloudways MCP (AI Agent, MCP, Cloudways MCP) and connected your website through the
> WordPress MCP (AI Agent, MCP, WordPress MCP)?

Options: both done / only Cloudways MCP / only WordPress MCP / neither. For anything but both done, guide:

- **Cloudways MCP:** in the Cloudways platform open AI Agent, then MCP, then Cloudways MCP, and add or enable it
  for this agent. If the tools are still missing, use `manage_connections` (`status`, `install`, `enable`,
  `authorize`, see check 2).
- **WordPress MCP:** in the Cloudways platform open AI Agent, then MCP, then WordPress MCP, and connect the
  website to migrate. This writes `WP_SITES`, `WP_URL_<name>` and `WP_BASIC_AUTH_<name>` for the site (see the
  `wordpress-mcp-auth` skill). The user never pastes a password in chat.

The answer is not evidence. The connection checks below decide whether each one is Ready.

## Connection Checks (run first, in this order)

### 1. WordPress Application Password connected

Pass when an authenticated call returns the user with an Editor or Administrator role.

Credentials can come from two places. Check both and use the first that works:

- **WordPress MCP connection (preferred).** `WP_SITES`, `WP_URL_<name>`, `WP_BASIC_AUTH_<name>` in
  `~/.hermes/.env` (see the `wordpress-mcp-auth` skill). Match `<name>` to the site by its URL, not by
  label: the label can be the site title and not the app name.
- **Plain variables.** `WP_SITE_URL` + `WP_USERNAME` + `WP_APP_PASSWORD`, or `WP_SITE_URL` + `WP_BASIC_AUTH`.

```bash
# Never print the auth value. Parse .env with Python or Node, not `source`
# (other lines in .env can break a shell source).
curl -s -H "Authorization: <value of WP_BASIC_AUTH_<name>>" "<WP_URL_<name>>/wp-json/wp/v2/users/me?context=edit"
# Expect: "slug" and "roles" containing administrator or editor.
# 401 rest_not_logged_in -> password wrong or Application Passwords disabled
# 403 on /wp-json/        -> security plugin or Cloudflare blocking the REST API
```

Also confirm `GET /wp-json/` lists `application-passwords` under `authentication`. Then pass the site name to
the exporter as `--site <name>`.

If neither source exists, ask the user to create an Application Password in wp-admin (Users, Profile,
Application Passwords) and add it to `~/.hermes/.env` themselves, or to connect the site through the
WordPress MCP. Never accept the password in chat.

### 2. Cloudways MCP connected

Pass when a read-only Cloudways call returns data for the account.

```text
tool_search ["cloudways"]                          -> mcp__cloudways__* tools must be listed
mcp__cloudways__app_list {label: "<app name>"}     -> returns the app, with server_id and app_id
mcp__cloudways__server_get {server_id}             -> public_ip, master_user
velocity_tools > velocity_plans_list               -> plans, regions, framework and Node ids
velocity_tools > velocity_server_list              -> existing Velocity servers (and app slots)
```

Note `server_id`, `app_id`, the server IP and the app's `sys_user` for later steps. Keep them in the
project or session, never in this skill.

- **No `mcp__cloudways__*` tools:** the MCP isn't installed or enabled. Use `manage_connections`
  (action `status`, then `install`/`enable`/`authorize` with `mcp: true`).
- **`Your access token is invalid`:** some Cloudways endpoints return this while others work. Retry with a
  different read-only call before reporting the MCP as broken. If every call fails, ask the user to create a
  new API token in the Cloudways dashboard.
- **App not found:** list without a label filter and ask the user which app it is.

Without the MCP, rows 5, 9, 10 and 11 fall back to the Cloudways UI (`references/velocity-deploy.md`).

### 3. SFTP access (default path: always try it. The credential and allowlist changes are approval gates)

SFTP is the primary way to reach the site's files: the full uploads folder, no HTTP rate limits, and no bot
challenge. Always attempt it, and ask before each change to the user's account. Creating an SFTP/SSH user
changes the user's Cloudways account and puts a new password in play. **Always ask
for explicit approval first, even if the user said earlier "create SFTP credentials" or "do whatever is needed".**
Ask with the `clarify` tool and show exactly what will happen, with the real values filled in:

> To read the uploads folder over SFTP I will, on app **<app label>** (server <server_id>):
> 1. Create an SFTP/SSH user `<username>` with a random password (stored only in `~/.hermes/.env`)
> 2. Attach a new SSH key from this machine (`~/.ssh/<app>_ed25519`) and connect with the key only
> 3. Turn on SSH access for the app
>
> Nothing on the WordPress site itself changes. You can delete the user afterwards in Cloudways,
> Application, Access Details. Approve?

Options: approve, skip SFTP (REST API only), or the user creates the credential themselves.

If the user picks skip, mark row 5 Optional skipped and fall back to the REST API and HTTP media. Do not skip on
your own: try SFTP first.

Before asking, check what already exists: `app_credentials` (existing users) and `app_ssh_access_get`. If a
usable credential already exists, ask to use it instead of creating a new one.

After approval:
1. `apps` > `app_credentials_create` (username, generated password). The Cloudways API requires the password
   in the call, so it is visible in the transcript. Tell the user to rotate it afterwards. Access uses the
   key only.
2. `ssh_keys` > `ssh_key_create` with `app_creds_id`. Use a dedicated ed25519 key generated locally.
3. `apps` > `app_ssh_access_update enable`, then poll `operation_status`.
4. Save host, user, password, key path and app path to the runtime's credential store (Hermes: `~/.hermes/.env`,
   chmod 600). Add a `Host` alias to `~/.ssh/config`. The local half is `scripts/sftp-access.sh`:
   `keygen <alias>` (prints the public key to attach), `config <alias> <host> <user>`, `myip`, `test <alias>`,
   `pull <alias> <dir>`. The host is the server's `public_ip` from `server_get`.
5. **Allowlist this machine's IP when port 22 is blocked** (approval gate, second yes). Test the port first
   (`bash -c 'echo > /dev/tcp/<ip>/22'` with a 10 second timeout). If it times out although SSH is enabled:
   - `security` toolset, `security_get_whitelisted_ips` (read-only): note the current list and policy. Then
     `security_check_blacklisted_ip` for this machine's IP (`sftp-access.sh myip`).
   - Ask with `clarify` to set the SFTP allowlist: `security_update_whitelisted_ips` with `type: sftp`,
     `ipPolicy: block_all` and the **full** list (existing IPs plus this machine's IP). The call replaces the
     list, so an incomplete list can lock the user out. Show the final list in the prompt.
   - Retest after about 30 seconds. In the field, port 22 opened right after the change.
   - Tell the user at the end how to undo it (remove the IP, or set the policy back to what it was).
6. The same applies to other blocks on the way to the site. If the REST API answers with an HTML challenge page
   instead of JSON, first send a browser User-Agent. If it still fails, SFTP gives the files, and a database
   or `wp-admin` export (Tools, Export) gives the content. Ask the user to allowlist the agent IP in the
   Cloudways bot protection or security plugin only as the last resort.

Verify with real connections and report both results:
- `sftp -o BatchMode=yes -b - <alias>` listing `public_html/` -> SFTP Ready
- `ssh -o BatchMode=yes <alias> 'echo ok'` -> Shell Ready, or "Shell access is disabled" -> Shell Missing.
  `app_ssh_access_get` can keep reporting false after "Operation completed". Retry once at most, then report
  it. SFTP alone is enough for media, and the REST API covers content.

If the user declines, mark row 5 **Optional skipped** and continue. Media downloads over HTTP.

### 4. GitHub connected and authenticated

Pass only when **both** sides work.

**a. Local push access** (this machine creates the repo and pushes):

```bash
gh auth status                       # expect: Logged in to github.com account <login>, scopes include repo
gh api user --jq .login              # expect: the owner the user named
```

If `gh` isn't logged in, use the device flow in the `github` skill (`references/auth.md`). Ask for scopes
`repo,read:org,gist,workflow`. Show the user the code and URL, and poll in the background. On headless boxes
write `~/.config/gh/hosts.yml` directly (chmod 600), then `gh auth setup-git`. Never print the token.
A `GITHUB_TOKEN` in `~/.hermes/.env` also works (check it with `GET https://api.github.com/user`).

**b. Cloudways side** (Velocity pulls the code):

```text
velocity_tools > velocity_vcs_connections_get     -> github: connected true, status active, username
velocity_tools > velocity_vcs_namespaces_list     -> the owner's namespace id (refresh: true)
```

The Cloudways GitHub username must match the repo owner, or the owner must be an org that the Cloudways
GitHub app can access. If it isn't connected, the user connects GitHub in the Cloudways console (OAuth runs
in the browser, so the agent can't do it). After the repo exists, confirm it shows up in
`velocity_vcs_repos_list`. If it doesn't, the Cloudways Deploy app is limited to selected repositories, and
the user must add this repo there.

## Full Checklist

| # | Access | Required? | Why it is needed | How it is checked / provided |
|---|---|---|---|---|
| 1 | WordPress site URL | Required | Source of all content | `WP_URL_<name>` (MCP) or `WP_SITE_URL` |
| 2 | WordPress Application Password connected (Editor or Administrator) | Required | Read drafts, private pages, authors and media metadata | Connection check 1 |
| 3 | REST API reachable at `/wp-json/wp/v2/` | Required | Content export | Preflight 1. Allowlist in the security plugin or Cloudflare if blocked |
| 4 | Cloudways MCP connected | Required on Cloudways | Find the app, create SFTP access, launch Velocity | Connection check 2 |
| 5 | SFTP (and SSH with WP-CLI) | Default path, try it first, **approval gates** (credential, IP allowlist) | Full uploads folder, no bot challenge, faster export | Connection check 3. Never create it or change the allowlist without approval |
| 6 | SEO plugin in use (Yoast, Rank Math, none) | Required to know | Carry over meta titles, descriptions and canonicals | Detect from the plugin list or `/wp-json/` namespaces, then confirm |
| 7 | GitHub owner and repo name | Required | Where the Astro project lives | User names them. Suggest `<login>/<site>-astro`, private |
| 8 | GitHub authenticated locally (`gh` or token) | Required | Create the repo and push commits | Connection check 4a |
| 9 | GitHub connected to Cloudways | Required for Velocity | Velocity pulls code from GitHub | Connection check 4b |
| 10 | Velocity plan and region | Required, **approval gate** (paid) | Build memory, latency, cost | User picks from `velocity_plans_list`. Quote the price, and only activate after an explicit yes |
| 11 | Cloudways Deploy app has access to the repo | Required | Velocity can see the repo | Repo appears in `velocity_vcs_repos_list` |
| 12 | DNS control for the domain | Required for cutover | Point the domain to Velocity | User owns this step |
| 13 | Replacements for forms, comments, search, newsletter, analytics | Required to know | These WordPress features don't exist in static Astro | User picks a service or accepts a TODO |

## Preflight Commands

Run these after the connection checks pass. Show the results. `WP_URL` and `WP_AUTH` stand for the URL and
Authorization value found in connection check 1.

```bash
# 1. REST API reachable (expects 200 and a JSON array)
curl -s -o /dev/null -w "%{http_code}\n" "$WP_URL/wp-json/wp/v2/posts?per_page=1"

# 2. Content totals (X-WP-Total)
for t in posts pages categories tags media users; do
  printf "%s: " $t
  curl -s -D - -o /dev/null -H "Authorization: $WP_AUTH" "$WP_URL/wp-json/wp/v2/$t?per_page=1" | grep -i '^x-wp-total' | awk '{print $2}'
done

# 3. Node 22 or newer available
node -v
```

## Report Format

Show one table. The Detail column holds the evidence from the real call:

| # | Access | Status | Detail |
|---|---|---|---|
| 2 | WordPress App Password | Ready | `users/me` returns `<login>`, administrator |
| 4 | Cloudways MCP | Ready | App "<label>" = <app_id> on server <server_id> |
| 5 | SFTP | Ready / Optional skipped / Waiting for approval | SFTP lists `public_html`. Shell disabled |
| 8 | GitHub (local) | Ready | `gh` logged in as `<login>`, scopes repo, workflow |
| 9 | GitHub (Cloudways) | Ready | Connected as `<login>`, active |

## Messages to Use

If something is missing, tell the user exactly what to do, for example:

> The REST API returned 403. This is usually a security plugin. In Wordfence, go to Firewall, Rate Limiting and allow `/wp-json/`, or give me SSH access with WP-CLI instead.

Do not continue past Phase 0 while any Required row is Missing or an approval gate is unanswered.
