---
name: climanager-register-project
description: Register local projects in CLIManager with automatic discovery of startup commands, listening ports and web pages. Use also to list, create, rename or remove CLIManager groups, move projects in bulk or ungroup them.
---

# CLIManager

Use this skill's `scripts/register_project.sh` for both registration and grouping. Resolve the script relative to this SKILL.md. Run commands sequentially and check their JSON results. Use `--dry-run` for previews. Do not edit the data files directly.

## Register a project

1. Resolve the project directory and the requested launch mode. Use the user's command or the project's documented command first. Otherwise prefer a package's dev script, then start (respect the package manager), Makefile dev/run, Cargo, Swift, Go, Deno or a Python entry point. Ask when choosing between launch modes would change the requested service.
2. **Discover network settings on every registration**, even when the user supplied the entire command. Follow that command through the selected script or subcommand to its actual server configuration. Read only the relevant settings. Do not start the service, source shell files or print secrets to discover them.
3. Include all confirmed settings in the same import. Keep the launch command intact. Use `--group` only when the user specified a destination. A new import can create its group.

### How to find the ports and page

- Honor explicit user settings. Otherwise resolve effective values in the order the application applies them, including command flags, environment overrides, package scripts and code defaults. Check the selected mode's README, startup message or HTML routes for the browser entry. A command like `python listener.py dashboard` may define its port in the dashboard argument parser and its page in another module.
- Pass one `--port` per distinct stable TCP listening port (1–65535). For containers use published host ports. Exclude outbound dependencies, proxy targets, unrelated services and ports from other launch modes. Omit port 0, dynamically allocated values and unresolved conflicts. Treat a port from a single run as evidence only when the configuration confirms it.
- Pass one `--url` for the confirmed human-facing HTTP(S) page. Preserve its scheme, effective port and path, including a non-root base like `/catalog/`. For a wildcard local bind use a reachable loopback address. Keep API-only, MCP, health, WebSocket and database listeners port-only. Never include credentials, tokens or signed links. If the page is unclear, keep the confirmed ports and omit the URL.
- Missing optional information should not block registration. Report what was found and which settings were left unset.

In this example a single command starts a web UI and an API. Replace all example values with the project’s own.

```bash
./scripts/register_project.sh --path "/absolute/path" --name "Console" --command "npm run dev" \
  --port 3000 --port 8000 --url "http://localhost:3000/admin/" --group "Tools"
```

Check the returned project, including `network.ports` and `network.webURL` when applicable. A duplicate path and command returns `unchanged` and preserves the saved record. Use a separate group move if the user requested one. Do not claim inferred values were saved on an unchanged import.

## Organize projects

Start with `group list` to see groups and project IDs. Match the user's selection against the inventory. Use the returned project UUIDs for batch moves, especially for duplicate names. If the intended projects are ambiguous, clarify before changing them. Do not infer permission to reorganize unrelated projects.

```bash
./scripts/register_project.sh group list
./scripts/register_project.sh group create "Tools" "Project A" "Project B" --dry-run
./scripts/register_project.sh group move "Tools" "Project A" "Project B" --dry-run
./scripts/register_project.sh group rename "Tools" "Local tools"
./scripts/register_project.sh group ungroup "Project A" "Project B"
./scripts/register_project.sh group remove "Local tools"
```

Use one command per destination. Choose `create` with all selected projects for a new group, or `move` for an existing group. To create an empty group omit the projects. Preview inferred batches and check the selection before applying the same move without `--dry-run`. For a preview-only request, make no writes. Removing a group leaves its projects ungrouped and running processes alone. Verify membership with `group list` and summarize the results.

The script uses the official CLI. Set `CLIMANAGER_CLI_PATH` for a specific executable or `CLIMANAGER_PACKAGE_PATH` for a source checkout. If an older CLI rejects a requested option, use a compatible build or report the issue. Do not silently drop the option.
