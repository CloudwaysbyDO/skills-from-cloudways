# Provisioning a WordPress site through Cloudways MCP

Use this when Hermes sets up SSH/SFTP access or a plugin itself. Plugin installs and activations always go through WP Manager, and Hermes always offers them when a fix needs a missing or inactive plugin. Ask for approval in a `clarify` prompt box before each write step. A timed-out prompt means no.

## Calling convention

Most tools are not in the default list. Find them with `get_toolset_tools(toolset=<id>)`, then call them with `execute_tool(toolset=<id>, tool_name=<name>, arguments={...})`. Both calls need the `toolset` argument; leaving it out returns an error and nothing runs. The `wp_manager` toolset listing is about 60 KB and spills to a file, so filter it with `jq '.tools[]|select(.name|test("plugin|subscri"))'`.

## Order

1. **Read-only checks first.** Run all of these before asking for any approval, so the prompt can describe the real state:
   - `app_credentials(server_id, app_id)` lists existing app users. Leave users you didn't create alone.
   - `apps/app_ssh_access_get` shows whether SSH is on for the app.
   - `wp_manager/wp_manager_subscription_check`
   - `security/security_get_whitelisted_ips(server_id)` shows the SSH/SFTP allow-list.
   - Get this machine's IP with `curl -s https://api.ipify.org`.
   - Get the plugin's current version from `https://api.wordpress.org/plugins/info/1.2/?action=plugin_information&request%5Bslug%5D=<slug>`. Encode the brackets as `%5B`/`%5D`, because unencoded brackets return nothing.
2. **Backup.** Run `app_backup` and poll `operation_status` until `is_completed` is 1.
3. **App user.**
   - Generate the password locally (`openssl rand`) and write it to `~/.hermes/secrets/<site>-sftp.env` with `umask 077`. Never show it to the user.
   - Call `apps/app_credentials_create(username, password)`, which returns `app_cred_id`.
   - Call `ssh_keys/ssh_key_create(server_id, ssh_key_name, ssh_key, app_creds_id=<app_cred_id>, app_id)`. The `app_creds_id` scopes the key to the app user.
   - Call `apps/app_ssh_access_update(update_perms_action=enable)`. It runs async.
4. **SSH allow-list.** If the policy is `block_all` and this machine's IP isn't listed, port 22 times out even with a valid key. Adding the IP is a **separate server-wide approval**, because it affects every app on the server. `security_update_whitelisted_ips` replaces the whole list, so always send the existing IPs plus the new one.
5. **Plugins (any plugin: Yoast, Rank Math, Redirection).** WP Manager is the only route for installs and activations (Hard Rule 8).
   - First call `wp_manager_plugin_list` (after subscribing). If the plugin is installed but inactive, offer activation only. Skip the install.
   - Subscribe with `wp_manager_subscribe(plan=wp_manager_free)`. Never choose `wp_manager_pro` without explicit approval, because Pro is paid.
   - Install with `wp_manager_plugin_install(plugins=[{slug, name, version, package: https://downloads.wordpress.org/plugin/<slug>.<version>.zip}])`.
   - Call `wp_manager_plugin_list` again to get the filename (Yoast's is `wordpress-seo/wp-seo.php`; Redirection's is `redirection/redirection.php`).
   - Activate with `wp_manager_plugin_activate(filename=[...])`, then confirm with `wp_manager_plugin_list` that `active` is `true`.
6. **Verify.**
   - Run `app_purge_cache`, then `curl` the home page and one post with a cache-busting query.
   - Yoast is working if the HTML has its `<!-- This site is optimized with the Yoast` comment, `rel="canonical"`, `og:` tags and `yoast-schema-graph`. Also check that `/sitemap_index.xml` returns 200 and `/wp-sitemap.xml` redirects to it.
7. **Record the result.** Add `wp_ssh`, `app_cred_id`, `ssh_key_id`, the password file path and `seo_plugin` to the site YAML.

## Pitfalls

- **Cloudways runs one operation per server at a time.** A second write returns 422 "An operation is already in progress", so poll `operation_status` until the first one finishes before sending the next.
- **Yoast defaults already cover canonical tags, Open Graph, schema and the sitemap.** Leave extra settings, such as noindex on tags or turning off author archives, as an optional separate approval.
