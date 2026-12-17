# Mtime Preserver

This project was inspired by [git-mtime-extension](https://github.com/kareltucek/git-mtime-extension), but has been developed completely from scratch and supports additional uses, not only with git.

The essential component of this project is the `mtimestore.sh` script that saves and restores the last modified timestamps of files and directories.

**NOTE: This script can modify file and directory modification timestamps. Use with care and ensure your data is backed up. This program comes with ABSOLUTELY NO WARRANTY.**

Git preserves file contents and directory structure, but it does not preserve filesystem modification times when checking out a branch or changing revisions. The `mtimestore.sh` script provides a way to retain and restore those timestamps.

The script is also useful outside Git. It can create a chronological record of files in a directory tree, making it easier to organize and review files. It can also restore previously saved timestamps if file operations such as copying or moving have changed them.

## Features

- Save and restore file and directory modified timestamps.
- Preserve timestamps across Git branch changes and checkouts.
- Update the timestamps in `.mtimes` file selectively when files are staged for a commit.
- Rebuild the `.mtimes` file for all applicable files.
- Sort `.mtimes` file entries chronologically, including timestamps recorded in
  different time zones.
- Handle filenames containing spaces and other unusual characters.
- Remove entries for files and directories that no longer exist.
- Work in standalone directories without requiring a Git repository.
- Provide a debug preview of proposed changes without modifying the `.mtimes` file
  or filesystem timestamps.

## Dependencies

- Bash.
- Perl.
- GNU-compatible `stat` and `touch` utilities.
- Git for the `-s` option and Git repository integration.

The script is intended for GNU/Linux and Git Bash on Windows.

## Installation

Place `mtimestore.sh` somewhere in your executable PATH, or run it directly from
its directory.

For example:

```bash
chmod +x mtimestore.sh
```

Run the script without arguments, or use `-h` or `--help`, to display its usage information.

## Usage

```text
mtimestore.sh [option] [--root DIR]
```

The available options are:

| Option | Description |
|---|---|
| `-a` | Create or rebuild the `.mtimes` file. |
| `-s` | Update the `.mtimes` file for staged Git changes. |
| `-r` | Restore modified timestamps from the `.mtimes` file. |
| `--debug` | Preview the proposed operation without writing changes. |
| `--root DIR` | Specify the root directory when working outside Git. |
| `-h`, `--help` | Display help. |

### Create or rebuild the `.mtimes` file: `-a`

```bash
mtimestore.sh -a
```

Creates or rebuilds `.mtimes`, recording the current modified timestamps of applicable files and directories.

When run inside a Git repository, the operation uses the files tracked by Git. Outside Git, it processes the applicable files in the specified directory tree.

Use `-a` to initialize a `.mtimes` file or rebuild it from the current filesystem state.

### Update staged changes: `-s`

```bash
mtimestore.sh -s
```

Updates `.mtimes` to reflect staged Git changes.

This is intended for use in a Git `pre-commit` hook. It updates entries affected by staged additions, changes, deletions and renames, while retaining the existing timestamps for unaffected entries.

Unlike `-a`, this is a selective update rather than a complete rebuild.

An existing, compatible `.mtimes` file is required. If the `.mtimes` file is missing, initialize it with `-a` first.

The operation uses the Git repository root; `--root` cannot be used with `-s`.

### Restore timestamps: `-r`

```bash
mtimestore.sh -r
```

Restores the recorded modified timestamps of files and directories from `.mtimes`.

Files are restored before directories so that subsequent filesystem changes do not unnecessarily alter the directory timestamps being restored.

This is intended for use after Git checkouts and branch changes.

### Specify a root directory: `--root DIR`

```bash
mtimestore.sh -a --root /path/to/project
mtimestore.sh -r --root /path/to/project
```

The `--root DIR` option allows the script to operate on a specified directory
tree outside a Git repository and the `.mtimes` file is stored in that directory.
The current directory is not assumed. DIR may be absolute or relative.
Use `--root .` for the current directory.

All paths in .mtimes are relative to the root; no absolute root path is stored.

The `--root` option is not available with `-s`, because Git determines the
repository root for that operation.

The `--root` option cannot be used inside a Git workspace.

### Debug preview: `--debug`

```bash
mtimestore.sh -a --debug
mtimestore.sh -s --debug
mtimestore.sh -r --debug
mtimestore.sh -a --root . --debug
mtimestore.sh -r --root . --debug
```

Displays a preview of the proposed operation without writing to `.mtimes` or changing filesystem timestamps.

The report includes: changed flag, entry type, saved timestamp, created timestamp, current modified timestamp, and filename.

Use this option to inspect what the script would do before allowing it to make changes.

## Git integration

One of the main uses of `mtimestore.sh` is to preserve the modified timestamps when working with Git branches.

Git does not retain filesystem modified timestamps as part of its normal checkout process. A checkout can therefore change the modified timestamps of files even when their contents have not changed.

The `.mtimes` file provides a way to restore those timestamps.

### Initial setup

First, create the `.mtimes` file:

```bash
mtimestore.sh -a
```

This should be done before enabling the Git hooks.

### Pre-commit hook

A `pre-commit` hook can update the `.mtimes` file whenever a commit is made:

```bash
#!/bin/bash
mtimestore.sh -s || exit 1
git add -- .mtimes
```

The hook should propagate a nonzero exit status so that a failed `.mtimes` update prevents the commit from proceeding.

### Post-checkout hook

A `post-checkout` hook can restore timestamps after a checkout:

```bash
#!/bin/bash
RESTORE_TIMESTAMPS=true
[ "$RESTORE_TIMESTAMPS" = "true" ] || exit 0
mtimestore.sh -r
```
Set `RESTORE_TIMESTAMPS=true` to enable it, or false to disable it.

This also runs during some Git operations that perform checkouts, including rebases. It may therefore be invoked more than once during an operation.

Review existing Git hooks when upgrading to a new version of `mtimestore.sh`, particularly if the `.mtimes` format has changed.

### Branches and `.mtimes` changes

The `.mtimes` file is tracked by Git like any other file. Its contents can therefore change when switching branches or merging changes.

Git handles these changes using its normal merge process. Compatible changes may merge automatically, while overlapping changes can produce conflicts that need to be resolved.

The `.mtimes` file records the latest modified timestamp for each path. It is not a complete history of every time the file has been modified or every change made to the file.

## The `.mtimes` file

The `.mtimes` file is a text file located at the root of the project being processed.

It records modified timestamps for files and directories. The root directory itself and the `.mtimes` file are excluded.

Timestamps include their UTC offset and available fractional-second precision. This is important when a project is used by people working in different time zones.

### Time zones

Timestamps recorded in different time zones can coexist in the same `.mtimes` file.

Each timestamp includes its UTC offset, allowing the script to compare and sort entries by their actual chronological order rather than by their displayed local time.

When a timestamp is restored on a machine in another time zone, the same absolute moment is restored. Its displayed local clock time will naturally reflect the destination machine's time zone.

Running `-a` rebuilds the `.mtimes` file using the timestamps currently present on the local filesystem.

### Chronological ordering

The .mtimes entries are sorted chronologically, oldest first. This makes the file useful as a simple chronological index of the project.

Entries with equivalent timestamps are ordered consistently, with directory entries appearing before their descendants where applicable.

### Compatibility

The script checks that an existing `.mtimes` file has the expected format before performing `-s` or `-r`.

If the `.mtimes` file was created by an incompatible version of `mtimestore`, those operations are refused.

To recover:

1. Back up or remove the existing `.mtimes` file.
2. Run `mtimestore.sh -a` to create a new file.
3. Review any existing Git hooks that use `mtimestore`.

The `-a` option can rebuild the `.mtimes` file without requiring the old file to be removed first.

## Uses outside Git

Although Git integration is a major feature, `mtimestore.sh` is not limited to software projects. Any directory tree where modified timestamps are useful can benefit from a chronological `.mtimes` file.

It may be useful for collections of document files, digital photographs, or media files.

### Organizing audio recordings and takes

An audio project may contain multiple recordings or takes whose filenames do not reliably indicate their recording order.

Running:

```bash
mtimestore.sh -a --root /path/to/audio-project
```

creates a chronological listing of the applicable files and directories.

The resulting `.mtimes` file can help identify the order in which recordings were last modified, even when filenames are inconsistent or do not contain useful sequence numbers.

This can be particularly helpful when reviewing multiple takes or organizing an existing recording project.

### Chronological project inventories

The `.mtimes` file can also serve as a lightweight chronological index for other projects, such as collections of documents, images, research material or working files.

Rather than relying on filenames or directory listings, the entries can be reviewed in order of their recorded modified times.

### Restoring timestamps after file operations

Some file-copying, synchronization or extraction operations can alter filesystem modified timestamps.

Where the original timestamps have already been recorded, `mtimestore.sh -r` can restore them, provided the relevant files and directories are still present and the recorded paths remain valid.

## Limitations and considerations

- The `.mtimes` file stores modified timestamps, not a complete history of file changes.
- Creation timestamps may be displayed in debug reports where available, but they are not saved or restored.
- Restoring timestamps does not restore file contents.
- Files or directories that have been removed cannot have their timestamps restored.
- Git merges of `.mtimes` are subject to the normal Git merge rules.
- The `-s` option requires a Git repository and an existing compatible `.mtimes` file.
- The `-a` option rebuilds the `.mtimes` file from the current filesystem state; it should not be confused with the selective staged-change update performed by `-s`.

## License

This project is licensed under the GNU General Public License, v3.0 or later.
See LICENSE for the full license text.
