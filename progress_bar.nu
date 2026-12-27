# Generic nu-rich progress bar module for Nushell loops and pipelines.
# Inspired by ydx sync here: adaptive bar width, elapsed time, throughput rate,
# ETA, truncated item labels, persistent ✓/✗ summary lines, and non-TTY safety.

# Strip ANSI escape codes and escape nu-rich markup brackets.
export def _pb-escape-markup [
  text: string # Raw label or item text
]: nothing -> string {
  $text | ansi strip | str replace --all "[" '\['
}

# Format a float with exactly one decimal place (avoiding dropped ".0").
def _pb-fmt-tenth [val: float]: nothing -> string {
  let r = $val | math round --precision 1
  let s = $r | into string
  if ($s | str contains ".") { $s } else { $s + ".0" }
}

# Clamp completed/total into safe counts, ratio [0.0, 1.0], and integer percentage [0, 100].
export def _pb-clamp-ratio [
  completed: int # Completed count (negative clamped to 0)
  total: int     # Total count (<= 0 handled safely as 0)
]: nothing -> record<done: int, total: int, ratio: float, pct: int> {
  let done = if $completed < 0 { 0 } else { $completed }
  if $total <= 0 {
    return { done: $done, total: 0, ratio: 0.0, pct: 0 }
  }
  let raw_ratio = ($done | into float) / ($total | into float)
  let r0 = [$raw_ratio 0.0] | math max
  let ratio = [$r0 1.0] | math min
  let pct = ($ratio * 100.0 | math round | into int)
  { done: $done, total: $total, ratio: $ratio, pct: $pct }
}

# Format duration seconds into compact human-readable form (e.g. 1.2s, 2m05s, 1h02m).
export def _pb-format-duration [
  sec: float # Duration in seconds (negative clamped to 0)
  --integer  # Omit decimal tenths for <60s (used for ETA)
]: nothing -> string {
  let s = if $sec < 0.0 { 0.0 } else { $sec }
  if $s >= 3600.0 {
    let hrs = ($s / 3600.0 | math floor | into int)
    let rem_s = (($s | math floor | into int) mod 3600)
    let mins = ($rem_s / 60 | math floor | into int)
    let m_pad = ($mins | into string | fill -a r -c "0" -w 2)
    $"($hrs)h($m_pad)m"
  } else if $s >= 60.0 {
    let mins = ($s / 60.0 | math floor | into int)
    let rem = (($s | math floor | into int) mod 60)
    let s_pad = ($rem | into string | fill -a r -c "0" -w 2)
    $"($mins)m($s_pad)s"
  } else if $integer {
    let whole = ($s | math round | into int)
    $"($whole)s"
  } else {
    (_pb-fmt-tenth $s) + "s"
  }
}

# Format item throughput rate; suppressed when completed <= 0 or elapsed < 0.05s.
export def _pb-format-rate [
  completed: int     # Completed items so far
  elapsed_sec: float # Elapsed seconds since start
  unit: string = ""  # Optional unit name (e.g. "files", "items")
]: nothing -> string {
  if ($completed <= 0) or ($elapsed_sec < 0.05) {
    return ""
  }
  let rate = ($completed | into float) / $elapsed_sec
  let r_str = _pb-fmt-tenth $rate
  let u = $unit | ansi strip | str trim
  if ($u | is-not-empty) {
    $"($r_str) ($u)/s"
  } else {
    $"($r_str)/s"
  }
}

# Format remaining ETA; suppressed when completed <= 0, completed >= total, total <= 0, or elapsed < 0.25s.
export def _pb-format-eta [
  completed: int     # Completed items so far
  total: int         # Total expected items
  elapsed_sec: float # Elapsed seconds since start
]: nothing -> string {
  if ($completed <= 0) or ($total <= 0) or ($completed >= $total) or ($elapsed_sec < 0.25) {
    return ""
  }
  let rate = ($completed | into float) / $elapsed_sec
  let remaining = (($total - $completed) | into float) / $rate
  "ETA " + (_pb-format-duration $remaining --integer)
}

# Truncate an item label with a trailing ellipsis to fit within max_len characters.
export def _pb-truncate-item [
  item: string # Cleaned item string
  max_len: int # Maximum visible character budget
]: nothing -> string {
  if $max_len <= 0 {
    return ""
  }
  let chars = $item | split chars
  if ($chars | length) <= $max_len {
    return $item
  }
  if $max_len == 1 {
    return "…"
  }
  ($chars | take ($max_len - 1) | str join "") + "…"
}

# Resolve explicit or automatic progress status ("active", "ok", or "fail").
export def _pb-resolve-status [
  status: string # Requested status: auto | active | ok | fail
  completed: int # Completed count
  total: int     # Total count
]: nothing -> string {
  match $status {
    "auto" => {
      if ($total > 0) and ($completed >= $total) { "ok" } else { "active" }
    }
    "active" => "active"
    "ok" => "ok"
    "fail" => "fail"
    _ => {
      return-error ("Invalid progress-bar status '" + $status + "'; expected auto, active, ok, or fail.")
    }
  }
}

# Decide whether an active loop iteration should redraw based on throttling interval.
export def _pb-should-redraw [
  completed: int             # Completed count after this step
  total: int                 # Total count
  elapsed_since_draw: duration # Time since last redraw
  min_interval: duration     # Minimum interval between intermediate redraws
]: nothing -> bool {
  ($completed <= 0) or ($completed >= $total) or ($elapsed_since_draw >= $min_interval)
}

# Normalize pipeline input (list, table, range, single record, string, or empty) into a list.
export def _pb-normalize-items [
  raw: any # Value captured from $in
]: nothing -> list<any> {
  if ($raw | is-empty) {
    return []
  }
  let desc = $raw | describe
  if ($desc | str starts-with "record") or ($desc | str starts-with "string") {
    return [$raw]
  }
  $raw | each { |x| $x }
}

# Render a plain/ANSI Unicode fallback bar when nu-rich is unavailable.
export def _pb-render-fallback [
  prefix: string # Plain or styled prefix string
  pct: int       # Clamped percentage (0..100)
  tail: string   # Trailing suffix string (count, rate, ETA, item)
  width: int     # Maximum line width
  status: string # Resolved status: active | ok | fail
]: nothing -> string {
  let pct_clamped = [([$pct 0] | math max) 100] | math min
  let pfx = if ($prefix | is-empty) { "" } else { $prefix + " " }
  let pct_str = $"  ($pct_clamped)%"
  let tail_part = if ($tail | is-empty) { "" } else { " " + $tail }
  let used = ($pfx | ansi strip | split chars | length) + ($pct_str | split chars | length) + ($tail_part | ansi strip | split chars | length)
  let bar_w = [($width - $used) 4] | math max
  let filled = ((($pct_clamped | into float) / 100.0 * ($bar_w | into float)) | math floor | into int)
  let empty = $bar_w - $filled
  let fill_ch = if $filled > 0 { 0..<$filled | each { "█" } | str join "" } else { "" }
  let emp_ch = if $empty > 0 { 0..<$empty | each { "░" } | str join "" } else { "" }
  let bar_color = match $status {
    "ok" => (ansi green)
    "fail" => (ansi red)
    _ => (ansi cyan)
  }
  $pfx + $bar_color + $fill_ch + (ansi reset) + (ansi dark_gray) + $emp_ch + (ansi reset) + $pct_str + $tail_part
}

# Render a single adaptive nu-rich progress bar line (with plain Unicode fallback).
export def _pb-render-line [
  completed: int                       # Completed item count
  total: int                           # Total item count
  --label (-l): string = ""            # Leading task description
  --item (-i): string = ""             # Current/failing item text
  --elapsed-sec: float = (-1.0)        # Elapsed seconds (< 0 omits elapsed/rate/ETA)
  --unit (-u): string = ""             # Optional unit label (e.g. "files")
  --style (-s): string = "cyan"        # Active bar nu-rich style
  --done-style (-d): string = "green"  # Completed bar nu-rich style
  --fail-style: string = "red"         # Failed bar nu-rich style
  --back-style (-b): string = "grey50" # Unfilled track nu-rich style
  --width (-w): int                    # Max line width override
  --status: string = "auto"            # Status mode: auto | active | ok | fail
  --no-eta                             # Suppress ETA
  --no-rate                            # Suppress rate
  --no-rich                            # Force plain Unicode fallback renderer
]: nothing -> string {
  let resolved = _pb-resolve-status $status $completed $total
  let clamped = _pb-clamp-ratio $completed $total
  let done = $clamped.done
  let tot_disp = $clamped.total
  let bar_total = if $resolved == "ok" { 1 } else if $tot_disp <= 0 { 1 } else { $tot_disp }
  let bar_done = if $resolved == "ok" { 1 } else { [$done $bar_total] | math min }
  let pct = if $resolved == "ok" { 100 } else { $clamped.pct }

  let cols = try { (term size).columns - 1 } catch { 80 }
  let cap_raw = if $width != null { [$width $cols] | math min } else { [$cols 100] | math min }
  let cap = [$cap_raw 20] | math max

  let label_safe = _pb-escape-markup $label
  let label_disp = if ($label | is-empty) {
    ""
  } else if $no_rich {
    $label | ansi strip
  } else {
    try { rich render $label_safe } catch { $label | ansi strip }
  }
  let unit_clean = $unit | ansi strip | str trim
  let item_clean = $item | ansi strip | str trim

  let elapsed_txt = if $elapsed_sec >= 0.0 {
    "(" + (_pb-format-duration $elapsed_sec) + ")"
  } else {
    ""
  }

  let prefix = match $resolved {
    "ok" => {
      let icon = if $no_rich { "✓" } else { try { rich render "[bold green]✓[/]" } catch { $"(ansi green_bold)✓(ansi reset)" } }
      [$icon $label_disp $elapsed_txt] | where { |p| $p | is-not-empty } | str join " "
    }
    "fail" => {
      let icon = if $no_rich { "✗" } else { try { rich render "[bold red]✗[/]" } catch { $"(ansi red_bold)✗(ansi reset)" } }
      [$icon $label_disp $elapsed_txt] | where { |p| $p | is-not-empty } | str join " "
    }
    _ => $label_disp
  }

  let count_part = if ($unit_clean | is-not-empty) {
    $"($done)/($tot_disp) ($unit_clean)"
  } else {
    $"($done)/($tot_disp)"
  }
  let rate_part = if (not $no_rate) and ($elapsed_sec >= 0.0) {
    _pb-format-rate $done $elapsed_sec $unit_clean
  } else {
    ""
  }
  let eta_part = if ($resolved == "active") and (not $no_eta) and ($elapsed_sec >= 0.0) {
    _pb-format-eta $done $tot_disp $elapsed_sec
  } else {
    ""
  }

  let base_suffix = match $resolved {
    "ok" => {
      [$count_part $rate_part] | where { |p| $p | is-not-empty } | str join " · "
    }
    "fail" => $count_part
    _ => {
      let meta = [$count_part $rate_part $eta_part] | where { |p| $p | is-not-empty } | str join " · "
      if ($elapsed_txt | is-not-empty) {
        $elapsed_txt + " " + $meta
      } else {
        $meta
      }
    }
  }

  let min_bar = if $cap < 40 { 6 } else if $cap < 70 { 12 } else { 18 }
  let prefix_len = if ($prefix | is-empty) { 0 } else { ($prefix | ansi strip | split chars | length) + 1 }
  let pct_len = ($"  ($pct)%" | split chars | length)
  let base_suf_len = if ($base_suffix | is-empty) { 0 } else { 1 + ($base_suffix | split chars | length) }
  let item_room = $cap - $prefix_len - $min_bar - $pct_len - $base_suf_len - 3

  let final_suffix = if ($resolved != "ok") and ($item_clean | is-not-empty) and ($item_room >= 4) {
    let max_item = [$item_room 28] | math min
    let item_disp = _pb-truncate-item $item_clean $max_item
    if ($base_suffix | is-empty) { $item_disp } else { $base_suffix + " · " + $item_disp }
  } else {
    $base_suffix
  }

  if $no_rich {
    return (_pb-render-fallback $prefix $pct $final_suffix $cap $resolved)
  }

  let bar_style = match $resolved {
    "ok" => $done_style
    "fail" => $fail_style
    _ => $style
  }
  let raw_ratio_len = 1 + ($"($bar_done)/($bar_total)" | str length)
  let full_suf_len = if ($final_suffix | is-empty) { 0 } else { 1 + ($final_suffix | split chars | length) }
  let extra_w = $full_suf_len - $raw_ratio_len
  let adj_raw = $cap - $extra_w
  let adj_w = [$adj_raw 4] | math max
  let repl = if ($final_suffix | is-not-empty) { " " + $final_suffix } else { "" }

  try {
    let line = rich progress --completed $bar_done --total $bar_total --description $prefix --style $bar_style --back-style $back_style --width $adj_w
    $line | str replace --regex '\s+\d+/\d+$' $repl
  } catch {
    _pb-render-fallback $prefix $pct $final_suffix $cap $resolved
  }
}

# Emit a rendered progress line respecting TTY vs non-TTY stdout and --clear semantics.
export def _pb-emit-line [
  line: string   # Rendered progress line
  status: string # Resolved status: active | ok | fail
  --clear        # Erase line on ok completion (ignored for fail)
  --is-tty       # Explicit TTY flag (allows deterministic testing)
]: nothing -> nothing {
  if $is_tty {
    if $status == "active" {
      let esc = "\u{1b}"
      print --raw -n ($esc + "[?7l" + (char cr) + (ansi erase_entire_line) + $line + $esc + "[?7h")
    } else if ($status == "ok") and $clear {
      print --raw -n ((char cr) + (ansi erase_entire_line))
    } else {
      print --raw ((char cr) + (ansi erase_entire_line) + $line)
    }
    return
  }
  if ($status == "ok") and (not $clear) {
    print ($line | ansi strip)
  } else if $status == "fail" {
    print ($line | ansi strip)
  }
}

# Render or update a nu-rich progress bar for explicit loops (step-call mode).
#
# Example:
#   let t0 = date now
#   for i in 1..5 {
#     sleep 100ms
#     progress-bar $i 5 --label "Copying" --item $"file_($i).mkv" --start $t0 --unit "files"
#   }
export def progress-bar [
  completed: int                       # Completed item count (0..total; negative clamped to 0)
  total: int                           # Total item count (<= 0 handled safely without division by zero)
  --label (-l): string = ""            # Leading task description (e.g., "Copying")
  --item (-i): string = ""             # Current item label (ANSI-stripped, truncated)
  --start (-t): datetime               # Optional start timestamp (date now) for elapsed, rate, and ETA
  --unit (-u): string = ""             # Optional unit label (e.g., "files", "lines", "casts")
  --style (-s): string = "cyan"        # Active bar nu-rich style
  --done-style (-d): string = "green"  # Completed bar nu-rich style
  --fail-style: string = "red"         # Failed bar nu-rich style
  --back-style (-b): string = "grey50" # Unfilled track nu-rich style
  --width (-w): int                    # Max line width override (default: min(term_cols - 1, 100))
  --status: string = "auto"            # Status mode: auto | active | ok | fail
  --clear (-c)                         # Erase line on completion instead of keeping persistent ✓ summary
  --no-eta                             # Suppress ETA display even when --start is given
  --no-rate                            # Suppress rate display even when --start is given
  --quiet (-q)                         # Suppress all terminal output
]: nothing -> nothing {
  let resolved = _pb-resolve-status $status $completed $total
  if $quiet { return }
  let is_tty = is-terminal --stdout
  if (not $is_tty) and (($resolved == "active") or (($resolved == "ok") and $clear)) {
    return
  }
  let elapsed_sec = if $start != null {
    (((date now) - $start) / 1sec) | into float
  } else {
    -1.0
  }
  let line = _pb-render-line $completed $total --label $label --item $item --elapsed-sec $elapsed_sec --unit $unit --style $style --done-style $done_style --fail-style $fail_style --back-style $back_style --width $width --status $resolved --no-eta=$no_eta --no-rate=$no_rate
  _pb-emit-line $line $resolved --clear=$clear --is-tty=$is_tty
}

# Run a pipeline or closure with a live nu-rich progress bar, throttling, and safe terminal restoration.
#
# Example:
#   ls | progress-bar run --label "Hashing" --unit "files" --item-fn { |f| $f.name | path basename } { |f| open --raw $f.name | hash sha256 }
export def "progress-bar run" [
  action?: closure                     # Per-item closure {|item| ... }; pass-through if omitted
  --label (-l): string = "Working"     # Leading task label
  --item-fn: closure                   # Optional closure {|item| ... } returning display string for current item
  --unit (-u): string = ""             # Optional unit suffix
  --style (-s): string = "cyan"        # Active bar nu-rich style
  --done-style (-d): string = "green"  # Completion bar nu-rich style
  --fail-style: string = "red"         # Failure bar nu-rich style
  --back-style (-b): string = "grey50" # Unfilled track nu-rich style
  --width (-w): int                    # Max line width override
  --min-interval: duration = 50ms      # Minimum interval between intermediate TTY redraws
  --clear (-c)                         # Erase bar on successful completion instead of keeping ✓ summary
  --no-eta                             # Hide ETA
  --no-rate                            # Hide throughput rate
  --quiet (-q)                         # Suppress UI output while still executing action and returning results
]: [list -> list, table -> list, range -> list, record -> list, string -> list, nothing -> list] {
  let items = _pb-normalize-items $in
  if ($items | is-empty) {
    return []
  }

  let total = $items | length
  let t0 = date now
  let is_tty = (is-terminal --stdout) and (not $quiet)
  let esc = "\u{1b}"
  if $is_tty {
    print --raw -n ((ansi cursor_off) + $esc + "[?7l")
  }

  let run_res = try {
    if $is_tty {
      let init_item = if $item_fn != null {
        try { do $item_fn ($items | first) | into string } catch { "" }
      } else {
        ""
      }
      let init_line = _pb-render-line 0 $total --label $label --item $init_item --elapsed-sec 0.0 --unit $unit --style $style --done-style $done_style --fail-style $fail_style --back-style $back_style --width $width --status "active" --no-eta=$no_eta --no-rate=$no_rate
      _pb-emit-line $init_line "active" --is-tty
    }

    mut results = []
    mut completed = 0
    mut last_draw = $t0

    for entry in ($items | enumerate) {
      let idx = $entry.index
      let item = $entry.item
      let item_str = if $item_fn != null {
        try { do $item_fn $item | into string } catch { "" }
      } else {
        ""
      }
      let done_snap = $completed

      let val = try {
        if $action != null {
          do $action $item
        } else {
          $item
        }
      } catch { |err|
        if not $quiet {
          let el_fail = (((date now) - $t0) / 1sec) | into float
          let fail_line = _pb-render-line $done_snap $total --label $label --item $item_str --elapsed-sec $el_fail --unit $unit --style $style --done-style $done_style --fail-style $fail_style --back-style $back_style --width $width --status "fail" --no-eta=$no_eta --no-rate=$no_rate
          _pb-emit-line $fail_line "fail" --is-tty=$is_tty
        }
        error make $err.raw
      }

      $results = ($results | append $val)
      $completed = $idx + 1

      if $is_tty and ($completed < $total) {
        let now = date now
        if (_pb-should-redraw $completed $total ($now - $last_draw) $min_interval) {
          let next_item = if $item_fn != null {
            try { do $item_fn ($items | get $completed) | into string } catch { "" }
          } else {
            ""
          }
          let el = (($now - $t0) / 1sec) | into float
          let line = _pb-render-line $completed $total --label $label --item $next_item --elapsed-sec $el --unit $unit --style $style --done-style $done_style --fail-style $fail_style --back-style $back_style --width $width --status "active" --no-eta=$no_eta --no-rate=$no_rate
          _pb-emit-line $line "active" --is-tty
          $last_draw = $now
        }
      }
    }

    $results
  } finally {
    if $is_tty {
      print --raw -n ($esc + "[?7h" + (ansi cursor_on))
    }
  }

  if not $quiet {
    let el_done = (((date now) - $t0) / 1sec) | into float
    let ok_line = _pb-render-line $total $total --label $label --elapsed-sec $el_done --unit $unit --style $style --done-style $done_style --fail-style $fail_style --back-style $back_style --width $width --status "ok" --no-eta=$no_eta --no-rate=$no_rate
    _pb-emit-line $ok_line "ok" --clear=$clear --is-tty=$is_tty
  }

  $run_res
}

# Interactive visual showcase of progress-bar modes (run, step-call, failure, and --clear).
#
# Example:
#   progress-bar demo
#   progress-bar demo --fast
export def "progress-bar demo" [
  --fast # Use short delays suitable for automated smoke tests
]: nothing -> nothing {
  let delay = if $fast { 15ms } else { 140ms }
  try {
    print (rich rule "progress-bar demo" --style "bold cyan")
  } catch {
    print "=== progress-bar demo ==="
  }

  let sample_files = [
    "[SubsPlease] Episode 01 [1080p].mkv"
    "[Erai-raws] Lecture - 02 [HEVC].mkv"
    "[Group] Bonus OVA [BD 1080p].mkv"
    "[Arch] Backup Archive [2026-12-27].tar.zst"
    "notes_final_very_long_filename_to_preview_truncation.pdf"
  ]
  $sample_files | progress-bar run --label "Staging batch" --unit "files" --item-fn { |f| $f } { |f|
    sleep $delay
    $f
  } | ignore

  let t0 = date now
  let steps = 8
  progress-bar 0 $steps --label "Syncing metadata" --style "magenta" --unit "items" --start $t0 --status "active"
  for i in 1..$steps {
    sleep $delay
    progress-bar $i $steps --label "Syncing metadata" --style "magenta" --unit "items" --item $"record_($i)" --start $t0
  }

  try {
    ["chunk_01.bin", "chunk_02.bin", "chunk_03 [corrupt].bin", "chunk_04.bin"]
      | progress-bar run --label "Uploading batch" --unit "files" --item-fn { |c| $c } { |c|
          sleep $delay
          if $c == "chunk_03 [corrupt].bin" {
            error make { msg: "checksum mismatch" }
          }
          $c
        }
      | ignore
  } catch { }

  1..6 | progress-bar run --label "Cleaning temp" --clear --unit "items" { |i|
    sleep $delay
    $i
  } | ignore
  try {
    rich print "[dim]  (--clear demo finished cleanly with no lingering bar)[/]"
  } catch {
    print "  (--clear demo finished cleanly with no lingering bar)"
  }
}
