# Fix Plan Format

Hermes writes one plan per run. `seo-ops.sh` validates it before touching anything and rejects types that do not belong to the site's platform.

## Top level

| Field | Type | Notes |
|---|---|---|
| `run_id` | string | `^[A-Za-z0-9._-]{1,80}$`, unique per apply. On Node it becomes the branch `seo/<run_id>` |
| `site` | string | Matches the site YAML name |
| `changes` | array | Change objects below |

## Change object

Every change needs `id` (`^[A-Za-z0-9._-]+$`, unique), `type`, and `tier` (`auto` or `approval`). Approval items run only with `"approved": true`. Add `reason` and `severity`; on Node `reason` becomes the commit message. Recommend only items never go in the plan.

### WordPress types

| type | Required fields | What it writes |
|---|---|---|
| `meta_title` | `post_id`, `value` | Yoast `_yoast_wpseo_title` or Rank Math `rank_math_title` |
| `meta_description` | `post_id`, `value` | Yoast `_yoast_wpseo_metadesc` or Rank Math `rank_math_description` |
| `image_alt` | `attachment_id`, `value` | `_wp_attachment_image_alt` |
| `replace_link` | `post_id`, `from`, `to` | Replaces every occurrence of `from` in post content |
| `redirect` | `source`, `target`, optional `code` | Redirection plugin entry |

### Node types

| type | Required fields | What it writes |
|---|---|---|
| `file_patch` | `patch` (unified diff, `git diff` format) | One commit on `seo/<run_id>` |
| `redirect` | `source`, `target`, optional `code` | Entry in `redirects_file` using `redirects_format`, one commit |

`file_patch` is rejected (status `blocked`) when it
- touches a path outside `EDITABLE_PATHS`
- touches a denied path: `.env*`, `package.json`, lockfiles, `.npmrc`, `.github/`, CI config, `node_modules/`, `Dockerfile`, `*.sh`, `*.php`, `*.py`
- creates an executable file, renames or copies files, or contains a binary patch

A patch that does not apply is `failed` and its partial changes are discarded.

Redirect codes 301 and 308 are written as `permanent: true`, 302 and 307 as `false`.

## WordPress example

```json
{
  "run_id": "acme-20261207-0600",
  "site": "acme",
  "changes": [
    { "id": "c1", "type": "meta_description", "tier": "auto", "post_id": 412,
      "value": "Hand stitched leather wallets with RFID lining. Free returns within 30 days.",
      "reason": "Missing meta description" },
    { "id": "c2", "type": "image_alt", "tier": "auto", "attachment_id": 988,
      "value": "Brown leather bifold wallet open on a wooden table" },
    { "id": "c3", "type": "redirect", "tier": "approval", "approved": true,
      "source": "/old-wallets/", "target": "https://acme.com/wallets/", "code": 301,
      "reason": "Linked from 6 posts, returns 404" }
  ]
}
```

## Node example (Next.js App Router)

```json
{
  "run_id": "acmejs-20261207-0600",
  "site": "acmejs",
  "changes": [
    {
      "id": "c1",
      "type": "file_patch",
      "tier": "approval",
      "approved": true,
      "reason": "Add title template so every page gets a unique title",
      "patch": "diff --git a/app/layout.tsx b/app/layout.tsx\n--- a/app/layout.tsx\n+++ b/app/layout.tsx\n@@ -1,3 +1,3 @@\n export const metadata = {\n-  title: \"Acme\",\n+  title: { default: \"Acme\", template: \"%s | Acme\" },\n };\n"
    },
    {
      "id": "c2",
      "type": "redirect",
      "tier": "approval",
      "approved": true,
      "source": "/old-wallets",
      "target": "/wallets",
      "code": 308,
      "reason": "Linked from footer, returns 404"
    }
  ]
}
```

## Run folder

`~/.hermes/seo-ops/runs/<run_id>/`

| File | WordPress | Node |
|---|---|---|
| `plan.json` | Copy of the plan | Copy of the plan |
| `snapshot.jsonl` / `snapshot.json` | Before value per change | Base commit SHA |
| `changes.jsonl` | Before value and status per change | Status, commit SHA and note per change |
| `<id>.patch` | | Each patch as applied |
| `summary.json` | Counts per status | Counts, branch, pushed, PR URL |
| `undo.patch` | | Written on rollback |
| `rolled_back.json` | After rollback | After rollback, with state `not_in_base`, `live_in_base` or `conflict` |
