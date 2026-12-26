# CLIManager

CLIManager is a lightweight macOS app to organize and run commands across many local projects from one place. It is designed for people who constantly hop between directories and want a single, simple control panel to start/stop tasks and view logs.

![主界面截图](assets/截图.png)

## Features

- Organize projects in collapsible groups and search by name, group, path, port, or start command
- Start/stop processes and see their running status
- See registered and live TCP ports and open a project's web page in the default browser
- Auto-detect processes started outside the app and keep their status in sync
- Follow live logs, find text, copy across lines, and revisit saved output after a restart
- Check for app updates from the menu (powered by Sparkle)
- Stores data locally in Application Support

## Usage

1. Add a project with:
   - Name
   - Path (must exist and be a directory)
   - Start Command (for example: `npm run dev`)
2. Select a project to view details and logs.
3. Use **Start** / **Stop** to control the process.

CLIManager recognizes an external process when its working directory, command and arguments
identify a single project and a single process. Ambiguous matches stay unassigned.
Shell pipelines, aliases and commands with shell quoting may need to be started from the app.
The project list updates whenever the background monitor detects a change.

### Ports and web pages

Click the pencil next to the project name to edit **Ports** and **Web page**.
Both are optional. Separate multiple ports with commas. A local URL such as
`http://127.0.0.1:8766/` supplies the registered port when **Ports** is blank.
These settings leave the start command unchanged.

**Registered** stays visible after the project stops. **Listening** shows the TCP
ports currently held by the process and its descendants, refreshed every two seconds.
The sidebar shows a live port when available and falls back to a registered port.
Press **⌘K** to search either value.

Click **Open in Browser** whenever you need the page. CLIManager never opens it
automatically. For localhost, 127.0.0.1 and ::1, the button waits until the running
project listens on that port. Detached services such as `docker compose up -d`
can outlive their launcher, leaving their ports outside the monitored process tree.

### Organize projects

Drag a project onto a group name or into the group. **⌘-click** to select individual
projects or **Shift-click** to select a range, then drag any selected row to move them
together. You can drop onto a collapsed group, **Ungrouped**, or **New Group**.
To move a selection to a group hidden by a search, right-click and choose **Move to Group**.

You can also choose a group when adding or editing a project. Use the group’s **…** menu to
rename or remove it. Removing a group moves its projects to **Ungrouped** without stopping them.
New CLI imports appear in **Ungrouped** unless you specify a group.

Press **⌘K** to search. Results include group names, project names, full paths,
commands and ports. Press Return to select the first match or Escape to clear the search.

### Read logs

Scroll up, select text, or press **⌘F** to search the displayed output. The view stays
in place while new output arrives. Drag across lines and press **⌘C** to copy.
Click **Latest** to jump to the end and resume following.

The live view keeps up to 5,000 lines or 1 MiB, trimming older text in batches.
Click the folder button to reveal the full saved log in Finder. For processes started
outside CLIManager, only previously recorded sessions are available.

## CLI Import API

CLIManager also exposes a CLI entrypoint for automation:

```bash
swift run CLIManagerCLI import --path /absolute/path/to/project
```

To install the global `climanager` command from a source checkout:

```bash
swift run CLIManagerCLI install-cli
```

Optional flags:

- `--name "Custom Name"`
- `--command "npm run dev"`
- `--port 8766` (repeat for additional ports)
- `--url http://127.0.0.1:8766/` (HTTP or HTTPS, including any page path)
- `--group "Tools"` (use an existing group or create it for a new project)
- `--dry-run`
- `install-cli --target ~/bin/climanager`

The command prints a JSON result with:

- `action`: `created`, `unchanged`, or `preview`
- `project`: the registered project record
- `projectsFile`: the `projects.json` path used
- `group`: the destination name when previewing or creating a grouped project

Importing the same path and command again keeps the existing record. Edit its
ports and web page in the app.

Inside the app, use the `Automation` toolbar button to view the import command, copy it, and reveal the CLIManager data location in Finder.
The same panel can install the bundled `climanager` command. The app watches both
`projects.json` and `groups.json` for external changes.

### Batch grouping

Use project UUIDs from `group list` or unique project names. Each command
validates the full selection before saving. Add `--dry-run` to preview changes.

```bash
climanager group list
climanager group create "Tools" "Console" "Worker" --dry-run
climanager group create "Tools" "Console" "Worker"
climanager group move "Tools" "Dashboard" "API"
climanager group rename "Tools" "Local tools"
climanager group ungroup "API" "Worker"
climanager group remove "Local tools"
```

Removing a group preserves its projects and leaves running processes alone.

## Skill

This repo also ships the `climanager-register-project` skill for agent ecosystems such as skills.sh.

Ask the skill to register a project, optionally naming a destination group. The agent
inspects the selected launch command and project files for stable listening ports and
a browser entry page. It passes confirmed settings to the CLI without starting the
service. Raw CLI imports take these settings explicitly. You can also ask the skill
to group existing projects in bulk, for example “Move all OCR projects into OCR.”

Install from GitHub with:

```bash
npx skills add https://github.com/snowshadow/CLIManager.git --skill climanager-register-project
```

## Releasing

```bash
scripts/release.sh            # patch bump  (v2.0.3 → v2.0.4)
scripts/release.sh minor      # minor bump  (v2.0.3 → v2.1.0)
scripts/release.sh major      # major bump  (v2.0.3 → v3.0.0)
scripts/release.sh 2.5.0      # exact version
```

The script builds and tests, commits any staged changes, tags the release, and pushes — then CI builds the DMG and publishes the GitHub Release.

## Build & Run

Requirements:
- macOS 14+
- Swift 6

Build:

```bash
swift build
```

Run the app:

```bash
swift run CLIManagerApp
```

Run tests:

```bash
swift test
```

## Data Storage

Data is stored in:

`~/Library/Application Support/CLIManager/`

Files:
- `projects.json`
- `groups.json` (manual groups and project IDs)
- `runtime_state.json`
- `logs/`

## License

[MIT + No Capture (MITNC-1.1)](LICENSE)（[MITNC-1.1](https://github.com/the-shop/mitnc)）
