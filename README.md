# NoCap

A screenshot drawer for macOS. It hides as a faint sliver of glass in the bottom-left corner of the screen. Hover it and a small glass folder rises with your most recent screenshots.

- **Drawer:** shows the newest nine screenshots from the last 7 days.
- **Folder:** after 7 days a screenshot leaves the drawer and stays in your screenshots folder.
- **30 days:** screenshots older than 30 days are moved to the Trash (not erased).
- **Using it:** click a thumbnail to open it, drag it out to drop a copy into another app, right-click for Open / Copy / Show in Finder.
- **Menu:** right-click the tab or footer for Open Screenshots Folder, Open at Login, and Quit.

NoCap stays out of the screenshots it collects, has no Dock or menu bar icon, and uses about 14 MB of memory.

## Requirements

- macOS 26 or later (it uses Liquid Glass)
- Apple's Command Line Tools. On a Mac that has never had them, macOS offers to install them the first time `git` or the install script runs. Let that finish (a few minutes), then run the command again.
- The GitHub CLI, signed in to the account that owns this private repo: install it from https://cli.github.com (or `brew install gh`), then run `gh auth login` once.

## Install on a Mac

```bash
gh repo clone youbethemoose/nocap && cd nocap && ./install.sh
```

The script builds NoCap on that Mac, copies it to `~/Applications/NoCap.app`, and launches it. Because it is built locally, macOS does not block it as an unidentified download. If NoCap is already running, the script quits it and starts the new copy.

Then, once per Mac:

1. If macOS asks to let NoCap access a folder, click **Allow**.
2. Press ⇧⌘5, click **Options**, choose **Other Location…**, and pick `Documents/Screenshots` (create it if needed). NoCap follows whatever folder is chosen there. Setting it from the command line with `defaults write` is ignored by current macOS.
3. Right-click NoCap's tab and tick **Open at Login**.

## Update

```bash
cd nocap && git pull && ./install.sh
```

macOS treats each new build as a new app, so it asks for folder access again after an update.

## Uninstall

Right-click the tab and choose Quit, then delete `~/Applications/NoCap.app`.

## Safety rules

The only thing NoCap ever does to a file is move it to the Trash, and only when all of these hold:

- it is a plain image file (not a folder, not a link) directly inside the screenshots folder
- it is a screenshot (named `Screenshot…` / `Screen Shot…`, or tagged as one by macOS)
- it was created more than 30 days ago
- the screenshots folder is a dedicated one: never the Desktop, Documents, Downloads, Pictures or home folder itself

## Files

- `main.swift`: the whole app (AppKit, no dependencies)
- `Info.plist`: bundle settings
- `build.sh`: builds the app; `./build.sh install` also installs and launches it
- `install.sh`: checks requirements, then runs `./build.sh install`
