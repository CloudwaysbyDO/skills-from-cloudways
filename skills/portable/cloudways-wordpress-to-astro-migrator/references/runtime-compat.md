# Runtime compatibility: Hermes Agent and OpenClaw

The procedure in `SKILL.md` is identical on both runtimes. Detect the runtime first, then use this table for
anything that names a tool, a path or a command.

## Detect the runtime

```bash
command -v hermes   >/dev/null && echo hermes
command -v openclaw >/dev/null && echo openclaw
```

If both exist, use the one that is running this session (the system prompt names it). If you can't tell, ask.

## Mapping

| Step | Hermes Agent | OpenClaw |
|---|---|---|
| Skill location | `~/.hermes/skills/<category>/cloudways-wordpress-to-astro-migrator` | workspace `skills/`, or `~/.openclaw/skills` with `openclaw skills install <source> --global` |
| Install from Git | `git clone` into the skills folder | `openclaw skills install git:<owner>/<repo>` (SKILL.md must be at the repo root) |
| Frontmatter | `metadata.hermes`, `required_environment_variables` | `metadata.openclaw` (`requires.bins`, `envVars`). Both blocks are present, each runtime ignores the other |
| Ask the user (prompt box) | `clarify` tool, with choices | the runtime's ask-user / question tool. If it has none, ask in chat, give the options as a numbered list, and stop until the user answers |
| Approval wait | `approvals.timeout: 300` (5 minutes) | wait at least 5 minutes for the user. Never continue on silence and never retry a timed-out step |
| Credential store | `~/.hermes/.env` (secrets only) | `skills.entries.<skill>.env` / `.apiKey` in `openclaw.json` (injected into `process.env` for the run), or the process environment |
| WordPress MCP credentials | `WP_SITES`, `WP_URL_<name>`, `WP_BASIC_AUTH_<name>` in `~/.hermes/.env` (see the `wordpress-mcp-auth` skill) | the same variable names, from whichever credential store the WordPress MCP connection wrote to. Check `process.env` first |
| MCP servers | managed in the Hermes MCP settings | `openclaw mcp list`, `openclaw mcp add`, `openclaw mcp doctor <name> --probe` |
| Cloudways MCP tool names | `mcp__cloudways__<tool>` | `cloudways__<tool>` (server name, double underscore, tool). Confirm with `openclaw mcp tools cloudways` |
| Cloudways non-default tools | `mcp__cloudways__execute_tool` with `toolset`, `tool_name`, `arguments` (Cloudways MCP feature, same on both) | same, through the Cloudways MCP server |
| Tool discovery | `tool_search`, `tool_describe`, `tool_call` | `tool_describe` / the MCP catalog, or `openclaw mcp tools <name>` |
| Save lessons into the skill | `skill_manage` | edit `SKILL.md` or its references directly (the skill folder is plain files), or use Skill Workshop |
| File writes | `write_file` only under `~/.hermes`. Write project files in scratch and `cp` them | no such limit known. Still keep scratch files out of the project until reviewed |
| Terminal approvals | `approvals.mode` (`smart`, `manual`, `off`) | follow the runtime's exec approval policy. Same rule: never bypass it for the gated steps |

## Credentials in the scripts

`scripts/wp-export.mjs` reads, in this order: `process.env`, then `~/.hermes/.env`, then
`$OPENCLAW_STATE_DIR/.env` or `~/.openclaw/.env` if that file exists. On OpenClaw, prefer
`skills.entries.cloudways-wordpress-to-astro-migrator.env` so the variables arrive in `process.env`. Pass
`--site <name>` for a WordPress MCP site, or set `WP_SITE_URL` with `WP_BASIC_AUTH` or
`WP_USERNAME` + `WP_APP_PASSWORD`.

Not verified on OpenClaw: that a `.env` file at `~/.openclaw/.env` is loaded by OpenClaw itself, and the exact
name of the ask-user tool. Check both on the first run and record the result here.

## What never changes between runtimes

- Phase 0 starts with the MCP question: Cloudways MCP (AI Agent, MCP, Cloudways MCP) and WordPress MCP
  (AI Agent, MCP, WordPress MCP), then the real checks.
- Approval gates: SFTP user, SFTP allowlist change, paid Velocity plan (always ask which plan, with prices).
- Read-only access to WordPress. No DNS changes.
- `migration/COMPARISON.md` is written and shared at the end.
