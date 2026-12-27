#transmission wrapper

export def "t help" [] {
  try { rich rule "Transmission CLI Commands" --style "bold cyan" } catch { print "transmission-daemon wrapper\n" }
  let commands = [
    { name: "t start", description: "Start transmission daemon service" },
    { name: "t stop", description: "Stop transmission daemon service" },
    { name: "t reload", description: "Reload transmission daemon service" },
    { name: "t list", description: "List all active/idle torrents with status" },
    { name: "t basic-stats", description: "Show basic transmission statistics in panel" },
    { name: "t full-stats", description: "Show comprehensive transmission statistics" },
    { name: "t ui", description: "Interactive Transmission TUI (list, sort, multi-select, add)" },
    { name: "t add", description: "Add magnet URL or torrent file to queue" },
    { name: "t add-from-file", description: "Add torrent file directly" },
    { name: "t info", description: "Show detailed info for a specific torrent" },
    { name: "t remove", description: "Remove a torrent from transmission" },
    { name: "t remove-delete", description: "Remove a torrent and delete downloaded data" },
    { name: "t remove-done", description: "Remove all finished torrents" },
    { name: "t remove-name", description: "Remove torrents whose name matches a search term" },
    { name: "t start-all-torrents", description: "Start all torrent transfers" },
    { name: "t stop-all-torrents", description: "Stop all torrent transfers" },
  ]
  for cmd in $commands {
      let padded = $cmd.name | fill -w 22 -a left
      try {
          rich print $"  [bold cyan]($padded)[/] [dim]#[/] ($cmd.description)"
      } catch {
          print $"  ($padded)  # ($cmd.description)"
      }
  }
}

#transmission start
export def "t start" [] {
  sudo systemctl start transmission-daemon
}

#transmission stop
export def "t stop" [] {
  sudo systemctl stop transmission-daemon
}

#transmission reload
export def "t reload" [] {
  sudo systemctl reload-or-restart transmission-daemon
}

# Parse raw `transmission-remote -l` stdout into structured torrent rows,
# preserving full verbatim torrent names containing multiple consecutive spaces.
export def _t-parse-list [
  raw: string # Raw stdout from `transmission-remote -l`
]: nothing -> list<record> {
  let row_re = '^\s*(?<ID>\d+\*?)\s+(?<Done>\S+)\s+(?<Have>None|\d+(?:\.\d+)?\s+\S+)\s+(?<ETA>Done|Unknown|n/a|N/A|-|\d+\s+\S+(?:\s+\d+\s+\S+)*)\s+(?<Up>\d+(?:\.\d+)?)\s+(?<Down>\d+(?:\.\d+)?)\s+(?<Ratio>\S+)\s+(?<Status>.+?)\s{2,}(?<Name>.+)$'
  $raw
  | lines
  | where { |line|
      let trimmed = ($line | str trim)
      ($trimmed | is-not-empty) and (not ($trimmed | str starts-with "ID")) and (not ($trimmed | str starts-with "Sum:"))
    }
  | each { |line|
      $line | parse --regex $row_re | get -o 0
    }
  | compact
}

#transmission list
export def "t list" [] {
  let res = (do { transmission-remote -n 'transmission:transmission' -l } | complete)
  if $res.exit_code != 0 {
    print $"(ansi red)Transmission daemon is not responding. Ensure it is started via 't start'.(ansi reset)"
    return []
  }
  let rows = (_t-parse-list $res.stdout)
  if ($rows | is-empty) {
    return []
  }
  $rows
  | reject Ratio
  | update Have {|c| try {$c.Have | into filesize} catch {$c.Have}}
  | update Status {|c|
      match $c.Status {
        "Stopped" => {$"(ansi red)($c.Status)(ansi reset)"},
        "Downloading" | "Up & Down" => {$"(ansi green)($c.Status)(ansi reset)"},
        "Seeding" => {$"(ansi cyan)($c.Status)(ansi reset)"},
        "Paused" => {$"(ansi orange)($c.Status)(ansi reset)"},
        "Queued" | "Verifying" | "Will Verify" => {$"(ansi yellow)($c.Status)(ansi reset)"},
        "Idle" => {$"(ansi blue)($c.Status)(ansi reset)"},
        _ => {$c.Status},
      }
    }
  | update Up {|c| try { $c.Up | into float } catch { 0.0 }}
  | update Down {|c| try { $c.Down | into float } catch { 0.0 }}
  | update Up {|c|
  		if $c.Up > 0 {
 			$"(ansi cyan)($c.Up)(ansi reset)"
  		} else {
  			$c.Up | into string --decimals 1
  		}
    }
  | update Down {|c|
 		if $c.Down > 0 {
 			$"(ansi green)($c.Down)(ansi reset)"
 		} else {
 			$c.Down | into string --decimals 1
 		}
    }
  | update Name {|c| 
  		if ($c.Name | path parse | get extension | is-empty) {
  			$"(ansi blue_bold)($c.Name)(ansi reset)"
  		} else if ($c.Name | path parse | get extension) in ["mp4", "mkv", "mp3", "avi", "mov", "webm", "flv", "png", "jpg", "jpeg", "gif"] {
  			$"(ansi purple_bold)($c.Name)(ansi reset)"
  		} else {
  			$"(ansi white_bold)($c.Name)(ansi reset)"
  		}
    }
}

#transmission basic stats
export def "t basic-stats" [] {
  let stats_text = (do { transmission-remote -n 'transmission:transmission' -st } | complete).stdout
  try {
    $stats_text | str trim | rich panel --title "Transmission Basic Stats" --box rounded --border-style cyan
  } catch {
    transmission-remote -n 'transmission:transmission' -st
  }
}

#transmission full stats
export def "t full-stats" [] {
  let stats_text = (do { transmission-remote -n 'transmission:transmission' -si } | complete).stdout
  try {
    $stats_text | str trim | rich panel --title "Transmission Full Stats" --box rounded --border-style cyan
  } catch {
    transmission-remote -n 'transmission:transmission' -si
  }
}

#add file to transmission download queue
export def "t add" [
  down  #magnetic link or torrent file
] {
  transmission-remote -n 'transmission:transmission' -a $down
}

#add magnetic links from file to transmission download queue
export def "t add-from-file" [
  file  #text file with 1 magnetic link per line
] {
  open $file 
  | lines 
  | each {|link|
      transmission-remote -n 'transmission:transmission' -a $link
    }
}

#get info of a torrent download 
export def "t info" [
  id:int  #id of the torrent to http get
] {
  transmission-remote -t $id -n 'transmission:transmission' -i
}

# Strip ANSI and escape `[` so torrent names render literally in nu-rich markup.
export def _t-safe-name [
  name: string  # Torrent name or error text
] {
  $name | ansi strip | str replace --all "[" '\['
}

# Normalize pipeline torrent rows, a single record, or scalar IDs into {id, name} targets.
export def _t-targets [] {
  let input = $in
  let input_type = ($input | describe)
  let is_collection = (
    ($input_type | str starts-with "list") or ($input_type | str starts-with "table")
  )
  let items = if $is_collection {
    $input
  } else if $input_type == "nothing" {
    []
  } else {
    [$input]
  }
  $items
  | each {|item|
    if (($item | describe) | str starts-with "record") {
      let id = (
        $item
        | get -o ID
        | default ""
        | into string
        | str trim
        | str replace --all "*" ""
      )
      let name = (
        $item
        | get -o Name
        | default ""
        | into string
      )
      {id: $id, name: $name}
    } else {
      let id = (
        $item
        | into string
        | str trim
        | str replace --all "*" ""
      )
      {id: $id, name: ""}
    }
  }
  | where id != ""
}

# Remove torrents with nu-rich feedback and return {removed, failed, total}.
# Parameters:
#   targets: normalized {id, name} records.
#   --delete-data: pass -rad instead of --remove.
export def _t-remove-targets [
  targets: list<record>  # Normalized {id, name} targets
  --delete-data          # Delete downloaded data (-rad)
] {
  if ($targets | is-empty) {
    try {
      rich print "[dim]No torrents to remove.[/]"
    } catch {
      print (echo-r "No torrents to remove.")
    }
    return {removed: 0, failed: 0, total: 0}
  }

  let action = if $delete_data { "-rad" } else { "--remove" }
  let total = ($targets | length)
  mut removed = 0
  mut failed = 0

  try { print (rich rule "Removing Transmission Torrents" --style "bold cyan") } catch { }

  for $target in $targets {
    let label = if (($target.name | default "" | is-empty)) {
      $"#($target.id)"
    } else {
      $target.name
    }

    let res = try {
      do {
        transmission-remote -t $target.id -n 'transmission:transmission' $action
      } | complete
    } catch {|err|
      {stdout: "", stderr: $err.msg, exit_code: 1}
    }

    if $res.exit_code == 0 {
      $removed = $removed + 1
      let safe_label = (_t-safe-name $label)
      try {
        rich print $"  [bold green]✓[/] [bold]($safe_label)[/]"
      } catch {
        print (echo-g $"✓ ($label)")
      }
    } else {
      $failed = $failed + 1
      let err_stderr = ($res.stderr | default "" | str trim)
      let err_stdout = ($res.stdout | default "" | str trim)
      let err_msg = if ($err_stderr | is-not-empty) {
        $err_stderr
      } else if ($err_stdout | is-not-empty) {
        $err_stdout
      } else {
        $"exit code ($res.exit_code)"
      }
      let safe_label = (_t-safe-name $label)
      let safe_error = (_t-safe-name $err_msg)
      try {
        rich print $"  [bold red]✗ Failed:[/] ($safe_label) - ($safe_error)"
      } catch {
        print (echo-r $"FAILED: ($label) - ($err_msg)")
      }
    }
  }

  let final_removed = $removed
  let final_failed = $failed

  if $final_failed > 0 {
    let summary = $"Removed ($final_removed)/($total) torrents.\n($final_failed) failed."
    try {
      print ($summary | rich panel --title "Transmission Torrents Result" --box rounded --border-style red)
    } catch {
      print (echo-r $summary)
    }
  } else {
    let summary = $"All ($total) torrent\(s\) removed."
    try {
      print ($summary | rich panel --title "Transmission Torrents Complete" --box rounded --border-style green)
    } catch {
      print (echo-g $summary)
    }
  }

  {removed: $final_removed, failed: $final_failed, total: $total}
}

# Remove torrents from the Transmission queue without deleting files.
# Parameters:
#   ...ids: positional torrent IDs or pipeline rows from `t list`.
# Example: t remove 1 2; t list | where Status =~ Seeding | t remove
export def "t remove" [
  ...ids    #list of ids or pipeline rows
] {
  let t = $in
  let raw = if ($ids | is-not-empty) {
    $ids
  } else if ($t | is-not-empty) {
    $t
  } else {
    []
  }
  let targets = if ($raw | is-empty) { [] } else { ($raw | _t-targets) }
  if ($targets | is-empty) {
    try {
      rich print "[dim]No torrents selected to remove.[/]"
    } catch {
      print (echo-r "No torrents selected to remove.")
    }
    return {removed: 0, failed: 0, total: 0}
  }
  _t-remove-targets $targets
}

# Remove torrents from the Transmission queue and delete downloaded data.
# Parameters:
#   ...ids: positional torrent IDs or pipeline rows from `t list`.
# Example: t remove-delete 2 3 6 9; t list | where Done == "100%" | t remove-delete
export def "t remove-delete" [
  ...ids    #list of ids or pipeline rows
] {
  let t = $in
  let raw = if ($ids | is-not-empty) {
    $ids
  } else if ($t | is-not-empty) {
    $t
  } else {
    []
  }
  let targets = if ($raw | is-empty) { [] } else { ($raw | _t-targets) }
  if ($targets | is-empty) {
    try {
      rich print "[dim]No torrents selected to remove and delete.[/]"
    } catch {
      print (echo-r "No torrents selected to remove and delete.")
    }
    return {removed: 0, failed: 0, total: 0}
  }
  _t-remove-targets $targets --delete-data
}

# Remove all finished torrents from the queue without deleting files.
# Returns {removed, failed, total} with a nu-rich summary.
export def "t remove-done" [] {
  let targets = (
    t list
    | where {|row| $row.Done == "100%" and $row.ETA == "Done"}
    | _t-targets
  )
  if ($targets | is-empty) {
    try {
      rich print "[dim]No finished torrents found to remove.[/]"
    } catch {
      print (echo-r "No finished torrents found to remove.")
    }
    return {removed: 0, failed: 0, total: 0}
  }
  _t-remove-targets $targets
}

# Remove torrents whose Name contains a case-insensitive search term.
# Parameters:
#   search: non-empty substring matched against ANSI-stripped torrent names.
# Returns {removed, failed, total} with a nu-rich summary.
export def "t remove-name" [
  search    #search term
] {
  if ($search | str trim | is-empty) {
    return-error "Search term cannot be empty."
  }
  let needle = ($search | ansi strip | str lowercase)
  let targets = (
    t list
    | where {|row|
      (($row.Name? | default "" | ansi strip | str lowercase) | str contains $needle)
    }
    | _t-targets
  )
  if ($targets | is-empty) {
    let safe_search = (_t-safe-name $search)
    try {
      rich print $"[dim]No torrents matching \"($safe_search)\" found to remove.[/]"
    } catch {
      print (echo-r $"No torrents matching \"($search)\" found to remove.")
    }
    return {removed: 0, failed: 0, total: 0}
  }
  _t-remove-targets $targets
}

#start a torrent from download queue
export def "t start-torrent" [
  id:int  #torrent id
] {
  transmission-remote -t $id -n 'transmission:transmission' -s
}

#start all torrents
export def "t start-all-torrents" [] {
  t list
  | _t-targets
  | each {|target|
      transmission-remote -t $target.id -n 'transmission:transmission' -s
    }
}

#stop a torrent from download queue
export def "t stop-torrent" [
  id:int  #torrent id
] {
  transmission-remote -t $id -n 'transmission:transmission' -S
}

#stop all torrents
export def "t stop-all-torrents" [] {
  t list
  | _t-targets
  | each {|target|
      transmission-remote -t $target.id -n 'transmission:transmission' -S
    }
}
