#!/usr/bin/env bash
# mtimestore.sh - Save and restore file and directory modification timestamps.
# Compatible with Git Bash and GNU/Linux Bash environments.
#
# Copyright (C) 2026
# SPDX-License-Identifier: GPL-3.0-or-later
# This program is free software: you can redistribute it and/or modify it under
# the terms of the GNU General Public License as published by the Free Software
# Foundation, either version 3 of the License, or (at your option) any later version.
# This program is distributed in the hope that it will be useful, but
# WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY
# or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for
# more details. You should have received a copy of the GNU General Public
# License along with this program. If not, see <http://www.gnu.org/licenses/>.

set -o pipefail
shopt -s extglob

PROGRAM=${0##*/}
MTIMES_NAME=.mtimes
ACTION=''
ROOT_ARG=''
ROOT_EXPLICIT=0
TMP_FILES=()
TMP_FILE=''
TMP_OUTPUT=''
DEBUG=0

make_temp_file() {
  local temp_dir=${TMPDIR:-/tmp}
  TMP_FILE=$(mktemp "$temp_dir/mtimestore.XXXXXX") || {
    error "could not create temporary file in $temp_dir"
    return 1
  }
  TMP_FILES+=("$TMP_FILE")
}

cleanup_temp_files() {
  progress_end
  if ((${#TMP_FILES[@]})); then
    rm -f -- "${TMP_FILES[@]}"
  fi
  [[ -z "$TMP_OUTPUT" ]] || rm -f -- "$TMP_OUTPUT"
  return 0
}
trap cleanup_temp_files EXIT

usage() {
  cat <<USAGE
mtimestore - Bash timestamp management script for Git and standalone directories.
Version 1.0.
This program comes with ABSOLUTELY NO WARRANTY.

Dependency:
  Perl is required for safe handling of unusual filenames.
  Test for Perl with: perl -e 'print "OK\\n"'
  The script checks for Perl before running.

Usage: mtimestore.sh [OPTION] [--root DIR]

Options:
  -h              Display this help (also the default with no option).
  -a              Create or refresh .mtimes for all applicable files and directories.
  -s              Save timestamps for staged Git changes (pre-commit).
  -r              Restore timestamps from .mtimes (post-checkout).
  --debug         Display a paged report (20 lines per page), only as a preview.
  --root DIR      Use DIR as the root directory in a non-Git tree.

Root directory:
  Outside Git, --root DIR is required; the current directory is not assumed.
  DIR may be absolute or relative; use --root . for the current directory.
  All paths in .mtimes are relative to the root; no absolute root path is stored.
  --root cannot be used inside a Git workspace.

  Inside a Git repository, the default root is the repository root and .mtimes
  is stored there. The default operation uses the Git index to identify tracked
  files and staged additions, along with their parent directories in the working
  tree. Untracked and ignored files
  The -a option includes all applicable files and directories in the working
  tree, including unchanged tracked files, subject to Git exclusions.
  The -s option uses Git's staged changes and commit history to select files
  and directories for updating .mtimes, rather than scanning the entire
  working tree.

Main options:
  -a Create or refresh .mtimes for all applicable files and directories.
  -s Save modified timestamps for applicable files and directories (pre-commit).
  -r Restore modified timestamps. Creation timestamps are not saved or restored.
     Creation timestamps are displayed only when --debug is specified.
     Creation timestamps depend on platform and filesystem support.
     Timestamps for .mtimes and .git directories are never saved.

Debug (--debug):
  The debug option can be used with other options, including --root DIR.
  It does not modify the .mtimes file or any file or directory timestamps.
  The debug report displays: the change flag, entry type, saved timestamp
  (when available), creation timestamp, and current modified timestamp.

Git hook examples (mtimestore.sh must be available in PATH):
  .git/hooks/pre-commit:
    #!/bin/bash
    mtimestore.sh -s || exit 1
    git add -- .mtimes

  .git/hooks/post-checkout:
    #!/bin/bash
    RESTORE_TIMESTAMPS=true
    [ "$RESTORE_TIMESTAMPS" = "true" ] || exit 0
    mtimestore.sh -r

  Set RESTORE_TIMESTAMPS=true to enable it, or false to disable it.

To rebuild .mtimes file, delete .mtimes then run mtimestore.sh -a
USAGE
}

error() { printf '%s: %s\n' "$PROGRAM" "$*" >&2; }

check_mtimes_format() {
  [[ -f "$MTIMES" ]] || return 0

  local header
  IFS= read -r header < "$MTIMES"

  [[ "$header" == '# mtimestore v1.0 timestamps' ]] && return 0

  error "The existing .mtimes file was not created by a compatible version of mtimestore."
  error "Back up or remove .mtimes, then run mtimestore.sh -a to create"
  error "a new .mtimes file. Review any git hooks that use mtimestore; see --help."
  return 1
}

debug() { [[ "$DEBUG" == 1 ]] && printf '%s: DEBUG: %s\n' "$PROGRAM" "$*" >&2; }

is_mtimes_relpath() { [[ "$1" == "$MTIMES_NAME" ]]; }
is_valid_relpath() {
  [[ -n "$1" && "$1" != /* && "$1" != '..' && "$1" != ../* && "$1" != */../* && "$1" != */.. ]]
}

absolute_dir() {
  local dir=$1
  [[ -d "$dir" ]] || return 1
  (cd -P -- "$dir" 2>/dev/null && pwd -P)
}

git_root_from() {
  git -C "$PWD" rev-parse --show-toplevel 2>/dev/null
}

resolve_root() {
  local git_root
  if ((ROOT_EXPLICIT)); then
    ROOT=$(absolute_dir "$ROOT_ARG") || { error "root directory does not exist: $ROOT_ARG"; return 1; }
    git_root=$(git -C "$ROOT" rev-parse --show-toplevel 2>/dev/null || true)
    if [[ -n "$git_root" ]]; then
      error "--root is only available outside a Git workspace (detected: $git_root)"
      return 1
    fi
  else
    git_root=$(git_root_from || true)
    if [[ -n "$git_root" ]]; then
      ROOT=$(absolute_dir "$git_root") || { error "cannot resolve Git root: $git_root"; return 1; }
    else
      error 'outside Git, --root DIR is required (use --root . for the current directory)'
      return 1
    fi
  fi
  MTIMES="$ROOT/$MTIMES_NAME"
}

# Metadata maps are keyed by paths relative to ROOT.
declare -A FILE_MTIME=() DIR_MTIME=() DIR_SEEN=()

load_mtimes() {
  local decoded_records kind mtime path
  FILE_MTIME=(); DIR_MTIME=(); DIR_SEEN=()
  [[ -f "$MTIMES" ]] || return 0

  # Decode percent-escaped path fields in one Perl process.
  make_temp_file || return 1
  decoded_records=$TMP_FILE
  perl -e '
    use strict;
    use warnings;
    binmode STDIN;
    binmode STDOUT;
    while (my $line = <STDIN>) {
      chomp $line;
      next if $line eq q{} || $line =~ /^#/;
      my @f = split /\t/, $line, -1;
      next unless @f == 3 && ($f[0] eq q{F} || $f[0] eq q{D});
      $f[2] =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/eg;
      $f[2] =~ s{/$}{} if $f[0] eq q{D};
      print join("\0", @f), "\0";
    }
  ' < "$MTIMES" > "$decoded_records" || {
    error "could not decode $MTIMES_NAME"; return 1;
  }

  while IFS= read -r -d '' kind; do
    IFS= read -r -d '' mtime || break
    IFS= read -r -d '' path || break
    [[ -n "$mtime" && "$mtime" != '-' ]] || continue
    is_valid_relpath "$path" || continue
    if [[ "$kind" == F ]]; then
      is_mtimes_relpath "$path" && continue
      FILE_MTIME["$path"]=$mtime
    elif [[ "$kind" == D ]]; then
      [[ "$path" == .git || "$path" == .git/* ]] && continue
      DIR_MTIME["$path"]=$mtime
    fi
  done < "$decoded_records"
}

write_mtimes() {
  local path raw_records
  TMP_OUTPUT="$MTIMES.tmp.$$"
  make_temp_file || return 1
  raw_records=$TMP_FILE

  {
    printf '# mtimestore v1.0 timestamps\n'
    printf '# paths are relative to this .mtimes file with columns: type, modified timestamp, filename.\n'
    printf '#\n'
  } > "$TMP_OUTPUT" || {
    error "could not write $MTIMES_NAME"; return 1;
  }

  for path in "${!FILE_MTIME[@]}"; do
    [[ -n "$path" ]] || continue
    is_mtimes_relpath "$path" && continue
    printf 'F\0%s\0%s\0' "${FILE_MTIME[$path]}" "$path" >> "$raw_records"
  done
  for path in "${!DIR_MTIME[@]}"; do
    [[ -n "$path" && "$path" != .git && "$path" != .git/* ]] || continue
    [[ "${DIR_MTIME[$path]}" == '-' ]] && continue
    printf 'D\0%s\0%s\0' "${DIR_MTIME[$path]}" "$path" >> "$raw_records"
  done

  perl -e '
    use strict;
    use warnings;
    binmode STDIN;
    binmode STDOUT;
    local $/ = "\0";
    my @records;
    while (defined(my $kind = <STDIN>)) {
      chomp $kind;
      my ($mtime, $path) = map { scalar <STDIN> } 1..2;
      die "incomplete timestamp record\n" unless defined $path;
      chomp($mtime, $path);
      my $sort_path = $path;
      $sort_path =~ s/([%\x09\x0A\x0D])/sprintf("%%%02X", ord($1))/ge;
      my $shown_mtime = $mtime;
      $shown_mtime = q{-} x 35 if $kind eq q{D} && $mtime eq q{-};
      push @records, [$kind, $mtime, $sort_path, "$kind\t$shown_mtime\t$sort_path" . ($kind eq q{D} ? q{/} : q{}) . "\n"];
    }

    # Sort chronologically, oldest first.
    # my @sorted = sort {
    #   $a->[1] cmp $b->[1] || $a->[2] cmp $b->[2]
    # } @records;

    # Convert timestamps to UTC seconds for chronological sorting.
    my $utc_key = sub {
      my ($timestamp) = @_;
      return 0 if $timestamp eq q{-};

      my ($year, $month, $day, $hour, $minute, $second, $fraction, $sign, $offset_hour, $offset_minute) =
        $timestamp =~ /^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2}):(\d{2})\.(\d+) ([+-])(\d{2})(\d{2})$/;

      die "invalid timestamp: $timestamp\n" unless defined $year;

      require Time::Local;
      my $epoch = Time::Local::timegm(
        $second, $minute, $hour, $day, $month - 1, $year
      );

      my $offset = ($offset_hour * 3600) + ($offset_minute * 60);
      $epoch -= $offset if $sign eq q{+};
      $epoch += $offset if $sign eq q{-};

      return ($epoch, $fraction);
    };

    # Sort chronologically, oldest first.
    my @sorted = sort {
      my @a_time = $utc_key->($a->[1]);
      my @b_time = $utc_key->($b->[1]);

      $a_time[0] <=> $b_time[0]
        || $a_time[1] cmp $b_time[1]
        || $a->[2] cmp $b->[2]
    } @records;

    # Ensure parent directories precede their descendants.
    my @dirs = sort {
      ($a->[2] =~ tr{/}{/}) <=> ($b->[2] =~ tr{/}{/})
        || $a->[2] cmp $b->[2]
    } grep { $_->[0] eq q{D} } @sorted;

    for my $dir (@dirs) {
      my $dir_path = $dir->[2];
      my ($dir_index, $first_child);
      for my $i (0 .. $#sorted) {
        $dir_index = $i if $sorted[$i] == $dir;
        if (index($sorted[$i]->[2], "$dir_path/") == 0) {
          $first_child = $i unless defined $first_child;
        }
      }
      next unless defined $first_child && $dir_index > $first_child;
      splice @sorted, $dir_index, 1;
      for my $i (0 .. $#sorted) {
        if (index($sorted[$i]->[2], "$dir_path/") == 0) {
          splice @sorted, $i, 0, $dir;
          last;
        }
      }
    }
    print $_->[3] for @sorted;
  ' < "$raw_records" >> "$TMP_OUTPUT" || {
    error "could not encode timestamp records"; return 1;
  }

  if [[ "$DEBUG" == 1 ]]; then
    display_debug_report "$TMP_OUTPUT"
    return $?
  fi

  # Preserve the existing manifest and its modification time when unchanged.
  if [[ -f "$MTIMES" ]] && cmp -s -- "$TMP_OUTPUT" "$MTIMES"; then
    rm -f -- "$TMP_OUTPUT"
    TMP_OUTPUT=''
    return 0
  fi

  mv -f -- "$TMP_OUTPUT" "$MTIMES" || {
    error "could not replace $MTIMES_NAME"; return 1;
  }
  TMP_OUTPUT=''
}

record_file() {
  local path=$1 mtime
  [[ -f "$ROOT/$path" && ! -L "$ROOT/$path" ]] || return 0
  is_mtimes_relpath "$path" && return 0
  mtime=$(stat -c '%y' -- "$ROOT/$path" 2>/dev/null) || return 1
  FILE_MTIME["$path"]=$mtime
}

# Collect file modification timestamps in batches; NUL delimiters preserve unusual filenames.
batch_record_files() {
  local source_list=$1 path fullpath mtime absolute_list metadata_list
  make_temp_file || return 1; absolute_list=$TMP_FILE
  make_temp_file || return 1; metadata_list=$TMP_FILE

  while IFS= read -r -d '' path; do
    path=${path#./}
    [[ -n "$path" ]] || continue
    is_mtimes_relpath "$path" && continue
    printf '%s\0' "$ROOT/$path" >> "$absolute_list"
  done < "$source_list"

  if [[ -s "$absolute_list" ]]; then
    xargs -0 -r -n 100 stat --printf='%n\0%y\0' -- \
      < "$absolute_list" > "$metadata_list" || {
        error 'could not read file modification timestamps'; return 1;
      }
    while IFS= read -r -d '' fullpath && IFS= read -r -d '' mtime; do
      path=${fullpath#"$ROOT"/}
      is_valid_relpath "$path" || continue
      FILE_MTIME["$path"]=$mtime
    done < "$metadata_list"
  fi
}

record_dir() {
  local path=$1
  [[ -d "$ROOT/$path" && ! -L "$ROOT/$path" ]] || return 0
  [[ "$path" == .git || "$path" == .git/* ]] && return 0
  DIR_SEEN["$path"]=1
}

batch_record_dirs() {
  local path fullpath mtime absolute_list metadata_list
  make_temp_file || return 1; absolute_list=$TMP_FILE
  make_temp_file || return 1; metadata_list=$TMP_FILE

  for path in "${!DIR_SEEN[@]}"; do
    [[ -n "$path" && "$path" != . ]] || continue
    printf '%s\0' "$ROOT/$path" >> "$absolute_list"
  done

  if [[ -s "$absolute_list" ]]; then
    xargs -0 -r -n 100 stat --printf='%n\0%y\0' -- \
      < "$absolute_list" > "$metadata_list" || {
        error 'could not read directory modification timestamps'; return 1;
      }
    while IFS= read -r -d '' fullpath && IFS= read -r -d '' mtime; do
      path=${fullpath#"$ROOT"/}
      is_valid_relpath "$path" || continue
      DIR_MTIME["$path"]=$mtime
    done < "$metadata_list"
  fi
}

record_parent_dirs() {
  local dir=$1
  while [[ "$dir" == */* ]]; do
    dir=${dir%/*}
    [[ -n "$dir" ]] || break
    record_dir "$dir"
  done
}

prune_missing() {
  local path
  for path in "${!FILE_MTIME[@]}"; do
    [[ -f "$ROOT/$path" && ! -L "$ROOT/$path" ]] || unset 'FILE_MTIME[$path]'
  done
  for path in "${!DIR_MTIME[@]}"; do
    [[ -d "$ROOT/$path" && ! -L "$ROOT/$path" ]] || unset 'DIR_MTIME[$path]'
  done
}

display_debug_report() {
  [[ "$DEBUG" == 1 ]] || return 0

  local source=${1:-$MTIMES}
  local restore_preview=0
  [[ "$source" == "$MTIMES" ]] && restore_preview=1

  local decoded olddecoded paths metadata report
  local kind mtime path fullpath birth current key change
  local count=0 reply line

  [[ -f "$source" ]] || {
    error "debug report source not found: $source"
    return 1
  }

  make_temp_file || return 1
  decoded=$TMP_FILE
  make_temp_file || return 1
  olddecoded=$TMP_FILE
  make_temp_file || return 1
  paths=$TMP_FILE
  make_temp_file || return 1
  metadata=$TMP_FILE
  make_temp_file || return 1
  report=$TMP_FILE

  # printf '%s: preparing debug report...\n' "$PROGRAM" >&2

  # Decode paths while preserving arbitrary filename bytes.
  perl -e '
    use strict; use warnings; binmode STDIN; binmode STDOUT;
    while (my $line = <STDIN>) {
      chomp $line;
      next if $line eq q{} || $line =~ /^#/;
      my @f = split /\t/, $line, -1;
      next unless @f == 3 && ($f[0] eq q{F} || $f[0] eq q{D});
      $f[2] =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/eg;
      $f[2] =~ s{/$}{} if $f[0] eq q{D};
      print join("\0", @f), "\0";
    }
  ' < "$source" > "$decoded" || {
    error 'could not prepare debug report'
    return 1
  }

  printf '%s: collecting existing manifest for comparison...\n' "$PROGRAM" >&2

  # Decode the existing manifest for comparison.
  : > "$olddecoded"

  if [[ -f "$MTIMES" ]]; then
    perl -e '
      use strict; use warnings; binmode STDIN; binmode STDOUT;
      while (my $line = <STDIN>) {
        chomp $line;
        next if $line eq q{} || $line =~ /^#/;
        my @f = split /\t/, $line, -1;
        next unless @f == 3 && ($f[0] eq q{F} || $f[0] eq q{D});
        $f[2] =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/eg;
        $f[2] =~ s{/$}{} if $f[0] eq q{D};
        print join("\0", @f), "\0";
      }
    ' < "$MTIMES" > "$olddecoded" || {
      error 'could not read existing manifest for comparison'
      return 1
    }
  fi

  local -A old_times=() proposed=() seen=()
  local -A valid=() created=() modified=()

  # Index existing entries by type and path.
  while IFS= read -r -d '' kind &&
        IFS= read -r -d '' mtime &&
        IFS= read -r -d '' path; do
    old_times["$kind:$path"]="$mtime"
  done < "$olddecoded"

  # Build the list of proposed entries and paths to inspect.
  while IFS= read -r -d '' kind &&
        IFS= read -r -d '' mtime &&
        IFS= read -r -d '' path; do

    key="$kind:$path"
    proposed["$key"]=1

    fullpath="$ROOT/$path"

    if [[ "$kind" == F ]]; then
      [[ -f "$fullpath" && ! -L "$fullpath" ]] || continue
    else
      [[ -d "$fullpath" && ! -L "$fullpath" ]] || continue
    fi

    valid["$fullpath"]=1
    printf '%s\0' "$fullpath" >> "$paths"

  done < "$decoded"

  printf '%s: collecting file creation and modification timestamps...\n' "$PROGRAM" >&2

  # Collect birth and modification timestamps in batches of 100.
  if [[ -s "$paths" ]]; then
    xargs -0 -n 100 stat --printf='%n\0%w\0%y\0' -- \
      < "$paths" > "$metadata" 2>/dev/null || :
  fi

  # Index returned timestamps by filename.
  while IFS= read -r -d '' fullpath &&
        IFS= read -r -d '' birth &&
        IFS= read -r -d '' current; do

    [[ -n "$birth" && "$birth" != '-' ]] ||
      birth='------------unavailable------------'

    [[ -n "$current" && "$current" != '-' ]] ||
      current='------------unavailable------------'

    created["$fullpath"]="$birth"
    modified["$fullpath"]="$current"

  done < "$metadata"

  # Prepare the report in proposed manifest order.
  printf 'Flag  Type  Saved  Created  Modified  Filename\n' > "$report"

  while IFS= read -r -d '' kind &&
        IFS= read -r -d '' mtime &&
        IFS= read -r -d '' path; do

    key="$kind:$path"
    seen["$key"]=1

    if ((restore_preview)); then
      # For restore previews, show whether the saved time differs from disk.
      if [[ "${modified["$ROOT/$path"]:-unavailable}" == unavailable ]]; then
        change='-'
      elif [[ "${modified["$ROOT/$path"]}" != "$mtime" ]]; then
        change='*'
      else
        change=''
      fi
    elif [[ ! ${old_times["$key"]+yes} ]]; then
      change='+'
    elif [[ "${old_times["$key"]}" != "$mtime" ]]; then
      change='*'
    else
      change=''
    fi

    fullpath="$ROOT/$path"
    birth=${created["$fullpath"]:-'------------unavailable------------'}
    current=${modified["$fullpath"]:-'------------unavailable------------'}

    [[ "$kind" == D ]] && path+='/ '

    printf '%s  %s  SAVED=%s  %s  %s  %s\n' \
      "$change" "$kind" "$mtime" "$birth" "$current" "${path% }" \
      >> "$report"

  done < "$decoded"

  # Append entries that were in the old manifest but not the new one.
  while IFS= read -r -d '' kind &&
        IFS= read -r -d '' mtime &&
        IFS= read -r -d '' path; do

    key="$kind:$path"
    [[ ${seen["$key"]+yes} ]] && continue

    [[ "$kind" == D ]] && path+='/ '

    printf '%s  %s  SAVED=%s  %s  %s  %s\n' \
      '-' "$kind" "$mtime" \
      '------------unavailable------------' \
      '------------unavailable------------' "${path% }" \
      >> "$report"

  done < "$olddecoded"

  printf '%s: displaying debug report...\n' "$PROGRAM" >&2

  # Display the report, 20 lines at a time.
  while IFS= read -r line || [[ -n "$line" ]]; do
    printf '%s\n' "$line"
    ((count+=1))

    if ((count % 20 == 0)); then
      if [[ ! -r /dev/tty ]]; then
        printf '\n%s\n' \
          'Debug pagination requires an interactive terminal; stopping the report.' >&2
        break
      fi

      printf '%s' '-- More -- (Space = continue, Q = quit) '
      IFS= read -r -n 1 -s reply </dev/tty || reply=q
      printf '\n'

      [[ "$reply" == ' ' ]] || break
    fi
  done < "$report"
}

update_all() {
  local git_root path list_files list_dirs
  git_root=$(git -C "$ROOT" rev-parse --show-toplevel 2>/dev/null || true)
  if [[ -n "$git_root" ]]; then
    git_root=$(absolute_dir "$git_root") || return 1
    if [[ "$git_root" != "$ROOT" ]]; then
      error "--root must be the Git repository root when using -a inside Git ($git_root)"
      return 1
    fi
    FILE_MTIME=(); DIR_MTIME=(); DIR_SEEN=()
    printf '%s: collecting Git file list...\n' "$PROGRAM" >&2
    make_temp_file || return 1; list_files=$TMP_FILE
    git -C "$ROOT" ls-files --cached -z > "$list_files" || { error 'could not enumerate Git files'; return 1; }
    printf '%s: collecting file modification timestamps...\n' "$PROGRAM" >&2
    batch_record_files "$list_files" || return 1
    while IFS= read -r -d '' path; do record_parent_dirs "$path"; done < "$list_files"
    printf '%s: collecting directory modification timestamps...\n' "$PROGRAM" >&2
    batch_record_dirs || return 1
  else
    FILE_MTIME=(); DIR_MTIME=(); DIR_SEEN=()
    printf '%s: scanning directory tree...\n' "$PROGRAM" >&2
    make_temp_file || return 1; list_files=$TMP_FILE
    make_temp_file || return 1; list_dirs=$TMP_FILE
    (cd "$ROOT" && find . -path '*/.git' -prune -o -path "./$MTIMES_NAME" -prune -o -type f -print0) > "$list_files" || { error 'could not enumerate files'; return 1; }
    (cd "$ROOT" && find . -path '*/.git' -prune -o -type d -print0) > "$list_dirs" || { error 'could not enumerate directories'; return 1; }
    printf '%s: collecting file modification timestamps...\n' "$PROGRAM" >&2
    batch_record_files "$list_files" || return 1
    while IFS= read -r -d '' path; do path=${path#./}; record_parent_dirs "$path"; done < "$list_files"
    while IFS= read -r -d '' path; do path=${path#./}; [[ "$path" == . ]] && continue; record_dir "$path"; done < "$list_dirs"
    printf '%s: collecting directory modification timestamps...\n' "$PROGRAM" >&2
    batch_record_dirs || return 1
  fi
  if [[ "$DEBUG" == 1 ]]; then
    printf '%s: preparing debug report...\n' "$PROGRAM" >&2
  else
    printf '%s: writing %s...\n' "$PROGRAM" "$MTIMES_NAME" >&2
  fi
  write_mtimes || return 1
  if [[ "$DEBUG" == 1 ]]; then
    printf '%s: debug preview complete; %s was not changed.\n' "$PROGRAM" "$MTIMES_NAME"
  else
    printf '%s: created/refreshed %s (%d files, %d directories)\n' "$PROGRAM" "$MTIMES_NAME" "${#FILE_MTIME[@]}" "${#DIR_MTIME[@]}"
  fi
}

save_staged() {
  local git_root status path old_path new_path staged_changes
  git_root=$(git -C "$ROOT" rev-parse --show-toplevel 2>/dev/null) || {
    error '-s requires a Git repository'; return 1;
  }
  git_root=$(absolute_dir "$git_root") || return 1
  [[ "$git_root" == "$ROOT" ]] || { error '-s requires the Git repository root'; return 1; }
  [[ -f "$MTIMES" ]] || {
    error ".mtimes not found, run mtimestore.sh -a first."
    return 1
  }
  load_mtimes || return 1

  printf '%s: collecting staged and committed changes...\n' "$PROGRAM" >&2

  make_temp_file || return 1; staged_changes=$TMP_FILE
  git -C "$ROOT" diff --cached --name-status -z --find-renames -- > "$staged_changes" || { error 'could not read staged changes'; return 1; }
  while IFS= read -r -d '' status; do
    case "$status" in
      D*)
        IFS= read -r -d '' path || break
        unset 'FILE_MTIME[$path]'
        record_parent_dirs "$path"
        ;;
      R*|C*)
        IFS= read -r -d '' old_path || break
        IFS= read -r -d '' new_path || break
        unset 'FILE_MTIME[$old_path]'
        record_parent_dirs "$old_path"
        record_file "$new_path"
        record_parent_dirs "$new_path"
        ;;
      A*|M*|T*|U*)
        IFS= read -r -d '' path || break
        record_file "$path"
        record_parent_dirs "$path"
        ;;
      *) IFS= read -r -d '' path || break ;;
    esac
  done < "$staged_changes"

  prune_missing
  batch_record_dirs || return 1
  write_mtimes || return 1
  if [[ "$DEBUG" == 1 ]]; then
    printf '%s: debug preview complete; %s was not changed.\n' "$PROGRAM" "$MTIMES_NAME"
  else
    printf '%s: saved staged timestamps to %s\n' "$PROGRAM" "$MTIMES_NAME"
  fi
}

progress_start() {
  PROGRESS_START=$SECONDS
  (
    sleep_pid=''
    trap '[[ -z "$sleep_pid" ]] || kill "$sleep_pid" 2>/dev/null; exit 0' TERM INT
    while :; do
      sleep 5 &
      sleep_pid=$!
      wait "$sleep_pid"
      sleep_pid=''
      printf '.' >&2
    done
  ) &
  PROGRESS_PID=$!
}

progress_end() {
  if [[ -n "${PROGRESS_PID:-}" ]]; then
    kill -TERM "$PROGRESS_PID" 2>/dev/null
    wait "$PROGRESS_PID" 2>/dev/null
    if (( SECONDS - ${PROGRESS_START:-SECONDS} >= 5 )); then
      printf '\n' >&2
    fi
    unset PROGRESS_PID PROGRESS_START
  fi
}

restore_times() {
  local path current fullpath file_list stat_output
  if [[ "$DEBUG" == 1 ]]; then
    printf '%s: preparing restore preview from %s...\n' "$PROGRAM" "$MTIMES_NAME"
  else
    printf '%s: restoring modified timestamps from %s ...\n' "$PROGRAM" "$MTIMES_NAME"
  fi
  progress_start
  printf 'Loading manifest...\n' >&2
  load_mtimes || {
    progress_end
    return 1
  }
  printf 'Manifest loaded.\n' >&2
  if [[ "$DEBUG" == 1 ]]; then
    progress_end
    display_debug_report "$MTIMES"
    printf '%s: debug preview complete; no filesystem timestamps were changed.\n' "$PROGRAM"
    return $?
  fi

  printf 'Restoring files...\n' >&2

  make_temp_file || {
    progress_end
    return 1
  }
  file_list=$TMP_FILE

  make_temp_file || {
    progress_end
    return 1
  }
  stat_output=$TMP_FILE

  # Collect paths of existing regular files.
  for path in "${!FILE_MTIME[@]}"; do
    [[ -f "$ROOT/$path" && ! -L "$ROOT/$path" ]] &&
      printf '%s\0' "$ROOT/$path" >> "$file_list"
  done

  # Collect current modification timestamps in batches.
  if [[ -s "$file_list" ]]; then
    xargs -0 -n 100 stat --printf='%n\0%y\0' -- \
      < "$file_list" > "$stat_output" || {
        error "some file modification timestamps could not be read"
      }

    # Restore only files whose timestamps differ.
    while IFS= read -r -d '' fullpath &&
          IFS= read -r -d '' current; do
      path=${fullpath#"$ROOT"/}

      if [[ "$current" != "${FILE_MTIME[$path]}" ]]; then
        touch -d "${FILE_MTIME[$path]}" -- "$fullpath" 2>/dev/null ||
          error "could not restore file modification time: $path"
      fi
    done < "$stat_output"
  fi

  printf 'Restoring directories...\n' >&2
  # Restore directories deepest-first so child operations cannot change
  # the timestamps of their parent directories afterward.
  local dir_list
  make_temp_file || {
    progress_end
    return 1
  }
  dir_list=$TMP_FILE

  printf '%s\n' "${!DIR_MTIME[@]}" |
    awk 'NF { print length, $0 }' |
    sort -rn |
    cut -d' ' -f2- > "$dir_list"

  while IFS= read -r path; do
    [[ -n "$path" && "${DIR_MTIME[$path]:--}" != '-' ]] || continue
    if [[ -d "$ROOT/$path" && ! -L "$ROOT/$path" ]]; then
      current=$(stat -c '%y' -- "$ROOT/$path") || {
        error "could not read directory modification time: $path"
        continue
      }

      if [[ "$current" != "${DIR_MTIME[$path]}" ]]; then
        touch -d "${DIR_MTIME[$path]}" -- "$ROOT/$path" 2>/dev/null ||
          error "could not restore directory modification time: $path"
      fi
    fi
  done < "$dir_list"

  progress_end
  printf '%s: completed restoring modified timestamps.\n' "$PROGRAM"
  display_debug_report
}

check_dependencies() {
  command -v perl >/dev/null 2>&1 || {
    error "Perl is required but was not found in PATH. Install/use Git for Windows Perl, then verify with: perl -e 'print \"OK\\n\"'";
    return 1;
  }
  perl -e 'exit 0' >/dev/null 2>&1 || { error 'Perl was found but could not be executed'; return 1; }
}

main() {
  while (($#)); do
    case "$1" in
      -h|--help)
        [[ -z "$ACTION" ]] || { error 'specify only one action'; usage; return 2; }
        ACTION=-h; shift ;;
      -a|-s|-r)
        [[ -z "$ACTION" ]] || { error 'specify only one action'; usage; return 2; }
        ACTION=$1; shift ;;
      --debug) DEBUG=1; shift ;;
      --root)
        (($# >= 2)) || { error '--root requires a directory'; usage; return 2; }
        [[ $ROOT_EXPLICIT -eq 0 ]] || { error '--root may be specified only once'; return 2; }
        ROOT_ARG=$2; ROOT_EXPLICIT=1; shift 2 ;;
      --root=*)
        [[ $ROOT_EXPLICIT -eq 0 ]] || { error '--root may be specified only once'; return 2; }
        ROOT_ARG=${1#*=}; [[ -n "$ROOT_ARG" ]] || { error '--root requires a directory'; return 2; }
        ROOT_EXPLICIT=1; shift ;;
      *) error "unknown option or argument: $1"; usage; return 2 ;;
    esac
  done

  [[ -n "$ACTION" ]] || ACTION=-h
  [[ "$ACTION" == -h ]] && { usage; return 0; }
  check_dependencies || return 1
  resolve_root || return 1

  if [[ "$ACTION" == -s && $ROOT_EXPLICIT -eq 1 ]]; then
    error '--root cannot be used with -s; Git determines the repository root'
    return 1
  fi

  if [[ "$ACTION" == -s || "$ACTION" == -r ]]; then
    check_mtimes_format || return 1
  fi

  case "$ACTION" in
    -a) update_all ;;
    -s) save_staged ;;
    -r)
      [[ -f "$MTIMES" ]] || { error "$MTIMES_NAME not found; run -a first"; return 1; }
      restore_times
      ;;
  esac
}

main "$@"
