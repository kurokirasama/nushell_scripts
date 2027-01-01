# Hourly bidirectional Yandex.Disk sync workaround via rclone bisync.
# Flat-module compliant: zero internal use/source statements and no hardcoded user/host secrets.

export const YDX_SENTINEL_FILE = "RCLONE_TEST"
export const YDX_CRON_BEGIN = "# YANDEX-RCLONE-SYNC-BEGIN"
export const YDX_CRON_END = "# YANDEX-RCLONE-SYNC-END"
export const YDX_SYNC_DEFAULT_HOSTS = {
  desktop: "host-desktop"
  laptop1: "host-laptop-1"
  laptop2: "host-laptop-2"
}
export const YDX_BUILTIN_EXCLUDES = [
  "- /.sync/**"
  "- /.sync"
  "- .git/**"
  "- .git"
  "- node_modules/**"
  "- .venv/**"
  "- venv/**"
  "- __pycache__/**"
  "- .pytest_cache/**"
  "- target/**"
  "- .next/**"
]

# Resolve default local Yandex.Disk directory.
export def _ydx-default-local-dir []: nothing -> string {
  $env.MY_ENV_VARS?.base_yandex? | default ($env.HOME | path join "Yandex.Disk") | path expand
}

# Resolve default native yandex-disk config.cfg path.
export def _ydx-default-config-path []: nothing -> string {
  $env.HOME | path join ".config" "yandex-disk" "config.cfg"
}

# Resolve default machine-local state directory.
export def _ydx-default-state-dir []: nothing -> string {
  let xdg_state = $env.XDG_STATE_HOME? | default ""
  let base = if ($xdg_state | is-not-empty) {
    $xdg_state
  } else {
    $env.HOME | path join ".local" "state"
  }
  $base | path join "ydx-rclone-sync"
}

# Parse comma-separated exclude-dirs entries from a yandex-disk config.cfg file.
export def _ydx-parse-exclude-dirs [
  config_path: string # Path to yandex-disk config.cfg
]: nothing -> list<string> {
  if not ($config_path | path exists) {
    return []
  }

  let raw = open --raw $config_path | into string
  let parsed = $raw | parse --regex '(?m)^exclude-dirs="(?P<dirs>[^"]*)"'
  if ($parsed | is-empty) {
    return []
  }

  $parsed
  | get 0.dirs
  | split row ","
  | each { |entry| $entry | str trim | str trim --char "/" }
  | where { |entry| $entry | is-not-empty }
  | uniq
  | sort
}

# Build deterministic rclone filters file content from parsed exclude-dirs entries.
export def _ydx-build-filters-content [
  exclude_dirs: list<string> # Relative directory paths from config.cfg
]: nothing -> string {
  let dynamic_rules = $exclude_dirs
    | each { |entry| $entry | str trim | str trim --char "/" }
    | where { |entry| $entry | is-not-empty }
    | uniq
    | sort
    | each { |entry| $"- /($entry)/**" }

  let lines = [$"+ /($YDX_SENTINEL_FILE)"]
    | append $YDX_BUILTIN_EXCLUDES
    | append $dynamic_rules

  let body = $lines | str join (char nl)
  $"($body)(char nl)"
}

# Compute SHA-256 hex digest of a filters file content string.
export def _ydx-filter-hash [
  content: string # Filters file text
]: nothing -> string {
  $content | hash sha256
}

# Return true when a previously recorded filter hash differs from the current hash.
export def _ydx-detect-filter-drift [
  stored_hash: string  # Last successfully synced filters_sha256
  current_hash: string # Newly generated filters_sha256
]: nothing -> bool {
  if ($stored_hash | str trim | is-empty) {
    return false
  }
  $stored_hash != $current_hash
}

# Build the argument vector for rclone bisync.
export def _ydx-build-bisync-args [
  local_dir: string                   # Local sync root directory
  remote: string                      # Remote target (e.g. yandex: or sandbox path)
  filters_file: string                # Path to generated rclone filters file
  log_file: string                    # Path to rotating bisync log file
  --dry-run                           # Preview changes without modifying files
  --force                             # Bypass max-delete safety abort
  --resync                            # Initialize or reset bisync baseline
  --resync-mode: string = "newer"     # Conflict winner mode during --resync
  --max-delete: int = 15              # Integer percentage delete guardrail
  --workdir: string = ""              # Optional isolated bisync working directory
  --skip-check-access                 # Skip --check-access (preview when sentinel absent)
]: nothing -> list<string> {
  mut args = [
    "bisync"
    $local_dir
    $remote
    "--filters-file" $filters_file
  ]

  if not $skip_check_access {
    $args = $args | append ["--check-access" "--check-filename" $YDX_SENTINEL_FILE]
  }

  $args = $args | append [
    "--compare" "size,modtime"
    "--ignore-listing-checksum"
    "--conflict-resolve" "newer"
    "--conflict-loser" "num"
    "--conflict-suffix" "conflict"
    "--max-delete" ($max_delete | into string)
    "--resilient"
    "--recover"
    "--max-lock" "50m"
    "--yandex-upload-wait" "2s"
    "--no-update-dir-modtime"
    "--skip-links"
    "--checkers" "16"
    "--transfers" "4"
    "--tpslimit" "10"
    "--tpslimit-burst" "20"
    "--log-file" $log_file
    "--log-file-max-size" "10M"
    "--log-file-max-backups" "5"
    "--log-file-compress"
    "--stats-one-line"
  ]

  if ($workdir | is-not-empty) {
    $args = $args | append ["--workdir" $workdir]
  }
  if $resync {
    $args = $args | append ["--resync" "--resync-mode" $resync_mode]
  }
  if $dry_run {
    $args = $args | append "--dry-run"
  }
  if $force {
    $args = $args | append "--force"
  }
  $args
}

# Resolve staggered hourly cron minute for a host from schedule record or override.
export def _ydx-resolve-host-minute [
  hostname: string    # Hostname key to look up
  schedule: record    # Mapping of hostname -> minute integer
  --minute: any = null # Optional explicit minute override
]: nothing -> int {
  let resolved = if $minute != null {
    $minute | into int
  } else {
    let entry = $schedule | get --optional $hostname
    if $entry == null {
      let known = $schedule | columns | str join ", "
      return-error $"No yandex_sync_schedule entry for host '($hostname)'. Known hosts: [($known)]. Pass --minute <0-59>."
    }
    $entry | into int
  }

  if ($resolved < 0) or ($resolved > 59) {
    return-error $"Invalid cron minute ($resolved); expected integer between 0 and 59."
  }
  $resolved
}

# Build the hourly crontab line for ydx sync --cron.
export def _ydx-build-cron-line [
  minute: int       # Minute offset within the hour (0-59)
  home_dir: string  # User home directory for Nushell config paths
]: nothing -> string {
  let cfg = $home_dir | path join ".config" "nushell" "config.nu"
  let env_cfg = $home_dir | path join ".config" "nushell" "env.nu"
  $"($minute) * * * * nu --config ($cfg) --env-config ($env_cfg) -c \"ydx sync --cron\""
}

# Remove the managed ydx sync block from crontab text while preserving all other lines.
export def _ydx-remove-cron-block [
  crontab_text: string # Existing crontab contents
]: nothing -> string {
  mut in_block = false
  mut kept = []

  for line in ($crontab_text | lines) {
    let trimmed = $line | str trim
    if $trimmed == $YDX_CRON_BEGIN {
      $in_block = true
      continue
    }
    if $trimmed == $YDX_CRON_END {
      $in_block = false
      continue
    }
    if not $in_block {
      $kept = $kept | append $line
    }
  }

  if ($kept | is-empty) {
    return ""
  }
  let joined = $kept | str join (char nl)
  $"($joined)(char nl)"
}

# Idempotently insert or replace the managed ydx sync block in crontab text.
export def _ydx-upsert-cron-block [
  crontab_text: string # Existing crontab contents
  cron_line: string    # Schedule command line to place inside markers
]: nothing -> string {
  let cleaned = _ydx-remove-cron-block $crontab_text
  let block = [$YDX_CRON_BEGIN $cron_line $YDX_CRON_END] | str join (char nl)
  if ($cleaned | str trim | is-empty) {
    return $"($block)(char nl)"
  }
  let base = $cleaned | str trim --right
  $"($base)(char nl)($block)(char nl)"
}

# Comment out active yandex-disk launch lines in Hyprland .conf or .lua startup files.
export def _ydx-comment-hypr-yandex-lines [
  content: string      # File contents
  --mode: string = "conf" # File format: 'conf' or 'lua'
]: nothing -> record {
  let has_trailing_nl = $content | str ends-with (char nl)
  mut changed = 0
  mut out_lines = []

  for line in ($content | lines) {
    let trimmed = $line | str trim
    let updated = match $mode {
      "lua" => {
        if ($trimmed | str starts-with "--") {
          $line
        } else if ($trimmed =~ '^o\.launch_on_start\s*\(.*\byandex-disk\b') {
          $changed = $changed + 1
          $"-- ($line) -- disabled by ydx-rclone-sync"
        } else {
          $line
        }
      }
      _ => {
        if ($trimmed | str starts-with "#") {
          $line
        } else if ($trimmed =~ '^exec-once\s*=\s*.*\byandex-disk\b') {
          $changed = $changed + 1
          $"# ($line) # disabled by ydx-rclone-sync"
        } else {
          $line
        }
      }
    }
    $out_lines = $out_lines | append $updated
  }

  let body = $out_lines | str join (char nl)
  let final_content = if $has_trailing_nl { $"($body)(char nl)" } else { $body }
  { content: $final_content, changed: $changed }
}

# Return true when an XDG .desktop entry launches the native yandex-disk daemon.
export def _ydx-is-desktop-yandex-disk [
  desktop_content: string # Raw contents of a .desktop file
]: nothing -> bool {
  $desktop_content
  | lines
  | any { |line|
      let lower = $line | str trim | str lowercase
      $lower =~ '^exec\s*=.*\byandex-disk\b'
    }
}

# Return true only for genuine rclone bisync conflict resolution notices (never bare filename words).
export def _ydx-is-conflict-log-line [
  line: string # Single log line from rclone bisync
]: nothing -> bool {
  let is_renaming = $line =~ '(?i)renaming\s+path[12]\s+copy.*\.conflict\d*'
  let is_notice = $line =~ '(?i)NOTICE:\s*-\s*Path[12]\s+Renaming\s+Path[12]\s+copy'
  let is_detected = $line =~ '(?i)\bconflict\s+detected\b'
  $is_renaming or $is_notice or $is_detected
}

# Parse conflict, error, safety-abort, error category, and transfer metrics from an rclone bisync log slice.
export def _ydx-extract-sync-metrics [
  log_text: string # Log text from a single bisync run
]: nothing -> record {
  let all_lines = $log_text | lines
  let conflicts = $all_lines
    | where { |l| _ydx-is-conflict-log-line $l }
    | length
  let errors = $all_lines
    | where { |l| $l =~ '(?i)\bERROR\s*:' }
    | length
  let async_upload_errors = $all_lines
    | where { |l| $l =~ '(?i)(disknotfounderror|202\s+accepted)' }
    | length
  let auth_errors = $all_lines
    | where { |l| $l =~ '(?i)(401\s+unauthorized|invalid_grant|\bunauthenticated\b)' }
    | length
  let rate_limit_errors = $all_lines
    | where { |l| $l =~ '(?i)(toomanyrequestserror|\b429\b.*(?:too\s+many|rate)|rate\s*limit)' }
    | length
  let max_delete_abort = $all_lines
    | any { |l| $l =~ '(?i)too many deletes|max-delete' }
  let error_category = if $max_delete_abort {
    "max_delete"
  } else if $async_upload_errors > 0 {
    "async_upload_202_404"
  } else if $auth_errors > 0 {
    "auth"
  } else if $rate_limit_errors > 0 {
    "rate_limit_429"
  } else if $errors > 0 {
    "other"
  } else {
    "none"
  }
  let transferred_rows = $all_lines
    | each { |l|
        let p = $l | parse --regex 'Transferred:\s+(?P<count>\d+)\s*/\s*\d+'
        if ($p | is-empty) { null } else { $p | get 0.count | into int }
      }
    | compact
  let transferred = if ($transferred_rows | is-empty) { 0 } else { $transferred_rows | last }

  {
    conflicts: $conflicts
    errors: $errors
    async_upload_errors: $async_upload_errors
    auth_errors: $auth_errors
    rate_limit_errors: $rate_limit_errors
    max_delete_abort: $max_delete_abort
    error_category: $error_category
    transferred: $transferred
  }
}

# Format a categorized Discord alert message without bare-word parentheses.
export def _ydx-format-alert [
  hostname: string     # Host emitting the alert
  status: string       # Run status string
  exit_code: int       # Process exit code
  duration_sec: float  # Elapsed seconds
  metrics: record      # Output from _ydx-extract-sync-metrics
  excerpt: string      # Trailing log excerpt
]: nothing -> string {
  let category = $metrics.error_category? | default "none"
  let async_count = $metrics.async_upload_errors? | default 0
  let hint = if ($category == "async_upload_202_404") or ($async_count > 0) {
    "Hint [rclone#8994]: Yandex returned 202 Accepted or DiskNotFoundError during async upload finalization. Exclude multi-GB ISOs/VMs or run one-off rclone copy --yandex-upload-wait 30s --retries 2."
  } else if $category == "auth" {
    "Hint [auth]: OAuth credentials rejected. Refresh token via rclone config reconnect yandex: and verify personal client_id."
  } else if $category == "rate_limit_429" {
    "Hint [429]: Yandex API rate limit hit. Check cron stagger overlap or configure a personal OAuth client_id."
  } else if $category == "max_delete" {
    "Hint [max_delete]: Safety abort triggered above 15% delete threshold. Audit logs and use ydx sync mv for folder moves."
  } else {
    ""
  }

  let header = $"ydx sync ($status) [($category)] on ($hostname) exit=($exit_code) duration=($duration_sec)s:"
  if ($hint | is-empty) {
    $"($header)\n($excerpt)"
  } else {
    $"($header)\n($hint)\n($excerpt)"
  }
}

# Return true when rclone.conf defines a non-empty personal client_id for the remote.
export def _ydx-has-custom-oauth [
  rclone_conf_text: string # Raw contents of rclone.conf
  remote: string = "yandex" # Remote name or spec such as yandex: or yandex:sub
]: nothing -> bool {
  let is_local = (not ($remote | str contains ":")) and (($remote | str starts-with "/") or ($remote | str contains "/"))
  if $is_local {
    return false
  }
  let remote_name = if ($remote | str contains ":") {
    $remote | split row ":" | first | str trim
  } else {
    $remote | str trim
  }
  if ($remote_name | is-empty) {
    return false
  }

  let target_header = $"[($remote_name)]"
  mut in_section = false
  for line in ($rclone_conf_text | lines) {
    let trimmed = $line | str trim
    if ($trimmed | is-empty) or ($trimmed | str starts-with "#") or ($trimmed | str starts-with ";") {
      continue
    }
    if ($trimmed | str starts-with "[") and ($trimmed | str ends-with "]") {
      $in_section = ($trimmed == $target_header)
      continue
    }
    if $in_section {
      let parsed = $trimmed | parse --regex '^client_id\s*=\s*(?P<val>.*)$'
      if ($parsed | is-not-empty) {
        let val = $parsed | get 0.val | str trim
        return ($val | is-not-empty)
      }
    }
  }
  false
}

# Check rclone.conf on disk for a personal OAuth client_id without exposing secret values.
def _ydx-check-custom-oauth [
  remote: string = "yandex:"
  rclone_config: string = ""
]: nothing -> bool {
  if not ($remote | str contains ":") {
    return false
  }
  let cfg_path = if ($rclone_config | is-not-empty) {
    $rclone_config | path expand
  } else {
    let res = ^rclone config file | complete
    if $res.exit_code != 0 {
      return false
    }
    let lines = $res.stdout | lines | where { |l| $l | str trim | is-not-empty }
    if ($lines | is-empty) {
      return false
    }
    $lines | last | str trim
  }
  if not ($cfg_path | path exists) {
    return false
  }
  let raw = try { open --raw $cfg_path | into string } catch { return false }
  _ydx-has-custom-oauth $raw $remote
}

# Count data entries in snapshot.tsv excluding its header line.
def _ydx-count-snapshot-entries [state_dir: string]: nothing -> int {
  let snap_file = $state_dir | path join "snapshot.tsv"
  if not ($snap_file | path exists) {
    return 0
  }
  let data_lines = try {
    open --raw $snap_file | lines | skip 1 | where { |l| $l | str trim | is-not-empty }
  } catch {
    []
  }
  $data_lines | length
}

# Count pending rename candidates saved in rename_plan.json.
def _ydx-count-pending-renames [state_dir: string]: nothing -> int {
  let plan_file = $state_dir | path join "rename_plan.json"
  if not ($plan_file | path exists) {
    return 0
  }
  try {
    let plan = open $plan_file
    $plan.candidates? | default [] | length
  } catch {
    0
  }
}

# Ensure machine-local state directory exists with mode 0700.
def _ydx-ensure-state-dir [state_dir: string]: nothing -> string {
  mkdir $state_dir
  ^chmod 700 $state_dir | complete | ignore
  $state_dir
}

# Read persisted state.json or return empty record when missing/unreadable.
def _ydx-read-state [state_dir: string]: nothing -> record {
  let state_file = $state_dir | path join "state.json"
  if not ($state_file | path exists) {
    return {}
  }
  try {
    open $state_file
  } catch {
    {}
  }
}

# Atomically persist state.json using a temp file and force rename.
def _ydx-write-state [state_dir: string, state: record]: nothing -> nothing {
  _ydx-ensure-state-dir $state_dir | ignore
  let state_file = $state_dir | path join "state.json"
  let tmp_file = $state_dir | path join $"state.json.tmp.($nu.pid)"
  $state | to json | save --force $tmp_file
  mv --force $tmp_file $state_file
}

# Append a timestamped line to the bisync log file.
def _ydx-append-log [log_file: string, message: string]: nothing -> nothing {
  let parent = $log_file | path dirname
  mkdir $parent
  let ts = date now | format date "%Y/%m/%d %H:%M:%S"
  $"($ts) NOTICE: ($message)(char nl)" | save --append $log_file
}

# Return true if the given PID is currently alive on Linux.
def _ydx-pid-alive [pid: int]: nothing -> bool {
  if $pid <= 0 {
    return false
  }
  if ($"/proc/($pid)" | path exists) {
    return true
  }
  let res = ^ps -p ($pid | into string) | complete
  $res.exit_code == 0
}

# Inspect sync.lock without creating directories or mutating lock state.
export def _ydx-check-lock [state_dir: string]: nothing -> record<active: bool, pid: int, lock_file: string> {
  let lock_file = $state_dir | path join "sync.lock"
  if ($lock_file | path exists) {
    let raw_pid = try { open --raw $lock_file | str trim } catch { "" }
    let existing_pid = try { $raw_pid | into int } catch { -1 }
    if (_ydx-pid-alive $existing_pid) {
      return { active: true, pid: $existing_pid, lock_file: $lock_file }
    }
  }
  { active: false, pid: -1, lock_file: $lock_file }
}

# Acquire PID-checked lock file, recovering stale locks from dead PIDs.
def _ydx-acquire-lock [state_dir: string]: nothing -> record {
  _ydx-ensure-state-dir $state_dir | ignore
  let lock_file = $state_dir | path join "sync.lock"
  if ($lock_file | path exists) {
    let raw_pid = try { open --raw $lock_file | str trim } catch { "" }
    let existing_pid = try { $raw_pid | into int } catch { -1 }
    if (_ydx-pid-alive $existing_pid) {
      return { acquired: false, pid: $existing_pid, lock_file: $lock_file }
    }
  }
  let tmp_lock = $state_dir | path join $"sync.lock.tmp.($nu.pid)"
  $"($nu.pid)(char nl)" | save --force $tmp_lock
  mv --force $tmp_lock $lock_file
  { acquired: true, pid: $nu.pid, lock_file: $lock_file }
}

# Release lock file only if still owned by owner_pid.
def _ydx-release-lock [lock_file: string, owner_pid: int]: nothing -> nothing {
  if not ($lock_file | path exists) {
    return
  }
  let raw_pid = try { open --raw $lock_file | str trim } catch { "" }
  if $raw_pid == ($owner_pid | into string) {
    rm --force $lock_file
  }
}

# Wait until sync.lock clears using repeating check cycles with no hard timeout abort.
export def _ydx-wait-for-lock [
  state_dir: string                   # Machine-local ydx-rclone-sync state directory
  --wait-cycle: duration = 5min       # Status check cycle duration before repeating
  --wait-poll: duration = 1sec        # Poll interval inside each cycle
  --label: string = "local ydx sync"  # Human-readable lock holder label
  --quiet                             # Suppress spinner and cycle status output
]: nothing -> record<waited: bool, waited_sec: float, cycles: int, last_pid: int> {
  if $wait_cycle <= 0sec {
    return-error $"--wait-cycle must be > 0sec \(got ($wait_cycle)\)."
  }
  if $wait_poll <= 0sec {
    return-error $"--wait-poll must be > 0sec \(got ($wait_poll)\)."
  }
  let initial = _ydx-check-lock $state_dir
  if not $initial.active {
    return { waited: false, waited_sec: 0.0, cycles: 0, last_pid: -1 }
  }
  if $initial.pid == $nu.pid {
    return-error $"Cannot wait for sync.lock held by current process PID ($initial.pid)."
  }

  let t0 = date now
  let is_tty = (not $quiet) and (is-terminal --stdout)
  let esc = "\u{1b}"
  let spin_frames = ["⠋" "⠙" "⠹" "⠸" "⠼" "⠴" "⠦" "⠧" "⠇" "⠏"]
  let spin_len = $spin_frames | length
  mut frame_i = 0
  mut cycles = 0
  mut next_cycle_at = $t0 + $wait_cycle
  mut last_pid = $initial.pid
  mut waited_sec = 0.0

  if (not $quiet) and (not $is_tty) {
    print $"Waiting for ($label) \(PID ($last_pid)\) to finish..."
  }
  if $is_tty {
    print --raw -n $"(ansi cursor_off)($esc)[?7l"
  }

  try {
    loop {
      let st = _ydx-check-lock $state_dir
      if not $st.active {
        $waited_sec = ((date now) - $t0) / 1sec | math round --precision 2
        break
      }
      if $st.pid == $nu.pid {
        return-error $"Cannot wait for sync.lock held by current process PID ($st.pid)."
      }
      $last_pid = $st.pid
      let now = date now
      if $now >= $next_cycle_at {
        $cycles = $cycles + 1
        $next_cycle_at = $now + $wait_cycle
        if (not $quiet) and (not $is_tty) {
          let el_s = (($now - $t0) / 1sec | math round --precision 1)
          print $"Cycle ($cycles) check \(($el_s)s\): ($label) \(PID ($last_pid)\) still running; continuing to wait..."
        }
      }
      if $is_tty {
        let el_s = (($now - $t0) / 1sec | math round --precision 1)
        let spin = $spin_frames | get ($frame_i mod $spin_len)
        let cyc_tag = if $cycles > 0 { $" · cycle ($cycles)" } else { "" }
        print --raw -n $"(char cr)(ansi erase_entire_line)(ansi yellow)($spin)(ansi reset) Waiting for ($label) \(PID ($last_pid)\) ($el_s)s($cyc_tag)..."
        $frame_i = $frame_i + 1
      }
      sleep $wait_poll
    }
  } finally {
    if $is_tty {
      print --raw -n $"($esc)[?7h(ansi cursor_on)(char cr)(ansi erase_entire_line)"
    }
  }
  { waited: true, waited_sec: $waited_sec, cycles: $cycles, last_pid: $last_pid }
}

# Acquire sync.lock, waiting in a race-safe retry loop unless --no-wait is set.
def _ydx-acquire-lock-waiting [
  state_dir: string
  --no-wait
  --wait-cycle: duration = 5min
  --wait-poll: duration = 1sec
  --quiet
]: nothing -> record<acquired: bool, pid: int, lock_file: string, waited: bool, waited_sec: float> {
  if $no_wait {
    let lk = _ydx-acquire-lock $state_dir
    return {
      acquired: ($lk.acquired | into bool)
      pid: ($lk.pid | into int)
      lock_file: ($lk.lock_file | into string)
      waited: false
      waited_sec: 0.0
    }
  }
  mut waited = false
  mut total_waited = 0.0
  mut final_pid = -1
  mut final_lock_file = ""
  loop {
    let lk = _ydx-acquire-lock $state_dir
    if $lk.acquired {
      $final_pid = ($lk.pid | into int)
      $final_lock_file = ($lk.lock_file | into string)
      break
    }
    let w = _ydx-wait-for-lock $state_dir --wait-cycle $wait_cycle --wait-poll $wait_poll --quiet=$quiet
    $waited = true
    $total_waited = $total_waited + $w.waited_sec
  }
  {
    acquired: true
    pid: $final_pid
    lock_file: $final_lock_file
    waited: $waited
    waited_sec: ($total_waited | math round --precision 2)
  }
}

# Compare two rclone lsjson file listings by sorted Path, exact Size, and ModTime within tolerance.
export def _ydx-compare-lsjson-entries [
  local_entries: list<record>     # Local rclone lsjson entries
  remote_entries: list<record>    # Remote rclone lsjson entries
  --mtime-tolerance: duration = 2sec # Allowed modification-time skew
]: nothing -> record<synced: bool, reason: string, local_count: int, remote_count: int> {
  let loc_count = $local_entries | length
  let rem_count = $remote_entries | length
  if $loc_count != $rem_count {
    return { synced: false, reason: "path_mismatch", local_count: $loc_count, remote_count: $rem_count }
  }
  if $loc_count == 0 {
    return { synced: true, reason: "ok", local_count: 0, remote_count: 0 }
  }
  let loc_sorted = $local_entries | sort-by { |e| $e.Path? | default "" | into string }
  let rem_sorted = $remote_entries | sort-by { |e| $e.Path? | default "" | into string }
  for idx in 0..<$loc_count {
    let le = $loc_sorted | get $idx
    let re = $rem_sorted | get $idx
    let lp = $le.Path? | default "" | into string
    let rp = $re.Path? | default "" | into string
    if $lp != $rp {
      return { synced: false, reason: "path_mismatch", local_count: $loc_count, remote_count: $rem_count }
    }
    let ls = $le.Size? | default (-1) | into int
    let rs = $re.Size? | default (-2) | into int
    if $ls != $rs {
      return { synced: false, reason: "size_mismatch", local_count: $loc_count, remote_count: $rem_count }
    }
    let l_dt = try { ($le.ModTime? | default "" | into string) | into datetime } catch { null }
    let r_dt = try { ($re.ModTime? | default "" | into string) | into datetime } catch { null }
    if ($l_dt == null) or ($r_dt == null) {
      return { synced: false, reason: "invalid_mtime", local_count: $loc_count, remote_count: $rem_count }
    }
    let diff = $l_dt - $r_dt
    let abs_diff = if $diff < 0sec { 0sec - $diff } else { $diff }
    if $abs_diff > $mtime_tolerance {
      return { synced: false, reason: "mtime_mismatch", local_count: $loc_count, remote_count: $rem_count }
    }
  }
  { synced: true, reason: "ok", local_count: $loc_count, remote_count: $rem_count }
}

# Verify live local-vs-remote folder parity via rclone lsjson using scoped filters (fails open into syncing).
export def _ydx-verify-folder-synced [
  local_dir: string               # Local folder path
  remote_dst: string              # Remote folder spec
  filters_file: string            # Scoped rclone filter file path
  --mtime-tolerance: duration = 2sec # Allowed modification-time skew
]: nothing -> record<synced: bool, reason: string, local_count: int, remote_count: int> {
  if not ($local_dir | path exists) {
    return { synced: false, reason: "local_missing", local_count: 0, remote_count: 0 }
  }
  let loc_res = ^rclone lsjson -R --files-only --no-mimetype --skip-links --filter-from $filters_file $local_dir | complete
  if $loc_res.exit_code != 0 {
    return { synced: false, reason: "local_lsjson_error", local_count: 0, remote_count: 0 }
  }
  let rem_res = ^rclone lsjson -R --files-only --no-mimetype --skip-links --filter-from $filters_file $remote_dst | complete
  if $rem_res.exit_code != 0 {
    return { synced: false, reason: "remote_lsjson_error", local_count: 0, remote_count: 0 }
  }
  let loc_entries = try { $loc_res.stdout | from json } catch { null }
  let rem_entries = try { $rem_res.stdout | from json } catch { null }
  if ($loc_entries == null) or ($rem_entries == null) {
    return { synced: false, reason: "parse_error", local_count: 0, remote_count: 0 }
  }
  let loc_desc = $loc_entries | describe
  let rem_desc = $rem_entries | describe
  if (not ($loc_desc =~ '^(list|table)')) or (not ($rem_desc =~ '^(list|table)')) {
    return { synced: false, reason: "parse_error", local_count: 0, remote_count: 0 }
  }
  _ydx-compare-lsjson-entries $loc_entries $rem_entries --mtime-tolerance $mtime_tolerance
}

# Return true when the native yandex-disk daemon process is running.
def _ydx-daemon-running []: nothing -> bool {
  let res = ^pgrep -x yandex-disk | complete
  $res.exit_code == 0
}

# Return byte size of log_file (0 if missing).
def _ydx-log-byte-size [log_file: string]: nothing -> int {
  if not ($log_file | path exists) {
    return 0
  }
  try {
    ls $log_file | get 0.size | into int
  } catch {
    0
  }
}

# Read log bytes appended since start_offset, handling rotation safely.
def _ydx-read-log-slice [log_file: string, start_offset: int]: nothing -> string {
  if not ($log_file | path exists) {
    return ""
  }
  let cur_size = _ydx-log-byte-size $log_file
  if $cur_size == $start_offset {
    return ""
  }
  let raw = open --raw $log_file | into binary
  let slice = if $cur_size < $start_offset {
    $raw
  } else {
    $raw | bytes at $start_offset..
  }
  try {
    $slice | decode utf-8
  } catch {
    ""
  }
}

# Dispatch a Discord alert without throwing on webhook failure.
def _ydx-send-alert [message: string]: nothing -> nothing {
  try {
    to-discord $message --channel "gemini_cli_cron" -p | ignore
  } catch { }
}

# Build remote sentinel path for either rclone remotes (yandex:) or local directories.
def _ydx-remote-sentinel-path [remote: string]: nothing -> string {
  if ($remote | str contains ":") {
    if ($remote | str ends-with ":") or ($remote | str ends-with "/") {
      $"($remote)($YDX_SENTINEL_FILE)"
    } else {
      $"($remote)/($YDX_SENTINEL_FILE)"
    }
  } else {
    $remote | path join $YDX_SENTINEL_FILE
  }
}

# Check or idempotently create/mirror RCLONE_TEST sentinel across local and remote roots.
def _ydx-ensure-sentinel [
  local_dir: string
  remote: string
  --dry-run
]: nothing -> record {
  let local_sentinel = $local_dir | path join $YDX_SENTINEL_FILE
  let remote_sentinel = _ydx-remote-sentinel-path $remote
  let local_exists = $local_sentinel | path exists

  let remote_exists = if ($remote | str contains ":") {
    let check = ^rclone lsf --include $"/($YDX_SENTINEL_FILE)" --max-depth 1 $remote | complete
    ($check.exit_code == 0) and (($check.stdout | str trim) | is-not-empty)
  } else {
    $remote_sentinel | path exists
  }

  if $dry_run {
    return {
      local_exists: $local_exists
      remote_exists: $remote_exists
      both_ready: ($local_exists and $remote_exists)
    }
  }

  if (not $local_exists) and (not $remote_exists) {
    mkdir $local_dir
    "yandex-rclone-sync sentinel\n" | save --force $local_sentinel
    let copy_res = ^rclone copyto $local_sentinel $remote_sentinel | complete
    if $copy_res.exit_code != 0 {
      let err_text = $copy_res.stderr | str trim
      return-error $"Failed to upload ($YDX_SENTINEL_FILE) to ($remote_sentinel): ($err_text)"
    }
  } else if $local_exists and (not $remote_exists) {
    let copy_res = ^rclone copyto $local_sentinel $remote_sentinel | complete
    if $copy_res.exit_code != 0 {
      let err_text = $copy_res.stderr | str trim
      return-error $"Failed to copy ($YDX_SENTINEL_FILE) to ($remote_sentinel): ($err_text)"
    }
  } else if (not $local_exists) and $remote_exists {
    mkdir $local_dir
    let copy_res = ^rclone copyto $remote_sentinel $local_sentinel | complete
    if $copy_res.exit_code != 0 {
      let err_text = $copy_res.stderr | str trim
      return-error $"Failed to download ($YDX_SENTINEL_FILE) from ($remote_sentinel): ($err_text)"
    }
  }

  { local_exists: true, remote_exists: true, both_ready: true }
}

# Check whether the managed crontab block is currently installed.
def _ydx-cron-installed []: nothing -> bool {
  let res = ^crontab -l | complete
  if $res.exit_code != 0 {
    return false
  }
  $res.stdout | str contains $YDX_CRON_BEGIN
}

# Core runner shared by ydx sync and ydx sync init.
def _ydx-run-sync [
  --dry-run
  --cron
  --force
  --resync
  --resync-mode: string = "newer"
  --local-dir: string = ""
  --remote: string = "yandex:"
  --config-path: string = ""
  --state-dir: string = ""
]: nothing -> any {
  let eff_local = if ($local_dir | is-empty) { _ydx-default-local-dir } else { $local_dir | path expand }
  let eff_config = if ($config_path | is-empty) { _ydx-default-config-path } else { $config_path | path expand }
  let eff_state = if ($state_dir | is-empty) { _ydx-default-state-dir } else { $state_dir | path expand }
  _ydx-ensure-state-dir $eff_state | ignore

  let log_file = $eff_state | path join "rclone-bisync.log"
  let filters_file = $eff_state | path join "filters.txt"
  let workdir = $eff_state | path join "bisync-workdir"
  let hostname = try { sys host | get hostname } catch { "unknown" }
  let prev_state = _ydx-read-state $eff_state
  let stored_hash = $prev_state.filters_sha256? | default ""
  let now_iso = date now | format date "%Y-%m-%dT%H:%M:%S%:z"

  if (not $force) and (_ydx-daemon-running) {
    let blocked_state = {
      status: "blocked_daemon"
      last_run: $now_iso
      duration_sec: 0.0
      exit_code: 1
      dry_run: $dry_run
      resync: $resync
      hostname: $hostname
      local_dir: $eff_local
      remote: $remote
      filters_sha256: $stored_hash
      conflicts: 0
      errors: 1
      async_upload_errors: 0
      error_category: "none"
      max_delete_abort: false
      transferred: 0
      daemon_active: true
    }
    _ydx-write-state $eff_state $blocked_state
    _ydx-append-log $log_file "blocked_daemon: native yandex-disk daemon is running"
    if $cron {
      _ydx-send-alert $"ydx sync blocked_daemon on ($hostname): native yandex-disk daemon is running. Run ydx sync disable-daemon."
    }
    return-error "Native yandex-disk daemon is active. Run 'ydx sync disable-daemon' or pass --force."
  }

  let lock = _ydx-acquire-lock $eff_state
  if not $lock.acquired {
    _ydx-append-log $log_file $"already running with active PID ($lock.pid); skipping overlap"
    let skipped = {
      status: "skipped_locked"
      pid: $lock.pid
      conflicts: 0
      errors: 0
      transferred: 0
    }
    if $cron {
      return
    }
    return $skipped
  }

  try {
    let exclude_dirs = _ydx-parse-exclude-dirs $eff_config
    let filters_content = _ydx-build-filters-content $exclude_dirs
    let current_hash = _ydx-filter-hash $filters_content

    if (not $resync) and (_ydx-detect-filter-drift $stored_hash $current_hash) {
      let drift_state = {
        status: "blocked_filter_drift"
        last_run: $now_iso
        duration_sec: 0.0
        exit_code: 1
        dry_run: $dry_run
        resync: $resync
        hostname: $hostname
        local_dir: $eff_local
        remote: $remote
        filters_sha256: $stored_hash
        conflicts: 0
        errors: 1
        async_upload_errors: 0
        error_category: "none"
        max_delete_abort: false
        transferred: 0
        daemon_active: (_ydx-daemon-running)
      }
      _ydx-write-state $eff_state $drift_state
      _ydx-append-log $log_file "blocked_filter_drift: filters hash changed since last baseline"
      if $cron {
        _ydx-send-alert $"ydx sync blocked_filter_drift on ($hostname): filters changed. Run ydx sync init."
      }
      return-error 'Filter configuration changed since last synced baseline. Run "ydx sync init" to re-baseline safely.'
    }

    $filters_content | save --force $filters_file
    mkdir $workdir

    mut skip_access = false
    if $resync {
      let sent = if $dry_run {
        _ydx-ensure-sentinel $eff_local $remote --dry-run
      } else {
        _ydx-ensure-sentinel $eff_local $remote
      }
      if $dry_run and (not $sent.both_ready) {
        $skip_access = true
        _ydx-append-log $log_file $"dry-run preview skipping --check-access because ($YDX_SENTINEL_FILE) is not yet present on both sides"
      }
    }

    let start_ts = date now
    let start_offset = _ydx-log-byte-size $log_file

    let args = _ydx-build-bisync-args $eff_local $remote $filters_file $log_file --workdir $workdir --resync-mode $resync_mode --dry-run=$dry_run --force=$force --resync=$resync --skip-check-access=$skip_access
    let rc = ^rclone ...$args | complete
    let duration_sec = ((date now) - $start_ts) / 1sec | math round --precision 2

    let log_slice = _ydx-read-log-slice $log_file $start_offset
    let metrics = _ydx-extract-sync-metrics $log_slice
    let daemon_now = _ydx-daemon-running

    let status = if ($rc.exit_code != 0) and $metrics.max_delete_abort {
      "aborted_max_delete"
    } else if $rc.exit_code != 0 {
      "error"
    } else if $metrics.conflicts > 0 {
      "warning_conflicts"
    } else {
      "ok"
    }

    let next_hash = if ($rc.exit_code == 0) and (not $dry_run) {
      $current_hash
    } else {
      $stored_hash
    }

    if ($rc.exit_code == 0) and (not $dry_run) {
      let snapshot_file = $eff_state | path join "snapshot.tsv"
      if $resync {
        try {
          _ydx-capture-full-snapshot $remote $filters_file $snapshot_file | ignore
        } catch { |e|
          _ydx-append-log $log_file $"snapshot capture warning: ($e.msg)"
        }
      } else if ($snapshot_file | path exists) {
        try {
          _ydx-update-snapshot-incremental $eff_local $workdir $snapshot_file | ignore
        } catch { |e|
          _ydx-append-log $log_file $"snapshot incremental update warning: ($e.msg)"
        }
      }
      if ($remote | str contains ":") {
        try {
          let fresh_q = _ydx-fetch-quota $remote
          if ($fresh_q.total_bytes? | default 0) > 0 {
            _ydx-write-quota-cache $eff_state $fresh_q
          }
        } catch { |e|
          _ydx-append-log $log_file $"quota cache refresh warning: ($e.msg)"
        }
      }
    }

    let new_state = {
      status: $status
      last_run: $now_iso
      duration_sec: $duration_sec
      exit_code: $rc.exit_code
      dry_run: $dry_run
      resync: $resync
      hostname: $hostname
      local_dir: $eff_local
      remote: $remote
      filters_sha256: $next_hash
      conflicts: $metrics.conflicts
      errors: $metrics.errors
      async_upload_errors: $metrics.async_upload_errors
      error_category: $metrics.error_category
      max_delete_abort: $metrics.max_delete_abort
      transferred: $metrics.transferred
      daemon_active: $daemon_now
    }
    _ydx-write-state $eff_state $new_state

    if $rc.exit_code != 0 {
      let raw_tail = if ($log_slice | str trim | is-not-empty) {
        $log_slice
      } else {
        $rc.stderr
      }
      let excerpt = $raw_tail | lines | last 12 | str join (char nl)
      if $cron {
        let alert_msg = _ydx-format-alert $hostname $status $rc.exit_code $duration_sec $metrics $excerpt
        _ydx-send-alert $alert_msg
      }
      return-error $"ydx sync failed with status '($status)' exit=($rc.exit_code):\n($excerpt)"
    }

    if ($metrics.conflicts > 0) and $cron {
      let excerpt = $log_slice | lines | where { |l| _ydx-is-conflict-log-line $l } | last 8 | str join (char nl)
      _ydx-send-alert $"ydx sync warning_conflicts on ($hostname): ($metrics.conflicts) conflict entries detected:\n($excerpt)"
    }

    if ($metrics.async_upload_errors > 0) and $cron {
      let excerpt = $log_slice | lines | where { |l| $l =~ '(?i)(disknotfounderror|202\s+accepted)' } | last 6 | str join (char nl)
      let warn_msg = _ydx-format-alert $hostname "warning_async_upload" 0 $duration_sec $metrics $excerpt
      _ydx-send-alert $warn_msg
    }

    if $cron {
      return
    }
    $new_state
  } finally {
    _ydx-release-lock $lock.lock_file $lock.pid
  }
}

# Generate deterministic rclone filters from native yandex-disk config.cfg.
export def "ydx sync filters" [
  --config-path: string = "" # Override path to yandex-disk config.cfg
  --output: string = ""      # Override destination filters.txt path
  --print                    # Print generated filters text to stdout
]: nothing -> any {
  let eff_config = if ($config_path | is-empty) { _ydx-default-config-path } else { $config_path | path expand }
  let dirs = _ydx-parse-exclude-dirs $eff_config
  let content = _ydx-build-filters-content $dirs
  let digest = _ydx-filter-hash $content

  if $print {
    return $content
  }

  let eff_out = if ($output | is-empty) {
    let st = _ydx-ensure-state-dir (_ydx-default-state-dir)
    $st | path join "filters.txt"
  } else {
    $output | path expand
  }
  mkdir ($eff_out | path dirname)
  $content | save --force $eff_out
  {
    output: $eff_out
    rules: ($content | lines | length)
    sha256: $digest
  }
}

# Stop the native yandex-disk daemon, disable its user service, and disable autostart entries.
export def "ydx sync disable-daemon" [
  --dry-run (-n)          # Preview changes without modifying files or services
  --state-dir: string = "" # Override machine-local state directory
]: nothing -> record {
  let eff_state = if ($state_dir | is-empty) { _ydx-default-state-dir } else { $state_dir | path expand }
  let backup_dir = $eff_state | path join "disabled-autostart"
  let autostart_dir = $env.HOME | path join ".config" "autostart"
  let service_file = $env.HOME | path join ".config" "systemd" "user" "yandex-disk.service"
  let hypr_targets = [
    { path: ($env.HOME | path join ".config" "hypr" "UserConfigs" "Startup_Apps.conf"), mode: "conf" }
    { path: ($env.HOME | path join ".config" "hypr" "autostart.lua"), mode: "lua" }
  ]

  mut daemon_stopped = false
  if (_ydx-daemon-running) {
    if not $dry_run {
      let stop_res = ^yandex-disk stop | complete
      $daemon_stopped = ($stop_res.exit_code == 0)
    } else {
      $daemon_stopped = true
    }
  }

  mut systemd_disabled = false
  if ($service_file | path exists) {
    if not $dry_run {
      let sys_res = ^systemctl --user disable --now yandex-disk.service | complete
      $systemd_disabled = ($sys_res.exit_code == 0)
    } else {
      $systemd_disabled = true
    }
  }

  mut autostart_disabled = []
  if ($autostart_dir | path exists) {
    let entries = glob ($autostart_dir | path join "*.desktop")
    for entry in $entries {
      let body = open --raw $entry | into string
      if (_ydx-is-desktop-yandex-disk $body) {
        let fname = $entry | path basename
        $autostart_disabled = $autostart_disabled | append $fname
        if not $dry_run {
          _ydx-ensure-state-dir $eff_state | ignore
          mkdir $backup_dir
          cp --force $entry ($backup_dir | path join $fname)
          rm --force $entry
        }
      }
    }
  }

  if (not $dry_run) and (not ($autostart_disabled | is-empty)) {
    ^systemctl --user daemon-reload | complete | ignore
  }

  mut hypr_updated = []
  for target in $hypr_targets {
    if ($target.path | path exists) {
      let raw = open --raw $target.path | into string
      let patched = _ydx-comment-hypr-yandex-lines $raw --mode $target.mode
      if $patched.changed > 0 {
        $hypr_updated = $hypr_updated | append $target.path
        if not $dry_run {
          $patched.content | save --force $target.path
        }
      }
    }
  }

  {
    dry_run: $dry_run
    daemon_stopped: $daemon_stopped
    systemd_disabled: $systemd_disabled
    autostart_disabled: $autostart_disabled
    hypr_updated: $hypr_updated
  }
}

# Align local mtimes to match remote for byte-identical files (size + free remote MD5).
export def "ydx sync align-mtimes" [
  --dry-run (-n)             # Count alignments without modifying local mtimes
  --local-dir: string = ""   # Override local sync root directory
  --remote: string = "yandex:" # Override remote target
  --config-path: string = "" # Override yandex-disk config.cfg path
  --state-dir: string = ""   # Override machine-local state directory
]: nothing -> record {
  let eff_local = if ($local_dir | is-empty) { _ydx-default-local-dir } else { $local_dir | path expand }
  let eff_config = if ($config_path | is-empty) { _ydx-default-config-path } else { $config_path | path expand }
  let eff_state = if ($state_dir | is-empty) { _ydx-default-state-dir } else { $state_dir | path expand }
  _ydx-ensure-state-dir $eff_state | ignore

  let filters_file = $eff_state | path join "filters.txt"
  let exclude_dirs = _ydx-parse-exclude-dirs $eff_config
  let filters_content = _ydx-build-filters-content $exclude_dirs
  $filters_content | save --force $filters_file

  let tmp_dir = mktemp -d
  try {
    let csv_path = $tmp_dir | path join "remote_listing.csv"
    let lsf_res = ^rclone lsf -R --csv --files-only --format sthp --time-format unix --filter-from $filters_file --checkers 16 --tpslimit 10 --tpslimit-burst 20 $remote | complete
    if $lsf_res.exit_code != 0 {
      let err_text = $lsf_res.stderr | str trim
      return-error $"rclone lsf failed with exit=($lsf_res.exit_code): ($err_text)"
    }
    $lsf_res.stdout | save --force $csv_path

    let py_script = r#'
import csv, hashlib, json, os, sys

csv_path, local_dir, dry_flag = sys.argv[1], sys.argv[2], sys.argv[3] == "true"
local_root = os.path.realpath(local_dir)
counts = {
    "dry_run": dry_flag,
    "scanned": 0,
    "already_synced": 0,
    "aligned": 0,
    "md5_mismatch": 0,
    "size_mismatch": 0,
    "missing_local": 0,
    "errors": 0,
}

with open(csv_path, "r", encoding="utf-8", newline="") as fh:
    reader = csv.reader(fh)
    for row in reader:
        if len(row) != 4:
            counts["errors"] += 1
            continue
        size_s, mtime_s, remote_md5, rel_path = row
        counts["scanned"] += 1
        try:
            remote_size = int(size_s)
            remote_ts = int(float(mtime_s))
        except ValueError:
            counts["errors"] += 1
            continue
        remote_md5 = remote_md5.strip().lower()
        if not remote_md5 or rel_path.startswith("/") or ".." in rel_path.split("/"):
            counts["errors"] += 1
            continue
        full_path = os.path.join(local_root, rel_path)
        if not os.path.exists(full_path) or os.path.islink(full_path) or not os.path.isfile(full_path):
            counts["missing_local"] += 1
            continue
        try:
            st = os.stat(full_path, follow_symlinks=False)
            if st.st_size != remote_size:
                counts["size_mismatch"] += 1
                continue
            if abs(int(st.st_mtime) - remote_ts) <= 1:
                counts["already_synced"] += 1
                continue
            h = hashlib.md5()
            with open(full_path, "rb") as lf:
                while True:
                    chunk = lf.read(65536)
                    if not chunk:
                        break
                    h.update(chunk)
            local_md5 = h.hexdigest().lower()
            if local_md5 == remote_md5:
                if not dry_flag:
                    os.utime(full_path, (remote_ts, remote_ts))
                counts["aligned"] += 1
            else:
                counts["md5_mismatch"] += 1
        except OSError:
            counts["errors"] += 1

print(json.dumps(counts))
'#
    let dry_str = if $dry_run { "true" } else { "false" }
    let py_res = ^python3 -c $py_script $csv_path $eff_local $dry_str | complete
    if $py_res.exit_code != 0 {
      let err_text = $py_res.stderr | str trim
      return-error $"align-mtimes verifier failed: ($err_text)"
    }
    $py_res.stdout | from json
  } finally {
    rm -rf $tmp_dir
  }
}

# Normalize a path relative to local_dir and reject traversal or sentinel targets.
export def _ydx-normalize-rel-path [
  raw_path: string         # Relative or absolute path under sync root
  local_dir: string = ""   # Optional sync root directory to strip if prefixed
]: nothing -> string {
  mut rel = $raw_path | str trim
  if $rel == "~" {
    $rel = $env.HOME
  } else if ($rel | str starts-with "~/") {
    $rel = ($env.HOME | path join ($rel | str substring 2..))
  }
  if ($local_dir | is-not-empty) {
    let root = $local_dir | path expand | str trim --right --char "/"
    if $rel == $root {
      return-error "Path cannot be the sync root directory itself."
    }
    if ($rel | str starts-with $"($root)/") {
      $rel = $rel | str substring (($root | str length) + 1)..
    }
  }
  $rel = $rel | str trim --char "/"
  if ($rel | is-empty) {
    return-error $"Invalid empty sync path: '($raw_path)'."
  }
  let segments = $rel | split row "/"
  for seg in $segments {
    if ($seg == "..") or ($seg == ".") or ($seg | is-empty) {
      return-error $"Unsafe or invalid relative sync path: '($raw_path)'."
    }
  }
  if $rel == $YDX_SENTINEL_FILE {
    return-error $"Refusing to move sentinel file '($YDX_SENTINEL_FILE)'."
  }
  $rel
}

# Return true if a relative sync path is excluded by generated rclone filters rules.
export def _ydx-is-path-excluded [
  rel_path: string        # Normalized relative path under sync root
  filters_content: string # Generated rclone filters file content
]: nothing -> bool {
  let clean = $rel_path | str trim --char "/"
  let segments = $clean | split row "/"

  for raw_line in ($filters_content | lines) {
    let line = $raw_line | str trim
    if ($line | is-empty) or ($line | str starts-with "#") {
      continue
    }
    if ($line | str starts-with "+ ") {
      let pat = $line | str substring 2.. | str trim
      if ($pat == $"/($clean)") {
        return false
      }
      continue
    }
    if ($line | str starts-with "- ") {
      let pat = $line | str substring 2.. | str trim
      if ($pat | str starts-with "/") {
        let body = $pat | str substring 1..
        if ($body | str ends-with "/**") {
          let prefix = $body | str substring 0..(-4)
          if ($clean == $prefix) or ($clean | str starts-with $"($prefix)/") {
            return true
          }
        } else if $clean == $body {
          return true
        }
      } else {
        let name = if ($pat | str ends-with "/**") {
          $pat | str substring 0..(-4)
        } else {
          $pat
        }
        if ($name in $segments) {
          return true
        }
      }
    }
  }
  false
}

# Join a remote spec (e.g. yandex: or /local/dir) with a relative sync path.
export def _ydx-remote-join [
  remote: string   # Remote spec or local directory path
  rel_path: string # Normalized relative path
]: nothing -> string {
  if ($remote | str contains ":") {
    if ($remote | str ends-with ":") or ($remote | str ends-with "/") {
      $"($remote)($rel_path)"
    } else {
      $"($remote)/($rel_path)"
    }
  } else {
    $remote | path join $rel_path
  }
}

# Stat a single remote path via rclone lsjson --stat (exit 3 means missing).
def _ydx-remote-stat [remote_target: string]: nothing -> record {
  let res = ^rclone lsjson --stat $remote_target | complete
  if $res.exit_code == 0 {
    let parsed = try { $res.stdout | from json } catch {
      return-error $"Failed to parse rclone lsjson --stat output for ($remote_target)."
    }
    return {
      exists: true
      is_dir: ($parsed.IsDir? | default false)
      size: ($parsed.Size? | default 0)
    }
  }
  if $res.exit_code == 3 {
    return { exists: false, is_dir: false, size: 0 }
  }
  let err_text = $res.stderr | str trim
  return-error $"rclone lsjson --stat failed for ($remote_target) with exit=($res.exit_code): ($err_text)"
}

# Atomically rewrite matching paths in bisync listing v1 files (*.path1.lst / *.path2.lst).
export def _ydx-reconcile-bisync-listings [
  workdir: string          # Directory holding bisync *.path[12].lst files
  rewrites: list<record>   # Records with old_path, new_path, and kind (file|dir)
]: nothing -> record {
  if (not ($workdir | path exists)) or ($rewrites | is-empty) {
    return { reconciled: false, reason: "no_workdir", files_updated: 0, entries_rewritten: 0 }
  }

  let py_script = r#'
import glob, json, os, re, sys

workdir, rewrites_json, pid_str = sys.argv[1], sys.argv[2], sys.argv[3]
rewrites = json.loads(rewrites_json)
listing_files = sorted(glob.glob(os.path.join(workdir, "*.path1.lst")) + glob.glob(os.path.join(workdir, "*.path2.lst")))
if not listing_files:
    print(json.dumps({"reconciled": False, "reason": "no_listings", "files_updated": 0, "entries_rewritten": 0}))
    sys.exit(0)

# Validate every listing header before mutating any file
raw_contents = {}
for lst in listing_files:
    with open(lst, "r", encoding="utf-8") as fh:
        lines = fh.read().splitlines()
    if not lines or not lines[0].startswith("# bisync listing v1"):
        print(json.dumps({"reconciled": False, "reason": "unsupported_listing_version", "files_updated": 0, "entries_rewritten": 0}))
        sys.exit(0)
    raw_contents[lst] = lines

line_re = re.compile(r'^(.*? )(".*")$')
files_updated = 0
entries_rewritten = 0

for lst, lines in raw_contents.items():
    header = lines[0]
    entries = []
    changed = 0
    for line in lines[1:]:
        if not line:
            continue
        m = line_re.match(line)
        if not m:
            entries.append(("", line))
            continue
        prefix, qpath = m.group(1), m.group(2)
        rel = json.loads(qpath)
        new_rel = rel
        for rw in rewrites:
            old_p = rw["old_path"].strip("/")
            new_p = rw["new_path"].strip("/")
            kind = rw.get("kind", "file")
            if kind == "dir":
                if rel == old_p:
                    new_rel = new_p
                    break
                elif rel.startswith(old_p + "/"):
                    new_rel = new_p + rel[len(old_p):]
                    break
            else:
                if rel == old_p:
                    new_rel = new_p
                    break
        if new_rel != rel:
            changed += 1
        encoded = json.dumps(new_rel, ensure_ascii=False)
        entries.append((new_rel, prefix + encoded))
    entries.sort(key=lambda item: item[0])
    tmp_path = f"{lst}.tmp.{pid_str}"
    with open(tmp_path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(header + "\n")
        if entries:
            fh.write("\n".join(item[1] for item in entries) + "\n")
    os.replace(tmp_path, lst)
    files_updated += 1
    entries_rewritten += changed

print(json.dumps({
    "reconciled": True,
    "reason": "ok",
    "files_updated": files_updated,
    "entries_rewritten": entries_rewritten,
}))
'#
  let rewrites_json = $rewrites | to json --raw
  let res = ^python3 -c $py_script $workdir $rewrites_json ($nu.pid | into string) | complete
  if $res.exit_code != 0 {
    let err_text = $res.stderr | str trim
    return-error $"Bisync listing reconciliation failed: ($err_text)"
  }
  $res.stdout | from json
}

# Atomically rewrite matching paths in snapshot.tsv when present.
export def _ydx-rewrite-snapshot [
  snapshot_file: string  # Path to snapshot.tsv
  rewrites: list<record> # Records with old_path, new_path, and kind (file|dir)
]: nothing -> int {
  if (not ($snapshot_file | path exists)) or ($rewrites | is-empty) {
    return 0
  }

  let py_script = r#'
import json, os, sys

snap_path, rewrites_json, pid_str = sys.argv[1], sys.argv[2], sys.argv[3]
rewrites = json.loads(rewrites_json)
with open(snap_path, "r", encoding="utf-8") as fh:
    lines = fh.read().splitlines()
if not lines:
    print("0")
    sys.exit(0)
header = lines[0]
rows = []
changed = 0
for line in lines[1:]:
    if not line:
        continue
    parts = line.split("\t")
    if len(parts) != 4:
        continue
    rel, sz, md5, mt = parts
    new_rel = rel
    for rw in rewrites:
        old_p = rw["old_path"].strip("/")
        new_p = rw["new_path"].strip("/")
        kind = rw.get("kind", "file")
        if kind == "dir":
            if rel == old_p:
                new_rel = new_p
                break
            elif rel.startswith(old_p + "/"):
                new_rel = new_p + rel[len(old_p):]
                break
        else:
            if rel == old_p:
                new_rel = new_p
                break
    if new_rel != rel:
        changed += 1
    rows.append((new_rel, f"{new_rel}\t{sz}\t{md5}\t{mt}"))
rows.sort(key=lambda item: item[0])
tmp_path = f"{snap_path}.tmp.{pid_str}"
with open(tmp_path, "w", encoding="utf-8", newline="\n") as fh:
    fh.write(header + "\n")
    if rows:
        fh.write("\n".join(item[1] for item in rows) + "\n")
os.replace(tmp_path, snap_path)
print(str(changed))
'#
  let rewrites_json = $rewrites | to json --raw
  let res = ^python3 -c $py_script $snapshot_file $rewrites_json ($nu.pid | into string) | complete
  if $res.exit_code != 0 {
    return 0
  }
  $res.stdout | str trim | into int
}

# Atomically move/rename a file or directory on both remote and local, then reconcile bisync listings.
export def "ydx sync mv" [
  old_path: string             # Existing source path relative to sync root (or inside local_dir)
  new_path: string             # Non-existent destination path relative to sync root
  --dry-run (-n)               # Preview planned remote and local move without mutating either side
  --force (-f)                 # Bypass native yandex-disk daemon guard
  --local-dir: string = ""     # Override local sync root directory
  --remote: string = "yandex:" # Override remote target
  --config-path: string = ""   # Override yandex-disk config.cfg path
  --state-dir: string = ""     # Override machine-local state directory
]: nothing -> record {
  let eff_local = if ($local_dir | is-empty) { _ydx-default-local-dir } else { $local_dir | path expand }
  let eff_config = if ($config_path | is-empty) { _ydx-default-config-path } else { $config_path | path expand }
  let eff_state = if ($state_dir | is-empty) { _ydx-default-state-dir } else { $state_dir | path expand }
  _ydx-ensure-state-dir $eff_state | ignore

  let log_file = $eff_state | path join "rclone-bisync.log"
  let workdir = $eff_state | path join "bisync-workdir"
  let snapshot_file = $eff_state | path join "snapshot.tsv"

  if (not $force) and (_ydx-daemon-running) {
    return-error "Native yandex-disk daemon is active. Run 'ydx sync disable-daemon' or pass --force."
  }

  let lock = _ydx-acquire-lock $eff_state
  if not $lock.acquired {
    return-error $"ydx sync is already running with active PID ($lock.pid); retry after it finishes."
  }

  try {
    let old_rel = _ydx-normalize-rel-path $old_path $eff_local
    let new_rel = _ydx-normalize-rel-path $new_path $eff_local
    if $old_rel == $new_rel {
      return-error $"Source and destination are identical: '($old_rel)'."
    }
    if ($new_rel | str starts-with $"($old_rel)/") {
      return-error $"Cannot move directory '($old_rel)' into itself \('($new_rel)'\)."
    }

    let exclude_dirs = _ydx-parse-exclude-dirs $eff_config
    let filters_content = _ydx-build-filters-content $exclude_dirs
    if (_ydx-is-path-excluded $old_rel $filters_content) {
      return-error $"Source path '($old_rel)' is excluded by filters.txt."
    }
    if (_ydx-is-path-excluded $new_rel $filters_content) {
      return-error $"Destination path '($new_rel)' is excluded by filters.txt."
    }

    let local_old = $eff_local | path join $old_rel
    let local_new = $eff_local | path join $new_rel
    let remote_old = _ydx-remote-join $remote $old_rel
    let remote_new = _ydx-remote-join $remote $new_rel

    if not ($local_old | path exists) {
      return-error $"Local source path does not exist: '($local_old)'."
    }
    if ($local_new | path exists) {
      return-error $"Local destination path already exists: '($local_new)'."
    }

    let local_is_dir = ($local_old | path type) == "dir"
    let kind = if $local_is_dir { "dir" } else { "file" }

    let rem_old_st = _ydx-remote-stat $remote_old
    if not $rem_old_st.exists {
      return-error $"Remote source path does not exist: '($remote_old)'."
    }
    if $rem_old_st.is_dir != $local_is_dir {
      return-error $"Type mismatch between local \('($kind)'\) and remote for '($old_rel)'."
    }
    let rem_new_st = _ydx-remote-stat $remote_new
    if $rem_new_st.exists {
      return-error $"Remote destination path already exists: '($remote_new)'."
    }

    if $dry_run {
      return {
        dry_run: true
        old_path: $old_rel
        new_path: $new_rel
        kind: $kind
        remote_old: $remote_old
        remote_new: $remote_new
        local_old: $local_old
        local_new: $local_new
        reconciled: false
      }
    }

    # Execute server-side remote move first (zero bandwidth on Yandex Disk)
    let rem_mv = ^rclone moveto $remote_old $remote_new | complete
    if $rem_mv.exit_code != 0 {
      let err_text = $rem_mv.stderr | str trim
      return-error $"Remote rclone moveto failed for '($old_rel)' -> '($new_rel)': ($err_text)"
    }

    let local_parent = $local_new | path dirname
    let loc_mv = try {
      if not ($local_parent | path exists) {
        mkdir $local_parent
      }
      ^mv -n -- $local_old $local_new | complete
    } catch { |e|
      { exit_code: 1, stdout: "", stderr: ($e.msg | into string) }
    }
    if $loc_mv.exit_code != 0 {
      let loc_err = $loc_mv.stderr | str trim
      let rb = ^rclone moveto $remote_new $remote_old | complete
      if $rb.exit_code == 0 {
        _ydx-append-log $log_file $"ydx sync mv local move failed \('($old_rel)' -> '($new_rel)'\); remote move rolled back"
        return-error $"Local mv failed \('($loc_err)'\); remote move rolled back to '($remote_old)'."
      } else {
        let rb_err = $rb.stderr | str trim
        _ydx-append-log $log_file $"ydx sync mv CRITICAL: local move and remote rollback both failed for '($old_rel)' -> '($new_rel)'"
        return-error $"CRITICAL: local mv failed \('($loc_err)'\) AND remote rollback failed \('($rb_err)'\)."
      }
    }

    let rewrites = [{ old_path: $old_rel, new_path: $new_rel, kind: $kind }]
    let rec = _ydx-reconcile-bisync-listings $workdir $rewrites
    let snap_rewritten = _ydx-rewrite-snapshot $snapshot_file $rewrites
    _ydx-append-log $log_file $"ydx sync mv [($kind)] '($old_rel)' -> '($new_rel)' reconciled=($rec.reconciled) reason=($rec.reason)"

    {
      dry_run: false
      old_path: $old_rel
      new_path: $new_rel
      kind: $kind
      reconciled: $rec.reconciled
      listing_reason: $rec.reason
      files_updated: $rec.files_updated
      entries_rewritten: $rec.entries_rewritten
      snapshot_rewritten: $snap_rewritten
    }
  } finally {
    _ydx-release-lock $lock.lock_file $lock.pid
  }
}

# Capture a full snapshot.tsv baseline from remote using free MD5s in rclone lsf -R.
def _ydx-capture-full-snapshot [
  remote: string
  filters_file: string
  snapshot_file: string
]: nothing -> record {
  let lsf_res = ^rclone lsf -R --csv --files-only --format sthp --time-format unix --filter-from $filters_file --checkers 16 --tpslimit 10 --tpslimit-burst 20 $remote | complete
  if $lsf_res.exit_code != 0 {
    let err_text = $lsf_res.stderr | str trim
    return-error $"rclone lsf failed while capturing snapshot \(exit=($lsf_res.exit_code)\): ($err_text)"
  }

  let tmp_dir = mktemp -d
  try {
    let csv_path = $tmp_dir | path join "snapshot_remote.csv"
    $lsf_res.stdout | save --force $csv_path
    let py_script = r#'
import csv, json, os, sys

csv_path, snap_path, sentinel, pid_str = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
rows = []
with open(csv_path, "r", encoding="utf-8", newline="") as fh:
    for row in csv.reader(fh):
        if len(row) != 4:
            continue
        size_s, mtime_s, md5_s, rel = row
        rel = rel.strip("/")
        if not rel or rel == sentinel:
            continue
        try:
            sz = int(size_s)
            mt = int(float(mtime_s))
        except ValueError:
            continue
        md5_val = md5_s.strip().lower()
        if not md5_val:
            continue
        rows.append((rel, f"{rel}\t{sz}\t{md5_val}\t{mt}"))
rows.sort(key=lambda item: item[0])
os.makedirs(os.path.dirname(snap_path), exist_ok=True)
tmp_path = f"{snap_path}.tmp.{pid_str}"
with open(tmp_path, "w", encoding="utf-8", newline="\n") as fh:
    fh.write("relative_path\tsize\tmd5\tmtime\n")
    if rows:
        fh.write("\n".join(item[1] for item in rows) + "\n")
os.replace(tmp_path, snap_path)
print(json.dumps({"ok": True, "entries": len(rows), "snapshot_file": snap_path}))
'#
    let py_res = ^python3 -c $py_script $csv_path $snapshot_file $YDX_SENTINEL_FILE ($nu.pid | into string) | complete
    if $py_res.exit_code != 0 {
      let err_text = $py_res.stderr | str trim
      return-error $"Snapshot builder failed: ($err_text)"
    }
    $py_res.stdout | from json
  } finally {
    rm -rf $tmp_dir
  }
}

# Incrementally update snapshot.tsv from *.path2.lst, hashing only new or changed local files.
def _ydx-update-snapshot-incremental [
  local_dir: string
  workdir: string
  snapshot_file: string
]: nothing -> record {
  let py_script = r#'
import datetime, glob, hashlib, json, os, re, sys

local_dir, workdir, snap_path, sentinel, pid_str = sys.argv[1:6]
listings = sorted(glob.glob(os.path.join(workdir, "*.path2.lst")))
if not listings:
    print(json.dumps({"ok": False, "entries": 0, "hashed": 0, "reused": 0}))
    sys.exit(0)
lst = listings[-1]
with open(lst, "r", encoding="utf-8") as fh:
    lines = fh.read().splitlines()
if not lines or not lines[0].startswith("# bisync listing v1"):
    print(json.dumps({"ok": False, "entries": 0, "hashed": 0, "reused": 0}))
    sys.exit(0)

old_map = {}
if os.path.exists(snap_path):
    with open(snap_path, "r", encoding="utf-8") as fh:
        for i, line in enumerate(fh):
            if i == 0:
                continue
            parts = line.rstrip("\n").split("\t")
            if len(parts) == 4:
                try:
                    old_map[parts[0]] = (int(parts[1]), parts[2].lower(), int(parts[3]))
                except ValueError:
                    pass

def md5_file(path):
    h = hashlib.md5()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest().lower()

line_re = re.compile(r'^(.*? )(".*")$')
rows = []
hashed = 0
reused = 0
for line in lines[1:]:
    m = line_re.match(line)
    if not m:
        continue
    prefix, qpath = m.group(1), m.group(2)
    rel = json.loads(qpath).strip("/")
    if not rel or rel == sentinel:
        continue
    parts = prefix.split()
    if len(parts) < 5:
        continue
    try:
        sz = int(parts[1])
        dt_str = parts[4]
        if dt_str.endswith("+0000"):
            dt_str = dt_str[:-5] + "+00:00"
        mt = int(datetime.datetime.fromisoformat(dt_str).timestamp())
    except ValueError:
        continue
    cached = old_map.get(rel)
    if cached and cached[0] == sz and abs(cached[2] - mt) <= 1:
        rows.append((rel, f"{rel}\t{sz}\t{cached[1]}\t{mt}"))
        reused += 1
        continue
    full_path = os.path.join(local_dir, rel)
    if os.path.isfile(full_path) and not os.path.islink(full_path):
        try:
            digest = md5_file(full_path)
            rows.append((rel, f"{rel}\t{sz}\t{digest}\t{mt}"))
            hashed += 1
        except OSError:
            pass

rows.sort(key=lambda item: item[0])
tmp_path = f"{snap_path}.tmp.{pid_str}"
with open(tmp_path, "w", encoding="utf-8", newline="\n") as fh:
    fh.write("relative_path\tsize\tmd5\tmtime\n")
    if rows:
        fh.write("\n".join(item[1] for item in rows) + "\n")
os.replace(tmp_path, snap_path)
print(json.dumps({"ok": True, "entries": len(rows), "hashed": hashed, "reused": reused}))
'#
  let res = ^python3 -c $py_script $local_dir $workdir $snapshot_file $YDX_SENTINEL_FILE ($nu.pid | into string) | complete
  if $res.exit_code != 0 {
    let err_text = $res.stderr | str trim
    return-error $"Incremental snapshot update failed: ($err_text)"
  }
  $res.stdout | from json
}

# Capture a full snapshot.tsv baseline for Tier 2 rename detection.
export def "ydx sync snapshot" [
  --local-dir: string = ""     # Override local sync root directory
  --remote: string = "yandex:" # Override remote target
  --config-path: string = ""   # Override yandex-disk config.cfg path
  --state-dir: string = ""     # Override machine-local state directory
]: nothing -> record {
  let eff_config = if ($config_path | is-empty) { _ydx-default-config-path } else { $config_path | path expand }
  let eff_state = if ($state_dir | is-empty) { _ydx-default-state-dir } else { $state_dir | path expand }
  _ydx-ensure-state-dir $eff_state | ignore

  let lock = _ydx-acquire-lock $eff_state
  if not $lock.acquired {
    return-error $"ydx sync is already running with active PID ($lock.pid); retry after it finishes."
  }

  try {
    let filters_file = $eff_state | path join "filters.txt"
    let exclude_dirs = _ydx-parse-exclude-dirs $eff_config
    let filters_content = _ydx-build-filters-content $exclude_dirs
    $filters_content | save --force $filters_file
    let snapshot_file = $eff_state | path join "snapshot.tsv"
    _ydx-capture-full-snapshot $remote $filters_file $snapshot_file
  } finally {
    _ydx-release-lock $lock.lock_file $lock.pid
  }
}

# Resolve effective rename policy across old_path and new_path (strictest endpoint wins: off > confirm > auto).
export def _ydx-resolve-rename-policy [
  old_path: string   # Source relative path
  new_path: string   # Destination relative path
  policy_cfg: record # Record with default policy and rules map
]: nothing -> string {
  let default_pol = $policy_cfg.default? | default "confirm"
  let rules = $policy_cfg.rules? | default {}

  let pick = { |p: string|
    let clean = $p | str trim --char "/"
    mut best_len = -1
    mut best_pol = $default_pol
    for entry in ($rules | transpose prefix policy) {
      let pref = $entry.prefix | str trim --char "/"
      if ($pref | is-empty) {
        continue
      }
      if ($clean == $pref) or ($clean | str starts-with $"($pref)/") {
        let plen = $pref | str length
        if $plen > $best_len {
          $best_len = $plen
          $best_pol = $entry.policy
        }
      }
    }
    $best_pol
  }

  let rank = { auto: 0, confirm: 1, off: 2 }
  let p_old = do $pick $old_path
  let p_new = do $pick $new_path
  let r_old = $rank | get --optional $p_old | default 1
  let r_new = $rank | get --optional $p_new | default 1
  if $r_old >= $r_new { $p_old } else { $p_new }
}

# Load merged rename policy config (env defaults overlaid by state_dir/rename_policies.json).
def _ydx-load-rename-policies [state_dir: string]: nothing -> record {
  let env_pol = $env.MY_ENV_VARS?.yandex_rename_policies? | default {}
  mut default_pol = $env_pol.default? | default "confirm"
  mut rules = $env_pol.rules? | default {}

  let policy_file = $state_dir | path join "rename_policies.json"
  if ($policy_file | path exists) {
    let loaded = try { open $policy_file } catch { {} }
    if ($loaded.default? | is-not-empty) {
      $default_pol = $loaded.default
    }
    if ($loaded.rules? | is-not-empty) {
      $rules = $rules | merge $loaded.rules
    }
  }

  { default: $default_pol, rules: $rules }
}

# Atomically save rename policy config to state_dir/rename_policies.json.
def _ydx-save-rename-policies [state_dir: string, cfg: record]: nothing -> nothing {
  _ydx-ensure-state-dir $state_dir | ignore
  let policy_file = $state_dir | path join "rename_policies.json"
  let tmp_file = $state_dir | path join $"rename_policies.json.tmp.($nu.pid)"
  $cfg | to json | save --force $tmp_file
  mv --force $tmp_file $policy_file
}

# Display configured per-path rename policies.
export def "ydx sync rename-policy" [
  --state-dir: string = "" # Override machine-local state directory
  --raw                    # Return structured record
]: nothing -> any {
  let eff_state = if ($state_dir | is-empty) { _ydx-default-state-dir } else { $state_dir | path expand }
  let cfg = _ydx-load-rename-policies $eff_state
  if $raw {
    return $cfg
  }
  let rows = [[path_prefix policy]; ["<default>" $cfg.default]]
    | append ($cfg.rules | transpose path_prefix policy | sort-by path_prefix)
  $rows
}

# Set or remove a per-path rename policy (auto, confirm, off, or remove).
export def "ydx sync rename-policy-set" [
  path_prefix: string      # Relative path prefix, or "default" / "*" for default policy
  policy: string           # Policy value: auto, confirm, off, or remove
  --state-dir: string = "" # Override machine-local state directory
]: nothing -> record {
  let eff_state = if ($state_dir | is-empty) { _ydx-default-state-dir } else { $state_dir | path expand }
  let valid = ["auto" "confirm" "off" "remove"]
  if not ($policy in $valid) {
    return-error $"Invalid rename policy '($policy)'. Expected one of: auto, confirm, off, remove."
  }

  let cur = _ydx-load-rename-policies $eff_state
  let target = $path_prefix | str trim
  if ($target == "default") or ($target == "*") {
    if $policy == "remove" {
      return-error "Cannot remove default policy; set it to auto, confirm, or off."
    }
    let updated = { default: $policy, rules: $cur.rules }
    _ydx-save-rename-policies $eff_state $updated
    return $updated
  }

  let norm = $target | str trim --char "/"
  if ($norm | is-empty) or (".." in ($norm | split row "/")) {
    return-error $"Invalid path prefix: '($path_prefix)'."
  }

  let next_rules = if $policy == "remove" {
    if $norm in ($cur.rules | columns) {
      $cur.rules | reject $norm
    } else {
      $cur.rules
    }
  } else {
    $cur.rules | upsert $norm $policy
  }
  let updated = { default: $cur.default, rules: $next_rules }
  _ydx-save-rename-policies $eff_state $updated
  $updated
}

# Detect strict 1-to-1 (size, md5) rename candidates and group clean directory moves.
export def _ydx-detect-renames-core [
  payload: record # Record containing snapshot, remote, local lists and policy_cfg
]: nothing -> record {
  let py_script = r#'
import collections, json, os, sys

data = json.load(sys.stdin)
snap_list = data.get("snapshot", [])
rem_list = data.get("remote", [])
loc_list = data.get("local", [])
policy_cfg = data.get("policy_cfg", {"default": "confirm", "rules": {}})

RANK = {"auto": 0, "confirm": 1, "off": 2}

def pick_policy(path_str):
    clean = path_str.strip("/")
    best_len = -1
    best_pol = policy_cfg.get("default", "confirm")
    for pref, pol in policy_cfg.get("rules", {}).items():
        p = pref.strip("/")
        if not p:
            continue
        if clean == p or clean.startswith(p + "/"):
            if len(p) > best_len:
                best_len = len(p)
                best_pol = pol
    return best_pol

def resolve_policy(old_p, new_p):
    po = pick_policy(old_p)
    pn = pick_policy(new_p)
    return po if RANK.get(po, 1) >= RANK.get(pn, 1) else pn

def to_map(items):
    m = {}
    for it in items:
        rel = it["relative_path"].strip("/")
        if not rel:
            continue
        m[rel] = {
            "relative_path": rel,
            "size": int(it.get("size", 0)),
            "md5": (it.get("md5") or "").strip().lower(),
            "mtime": int(it.get("mtime", 0)),
        }
    return m

snap = to_map(snap_list)
rem = to_map(rem_list)
loc = to_map(loc_list)

def key_of(entry):
    if entry["size"] <= 0 or not entry["md5"]:
        return None
    return (entry["size"], entry["md5"])

snap_by_key = collections.defaultdict(list)
for rel, entry in snap.items():
    k = key_of(entry)
    if k is not None:
        snap_by_key[k].append(rel)

rem_gone_by_key = collections.defaultdict(list)
for rel, entry in snap.items():
    if rel not in rem:
        k = key_of(entry)
        if k is not None:
            rem_gone_by_key[k].append(rel)

rem_new_by_key = collections.defaultdict(list)
for rel, entry in rem.items():
    if rel not in snap:
        k = key_of(entry)
        if k is not None:
            rem_new_by_key[k].append(rel)

loc_gone_by_key = collections.defaultdict(list)
for rel, entry in snap.items():
    if rel not in loc:
        k = key_of(entry)
        if k is not None:
            loc_gone_by_key[k].append(rel)

loc_new_by_key = collections.defaultdict(list)
for rel, entry in loc.items():
    if rel not in snap:
        k = key_of(entry)
        if k is not None:
            loc_new_by_key[k].append(rel)

raw_files = []

# Cloud-to-local renames (moved on remote, untouched locally)
for k, gone_list in rem_gone_by_key.items():
    if len(snap_by_key[k]) != 1 or len(gone_list) != 1:
        continue
    new_list = rem_new_by_key.get(k, [])
    if len(new_list) != 1:
        continue
    if k in loc_gone_by_key or k in loc_new_by_key:
        continue
    old_rel = gone_list[0]
    new_rel = new_list[0]
    if old_rel == new_rel:
        continue
    if old_rel not in loc or new_rel in loc:
        continue
    loc_entry = loc[old_rel]
    if key_of(loc_entry) != k:
        continue
    raw_files.append({
        "direction": "cloud-to-local",
        "old_path": old_rel,
        "new_path": new_rel,
        "size": k[0],
        "md5": k[1],
    })

# Local-to-cloud renames (moved locally, untouched on remote)
for k, gone_list in loc_gone_by_key.items():
    if len(snap_by_key[k]) != 1 or len(gone_list) != 1:
        continue
    new_list = loc_new_by_key.get(k, [])
    if len(new_list) != 1:
        continue
    if k in rem_gone_by_key or k in rem_new_by_key:
        continue
    old_rel = gone_list[0]
    new_rel = new_list[0]
    if old_rel == new_rel:
        continue
    if old_rel not in rem or new_rel in rem:
        continue
    rem_entry = rem[old_rel]
    if key_of(rem_entry) != k:
        continue
    raw_files.append({
        "direction": "local-to-cloud",
        "old_path": old_rel,
        "new_path": new_rel,
        "size": k[0],
        "md5": k[1],
    })

def group_dir_moves(file_moves, direction):
    moving_side = rem if direction == "cloud-to-local" else loc
    lagging_side = loc if direction == "cloud-to-local" else rem
    groups = collections.defaultdict(list)
    singles = []
    for mv in file_moves:
        old_parts = mv["old_path"].split("/")
        new_parts = mv["new_path"].split("/")
        common = 0
        while (
            common < min(len(old_parts), len(new_parts)) - 1
            and old_parts[-1 - common] == new_parts[-1 - common]
        ):
            common += 1
        if common >= 1:
            old_dir = "/".join(old_parts[:-common])
            new_dir = "/".join(new_parts[:-common])
            if old_dir and new_dir and old_dir != new_dir:
                groups[(old_dir, new_dir)].append(mv)
            else:
                singles.append(mv)
        else:
            singles.append(mv)

    out = []
    for (old_dir, new_dir), items in groups.items():
        old_prefix = old_dir + "/"
        new_prefix = new_dir + "/"
        has_straggler = any(p.startswith(old_prefix) for p in moving_side.keys())
        lagging_new_exists = any(p.startswith(new_prefix) for p in lagging_side.keys())
        lagging_old_files = {p for p in lagging_side.keys() if p.startswith(old_prefix)}
        matched_old_files = {it["old_path"] for it in items}
        if (
            len(items) >= 2
            and (not has_straggler)
            and (not lagging_new_exists)
            and lagging_old_files == matched_old_files
        ):
            out.append({
                "direction": direction,
                "kind": "dir",
                "old_path": old_dir,
                "new_path": new_dir,
                "file_count": len(items),
                "bytes_saved": sum(it["size"] for it in items),
                "policy": resolve_policy(old_dir, new_dir),
            })
        else:
            singles.extend(items)

    for mv in singles:
        out.append({
            "direction": direction,
            "kind": "file",
            "old_path": mv["old_path"],
            "new_path": mv["new_path"],
            "file_count": 1,
            "bytes_saved": mv["size"],
            "policy": resolve_policy(mv["old_path"], mv["new_path"]),
        })
    return out

c2l = group_dir_moves([m for m in raw_files if m["direction"] == "cloud-to-local"], "cloud-to-local")
l2c = group_dir_moves([m for m in raw_files if m["direction"] == "local-to-cloud"], "local-to-cloud")
candidates = sorted(c2l + l2c, key=lambda c: (c["direction"], c["old_path"]))
print(json.dumps({
    "candidates": candidates,
    "stats": {
        "cloud_to_local": len(c2l),
        "local_to_cloud": len(l2c),
        "total_bytes_saved": sum(c["bytes_saved"] for c in candidates),
    },
}))
'#
  let input_json = $payload | to json --raw
  let res = $input_json | ^python3 -c $py_script | complete
  if $res.exit_code != 0 {
    let err_text = $res.stderr | str trim
    return-error $"Rename detector failed: ($err_text)"
  }
  $res.stdout | from json
}

# Detect pre-bisync cloud-to-local and local-to-cloud renames against snapshot.tsv.
export def "ydx sync rename-detect" [
  --local-dir: string = ""     # Override local sync root directory
  --remote: string = "yandex:" # Override remote target
  --config-path: string = ""   # Override yandex-disk config.cfg path
  --state-dir: string = ""     # Override machine-local state directory
  --raw                        # Return full detection record instead of candidate table
]: nothing -> any {
  let eff_local = if ($local_dir | is-empty) { _ydx-default-local-dir } else { $local_dir | path expand }
  let eff_config = if ($config_path | is-empty) { _ydx-default-config-path } else { $config_path | path expand }
  let eff_state = if ($state_dir | is-empty) { _ydx-default-state-dir } else { $state_dir | path expand }
  _ydx-ensure-state-dir $eff_state | ignore

  let snapshot_file = $eff_state | path join "snapshot.tsv"
  if not ($snapshot_file | path exists) {
    return-error "Missing snapshot.tsv baseline. Run 'ydx sync snapshot' or 'ydx sync init' first."
  }

  let lock = _ydx-acquire-lock $eff_state
  if not $lock.acquired {
    return-error $"ydx sync is already running with active PID ($lock.pid); retry after it finishes."
  }

  let tmp_dir = mktemp -d
  try {
    let filters_file = $eff_state | path join "filters.txt"
    let exclude_dirs = _ydx-parse-exclude-dirs $eff_config
    let filters_content = _ydx-build-filters-content $exclude_dirs
    $filters_content | save --force $filters_file

    let lsf_res = ^rclone lsf -R --csv --files-only --format sthp --time-format unix --filter-from $filters_file --checkers 16 --tpslimit 10 --tpslimit-burst 20 $remote | complete
    if $lsf_res.exit_code != 0 {
      let err_text = $lsf_res.stderr | str trim
      return-error $"rclone lsf failed during rename-detect \(exit=($lsf_res.exit_code)\): ($err_text)"
    }
    let csv_path = $tmp_dir | path join "remote.csv"
    $lsf_res.stdout | save --force $csv_path

    let py_collect = r#'
import csv, hashlib, json, os, sys

snap_path, csv_path, local_root, filters_path, sentinel = sys.argv[1:6]
local_root = os.path.realpath(local_root)

# Parse filters.txt rules
rules = []
with open(filters_path, "r", encoding="utf-8") as fh:
    for raw in fh:
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        rules.append(line)

def is_excluded(rel):
    clean = rel.strip("/")
    segs = clean.split("/")
    for line in rules:
        if line.startswith("+ "):
            pat = line[2:].strip()
            if pat == f"/{clean}":
                return False
        elif line.startswith("- "):
            pat = line[2:].strip()
            if pat.startswith("/"):
                body = pat[1:]
                if body.endswith("/**"):
                    pref = body[:-3]
                    if clean == pref or clean.startswith(pref + "/"):
                        return True
                elif clean == body:
                    return True
            else:
                name = pat[:-3] if pat.endswith("/**") else pat
                if name in segs:
                    return True
    return False

snapshot = []
snap_map = {}
snap_sizes = set()
with open(snap_path, "r", encoding="utf-8") as fh:
    for i, line in enumerate(fh):
        if i == 0:
            continue
        parts = line.rstrip("\n").split("\t")
        if len(parts) != 4:
            continue
        rel, sz_s, md5_s, mt_s = parts
        try:
            sz = int(sz_s)
            mt = int(mt_s)
        except ValueError:
            continue
        entry = {"relative_path": rel, "size": sz, "md5": md5_s.lower(), "mtime": mt}
        snapshot.append(entry)
        snap_map[rel] = entry
        if sz > 0:
            snap_sizes.add(sz)

remote = []
with open(csv_path, "r", encoding="utf-8", newline="") as fh:
    for row in csv.reader(fh):
        if len(row) != 4:
            continue
        sz_s, mt_s, md5_s, rel = row
        rel = rel.strip("/")
        if not rel or rel == sentinel:
            continue
        try:
            sz = int(sz_s)
            mt = int(float(mt_s))
        except ValueError:
            continue
        remote.append({"relative_path": rel, "size": sz, "md5": md5_s.strip().lower(), "mtime": mt})

def md5_file(path):
    h = hashlib.md5()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest().lower()

walked = []
local_seen = set()
for dirpath, dirnames, filenames in os.walk(local_root):
    rel_dir = os.path.relpath(dirpath, local_root).replace(os.sep, "/")
    if rel_dir == ".":
        rel_dir = ""
    # Prune excluded directories
    pruned = []
    for d in sorted(dirnames):
        sub_rel = f"{rel_dir}/{d}" if rel_dir else d
        if not is_excluded(sub_rel):
            pruned.append(d)
    dirnames[:] = pruned

    for fname in sorted(filenames):
        rel = f"{rel_dir}/{fname}" if rel_dir else fname
        if rel == sentinel or is_excluded(rel):
            continue
        full = os.path.join(dirpath, fname)
        if os.path.islink(full) or not os.path.isfile(full):
            continue
        try:
            st = os.stat(full, follow_symlinks=False)
        except OSError:
            continue
        walked.append((rel, full, int(st.st_size), int(st.st_mtime)))
        local_seen.add(rel)

local_disappeared_sizes = {e["size"] for rel, e in snap_map.items() if rel not in local_seen and e["size"] > 0}
remote_paths = {e["relative_path"] for e in remote}
remote_disappeared_paths = {rel for rel in snap_map if rel not in remote_paths}

local = []
for rel, full, sz, mt in walked:
    cached = snap_map.get(rel)
    if cached and cached["size"] == sz and abs(cached["mtime"] - mt) <= 1:
        local.append({"relative_path": rel, "size": sz, "md5": cached["md5"], "mtime": mt})
    elif (rel not in snap_map and sz > 0 and sz in local_disappeared_sizes) or (rel in remote_disappeared_paths and sz > 0):
        try:
            digest = md5_file(full)
            local.append({"relative_path": rel, "size": sz, "md5": digest, "mtime": mt})
        except OSError:
            local.append({"relative_path": rel, "size": sz, "md5": "", "mtime": mt})
    else:
        local.append({"relative_path": rel, "size": sz, "md5": "", "mtime": mt})

print(json.dumps({"snapshot": snapshot, "remote": remote, "local": local}))
'#
    let col_res = ^python3 -c $py_collect $snapshot_file $csv_path $eff_local $filters_file $YDX_SENTINEL_FILE | complete
    if $col_res.exit_code != 0 {
      let err_text = $col_res.stderr | str trim
      return-error $"Local rename scan failed: ($err_text)"
    }
    let collected = $col_res.stdout | from json
    let policy_cfg = _ydx-load-rename-policies $eff_state
    let detection = _ydx-detect-renames-core ($collected | insert policy_cfg $policy_cfg)
    let plan = {
      generated_at: (date now | format date "%Y-%m-%dT%H:%M:%S%:z")
      local_dir: $eff_local
      remote: $remote
      candidates: $detection.candidates
      stats: $detection.stats
    }

    let plan_file = $eff_state | path join "rename_plan.json"
    let tmp_plan = $eff_state | path join $"rename_plan.json.tmp.($nu.pid)"
    $plan | to json | save --force $tmp_plan
    mv --force $tmp_plan $plan_file

    if $raw {
      return $plan
    }
    $plan.candidates
  } finally {
    rm -rf $tmp_dir
    _ydx-release-lock $lock.lock_file $lock.pid
  }
}

# Plan (default dry-run) or apply detected renames on the lagging side before bisync.
export def "ydx sync rename-apply" [
  --dry-run (-n)               # Preview rename plan without mutating either side
  --apply                      # Actually execute approved renames (default is dry-run plan mode)
  --yes (-y)                   # Also apply confirm-policy candidates (off policies are never applied)
  --force (-f)                 # Bypass native yandex-disk daemon guard
  --local-dir: string = ""     # Override local sync root directory
  --remote: string = "yandex:" # Override remote target
  --config-path: string = ""   # Override yandex-disk config.cfg path
  --state-dir: string = ""     # Override machine-local state directory
]: nothing -> record {
  let eff_local = if ($local_dir | is-empty) { _ydx-default-local-dir } else { $local_dir | path expand }
  let eff_config = if ($config_path | is-empty) { _ydx-default-config-path } else { $config_path | path expand }
  let eff_state = if ($state_dir | is-empty) { _ydx-default-state-dir } else { $state_dir | path expand }
  let is_dry = $dry_run or (not $apply)

  let plan_file = $eff_state | path join "rename_plan.json"
  if not ($plan_file | path exists) {
    return {
      dry_run: $is_dry
      applied: 0
      would_apply: 0
      pending_confirm: 0
      skipped_off: 0
      remaining: 0
      failed: 0
      reconciled: false
      candidates: []
    }
  }

  let plan = open $plan_file
  let candidates = $plan.candidates? | default []
  if ($candidates | is-empty) {
    return {
      dry_run: $is_dry
      applied: 0
      would_apply: 0
      pending_confirm: 0
      skipped_off: 0
      remaining: 0
      failed: 0
      reconciled: false
      candidates: []
    }
  }

  let policy_cfg = _ydx-load-rename-policies $eff_state
  let exclude_dirs = _ydx-parse-exclude-dirs $eff_config
  let filters_content = _ydx-build-filters-content $exclude_dirs

  mut approved = []
  mut remaining_candidates = []
  mut pending_confirm = 0
  mut skipped_off = 0
  mut annotated = []

  for cand in $candidates {
    let eff_pol = _ydx-resolve-rename-policy $cand.old_path $cand.new_path $policy_cfg
    let enriched = $cand | upsert policy $eff_pol
    $annotated = $annotated | append $enriched
    if $eff_pol == "off" {
      $skipped_off = $skipped_off + 1
      $remaining_candidates = $remaining_candidates | append $enriched
    } else if ($eff_pol == "confirm") and (not $yes) {
      $pending_confirm = $pending_confirm + 1
      $remaining_candidates = $remaining_candidates | append $enriched
    } else {
      $approved = $approved | append $enriched
    }
  }

  if $is_dry {
    return {
      dry_run: true
      applied: 0
      would_apply: ($approved | length)
      pending_confirm: $pending_confirm
      skipped_off: $skipped_off
      remaining: ($candidates | length)
      failed: 0
      reconciled: false
      candidates: $annotated
    }
  }

  _ydx-ensure-state-dir $eff_state | ignore
  if (not $force) and (_ydx-daemon-running) {
    return-error "Native yandex-disk daemon is active. Run 'ydx sync disable-daemon' or pass --force."
  }

  let lock = _ydx-acquire-lock $eff_state
  if not $lock.acquired {
    return-error $"ydx sync is already running with active PID ($lock.pid); retry after it finishes."
  }

  try {
    let log_file = $eff_state | path join "rclone-bisync.log"
    let workdir = $eff_state | path join "bisync-workdir"
    let snapshot_file = $eff_state | path join "snapshot.tsv"
    mut applied_rewrites = []
    mut failed = 0

    for cand in $approved {
      let valid_meta = ($cand.direction? in ["cloud-to-local" "local-to-cloud"]) and ($cand.kind? in ["file" "dir"])
      let valid_paths = try {
        _ydx-normalize-rel-path $cand.old_path | ignore
        _ydx-normalize-rel-path $cand.new_path | ignore
        true
      } catch {
        false
      }
      if (not $valid_meta) or (not $valid_paths) {
        $failed = $failed + 1
        $remaining_candidates = $remaining_candidates | append $cand
        _ydx-append-log $log_file $"rename-apply rejected invalid candidate '($cand.old_path? | default "")' -> '($cand.new_path? | default "")'"
        continue
      }
      if (_ydx-is-path-excluded $cand.old_path $filters_content) or (_ydx-is-path-excluded $cand.new_path $filters_content) {
        $failed = $failed + 1
        $remaining_candidates = $remaining_candidates | append $cand
        _ydx-append-log $log_file $"rename-apply skipped excluded path '($cand.old_path)' -> '($cand.new_path)'"
        continue
      }

      if $cand.direction == "cloud-to-local" {
        let local_old = $eff_local | path join $cand.old_path
        let local_new = $eff_local | path join $cand.new_path
        if (not ($local_old | path exists)) or ($local_new | path exists) {
          $failed = $failed + 1
          $remaining_candidates = $remaining_candidates | append $cand
          _ydx-append-log $log_file $"rename-apply precondition failed locally for '($cand.old_path)' -> '($cand.new_path)'"
          continue
        }
        let parent_dir = $local_new | path dirname
        let mv_res = try {
          if not ($parent_dir | path exists) {
            mkdir $parent_dir
          }
          ^mv -n -- $local_old $local_new | complete
        } catch { |e|
          { exit_code: 1, stdout: "", stderr: ($e.msg | into string) }
        }
        if $mv_res.exit_code == 0 {
          $applied_rewrites = $applied_rewrites | append { old_path: $cand.old_path, new_path: $cand.new_path, kind: $cand.kind }
        } else {
          $failed = $failed + 1
          $remaining_candidates = $remaining_candidates | append $cand
          _ydx-append-log $log_file $"rename-apply local mv failed for '($cand.old_path)' -> '($cand.new_path)'"
        }
      } else {
        let rem_old = _ydx-remote-join $remote $cand.old_path
        let rem_new = _ydx-remote-join $remote $cand.new_path
        let stat_res = try {
          { ok: true, old: (_ydx-remote-stat $rem_old), new: (_ydx-remote-stat $rem_new) }
        } catch { |e|
          { ok: false, err: ($e.msg | into string) }
        }
        if not $stat_res.ok {
          $failed = $failed + 1
          $remaining_candidates = $remaining_candidates | append $cand
          _ydx-append-log $log_file $"rename-apply remote stat failed for '($cand.old_path)' -> '($cand.new_path)': ($stat_res.err)"
          continue
        }
        if (not $stat_res.old.exists) or $stat_res.new.exists {
          $failed = $failed + 1
          $remaining_candidates = $remaining_candidates | append $cand
          _ydx-append-log $log_file $"rename-apply precondition failed remotely for '($cand.old_path)' -> '($cand.new_path)'"
          continue
        }
        let rem_res = ^rclone moveto $rem_old $rem_new | complete
        if $rem_res.exit_code == 0 {
          $applied_rewrites = $applied_rewrites | append { old_path: $cand.old_path, new_path: $cand.new_path, kind: $cand.kind }
        } else {
          $failed = $failed + 1
          $remaining_candidates = $remaining_candidates | append $cand
          _ydx-append-log $log_file $"rename-apply remote moveto failed for '($cand.old_path)' -> '($cand.new_path)'"
        }
      }
    }

    let rec = if ($applied_rewrites | is-not-empty) {
      let r = _ydx-reconcile-bisync-listings $workdir $applied_rewrites
      _ydx-rewrite-snapshot $snapshot_file $applied_rewrites | ignore
      $r
    } else {
      { reconciled: false, reason: "none_applied", files_updated: 0, entries_rewritten: 0 }
    }

    let updated_plan = $plan | upsert candidates $remaining_candidates
    let tmp_plan = $eff_state | path join $"rename_plan.json.tmp.($nu.pid)"
    $updated_plan | to json | save --force $tmp_plan
    mv --force $tmp_plan $plan_file

    {
      dry_run: false
      applied: ($applied_rewrites | length)
      would_apply: 0
      pending_confirm: $pending_confirm
      skipped_off: $skipped_off
      remaining: ($remaining_candidates | length)
      failed: $failed
      reconciled: $rec.reconciled
      candidates: $remaining_candidates
    }
  } finally {
    _ydx-release-lock $lock.lock_file $lock.pid
  }
}

# Bootstrap RCLONE_TEST sentinel, generate filters, and run initial rclone bisync --resync.
export def "ydx sync init" [
  --dry-run (-n)                  # Preview bootstrap changes without modifying files
  --resync-mode: string = "newer" # Resync conflict resolution mode
  --force (-f)                    # Bypass daemon guard and max-delete abort
  --local-dir: string = ""        # Override local sync root directory
  --remote: string = "yandex:"    # Override remote target
  --config-path: string = ""      # Override yandex-disk config.cfg path
  --state-dir: string = ""        # Override machine-local state directory
]: nothing -> any {
  _ydx-run-sync --resync --resync-mode $resync_mode --dry-run=$dry_run --force=$force --local-dir $local_dir --remote $remote --config-path $config_path --state-dir $state_dir
}

# Execute one hourly bidirectional rclone bisync pass.
export def "ydx sync" [
  --dry-run (-n)                  # Preview changes without modifying files
  --cron                          # Silent on clean success; alert Discord on error/conflict
  --force (-f)                    # Bypass daemon guard and max-delete abort
  --resync                        # Re-baseline bisync state
  --resync-mode: string = "newer" # Resync conflict resolution mode
  --local-dir: string = ""        # Override local sync root directory
  --remote: string = "yandex:"    # Override remote target
  --config-path: string = ""      # Override yandex-disk config.cfg path
  --state-dir: string = ""        # Override machine-local state directory
]: nothing -> any {
  _ydx-run-sync --dry-run=$dry_run --cron=$cron --force=$force --resync=$resync --resync-mode $resync_mode --local-dir $local_dir --remote $remote --config-path $config_path --state-dir $state_dir
}

# Display current ydx rclone bisync state, daemon activity, cron schedule, OAuth hygiene, and lock status.
export def "ydx sync status" [
  --state-dir: string = ""     # Override machine-local state directory
  --remote: string = "yandex:" # Remote name/path used for OAuth client_id check
  --rclone-config: string = "" # Override rclone.conf path for OAuth client_id check
  --raw                        # Return structured record instead of formatted view
  --json                       # Emit compact single-line JSON for Waybar/Omarchy widgets
]: nothing -> any {
  let eff_state = if ($state_dir | is-empty) { _ydx-default-state-dir } else { $state_dir | path expand }
  let st = _ydx-read-state $eff_state
  let lock_file = $eff_state | path join "sync.lock"
  let lock_active = if ($lock_file | path exists) {
    let raw_pid = try { open --raw $lock_file | str trim } catch { "" }
    let pid = try { $raw_pid | into int } catch { -1 }
    _ydx-pid-alive $pid
  } else {
    false
  }

  let report = {
    status: ($st.status? | default "never_run")
    last_run: ($st.last_run? | default "")
    duration_sec: ($st.duration_sec? | default 0.0)
    exit_code: ($st.exit_code? | default 0)
    transferred: ($st.transferred? | default 0)
    errors: ($st.errors? | default 0)
    async_upload_errors: ($st.async_upload_errors? | default 0)
    error_category: ($st.error_category? | default "none")
    conflicts: ($st.conflicts? | default 0)
    max_delete_abort: ($st.max_delete_abort? | default false)
    daemon_active: (_ydx-daemon-running)
    cron_installed: (_ydx-cron-installed)
    custom_oauth_client: (_ydx-check-custom-oauth $remote $rclone_config)
    filters_sha256: ($st.filters_sha256? | default "")
    lock_active: $lock_active
    snapshot_entries: (_ydx-count-snapshot-entries $eff_state)
    pending_renames: (_ydx-count-pending-renames $eff_state)
    state_dir: $eff_state
  }

  if $json {
    return ($report | to json --raw)
  }
  if $raw {
    return $report
  }
  let rows = $report | transpose field value
  try {
    $rows | rich table --title "ydx sync status"
  } catch {
    $rows
  }
}

# Read trailing lines from the rotating rclone-bisync.log file.
export def "ydx sync logs" [
  --lines (-n): int = 50   # Number of trailing log lines to display
  --state-dir: string = "" # Override machine-local state directory
]: nothing -> string {
  let eff_state = if ($state_dir | is-empty) { _ydx-default-state-dir } else { $state_dir | path expand }
  let log_file = $eff_state | path join "rclone-bisync.log"
  if not ($log_file | path exists) {
    return ""
  }
  let tail = open --raw $log_file | lines | last $lines | str join (char nl)
  if ($tail | is-empty) { "" } else { $"($tail)(char nl)" }
}

# Idempotently install the staggered hourly ydx sync crontab block.
export def "ydx sync install-cron" [
  --host: string = ""    # Override hostname lookup in yandex_sync_schedule
  --minute: any = null   # Override cron minute (0-59)
  --dry-run (-n)         # Preview crontab line without installing
]: nothing -> record {
  let eff_host = if ($host | is-empty) {
    try { sys host | get hostname } catch { "unknown" }
  } else {
    $host
  }
  let schedule = $env.MY_ENV_VARS?.yandex_sync_schedule? | default {}
  let eff_minute = _ydx-resolve-host-minute $eff_host $schedule --minute $minute
  let cron_line = _ydx-build-cron-line $eff_minute $env.HOME

  if $dry_run {
    return { host: $eff_host, minute: $eff_minute, cron_line: $cron_line, dry_run: true }
  }

  let cur = ^crontab -l | complete
  let existing = if $cur.exit_code == 0 { $cur.stdout } else { "" }
  let updated = _ydx-upsert-cron-block $existing $cron_line

  let tmp_cron = mktemp --suffix .crontab
  try {
    $updated | save --force $tmp_cron
    let inst = ^crontab $tmp_cron | complete
    if $inst.exit_code != 0 {
      let err_text = $inst.stderr | str trim
      return-error $"Failed to install crontab: ($err_text)"
    }
  } finally {
    rm --force $tmp_cron
  }

  { host: $eff_host, minute: $eff_minute, cron_line: $cron_line, dry_run: false }
}

# Remove the managed ydx sync block from the current user's crontab.
export def "ydx sync uninstall-cron" [
  --dry-run (-n) # Preview removal without modifying crontab
]: nothing -> record {
  let cur = ^crontab -l | complete
  if $cur.exit_code != 0 {
    return { removed: false, dry_run: $dry_run }
  }
  let updated = _ydx-remove-cron-block $cur.stdout
  let changed = $updated != $cur.stdout
  if (not $dry_run) and $changed {
    let tmp_cron = mktemp --suffix .crontab
    try {
      $updated | save --force $tmp_cron
      let inst = ^crontab $tmp_cron | complete
      if $inst.exit_code != 0 {
        let err_text = $inst.stderr | str trim
        return-error $"Failed to update crontab: ($err_text)"
      }
    } finally {
      rm --force $tmp_cron
    }
  }
  { removed: $changed, dry_run: $dry_run }
}

# Resolve peer host alias-to-hostname mapping from explicit override, env, or sanitized fallback.
export def _ydx-sync-hosts [
  hosts?: any # Optional alias -> canonical hostname record override
]: nothing -> record {
  if ($hosts != null) and (($hosts | describe | str starts-with "record")) {
    $hosts
  } else {
    $env.MY_ENV_VARS?.yandex_sync_hosts? | default $YDX_SYNC_DEFAULT_HOSTS
  }
}

# Return peer host aliases excluding the current machine (matched by alias or canonical hostname).
export def _ydx-peer-host-aliases [
  current_hostname?: string # Optional hostname override for deterministic testing
  --hosts: any = null       # Optional alias -> canonical hostname map override
]: nothing -> list<string> {
  let eff_hosts = _ydx-sync-hosts $hosts
  let cur = if ($current_hostname | is-not-empty) {
    $current_hostname | str trim | str lowercase
  } else {
    try { sys host | get hostname | str trim | str lowercase } catch { "" }
  }
  $eff_hosts | columns | where { |alias|
    let canon = ($eff_hosts | get $alias | into string | str trim | str lowercase)
    ($canon != $cur) and (($alias | str trim | str lowercase) != $cur)
  }
}

# Dynamic parameter completer for `ydx sync here <host>` (Nushell 0.116+ token record signature).
export def _ydx-complete-peer-hosts [token: record]: nothing -> list<string> {
  _ydx-peer-host-aliases
}

# Resolve target peer host records for `ydx sync here`.
export def _ydx-resolve-here-targets [
  host: string               # Requested alias or canonical hostname ("" uses default)
  current_hostname: string   # Current machine hostname
  --all                      # Target every peer machine except current
  --local-only               # Upload only (return empty target list)
  --hosts: any = null        # Optional alias -> canonical hostname map override
  --default-host: string = "" # Optional preferred default alias override
]: nothing -> list<record<alias: string, hostname: string>> {
  if $local_only {
    return []
  }
  let eff_hosts = _ydx-sync-hosts $hosts
  let cur = $current_hostname | str trim | str lowercase
  let peer_aliases = _ydx-peer-host-aliases $current_hostname --hosts $eff_hosts
  if ($peer_aliases | is-empty) {
    return-error "No peer machines available to target."
  }

  if $all {
    return ($peer_aliases | each { |a| { alias: $a, hostname: ($eff_hosts | get $a | into string) } })
  }

  let req = $host | str trim
  if ($req | is-empty) {
    let pref = if ($default_host | str trim | is-not-empty) {
      $default_host | str trim
    } else if ($env.MY_ENV_VARS?.yandex_sync_default_host? | default "" | is-not-empty) {
      $env.MY_ENV_VARS.yandex_sync_default_host
    } else if ("desktop" in $peer_aliases) {
      "desktop"
    } else {
      $peer_aliases | first
    }
    let chosen = if ($pref in $peer_aliases) { $pref } else { $peer_aliases | first }
    return [{ alias: $chosen, hostname: ($eff_hosts | get $chosen | into string) }]
  }

  let req_low = $req | str lowercase
  let matched = $eff_hosts | columns | where { |a|
    let canon = ($eff_hosts | get $a | into string | str trim | str lowercase)
    (($a | str trim | str lowercase) == $req_low) or ($canon == $req_low)
  }
  if ($matched | is-empty) {
    let known = $eff_hosts | columns | str join ", "
    return-error $"Unknown peer host '($req)'. Known aliases: [($known)]."
  }
  let alias = $matched | first
  let canon = $eff_hosts | get $alias | into string
  if (($canon | str trim | str lowercase) == $cur) or (($alias | str trim | str lowercase) == $cur) {
    let choices = $peer_aliases | str join ", "
    return-error $"Cannot target the current host '($req)'. Choose one of: [($choices)]."
  }
  [{ alias: $alias, hostname: $canon }]
}

# Resolve a peer host IP from ips.json (prefers internal, falls back to external).
export def _ydx-resolve-host-ip [
  hostname: string # Canonical hostname key in ips.json
  ips_path: string # Path to ips.json
]: nothing -> string {
  let eff_path = $ips_path | path expand
  if not ($eff_path | path exists) {
    return-error $"Host IP inventory not found at '($eff_path)'."
  }
  let ips = try { open $eff_path } catch { |e|
    return-error $"Failed to read '($eff_path)': ($e.msg)"
  }
  let entry = $ips | get --optional $hostname
  if $entry == null {
    return-error $"No IP entry for host '($hostname)' in '($eff_path)'."
  }
  let internal = $entry.internal? | default "" | into string | str trim
  if ($internal | is-not-empty) {
    return $internal
  }
  let external = $entry.external? | default "" | into string | str trim
  if ($external | is-not-empty) {
    return $external
  }
  return-error $"Host '($hostname)' has neither internal nor external IP in '($eff_path)'."
}

# Validate and resolve a subfolder path relative to local_dir for `ydx sync here`.
export def _ydx-resolve-here-dir [
  target_dir: string # Directory to sync ("" defaults to $env.PWD)
  local_dir: string  # Local Yandex.Disk sync root directory
]: nothing -> record<abs_dir: string, rel_dir: string> {
  let root = $local_dir | path expand | str trim --right --char "/"
  let raw_target = if ($target_dir | str trim | is-empty) { $env.PWD } else { $target_dir }
  let abs = $raw_target | path expand | str trim --right --char "/"
  if not ($abs | path exists) {
    return-error $"Target path does not exist: '($abs)'."
  }
  if ($abs | path type) != "dir" {
    return-error $"Target path is not a directory: '($abs)'."
  }
  if $abs == $root {
    return-error "Current directory is the sync root itself. Run 'ydx sync' for a full sync."
  }
  if not ($abs | str starts-with $"($root)/") {
    return-error $"Directory '($abs)' is outside sync root '($root)'."
  }
  let rel = _ydx-normalize-rel-path $abs $root
  { abs_dir: $abs, rel_dir: $rel }
}

# Build subfolder-scoped rclone filter rules by keeping unanchored built-in excludes and rebasing nested exclude-dirs.
export def _ydx-build-folder-filters [
  rel_dir: string            # Normalized relative folder under sync root
  exclude_dirs: list<string> # Parsed exclude-dirs entries from config.cfg
]: nothing -> string {
  let clean_rel = $rel_dir | str trim --char "/"
  let prefix = $"($clean_rel)/"

  let unanchored = $YDX_BUILTIN_EXCLUDES | where { |rule|
    not ($rule | str starts-with "- /")
  }
  let rebased = $exclude_dirs
    | each { |entry| $entry | str trim | str trim --char "/" }
    | where { |entry| $entry | str starts-with $prefix }
    | each { |entry| $entry | str substring ($prefix | str length).. }
    | where { |sub| $sub | is-not-empty }
    | uniq
    | sort
    | each { |sub| $"- /($sub)/**" }

  let lines = $unanchored | append $rebased
  let body = $lines | str join (char nl)
  $"($body)(char nl)"
}

# Return true when rclone bisync aborted solely due to the subfolder "all files were changed" safety check.
export def _ydx-is-all-files-changed-abort [
  exit_code: int      # Process exit code
  stderr_text: string # Captured stderr text from rclone bisync
]: nothing -> bool {
  ($exit_code != 0) and ($stderr_text =~ '(?i)all files were changed')
}

# Detect rclone bisync's empty-directory critical abort and identify which side ("path1" | "path2" | "").
export def _ydx-is-empty-listing-abort [
  exit_code: int      # Process exit code
  stderr_text: string # Captured stderr text from rclone bisync
]: nothing -> string {
  if $exit_code == 0 {
    return ""
  }
  if ($stderr_text =~ '(?i)empty current path1 listing') {
    "path1"
  } else if ($stderr_text =~ '(?i)empty current path2 listing') {
    "path2"
  } else {
    ""
  }
}

# Extract clean human-readable error messages from rclone --use-json-log stderr output.
export def _ydx-extract-rclone-error [stderr_text: string]: nothing -> string {
  let errs = $stderr_text
    | lines
    | each { |line|
      let trimmed = $line | str trim
      if ($trimmed | str starts-with "{") {
        try {
          let obj = $trimmed | from json
          let lvl = $obj.level? | default "" | str lowercase
          if $lvl == "error" {
            $obj.msg? | default "" | ansi strip | str trim
          } else {
            null
          }
        } catch { null }
      } else {
        null
      }
    }
    | compact
    | where { |m| $m | is-not-empty }
  if ($errs | is-not-empty) {
    $errs | uniq | str join "; "
  } else {
    $stderr_text
      | lines
      | where { |l| not (($l | str trim) =~ '^\{"ydx_status":') }
      | str join (char nl)
      | ansi strip
      | str trim
  }
}

# Remove cached subfolder bisync listing files so the next non-empty sync starts cleanly via resync.
def _ydx-clear-here-listings [workdir: string, sub_base: string]: nothing -> nothing {
  for sfx in [".path1.lst" ".path2.lst" ".path1.lst-new" ".path2.lst-new"] {
    let p = $workdir | path join ($sub_base + $sfx)
    if ($p | path exists) {
      rm --force $p
    }
  }
}

# Build argument vector for folder-scoped two-way rclone bisync (harmonious with hourly bisync).
export def _ydx-build-folder-rclone-args [
  local_dir: string       # Local subfolder directory
  remote_dst: string      # Remote subfolder spec (e.g. yandex:rel_dir or sandbox path)
  filters_file: string    # Deterministic per-folder filters file path
  workdir: string         # Bisync workdir holding subfolder *.path[12].lst listings
  --resync                # Perform --resync --resync-mode newer
  --dry-run               # Preview transfer without modifying files
  --force                 # Bypass bisync safety checks
  --max-delete: int = 100 # Delete limit percentage (100 permits small-folder deletions)
]: nothing -> list<string> {
  mut args = [
    "bisync"
    $local_dir
    $remote_dst
    "--workdir" $workdir
    "--filters-file" $filters_file
    "--compare" "size,modtime"
    "--ignore-listing-checksum"
    "--conflict-resolve" "newer"
    "--conflict-loser" "num"
    "--conflict-suffix" "conflict"
    "--max-delete" ($max_delete | into string)
    "--resilient"
    "--recover"
    "--max-lock" "50m"
    "--yandex-upload-wait" "2s"
    "--no-update-dir-modtime"
    "--skip-links"
    "--checkers" "16"
    "--transfers" "4"
    "--tpslimit" "10"
    "--tpslimit-burst" "20"
    "--stats-one-line"
  ]
  if $resync {
    $args = $args | append ["--resync" "--resync-mode" "newer"]
  }
  if $dry_run {
    $args = $args | append "--dry-run"
  }
  if $force {
    $args = $args | append "--force"
  }
  $args
}

# Shared Python helper preparing subfolder bisync workdir, main-listing seeding, and .md5 filters hash.
def _ydx-here-prep-py []: nothing -> string {
  r#'
import glob, hashlib, json, os, re, shutil, sys, tempfile

local_dir, remote_dst, rel_dir, flt_content, main_wd, here_wd, resync_s, dry_s = sys.argv[1:9]
explicit_resync = resync_s.lower() == "true"
dry_run = dry_s.lower() == "true"
rel_clean = rel_dir.strip("/")
local_clean = local_dir.rstrip("/")
rem_clean = remote_dst if remote_dst.endswith(":") else remote_dst.rstrip("/")

def sanitize(p):
    return re.sub(r'[\\/:?"<>|* \t\r\n]', "_", p)

def side_slug(p):
    if (not p.startswith("/")) and (":" in p):
        return sanitize(p)
    return "local_" + sanitize(p)

sub_base = f"{side_slug(local_clean)}..{side_slug(rem_clean)}"
flt_name = f"filters_{hashlib.sha256(rel_clean.encode('utf-8')).hexdigest()[:16]}.txt"
cur_md5 = hashlib.md5(flt_content.encode("utf-8")).hexdigest()

temp_dir = ""
if dry_run:
    temp_dir = tempfile.mkdtemp(prefix="ydx-here-dry-")
    work_wd = temp_dir
    for name in [sub_base + ".path1.lst", sub_base + ".path2.lst", flt_name, flt_name + ".md5"]:
        src = os.path.join(here_wd, name)
        if os.path.exists(src):
            shutil.copy2(src, os.path.join(work_wd, name))
else:
    os.makedirs(here_wd, exist_ok=True)
    work_wd = here_wd

flt_path = os.path.join(work_wd, flt_name)
md5_path = flt_path + ".md5"
sub_p1 = os.path.join(work_wd, sub_base + ".path1.lst")
sub_p2 = os.path.join(work_wd, sub_base + ".path2.lst")

def write_atomic(path, data_bytes):
    tmp_p = f"{path}.tmp.{os.getpid()}"
    with open(tmp_p, "wb") as fh:
        fh.write(data_bytes)
    os.replace(tmp_p, path)

def has_entries(path):
    if not os.path.exists(path):
        return False
    try:
        with open(path, "r", encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    except OSError:
        return False
    if not lines or not lines[0].startswith("# bisync listing v1"):
        return False
    return any(ln.strip() for ln in lines[1:])

def clear_md5():
    if os.path.exists(md5_path):
        os.remove(md5_path)

if explicit_resync:
    write_atomic(flt_path, flt_content.encode("utf-8"))
    clear_md5()
    print(json.dumps({"workdir": work_wd, "filters_file": flt_path, "needs_resync": True, "source": "explicit_resync", "temp_dir": temp_dir, "sub_base": sub_base}))
    sys.exit(0)

sub_valid = has_entries(sub_p1) and has_entries(sub_p2)
sub_mtime = min(os.path.getmtime(sub_p1), os.path.getmtime(sub_p2)) if sub_valid else -1.0

local_root = local_clean
if local_clean.endswith("/" + rel_clean):
    local_root = local_clean[:-(len(rel_clean) + 1)]
root_prefix = side_slug(local_root) + ".."

candidates = []
if os.path.isdir(main_wd):
    for p1 in glob.glob(os.path.join(main_wd, "*.path1.lst")):
        bn = os.path.basename(p1)
        if not bn.endswith(".path1.lst"):
            continue
        base = bn[:-len(".path1.lst")]
        p2 = os.path.join(main_wd, base + ".path2.lst")
        if has_entries(p1) and has_entries(p2):
            mt = min(os.path.getmtime(p1), os.path.getmtime(p2))
            pref = 1 if base.startswith(root_prefix) else 0
            candidates.append((pref, mt, p1, p2))

candidates.sort(key=lambda item: (item[0], item[1]), reverse=True)
main_pair = candidates[0] if candidates else None

if main_pair is not None and (not sub_valid or main_pair[1] > sub_mtime):
    _, _, mp1, mp2 = main_pair
    line_re = re.compile(r'^(.*? )(".*")$')
    prefix = rel_clean + "/"
    def extract(src_path):
        with open(src_path, "r", encoding="utf-8") as fh:
            lines = fh.read().splitlines()
        hdr = lines[0]
        entries = []
        for ln in lines[1:]:
            if not ln.strip():
                continue
            m = line_re.match(ln)
            if not m:
                continue
            try:
                p = json.loads(m.group(2))
            except ValueError:
                continue
            if p.startswith(prefix):
                sub_p = p[len(prefix):]
                entries.append(m.group(1) + json.dumps(sub_p, ensure_ascii=False))
        return hdr, entries
    h1, p1_entries = extract(mp1)
    h2, p2_entries = extract(mp2)
    if len(p1_entries) > 0 and len(p2_entries) > 0:
        write_atomic(sub_p1, ("\n".join([h1] + p1_entries) + "\n").encode("utf-8"))
        write_atomic(sub_p2, ("\n".join([h2] + p2_entries) + "\n").encode("utf-8"))
        write_atomic(flt_path, flt_content.encode("utf-8"))
        write_atomic(md5_path, cur_md5.encode("ascii"))
        print(json.dumps({"workdir": work_wd, "filters_file": flt_path, "needs_resync": False, "source": "seeded_from_main", "temp_dir": temp_dir, "sub_base": sub_base}))
        sys.exit(0)
    write_atomic(flt_path, flt_content.encode("utf-8"))
    clear_md5()
    print(json.dumps({"workdir": work_wd, "filters_file": flt_path, "needs_resync": True, "source": "new_subfolder_resync", "temp_dir": temp_dir, "sub_base": sub_base}))
    sys.exit(0)

if sub_valid:
    old_md5 = ""
    if os.path.exists(md5_path):
        with open(md5_path, "r", encoding="utf-8") as fh:
            old_md5 = fh.read().strip().lower()
    write_atomic(flt_path, flt_content.encode("utf-8"))
    if old_md5 == cur_md5:
        print(json.dumps({"workdir": work_wd, "filters_file": flt_path, "needs_resync": False, "source": "existing_sub", "temp_dir": temp_dir, "sub_base": sub_base}))
        sys.exit(0)
    clear_md5()
    print(json.dumps({"workdir": work_wd, "filters_file": flt_path, "needs_resync": True, "source": "filter_drift_resync", "temp_dir": temp_dir, "sub_base": sub_base}))
    sys.exit(0)

write_atomic(flt_path, flt_content.encode("utf-8"))
clear_md5()
print(json.dumps({"workdir": work_wd, "filters_file": flt_path, "needs_resync": True, "source": "initial_resync", "temp_dir": temp_dir, "sub_base": sub_base}))
'#
}

# Prepare folder bisync workdir by seeding from main bisync-workdir when available and tracking filter MD5.
export def _ydx-prepare-here-bisync [
  local_dir: string       # Local subfolder path
  remote_dst: string      # Remote subfolder spec
  rel_dir: string         # Normalized relative subfolder path
  filters_content: string # Scoped rclone filter file content
  main_workdir: string    # Full-root bisync workdir
  here_workdir: string    # Subfolder bisync workdir
  --resync                # Force explicit --resync
  --dry-run               # Isolate state in a temp directory without mutating here_workdir
]: nothing -> record {
  let py_script = _ydx-here-prep-py
  let res = ^python3 -c $py_script $local_dir $remote_dst $rel_dir $filters_content $main_workdir $here_workdir ($resync | into string) ($dry_run | into string) | complete
  if $res.exit_code != 0 {
    let err_text = $res.stderr | str trim
    return-error $"Failed to prepare subfolder bisync state for '($rel_dir)': ($err_text)"
  }
  $res.stdout | from json
}

# Build a self-contained Nushell script executed on peer hosts over SSH for two-way folder rclone bisync.
export def _ydx-build-remote-bisync-script [
  rel_dir: string             # Normalized relative folder path under sync root
  remote: string              # Remote spec (e.g. yandex:)
  filters_content: string     # Scoped rclone filter file content
  --resync                    # Force --resync --resync-mode newer on peer
  --dry-run                   # Preview peer bisync without modifying files or listings
  --force                     # Bypass active remote sync.lock and bisync safety checks
  --force-bisync              # Pass --force to rclone bisync only while still enforcing remote sync.lock
  --sync-from-remote          # Mirror remote cloud state into peer dir via rclone sync when remote is empty
  --no-wait                   # Fail fast immediately if remote sync.lock is active
  --wait-cycle-sec: int = 300 # Status check cycle duration in seconds when waiting on remote sync.lock
  --wait-poll-sec: float = 1.0 # Poll interval in seconds inside each remote wait cycle
]: nothing -> string {
  let rel_q = $rel_dir | to json
  let rem_src_q = (_ydx-remote-join $remote $rel_dir) | to json
  let flt_q = $filters_content | to json
  let prep_q = (_ydx-here-prep-py) | to json
  let resync_flag = if $resync { 'true' } else { 'false' }
  let dry_flag = if $dry_run { 'true' } else { 'false' }
  let force_flag = if $force { 'true' } else { 'false' }
  let force_bisync_flag = if ($force or $force_bisync) { 'true' } else { 'false' }
  let sync_from_remote_flag = if $sync_from_remote { 'true' } else { 'false' }
  let no_wait_flag = if $no_wait { 'true' } else { 'false' }
  let eff_cycle_sec = if $wait_cycle_sec > 0 { $wait_cycle_sec } else { 300 }
  let eff_poll_ms = (($wait_poll_sec * 1000.0) | math round | into int)
  let eff_poll_ms_safe = if $eff_poll_ms > 0 { $eff_poll_ms } else { 10 }

  [
    $"let rel_dir = ($rel_q)"
    $"let remote_src = ($rem_src_q)"
    $"let filters_content = ($flt_q)"
    $"let prep_py = ($prep_q)"
    $"let resync_flag = ($resync_flag)"
    $"let dry_run = ($dry_flag)"
    $"let force = ($force_flag)"
    $"let force_bisync = ($force_bisync_flag)"
    $"let sync_from_remote = ($sync_from_remote_flag)"
    $"let no_wait = ($no_wait_flag)"
    $"let wait_cycle_dur = ($eff_cycle_sec) * 1sec"
    $"let wait_poll_dur = ($eff_poll_ms_safe) * 1ms"
    'let extra_bins = [($env.HOME | path join ".cargo" "bin") "/usr/local/bin"]'
    'let eff_path = ($extra_bins | append $env.PATH | uniq)'
    'let local_root = ($env.HOME | path join "Yandex.Disk")'
    'let dest_dir = ($local_root | path join $rel_dir)'
    'let xdg = ($env.XDG_STATE_HOME? | default "")'
    'let state_base = if ($xdg | is-not-empty) { $xdg } else { $env.HOME | path join ".local" "state" }'
    'let state_dir = ($state_base | path join "ydx-rclone-sync")'
    'let main_workdir = ($state_dir | path join "bisync-workdir")'
    'let here_workdir = ($state_dir | path join "here-bisync-workdir")'
    'let lock_file = ($state_dir | path join "sync.lock")'
    'mut waited = false'
    'mut total_waited = 0.0'
    'if not $force {'
    '  loop {'
    '    if not ($lock_file | path exists) { break }'
    '    let raw_pid = (try { open --raw $lock_file | str trim } catch { "" })'
    '    let pid = (try { $raw_pid | into int } catch { -1 })'
    '    if not (($pid > 0) and (($"/proc/($pid)" | path exists))) { break }'
    '    if $no_wait {'
    '      print ({ ok: false, exit_code: 2, dest_dir: $dest_dir, stderr: $"remote sync.lock active for PID ($pid)" } | to json --raw)'
    '      exit 2'
    '    }'
    '    if $pid == $nu.pid {'
    '      print ({ ok: false, exit_code: 2, dest_dir: $dest_dir, stderr: $"Cannot wait for sync.lock held by current process PID ($pid)" } | to json --raw)'
    '      exit 2'
    '    }'
    '    let wt0 = date now'
    '    mut cycles = 0'
    '    mut next_cyc = $wt0 + $wait_cycle_dur'
    '    mut last_pid = $pid'
    '    print -e ({ ydx_status: "waiting", pid: $last_pid, elapsed_sec: 0.0, cycle: $cycles } | to json --raw)'
    '    loop {'
    '      if not ($lock_file | path exists) { break }'
    '      let rp = (try { open --raw $lock_file | str trim } catch { "" })'
    '      let cp = (try { $rp | into int } catch { -1 })'
    '      if not (($cp > 0) and (($"/proc/($cp)" | path exists))) { break }'
    '      if $cp == $nu.pid {'
    '        print ({ ok: false, exit_code: 2, dest_dir: $dest_dir, stderr: $"Cannot wait for sync.lock held by current process PID ($cp)" } | to json --raw)'
    '        exit 2'
    '      }'
    '      let pid_changed = ($cp != $last_pid)'
    '      $last_pid = $cp'
    '      let now = date now'
    '      let cycle_tick = ($now >= $next_cyc)'
    '      if $cycle_tick {'
    '        $cycles = $cycles + 1'
    '        $next_cyc = $now + $wait_cycle_dur'
    '      }'
    '      if $cycle_tick or $pid_changed {'
    '        let el_s = (($now - $wt0) / 1sec | math round --precision 1)'
    '        print -e ({ ydx_status: "waiting", pid: $last_pid, elapsed_sec: $el_s, cycle: $cycles } | to json --raw)'
    '      }'
    '      sleep $wait_poll_dur'
    '    }'
    '    $waited = true'
    '    $total_waited = $total_waited + (((date now) - $wt0) / 1sec)'
    '  }'
    '}'
    'let waited_sec = ($total_waited | math round --precision 2)'
    'let dir_existed_before_mkdir = ($dest_dir | path exists)'
    'mkdir $state_dir'
    '^chmod 700 $state_dir | complete | ignore'
    'let tmp_lock = ($state_dir | path join $"sync.lock.tmp.($nu.pid)")'
    'try {'
    '  $"($nu.pid)(char nl)" | save --force $tmp_lock'
    '  mv --force $tmp_lock $lock_file'
    '  if (not $dry_run) and (not ($dest_dir | path exists)) { mkdir $dest_dir }'
    '  if (not $dry_run) { mkdir $here_workdir }'
    '  let prep_out = (^python3 -c $prep_py $dest_dir $remote_src $rel_dir $filters_content $main_workdir $here_workdir ($resync_flag | into string) ($dry_run | into string) | complete)'
    '  if $prep_out.exit_code != 0 {'
    '    print ({ ok: false, exit_code: $prep_out.exit_code, dest_dir: $dest_dir, stderr: ($prep_out.stderr | str trim) } | to json --raw)'
    '    exit $prep_out.exit_code'
    '  }'
    '  let prep = ($prep_out.stdout | from json)'
    '  try {'
    '    mut parity_synced = false'
    '    if $waited and (not $resync_flag) and (not $sync_from_remote) and $dir_existed_before_mkdir {'
    '      print -e ({ ydx_status: "verifying" } | to json --raw)'
    '      let loc_r = (with-env { PATH: $eff_path } { ^rclone lsjson -R --files-only --no-mimetype --skip-links --filter-from $prep.filters_file $dest_dir | complete })'
    '      let rem_r = (with-env { PATH: $eff_path } { ^rclone lsjson -R --files-only --no-mimetype --skip-links --filter-from $prep.filters_file $remote_src | complete })'
    '      if ($loc_r.exit_code == 0) and ($rem_r.exit_code == 0) {'
    '        let loc_e = (try { $loc_r.stdout | from json } catch { null })'
    '        let rem_e = (try { $rem_r.stdout | from json } catch { null })'
    '        if ($loc_e != null) and ($rem_e != null) and (($loc_e | describe) =~ "^(list|table)") and (($rem_e | describe) =~ "^(list|table)") and (($loc_e | length) == ($rem_e | length)) {'
    '          let lcnt = ($loc_e | length)'
    '          if $lcnt == 0 {'
    '            $parity_synced = true'
    '          } else {'
    '            let ls_e = ($loc_e | sort-by { |e| $e.Path? | default "" | into string })'
    '            let rs_e = ($rem_e | sort-by { |e| $e.Path? | default "" | into string })'
    '            mut all_ok = true'
    '            for i in 0..<$lcnt {'
    '              let le = ($ls_e | get $i)'
    '              let re = ($rs_e | get $i)'
    '              if (($le.Path? | default "" | into string) != ($re.Path? | default "" | into string)) { $all_ok = false; break }'
    '              if (($le.Size? | default (-1) | into int) != ($re.Size? | default (-2) | into int)) { $all_ok = false; break }'
    '              let ldt = (try { ($le.ModTime? | default "" | into string) | into datetime } catch { null })'
    '              let rdt = (try { ($re.ModTime? | default "" | into string) | into datetime } catch { null })'
    '              if ($ldt == null) or ($rdt == null) { $all_ok = false; break }'
    '              let df = ($ldt - $rdt)'
    '              let adf = (if $df < 0sec { 0sec - $df } else { $df })'
    '              if $adf > 2sec { $all_ok = false; break }'
    '            }'
    '            $parity_synced = $all_ok'
    '          }'
    '        }'
    '      }'
    '      if not $parity_synced {'
    '        print -e ({ ydx_status: "syncing" } | to json --raw)'
    '      }'
    '    }'
    '    if $parity_synced {'
    '      print ({ ok: true, exit_code: 0, dest_dir: $dest_dir, resync: false, source: "skipped_after_wait", skipped: true, waited_sec: $waited_sec } | to json --raw)'
    '    } else {'
    '      if (not $dry_run) { with-env { PATH: $eff_path } { ^rclone mkdir $remote_src | complete | ignore } }'
    '      if $sync_from_remote {'
    '        let base_sargs = ["sync" $remote_src $dest_dir "--filter-from" $prep.filters_file "--stats" "200ms" "--stats-one-line" "--stats-log-level" "NOTICE" "--use-json-log"]'
    '        let sargs = if $dry_run { $base_sargs | append "--dry-run" } else { $base_sargs }'
    '        let rc_code = (with-env { PATH: $eff_path } { try { ^rclone ...$sargs o> /dev/null; 0 } catch { $env.LAST_EXIT_CODE? | default 1 } })'
    '        if ($rc_code == 0) and (not $dry_run) {'
    '          for sfx in [".path1.lst" ".path2.lst" ".path1.lst-new" ".path2.lst-new"] {'
    '            let lp = ($here_workdir | path join ($prep.sub_base + $sfx))'
    '            if ($lp | path exists) { rm --force $lp }'
    '          }'
    '        }'
    '        print ({ ok: ($rc_code == 0), exit_code: $rc_code, dest_dir: $dest_dir, resync: false, source: "sync_from_remote", skipped: false, waited_sec: $waited_sec } | to json --raw)'
    '        if $rc_code != 0 { exit $rc_code }'
    '      } else {'
    '        let base_args = ["bisync" $dest_dir $remote_src "--workdir" $prep.workdir "--filters-file" $prep.filters_file "--compare" "size,modtime" "--ignore-listing-checksum" "--conflict-resolve" "newer" "--conflict-loser" "num" "--conflict-suffix" "conflict" "--max-delete" "100" "--resilient" "--recover" "--max-lock" "50m" "--yandex-upload-wait" "2s" "--no-update-dir-modtime" "--skip-links" "--checkers" "16" "--transfers" "4" "--tpslimit" "10" "--tpslimit-burst" "20" "--stats" "200ms" "--stats-one-line" "--stats-log-level" "NOTICE" "--use-json-log"]'
    '        let r_args = if $prep.needs_resync { $base_args | append ["--resync" "--resync-mode" "newer"] } else { $base_args }'
    '        let d_args = if $dry_run { $r_args | append "--dry-run" } else { $r_args }'
    '        let args = if $force_bisync { $d_args | append "--force" } else { $d_args }'
    '        let rc_code = (with-env { PATH: $eff_path } { try { ^rclone ...$args o> /dev/null; 0 } catch { $env.LAST_EXIT_CODE? | default 1 } })'
    '        print ({ ok: ($rc_code == 0), exit_code: $rc_code, dest_dir: $dest_dir, resync: $prep.needs_resync, source: $prep.source, skipped: false, waited_sec: $waited_sec } | to json --raw)'
    '        if $rc_code != 0 { exit $rc_code }'
    '      }'
    '    }'
    '  } finally {'
    '    if ($prep.temp_dir | is-not-empty) and ($prep.temp_dir | path exists) { rm -rf $prep.temp_dir }'
    '  }'
    '} finally {'
    '  let cur_pid = (try { open --raw $lock_file | str trim } catch { "" })'
    '  if $cur_pid == ($nu.pid | into string) { rm --force $lock_file }'
    '}'
  ] | str join (char nl)
}

# Build SSH argument vector for `_ydx-run-remote-bisync` including keepalives for long lock waits.
export def _ydx-build-remote-bisync-ssh-args [
  user: string       # SSH username
  ip: string         # Resolved peer IP address
  remote_cmd: string # Remote Nushell launcher string
]: nothing -> list<string> {
  [
    "-o" "BatchMode=yes"
    "-o" "ConnectTimeout=10"
    "-o" "ServerAliveInterval=30"
    "-o" "ServerAliveCountMax=6"
    "--"
    $"($user)@($ip)"
    $remote_cmd
  ]
}

# Dispatch a folder-scoped two-way bisync script to a peer host via SSH (or YDX_TEST_SSH_RUNNER in tests).
def _ydx-run-remote-bisync [
  target: record           # { alias, hostname }
  ip: string               # Resolved peer IP address
  user: string             # SSH username
  remote_script: string    # Self-contained Nushell bisync script
  --stats-log: string = "" # Optional path capturing live stderr JSON stats over SSH
]: nothing -> record {
  let start_ts = date now
  let test_runner = $env.YDX_TEST_SSH_RUNNER? | default "" | str trim
  let res = if ($test_runner | is-not-empty) {
    $remote_script | ^$test_runner $user $ip $target.alias $target.hostname | complete
  } else {
    if ($user | str trim | is-empty) {
      return-error $"SSH username is empty for peer '($target.alias)' \(($ip)\); pass --user or set USER."
    }
    let remote_cmd = 'let s = (open --raw /dev/stdin); let f = (mktemp --suffix .nu); $s | save -f $f; try { ^$nu.current-exe --no-config-file --no-std-lib $f } finally { rm -f $f }'
    let ssh_args = _ydx-build-remote-bisync-ssh-args $user $ip $remote_cmd
    if ($stats_log | is-not-empty) {
      let r = do { $remote_script | ^ssh ...$ssh_args e> $stats_log } | complete
      let err_body = try { open --raw $stats_log } catch { "" }
      { exit_code: $r.exit_code, stdout: $r.stdout, stderr: $err_body }
    } else {
      $remote_script | ^ssh ...$ssh_args | complete
    }
  }
  let dur = ((date now) - $start_ts) / 1sec | math round --precision 2
  let json_line = $res.stdout | lines | where { |l| ($l | str trim | str starts-with "{") } | last | default ""
  let parsed = if ($json_line | is-not-empty) {
    try { $json_line | from json } catch { {} }
  } else {
    {}
  }
  let real_stderr = $res.stderr
    | lines
    | where { |l| not (($l | str trim) =~ '^\{"ydx_status":') }
    | str join (char nl)
    | str trim
  let parsed_stderr = $parsed.stderr? | default "" | into string | str trim
  let err_msg = if $res.exit_code == 0 {
    ""
  } else if ($real_stderr | is-not-empty) {
    $real_stderr
  } else if ($parsed_stderr | is-not-empty) {
    $parsed_stderr
  } else {
    $res.stdout | str trim
  }
  {
    alias: $target.alias
    hostname: $target.hostname
    ip: $ip
    ok: ($res.exit_code == 0)
    exit_code: $res.exit_code
    duration_sec: $dur
    skipped: ($parsed.skipped? | default false | into bool)
    waited_sec: ($parsed.waited_sec? | default 0.0 | into float)
    error: $err_msg
  }
}

# Build a self-contained Nushell script executed inside a peer's synced objective directory.
export def _ydx-build-remote-cmd-script [
  rel_dir: string    # Normalized relative folder path under ~/Yandex.Disk
  remote_cmd: string # Verbatim Nushell command or pipeline to execute
]: nothing -> string {
  let rel_q = $rel_dir | to json
  [
    $"let rel_dir = ($rel_q)"
    'let dest_dir = ($env.HOME | path join "Yandex.Disk" $rel_dir)'
    'if not ($dest_dir | path exists) {'
    '  error make { msg: $"Remote objective directory does not exist: ($dest_dir)" }'
    '}'
    'cd $dest_dir'
    $remote_cmd
  ] | str join (char nl)
}

# Build SSH argument vector and transport mode for `_ydx-run-remote-cmd`.
# When an interactive TTY is present and the base64 script fits safely in argv, allocate a remote PTY (`-t`)
# without piping stdin so `/dev/tty`, live TUI/ETA bars, and Ctrl-C propagation work cleanly.
export def _ydx-build-remote-cmd-ssh-args [
  user: string          # SSH username
  ip: string            # Resolved peer IP address
  remote_script: string # Script built by _ydx-build-remote-cmd-script
  --tty                 # Allocate a remote PTY via `ssh -t` and base64-encoded launcher
]: nothing -> record<use_stdin: bool, args: list<string>> {
  let b64 = $remote_script | encode utf-8 | encode base64
  let use_pty = $tty and (($b64 | str length) <= 65536)
  if $use_pty {
    let launcher = 'let f = (mktemp --suffix .nu); "' + $b64 + '" | decode base64 | decode utf-8 | save -f $f; try { ^$nu.current-exe --config ($env.HOME | path join ".config" "nushell" "config.nu") --env-config ($env.HOME | path join ".config" "nushell" "env.nu") $f } finally { rm -f $f }'
    {
      use_stdin: false
      args: ["-t" "-o" "BatchMode=yes" "-o" "ConnectTimeout=10" "-o" "LogLevel=ERROR" "--" ($user + "@" + $ip) $launcher]
    }
  } else {
    let launcher = 'let s = (open --raw /dev/stdin); let f = (mktemp --suffix .nu); $s | save -f $f; try { ^$nu.current-exe --config ($env.HOME | path join ".config" "nushell" "config.nu") --env-config ($env.HOME | path join ".config" "nushell" "env.nu") $f } finally { rm -f $f }'
    {
      use_stdin: true
      args: ["-o" "BatchMode=yes" "-o" "ConnectTimeout=10" "--" ($user + "@" + $ip) $launcher]
    }
  }
}

# Execute a post-sync Nushell script on a peer over SSH with live terminal output streaming.
def _ydx-run-remote-cmd [
  target: record        # { alias, hostname }
  ip: string            # Resolved peer IP address
  user: string          # SSH username
  remote_script: string # Script built by _ydx-build-remote-cmd-script
]: nothing -> record {
  let start_ts = date now
  let cmd_runner = $env.YDX_TEST_SSH_CMD_RUNNER? | default "" | str trim
  let fallback_runner = $env.YDX_TEST_SSH_RUNNER? | default "" | str trim
  let test_runner = if ($cmd_runner | is-not-empty) { $cmd_runner } else { $fallback_runner }

  let exit_code = if ($test_runner | is-not-empty) {
    try {
      $remote_script | ^$test_runner $user $ip $target.alias $target.hostname "remote-cmd"
      0
    } catch {
      $env.LAST_EXIT_CODE? | default 1
    }
  } else {
    if ($user | str trim | is-empty) {
      return-error ("SSH username is empty for peer '" + $target.alias + "' (" + $ip + "); pass --user or set USER.")
    }
    let has_tty = (is-terminal --stdin) and (is-terminal --stdout)
    let ssh_spec = _ydx-build-remote-cmd-ssh-args $user $ip $remote_script --tty=$has_tty
    try {
      if $ssh_spec.use_stdin {
        $remote_script | ^ssh ...$ssh_spec.args
      } else {
        ^ssh ...$ssh_spec.args
      }
      0
    } catch {
      $env.LAST_EXIT_CODE? | default 1
    }
  }

  let dur = ((date now) - $start_ts) / 1sec | math round --precision 2
  {
    ok: ($exit_code == 0)
    exit_code: $exit_code
    duration_sec: $dur
    error: (if $exit_code == 0 { "" } else { $"remote command exited with code ($exit_code)" })
  }
}

# Escape markup brackets so dynamic paths/errors do not break nu-rich inline markup.
def _ydx-rich-escape [text: string]: nothing -> string {
  $text | str replace --all "[" '\['
}

# Print a styled nu-rich section rule with plain-text fallback.
def _ydx-ui-rule [
  title: string
  --style: string = "bold cyan"
  --quiet
]: nothing -> nothing {
  if $quiet { return }
  try {
    print (rich rule $title --style $style)
  } catch {
    print $"=== ($title) ==="
  }
}

# Print an inline nu-rich markup line with plain-text fallback.
def _ydx-ui-print [
  markup: string
  plain: string
  --quiet
]: nothing -> nothing {
  if $quiet { return }
  try {
    rich print $markup
  } catch {
    print $plain
  }
}

# Print a rounded nu-rich summary panel with plain-text fallback.
def _ydx-ui-panel [
  body: string
  title: string
  --border-style: string = "green"
  --quiet
]: nothing -> nothing {
  if $quiet { return }
  try {
    print ($body | rich panel --title $title --box rounded --border-style $border_style)
  } catch {
    print $"[($title)](char nl)($body)"
  }
}

# Format a transferred/total byte ratio with magnitude-appropriate binary units.
export def _ydx-format-transfer-ratio [
  done_b: int  # Transferred byte count
  total_b: int # Total byte count
]: nothing -> string {
  if $total_b <= 0 {
    return ""
  }
  if $total_b >= 1073741824 {
    let d = (($done_b | into float) / 1073741824.0) | math round --precision 2
    let t = (($total_b | into float) / 1073741824.0) | math round --precision 2
    $"($d)/($t) GiB"
  } else if $total_b >= 1048576 {
    let d = (($done_b | into float) / 1048576.0) | math round --precision 1
    let t = (($total_b | into float) / 1048576.0) | math round --precision 1
    $"($d)/($t) MiB"
  } else {
    let d = (($done_b | into float) / 1024.0) | math round --precision 0 | into int
    let t = (($total_b | into float) / 1024.0) | math round --precision 0 | into int
    $"($d)/($t) KiB"
  }
}

# Format a bytes-per-second transfer rate using binary units.
export def _ydx-format-speed [
  bps: float # Transfer rate in bytes per second
]: nothing -> string {
  if $bps <= 0.0 {
    return ""
  }
  if $bps >= 1073741824.0 {
    let v = ($bps / 1073741824.0) | math round --precision 2
    $"($v) GiB/s"
  } else if $bps >= 1048576.0 {
    let v = ($bps / 1048576.0) | math round --precision 1
    $"($v) MiB/s"
  } else if $bps >= 1024.0 {
    let v = ($bps / 1024.0) | math round --precision 0 | into int
    $"($v) KiB/s"
  } else {
    let v = $bps | math round --precision 0 | into int
    $"($v) B/s"
  }
}

# Build the trailing ratio and speed suffix for a finished or failed progress bar from parsed rclone stats.
export def _ydx-format-progress-suffix [
  prog: record               # Parsed record from _ydx-parse-rclone-progress
  --succeeded                # Clamp displayed completed count to total when the step exited 0
  --duration-sec: float = 0.0 # Optional elapsed step seconds fallback when transferTime is absent
  --speed-icon: string = ""  # Optional direction glyph (e.g. "↑" or "↓")
]: nothing -> string {
  let total_b = $prog.total_bytes? | default 0 | into int
  if $total_b > 0 {
    let done_b = if $succeeded { $total_b } else { $prog.bytes? | default 0 | into int }
    let ratio = (_ydx-format-transfer-ratio $done_b $total_b)
    let t_time = $prog.transfer_time? | default 0.0 | into float
    let raw_sp = $prog.speed_bps? | default 0.0 | into float
    let avg_bps = if ($done_b > 0) and ($t_time > 0.0) {
      ($done_b | into float) / $t_time
    } else if ($done_b > 0) and ($duration_sec > 0.0) {
      ($done_b | into float) / $duration_sec
    } else {
      $raw_sp
    }
    let sp_str = (_ydx-format-speed $avg_bps)
    if ($sp_str | is-not-empty) {
      let icon_pfx = if ($speed_icon | is-not-empty) { $"($speed_icon) " } else { "" }
      return $"($ratio) · ($icon_pfx)($sp_str)"
    }
    return $ratio
  }
  let total_c = $prog.total_checks? | default 0 | into int
  if $total_c > 0 {
    let done_c = if $succeeded { $total_c } else { $prog.checks? | default 0 | into int }
    return $"($done_c)/($total_c) checked"
  }
  ""
}

# Print a completed/failed nu-rich progress bar line with plain-text fallback.
def _ydx-ui-progress [
  description: string
  --completed: int = 100
  --total: int = 100
  --style: string = "green"
  --suffix: string = ""
  --quiet
]: nothing -> nothing {
  if $quiet { return }
  let cols = try { (term size).columns - 1 } catch { 76 }
  let base_cap = ([$cols 96] | math min)
  let done_clamped = ([$completed 0] | math max)
  let tot_eff = if $total <= 0 { 1 } else { $total }
  let raw_ratio_len = ($"($done_clamped)/($tot_eff)" | str length)
  let diff_w = if ($suffix | is-not-empty) { ($suffix | str length) - $raw_ratio_len } else { 0 }
  let extra_w = ([$diff_w 0] | math max)
  let adj = $base_cap - $extra_w
  let w = ([$adj 40] | math max)
  let pct_raw = ((($done_clamped | into float) / ($tot_eff | into float)) * 100.0 | math round | into int)
  let pct_p0 = ([$pct_raw 0] | math max)
  let pct_s = ([$pct_p0 100] | math min)
  try {
    let line = (rich progress --completed $completed --total $total --description $description --style $style --width $w)
    let repl = if ($suffix | is-not-empty) { $" ($suffix)" } else { "" }
    print ($line | str replace --regex '\s+\d+/\d+$' $repl)
  } catch {
    let tail = if ($suffix | is-not-empty) { $" ($suffix)" } else { "" }
    if $completed >= $total {
      print $"($description) [██████████] 100%($tail)"
    } else {
      print $"($description) [░░░░░░░░░░] ($pct_s)%($tail)"
    }
  }
}

# Parse the latest rclone --use-json-log stats line for progress percentage, counts, speed, and transfer direction.
export def _ydx-parse-rclone-progress [
  log_text: string          # Raw stderr/log text from rclone --use-json-log
  --local-path: string = "" # Optional local folder path for accurate upload/download detection
]: nothing -> record<pct: any, bytes: int, total_bytes: int, checks: int, total_checks: int, speed_bps: float, transfer_time: float, dir_icon: string> {
  let lp = $local_path | str trim --right --char "/"
  mut saw_up = false
  mut saw_down = false
  mut latest_bytes_st: any = null
  mut latest_checks_st: any = null
  for line in ($log_text | lines) {
    let trimmed = $line | str trim
    if not ($trimmed | str starts-with "{") { continue }
    let parsed = try { $trimmed | from json } catch { null }
    if $parsed == null { continue }
    let st = $parsed.stats? | default null
    if $st == null { continue }
    for x in ($st.transferring? | default []) {
      let sf = ($x.srcFs? | default "" | into string | str trim --right --char "/")
      let df = ($x.dstFs? | default "" | into string | str trim --right --char "/")
      if ($lp | is-not-empty) {
        if ($sf | str ends-with $lp) { $saw_up = true }
        if ($df | str ends-with $lp) { $saw_down = true }
      } else {
        let s_loc = $sf | str starts-with "local"
        let d_loc = $df | str starts-with "local"
        if $s_loc and (not $d_loc) { $saw_up = true }
        if $d_loc and (not $s_loc) { $saw_down = true }
      }
    }
    if ($st.totalBytes? | default 0 | into int) > 0 {
      $latest_bytes_st = $st
    } else if ($st.totalChecks? | default 0 | into int) > 0 {
      $latest_checks_st = $st
    }
  }
  let dir_icon = if $saw_up and $saw_down { "⇅" } else if $saw_up { "↑" } else if $saw_down { "↓" } else { "⇅" }
  let st = if $latest_bytes_st != null { $latest_bytes_st } else { $latest_checks_st }
  if $st == null {
    return { pct: null, bytes: 0, total_bytes: 0, checks: 0, total_checks: 0, speed_bps: 0.0, transfer_time: 0.0, dir_icon: "" }
  }
  let total_b = $st.totalBytes? | default 0 | into int
  let done_b = $st.bytes? | default 0 | into int
  let total_c = $st.totalChecks? | default 0 | into int
  let done_c = $st.checks? | default 0 | into int
  if $total_b > 0 {
    let raw_pct = ((($done_b | into float) / ($total_b | into float)) * 100.0 | math floor | into int)
    let p0 = ([$raw_pct 0] | math max)
    let clamped = ([$p0 100] | math min)
    let top_sp = $st.speed? | default 0.0 | into float
    let t_time = $st.transferTime? | default 0.0 | into float
    let xfer_sp = try {
      $st.transferring? | default [] | each { |x| $x.speed? | default 0.0 | into float } | math sum
    } catch {
      0.0
    }
    let sp_bps = if $top_sp > 0.0 {
      $top_sp
    } else if $xfer_sp > 0.0 {
      $xfer_sp
    } else if ($done_b > 0) and ($t_time > 0.0) {
      ($done_b | into float) / $t_time
    } else {
      0.0
    }
    return {
      pct: $clamped
      bytes: $done_b
      total_bytes: $total_b
      checks: $done_c
      total_checks: $total_c
      speed_bps: $sp_bps
      transfer_time: $t_time
      dir_icon: $dir_icon
    }
  }
  if $total_c > 0 {
    let raw_pct = ((($done_c | into float) / ($total_c | into float)) * 100.0 | math floor | into int)
    let p0 = ([$raw_pct 0] | math max)
    let clamped = ([$p0 100] | math min)
    return {
      pct: $clamped
      bytes: 0
      total_bytes: 0
      checks: $done_c
      total_checks: $total_c
      speed_bps: 0.0
      transfer_time: 0.0
      dir_icon: ""
    }
  }
  { pct: null, bytes: 0, total_bytes: 0, checks: 0, total_checks: 0, speed_bps: 0.0, transfer_time: 0.0, dir_icon: "" }
}

# Parse the latest ydx_status JSON event emitted over stderr by remote bisync scripts.
export def _ydx-parse-ydx-status [
  log_text: string # Raw stderr/log text from remote bisync script
]: nothing -> any {
  let lines_rev = $log_text | lines | reverse
  for line in $lines_rev {
    let trimmed = $line | str trim
    if not ($trimmed | str starts-with "{") { continue }
    let parsed = try { $trimmed | from json } catch { null }
    if $parsed == null { continue }
    let st = $parsed.ydx_status? | default "" | into string
    if $st in ["waiting" "verifying" "syncing"] {
      return {
        status: $st
        pid: ($parsed.pid? | default (-1) | into int)
        elapsed_sec: ($parsed.elapsed_sec? | default 0.0 | into float)
        cycle: ($parsed.cycle? | default 0 | into int)
      }
    }
  }
  null
}

# Run work while animating a 0%->99% progress bar on a TTY using live rclone JSON stats (0% scanning until stats arrive; builtin-only inside job spawn).
def _ydx-ui-run-with-bar [
  label: string
  work: closure
  --stats-log: string = ""
  --style: string = "cyan"
  --speed-icon: string = "⇅"
  --local-path: string = ""
  --quiet
]: nothing -> any {
  if $quiet or (not (is-terminal --stdout)) {
    return (do $work)
  }
  let lbl = $label
  let stats_file = $stats_log
  let sp_icon = $speed_icon
  let lp = $local_path | str trim --right --char "/"
  let bar_ansi = if $style == "yellow" { ansi yellow } else if $style == "red" { ansi red } else { ansi cyan }
  let dim_ansi = ansi dark_gray
  let rst = ansi reset
  let t0 = date now
  let esc = "\u{1b}"
  print --raw -n $"(ansi cursor_off)($esc)[?7l"
  let job_id = job spawn {
    let bar_w = 28
    let spin_frames = ["⠋" "⠙" "⠹" "⠸" "⠼" "⠴" "⠦" "⠧" "⠇" "⠏"]
    let spin_len = ($spin_frames | length)
    mut frame_i: int = 0
    mut phase: string = "scan"
    mut pct: int = 0
    mut done_b: int = 0
    mut total_b: int = 0
    mut done_c: int = 0
    mut total_c: int = 0
    mut speed_bps: float = 0.0
    mut saw_up: bool = false
    mut saw_down: bool = false
    mut live_icon: string = $sp_icon
    mut wait_pid: int = -1
    mut wait_cycle: int = 0
    loop {
      let elapsed = ((date now) - $t0) / 1sec
      let elapsed_str = $elapsed | math round --precision 1
      if ($stats_file | is-not-empty) and ($stats_file | path exists) {
        let tail = try { open --raw $stats_file | lines | last 16 | reverse } catch { [] }
        for ln in $tail {
          let tr = $ln | str trim
          if not ($tr | str starts-with "{") { continue }
          let obj = try { $tr | from json } catch { null }
          if $obj == null { continue }
          let yst = $obj.ydx_status? | default "" | into string
          if $yst == "waiting" {
            $phase = "waiting"
            $wait_pid = ($obj.pid? | default (-1) | into int)
            $wait_cycle = ($obj.cycle? | default 0 | into int)
            break
          } else if $yst == "verifying" {
            $phase = "verifying"
            break
          } else if $yst == "syncing" {
            $phase = "scan"
            break
          }
          let st = $obj.stats? | default null
          if $st == null { continue }
          let tb = $st.totalBytes? | default 0 | into int
          let db = $st.bytes? | default 0 | into int
          if $tb > 0 {
            let rp = ((($db | into float) / ($tb | into float)) * 100.0 | math floor | into int)
            let p0 = ([$rp 0] | math max)
            let top_sp = $st.speed? | default 0.0 | into float
            let t_time = $st.transferTime? | default 0.0 | into float
            let xfers = $st.transferring? | default []
            for x in $xfers {
              let sf = ($x.srcFs? | default "" | into string | str trim --right --char "/")
              let df = ($x.dstFs? | default "" | into string | str trim --right --char "/")
              if ($lp | is-not-empty) {
                if ($sf | str ends-with $lp) { $saw_up = true }
                if ($df | str ends-with $lp) { $saw_down = true }
              } else {
                let s_loc = $sf | str starts-with "local"
                let d_loc = $df | str starts-with "local"
                if $s_loc and (not $d_loc) { $saw_up = true }
                if $d_loc and (not $s_loc) { $saw_down = true }
              }
            }
            $live_icon = if $saw_up and $saw_down { "⇅" } else if $saw_up { "↑" } else if $saw_down { "↓" } else { $sp_icon }
            let xfer_sp = try {
              $xfers | each { |x| $x.speed? | default 0.0 | into float } | math sum
            } catch {
              0.0
            }
            $speed_bps = if $top_sp > 0.0 {
              $top_sp
            } else if $xfer_sp > 0.0 {
              $xfer_sp
            } else if ($db > 0) and ($t_time > 0.0) {
              ($db | into float) / $t_time
            } else {
              0.0
            }
            $phase = "bytes"
            $pct = ([$p0 99] | math min)
            $done_b = $db
            $total_b = $tb
            break
          }
          let tc = $st.totalChecks? | default 0 | into int
          let dc = $st.checks? | default 0 | into int
          if $tc > 0 {
            let rp = ((($dc | into float) / ($tc | into float)) * 100.0 | math floor | into int)
            let p0 = ([$rp 0] | math max)
            $phase = "checks"
            $pct = ([$p0 99] | math min)
            $done_c = $dc
            $total_c = $tc
            $speed_bps = 0.0
            break
          }
          $phase = "scan"
          $pct = 0
          $done_b = 0
          $total_b = 0
          $done_c = 0
          $total_c = 0
          $speed_bps = 0.0
          break
        }
      }
      let line = if $phase == "waiting" {
        let spin = ($spin_frames | get ($frame_i mod $spin_len))
        let empty_all = 0..<$bar_w | each { "━" } | str join
        let cyc_tag = if $wait_cycle > 0 { $", cycle ($wait_cycle)" } else { "" }
        $"($bar_ansi)($spin)($rst) ($lbl) ($dim_ansi)($empty_all)($rst)  0% waiting for PID ($wait_pid)($cyc_tag)... \(($elapsed_str)s\)"
      } else if $phase == "verifying" {
        let spin = ($spin_frames | get ($frame_i mod $spin_len))
        let empty_all = 0..<$bar_w | each { "━" } | str join
        $"($bar_ansi)($spin)($rst) ($lbl) ($dim_ansi)($empty_all)($rst)  0% verifying folder parity... \(($elapsed_str)s\)"
      } else if $phase == "scan" {
        let spin = ($spin_frames | get ($frame_i mod $spin_len))
        let empty_all = 0..<$bar_w | each { "━" } | str join
        $"($bar_ansi)($spin)($rst) ($lbl) ($dim_ansi)($empty_all)($rst)  0% scanning... \(($elapsed_str)s\)"
      } else {
        let filled = ((($pct | into float) / 100.0 * ($bar_w | into float)) | math floor | into int)
        let empty = $bar_w - $filled
        let head = if ($filled > 0) and ($filled < $bar_w) { "╸" } else { "" }
        let body_n = if $head == "" { $filled } else { $filled - 1 }
        let filled_str = if $body_n > 0 { 0..<$body_n | each { "━" } | str join } else { "" }
        let empty_str = if $empty > 0 { 0..<$empty | each { "━" } | str join } else { "" }
        if $phase == "checks" {
          $"($lbl) ($bar_ansi)($filled_str)($head)($dim_ansi)($empty_str)($rst)  ($pct)% \(($elapsed_str)s\) ($done_c)/($total_c) checked"
        } else {
          let size_str = if $total_b >= 1073741824 {
            let d = (($done_b | into float) / 1073741824.0) | math round --precision 2
            let t = (($total_b | into float) / 1073741824.0) | math round --precision 2
            $"($d)/($t) GiB"
          } else if $total_b >= 1048576 {
            let d = (($done_b | into float) / 1048576.0) | math round --precision 1
            let t = (($total_b | into float) / 1048576.0) | math round --precision 1
            $"($d)/($t) MiB"
          } else {
            let d = (($done_b | into float) / 1024.0) | math round --precision 0 | into int
            let t = (($total_b | into float) / 1024.0) | math round --precision 0 | into int
            $"($d)/($t) KiB"
          }
          let sp_str = if $speed_bps >= 1073741824.0 {
            let v = ($speed_bps / 1073741824.0) | math round --precision 2
            $"($v) GiB/s"
          } else if $speed_bps >= 1048576.0 {
            let v = ($speed_bps / 1048576.0) | math round --precision 1
            $"($v) MiB/s"
          } else if $speed_bps >= 1024.0 {
            let v = ($speed_bps / 1024.0) | math round --precision 0 | into int
            $"($v) KiB/s"
          } else if $speed_bps > 0.0 {
            let v = $speed_bps | math round --precision 0 | into int
            $"($v) B/s"
          } else {
            ""
          }
          let icon_pfx = if ($live_icon | is-not-empty) { $"($live_icon) " } else { "" }
          let sp_tail = if ($sp_str | is-not-empty) { $" · ($icon_pfx)($sp_str)" } else { "" }
          $"($lbl) ($bar_ansi)($filled_str)($head)($dim_ansi)($empty_str)($rst)  ($pct)% \(($elapsed_str)s\) ($size_str)($sp_tail)"
        }
      }
      $frame_i = $frame_i + 1
      print --raw -n $"(char cr)(ansi erase_entire_line)($line)"
      sleep 80ms
    }
  }
  try {
    do $work
  } finally {
    try { job kill $job_id } catch { }
    print --raw -n $"($esc)[?7h(ansi cursor_on)(char cr)(ansi erase_entire_line)"
  }
}

# Run read-only preflight checks for `ydx sync here` without creating dirs or acquiring sync.lock.
export def _ydx-preflight-here [
  host?: string              # Peer alias or canonical hostname
  --all (-a)                 # Target all peer hosts
  --local-only (-l)          # Local-only mode (skip peer/IP/SSH user checks)
  --force (-f)               # Bypass native yandex-disk daemon guard
  --allow-missing-dir        # Validate dir relative to local_dir even if not yet created
  --allow-active-lock        # Report active sync.lock in return record instead of throwing
  --user (-u): string = ""   # SSH username override
  --dir: string = ""         # Target subfolder path (defaults to $env.PWD)
  --local-dir: string = ""   # Override local Yandex.Disk root directory
  --config-path: string = "" # Override yandex-disk config.cfg path
  --state-dir: string = ""   # Override machine-local state directory
  --ips-path: string = ""    # Override ips.json path
  --hostname: string = ""    # Override current hostname (for testing)
]: nothing -> record {
  let eff_local = if ($local_dir | is-empty) { _ydx-default-local-dir } else { $local_dir | path expand }
  let eff_config = if ($config_path | is-empty) { _ydx-default-config-path } else { $config_path | path expand }
  let eff_state = if ($state_dir | is-empty) { _ydx-default-state-dir } else { $state_dir | path expand }
  let eff_ips = if ($ips_path | is-not-empty) { $ips_path } else { $env.MY_ENV_VARS?.ips? | default "" }
  let eff_user = if ($user | str trim | is-not-empty) { $user | str trim } else { $env.USER? | default "" }
  let eff_host = if ($hostname | str trim | is-not-empty) {
    $hostname | str trim
  } else {
    try { sys host | get hostname } catch { "unknown" }
  }

  if (not $force) and (_ydx-daemon-running) {
    return-error "Native yandex-disk daemon is active. Run 'ydx sync disable-daemon' or pass --force."
  }

  let root = $eff_local | path expand | str trim --right --char "/"
  let raw_target = if ($dir | str trim | is-empty) { $env.PWD } else { $dir }
  let abs = $raw_target | path expand | str trim --right --char "/"
  let dir_info = if $allow_missing_dir and (not ($abs | path exists)) {
    if $abs == $root {
      return-error "Current directory is the sync root itself. Run 'ydx sync' for a full sync."
    }
    if not ($abs | str starts-with $"($root)/") {
      return-error $"Directory '($abs)' is outside sync root '($root)'."
    }
    { abs_dir: $abs, rel_dir: (_ydx-normalize-rel-path $abs $root) }
  } else {
    _ydx-resolve-here-dir $dir $eff_local
  }

  let exclude_dirs = _ydx-parse-exclude-dirs $eff_config
  let full_filters = _ydx-build-filters-content $exclude_dirs
  if (_ydx-is-path-excluded $dir_info.rel_dir $full_filters) {
    return-error $"Directory '($dir_info.rel_dir)' is excluded by filters.txt."
  }

  let targets = _ydx-resolve-here-targets ($host | default "") $eff_host --all=$all --local-only=$local_only
  let peers = $targets | each { |t|
    let ip = _ydx-resolve-host-ip $t.hostname $eff_ips
    { alias: $t.alias, hostname: $t.hostname, ip: $ip }
  }
  if ($peers | is-not-empty) and ($eff_user | is-empty) and ($env.YDX_TEST_SSH_RUNNER? | default "" | str trim | is-empty) {
    return-error "SSH username is empty; pass --user or set USER."
  }

  let lock_status = _ydx-check-lock $eff_state
  if (not $allow_active_lock) and $lock_status.active {
    return-error $"ydx sync is already running with active PID ($lock_status.pid); retry after it finishes."
  }

  {
    ok: true
    dir_info: $dir_info
    exclude_dirs: $exclude_dirs
    resolved_targets: $peers
    eff_local: $eff_local
    eff_config: $eff_config
    eff_state: $eff_state
    eff_ips: $eff_ips
    eff_user: $eff_user
    eff_host: $eff_host
    lock_active: $lock_status.active
    lock_pid: $lock_status.pid
  }
}

# Run folder-scoped two-way rclone bisync on the current subfolder, then on target peer workstation(s).
export def "ydx sync here" [
  host?: string@_ydx-complete-peer-hosts # Peer alias from yandex_sync_hosts (defaults to yandex_sync_default_host or first peer)
  --all (-a)                             # Run two-way bisync on all other peer machines
  --local-only (-l)                      # Two-way bisync current folder with Yandex only (skip remote SSH)
  --remote-cmd (-c): string = ""         # Nushell command/pipeline to run in peer objective dir after remote bisync
  --resync                               # Force --resync --resync-mode newer on local (and remote) folder
  --dry-run (-n)                         # Preview local and remote bisync without modifying files or listings
  --force (-f)                           # Bypass native yandex-disk daemon guard and lock/safety checks
  --no-wait                              # Fail fast immediately if local or remote sync.lock is active
  --wait-cycle: duration = 5min          # Status check cycle duration when waiting on active sync.lock
  --wait-poll: duration = 1sec           # Lock poll interval inside each wait cycle
  --quiet (-q)                           # Suppress live progress output
  --user (-u): string = ""               # SSH username for peer hosts (defaults to $env.USER)
  --dir: string = ""                     # Override folder to sync (defaults to $env.PWD)
  --local-dir: string = ""               # Override local Yandex.Disk root directory
  --remote: string = "yandex:"           # Override rclone remote
  --config-path: string = ""             # Override yandex-disk config.cfg path
  --state-dir: string = ""               # Override machine-local state directory
  --ips-path: string = ""                # Override ips.json path
  --hostname: string = ""                # Override current hostname (for testing)
]: nothing -> record {
  if $wait_cycle <= 0sec {
    return-error $"--wait-cycle must be > 0sec \(got ($wait_cycle)\)."
  }
  if $wait_poll <= 0sec {
    return-error $"--wait-poll must be > 0sec \(got ($wait_poll)\)."
  }
  let pf = _ydx-preflight-here ($host | default "") --all=$all --local-only=$local_only --force=$force --allow-active-lock=(not $no_wait) --user $user --dir $dir --local-dir $local_dir --config-path $config_path --state-dir $state_dir --ips-path $ips_path --hostname $hostname
  let eff_state = $pf.eff_state
  let eff_user = $pf.eff_user
  let dir_info = $pf.dir_info
  let exclude_dirs = $pf.exclude_dirs
  let resolved_targets = $pf.resolved_targets
  let log_file = $eff_state | path join "rclone-bisync.log"
  let main_workdir = $eff_state | path join "bisync-workdir"
  let here_workdir = $eff_state | path join "here-bisync-workdir"
  let mode = "bisync"

  let scoped_filters = _ydx-build-folder-filters $dir_info.rel_dir $exclude_dirs
  let remote_dst = _ydx-remote-join $remote $dir_info.rel_dir
  let has_remote_cmd = ($remote_cmd | str trim | is-not-empty)
  let total_steps = if $has_remote_cmd and ($resolved_targets | is-not-empty) {
    1 + (2 * ($resolved_targets | length))
  } else {
    1 + ($resolved_targets | length)
  }
  let dry_badge = if $dry_run { " · DRY-RUN" } else { "" }
  let active_style = if $dry_run { "yellow" } else { "cyan" }
  let done_style = if $dry_run { "yellow" } else { "green" }
  let peers_desc = if ($resolved_targets | is-empty) {
    "local-only"
  } else {
    $resolved_targets | each { |t| $"($t.alias) \(($t.ip)\)" } | str join ", "
  }
  let safe_rel = _ydx-rich-escape $dir_info.rel_dir
  let safe_remote = _ydx-rich-escape $remote_dst
  let safe_peers = _ydx-rich-escape $peers_desc

  _ydx-ensure-state-dir $eff_state | ignore
  let lock = _ydx-acquire-lock-waiting $eff_state --no-wait=$no_wait --wait-cycle $wait_cycle --wait-poll $wait_poll --quiet=$quiet
  if not $lock.acquired {
    return-error $"ydx sync is already running with active PID ($lock.pid); retry after it finishes."
  }

  let bisync_out = try {
    let prep = _ydx-prepare-here-bisync $dir_info.abs_dir $remote_dst $dir_info.rel_dir $scoped_filters $main_workdir $here_workdir --resync=$resync --dry-run=$dry_run
    try {
      let resync_tag = if $prep.needs_resync { " (resync)" } else { "" }

      _ydx-ui-rule $"ydx sync here · ($mode)($resync_tag)($dry_badge)" --style (if $dry_run { "bold yellow" } else { "bold cyan" }) --quiet=$quiet
      _ydx-ui-print $"[dim]Folder:[/] [bold]($safe_rel)[/]  [dim]Remote:[/] ($safe_remote)  [dim]Baseline:[/] ($prep.source)  [dim]Peers:[/] ($safe_peers)" $"Folder: ($dir_info.rel_dir)  Remote: ($remote_dst)  Baseline: ($prep.source)  Peers: ($peers_desc)" --quiet=$quiet

      let step1_label = $"Step 1/($total_steps) Local bisync($resync_tag)"
      let parity = if $lock.waited and (not $resync) {
        _ydx-ui-print $"[dim]Verifying folder parity after waiting ($lock.waited_sec)s...[/]" $"Verifying folder parity after waiting ($lock.waited_sec)s..." --quiet=$quiet
        _ydx-verify-folder-synced $dir_info.abs_dir $remote_dst $prep.filters_file
      } else {
        { synced: false, reason: "unchecked", local_count: 0, remote_count: 0 }
      }

      let local_step = if $parity.synced {
        _ydx-append-log $log_file $"ydx sync here SKIPPED local bisync '($dir_info.rel_dir)' \(already synced after waiting ($lock.waited_sec)s\)"
        _ydx-ui-progress $"✓ ($step1_label) — skipped \(already synced, waited ($lock.waited_sec)s\)" --completed 100 --total 100 --style $done_style --quiet=$quiet
        { local_dur: 0.0, local_skipped: true }
      } else {
        if not $dry_run {
          ^rclone mkdir $remote_dst | complete | ignore
        }

        let start_ts = date now
        let args = _ydx-build-folder-rclone-args $dir_info.abs_dir $remote_dst $prep.filters_file $prep.workdir --resync=$prep.needs_resync --dry-run=$dry_run --force=$force
        let run_args = $args | append ["--stats" "200ms" "--stats-log-level" "NOTICE" "--use-json-log"]
        let step1_log = mktemp --suffix .ydx-stats
        let rc = try {
          _ydx-ui-run-with-bar $step1_label {
            let r = do { ^rclone ...$run_args e> $step1_log } | complete
            let err_body = try { open --raw $step1_log } catch { "" }
            let res1 = if (not $force) and (_ydx-is-all-files-changed-abort $r.exit_code $err_body) {
              let retry_args = $run_args | append "--force"
              let r2 = do { ^rclone ...$retry_args e> $step1_log } | complete
              let err_body2 = try { open --raw $step1_log } catch { "" }
              { exit_code: $r2.exit_code, stdout: $r2.stdout, stderr: $err_body2 }
            } else {
              { exit_code: $r.exit_code, stdout: $r.stdout, stderr: $err_body }
            }
            let empty_side = _ydx-is-empty-listing-abort $res1.exit_code $res1.stderr
            if $empty_side == "path1" {
              let base_sync_args = ["sync" $dir_info.abs_dir $remote_dst "--filter-from" $prep.filters_file "--stats" "200ms" "--stats-log-level" "NOTICE" "--use-json-log"]
              let sync_args = if $dry_run { $base_sync_args | append "--dry-run" } else { $base_sync_args }
              let rs = do { ^rclone ...$sync_args e> $step1_log } | complete
              let rs_err = try { open --raw $step1_log } catch { "" }
              if ($rs.exit_code == 0) and (not $dry_run) {
                _ydx-clear-here-listings $here_workdir $prep.sub_base
              }
              { exit_code: $rs.exit_code, stdout: $rs.stdout, stderr: $rs_err }
            } else if $empty_side == "path2" {
              let resync_args = _ydx-build-folder-rclone-args $dir_info.abs_dir $remote_dst $prep.filters_file $prep.workdir --resync --dry-run=$dry_run --force=$force | append ["--stats" "200ms" "--stats-log-level" "NOTICE" "--use-json-log"]
              let r_rs = do { ^rclone ...$resync_args e> $step1_log } | complete
              let r_rs_err = try { open --raw $step1_log } catch { "" }
              { exit_code: $r_rs.exit_code, stdout: $r_rs.stdout, stderr: $r_rs_err }
            } else {
              $res1
            }
          } --stats-log $step1_log --style $active_style --speed-icon "⇅" --local-path $dir_info.abs_dir --quiet=$quiet
        } finally {
          rm --force $step1_log
        }
        let local_dur = ((date now) - $start_ts) / 1sec | math round --precision 2
        let step1_prog = _ydx-parse-rclone-progress $rc.stderr --local-path $dir_info.abs_dir

        if $rc.exit_code != 0 {
          let err_text = $rc.stderr | str trim
          _ydx-append-log $log_file $"ydx sync here FAILED local ($mode) '($dir_info.rel_dir)' exit=($rc.exit_code): ($err_text)"
          let display_err = _ydx-extract-rclone-error $err_text
          let fail_pct = $step1_prog.pct | default 0
          let fail_sfx = _ydx-format-progress-suffix $step1_prog --duration-sec $local_dur --speed-icon $step1_prog.dir_icon
          _ydx-ui-progress $"✗ ($step1_label) \(exit=($rc.exit_code), ($local_dur)s\)" --completed $fail_pct --total 100 --style "red" --suffix $fail_sfx --quiet=$quiet
          return-error $"Local rclone ($mode) failed for '($dir_info.rel_dir)' \(exit=($rc.exit_code)\): ($display_err)"
        }
        let ok_sfx = _ydx-format-progress-suffix $step1_prog --succeeded --duration-sec $local_dur --speed-icon $step1_prog.dir_icon
        _ydx-ui-progress $"✓ ($step1_label) \(($local_dur)s\)" --completed 100 --total 100 --style $done_style --suffix $ok_sfx --quiet=$quiet
        { local_dur: $local_dur, local_skipped: false }
      }

      let local_dur = $local_step.local_dur
      let local_skipped = $local_step.local_skipped

      mut target_results = []
      if ($resolved_targets | is-not-empty) {
        let rem_cycle_sec = ([((($wait_cycle / 1sec) | math ceil | into int)) 1] | math max)
        let rem_poll_sec = ($wait_poll / 1sec)
        let remote_script = _ydx-build-remote-bisync-script $dir_info.rel_dir $remote $scoped_filters --resync=$resync --dry-run=$dry_run --force=$force --no-wait=$no_wait --wait-cycle-sec $rem_cycle_sec --wait-poll-sec $rem_poll_sec
        mut step_idx = 1
        for t in $resolved_targets {
          $step_idx = $step_idx + 1
          let peer_label = $"Step ($step_idx)/($total_steps) Remote bisync (_ydx-rich-escape $t.alias)"
          let peer_log = mktemp --suffix .ydx-stats
          let pull_out = try {
            let res = _ydx-ui-run-with-bar $peer_label {
              let r1 = _ydx-run-remote-bisync $t $t.ip $eff_user $remote_script --stats-log $peer_log
              let r_peer = if (not $force) and (not $r1.ok) and (_ydx-is-all-files-changed-abort $r1.exit_code $r1.error) {
                let retry_script = _ydx-build-remote-bisync-script $dir_info.rel_dir $remote $scoped_filters --resync=$resync --dry-run=$dry_run --force=$force --force-bisync --no-wait=$no_wait --wait-cycle-sec $rem_cycle_sec --wait-poll-sec $rem_poll_sec
                _ydx-run-remote-bisync $t $t.ip $eff_user $retry_script --stats-log $peer_log
              } else {
                $r1
              }
              let rem_empty = _ydx-is-empty-listing-abort $r_peer.exit_code $r_peer.error
              if (not $r_peer.ok) and ($rem_empty == "path1") {
                let retry_pull = _ydx-build-remote-bisync-script $dir_info.rel_dir $remote $scoped_filters --resync --dry-run=$dry_run --force=$force --no-wait=$no_wait --wait-cycle-sec $rem_cycle_sec --wait-poll-sec $rem_poll_sec
                _ydx-run-remote-bisync $t $t.ip $eff_user $retry_pull --stats-log $peer_log
              } else if (not $r_peer.ok) and ($rem_empty == "path2") {
                let retry_mirror = _ydx-build-remote-bisync-script $dir_info.rel_dir $remote $scoped_filters --sync-from-remote --dry-run=$dry_run --force=$force --no-wait=$no_wait --wait-cycle-sec $rem_cycle_sec --wait-poll-sec $rem_poll_sec
                _ydx-run-remote-bisync $t $t.ip $eff_user $retry_mirror --stats-log $peer_log
              } else {
                $r_peer
              }
            } --stats-log $peer_log --style $active_style --speed-icon "⇅" --quiet=$quiet
            let p_txt = try { open --raw $peer_log } catch { "" }
            { tr: $res, prog: (_ydx-parse-rclone-progress $p_txt) }
          } finally {
            rm --force $peer_log
          }
          let tr = $pull_out.tr
          if $tr.ok and ($tr.skipped? | default false) {
            _ydx-ui-progress $"✓ ($peer_label) — skipped \(already synced, waited ($tr.waited_sec)s\)" --completed 100 --total 100 --style $done_style --quiet=$quiet
          } else if $tr.ok {
            let p_sfx = _ydx-format-progress-suffix $pull_out.prog --succeeded --duration-sec $tr.duration_sec --speed-icon $pull_out.prog.dir_icon
            _ydx-ui-progress $"✓ ($peer_label) \(($tr.duration_sec)s\)" --completed 100 --total 100 --style $done_style --suffix $p_sfx --quiet=$quiet
          } else {
            let p_pct = $pull_out.prog.pct | default 0
            let p_sfx = _ydx-format-progress-suffix $pull_out.prog --duration-sec $tr.duration_sec --speed-icon $pull_out.prog.dir_icon
            _ydx-ui-progress $"✗ ($peer_label) \(exit=($tr.exit_code), ($tr.duration_sec)s\)" --completed $p_pct --total 100 --style "red" --suffix $p_sfx --quiet=$quiet
          }
          $target_results = $target_results | append $tr
        }
      }

      {
        resync: $prep.needs_resync
        baseline_source: $prep.source
        resync_tag: $resync_tag
        local_dur: $local_dur
        local_skipped: $local_skipped
        target_results: $target_results
      }
    } finally {
      if ($prep.temp_dir | is-not-empty) and ($prep.temp_dir | path exists) { rm -rf $prep.temp_dir }
    }
  } finally {
    _ydx-release-lock $lock.lock_file $lock.pid
  }

  # Local sync.lock is now released before executing potentially long-running remote commands.
  if $has_remote_cmd and $local_only {
    _ydx-ui-print "[yellow]Note:[/] --local-only set; skipping --remote-cmd." "Note: --local-only set; skipping --remote-cmd." --quiet=$quiet
  }

  mut final_targets = $bisync_out.target_results
  if $has_remote_cmd and ($bisync_out.target_results | is-not-empty) {
    let cmd_script = _ydx-build-remote-cmd-script $dir_info.rel_dir $remote_cmd
    let safe_cmd = _ydx-rich-escape $remote_cmd
    mut cmd_step = 1 + ($bisync_out.target_results | length)
    mut updated_targets = []
    for tr in $bisync_out.target_results {
      $cmd_step = $cmd_step + 1
      let safe_alias = _ydx-rich-escape $tr.alias
      if not $tr.ok {
        $updated_targets = ($updated_targets | append ($tr | merge {
          bisync_ok: false
          remote_cmd_ok: false
          remote_cmd_skipped: true
          remote_cmd_dry_run: false
          remote_cmd_exit_code: null
          remote_cmd_duration_sec: 0.0
          remote_cmd_error: "skipped: remote bisync failed"
        }))
      } else if $dry_run {
        let preview_plain = $"[dry-run] Step ($cmd_step)/($total_steps) Would run on ($tr.alias) in ~/Yandex.Disk/($dir_info.rel_dir): ($remote_cmd)"
        let preview_markup = $"[yellow]\\[dry-run][/] Step ($cmd_step)/($total_steps) Would run on [bold]($safe_alias)[/] in ~/Yandex.Disk/($safe_rel): [dim]($safe_cmd)[/]"
        _ydx-ui-print $preview_markup $preview_plain --quiet=$quiet
        $updated_targets = ($updated_targets | append ($tr | merge {
          bisync_ok: true
          remote_cmd_ok: true
          remote_cmd_skipped: false
          remote_cmd_dry_run: true
          remote_cmd_exit_code: 0
          remote_cmd_duration_sec: 0.0
          remote_cmd_error: ""
        }))
      } else {
        _ydx-ui-rule $"Step ($cmd_step)/($total_steps) Remote cmd ($safe_alias) · ($safe_rel)" --style "bold magenta" --quiet=$quiet
        let cmd_res = _ydx-run-remote-cmd { alias: $tr.alias, hostname: $tr.hostname } $tr.ip $eff_user $cmd_script
        if $cmd_res.ok {
          _ydx-ui-print $"[bold green]✓[/] Remote cmd ($safe_alias) \(($cmd_res.duration_sec)s\)" $"✓ Remote cmd ($tr.alias) (($cmd_res.duration_sec)s)" --quiet=$quiet
        } else {
          _ydx-append-log $log_file ("ydx sync here FAILED remote-cmd '" + $dir_info.rel_dir + "' on " + $tr.alias + " (" + $tr.ip + "): " + $cmd_res.error)
          _ydx-ui-print $"[bold red]✗[/] Remote cmd ($safe_alias) \(exit=($cmd_res.exit_code), ($cmd_res.duration_sec)s\)" $"✗ Remote cmd ($tr.alias) (exit=($cmd_res.exit_code), ($cmd_res.duration_sec)s)" --quiet=$quiet
        }
        $updated_targets = ($updated_targets | append ($tr | merge {
          bisync_ok: true
          remote_cmd_ok: $cmd_res.ok
          remote_cmd_skipped: false
          remote_cmd_dry_run: false
          remote_cmd_exit_code: $cmd_res.exit_code
          remote_cmd_duration_sec: $cmd_res.duration_sec
          remote_cmd_error: $cmd_res.error
          ok: ($tr.ok and $cmd_res.ok)
          error: (if $cmd_res.ok { "" } else { $cmd_res.error })
        }))
      }
    }
    $final_targets = $updated_targets
  }

  let ok_count = $final_targets | where ok | length
  let total_targets = $final_targets | length
  let peer_summary = if $total_targets == 0 { "local-only" } else { $"($ok_count)/($total_targets) ok" }
  _ydx-append-log $log_file $"ydx sync here ($mode) resync=($bisync_out.resync) source=($bisync_out.baseline_source) dry_run=($dry_run) '($dir_info.rel_dir)' local_dur=($bisync_out.local_dur)s peers=($ok_count)/($total_targets)"

  let local_summary = if $bisync_out.local_skipped {
    $"skipped \(already synced, waited ($lock.waited_sec)s\)"
  } else if $lock.waited_sec > 0.0 {
    $"($bisync_out.local_dur)s \(waited ($lock.waited_sec)s\)"
  } else {
    $"($bisync_out.local_dur)s"
  }

  let failed = $final_targets | where { |tr| not $tr.ok }
  if ($failed | is-not-empty) {
    let summary = $failed | each { |f| $"($f.alias) \(($f.ip)\): (_ydx-extract-rclone-error $f.error)" } | str join "; "
    _ydx-append-log $log_file $"ydx sync here FAILED remote '($dir_info.rel_dir)': ($summary)"
    let fail_body = $"Folder: ($dir_info.rel_dir)\nMode: ($mode)($bisync_out.resync_tag)($dry_badge)\nBaseline: ($bisync_out.baseline_source)\nLocal: ($local_summary)\nPeers: ($peer_summary)\nError: ($summary)"
    _ydx-ui-panel $fail_body "ydx sync here Failed" --border-style red --quiet=$quiet
    return-error $"Local bisync succeeded for '($dir_info.rel_dir)', but remote step failed on: ($summary)"
  }

  let panel_title = if $dry_run { "ydx sync here Dry-Run Complete" } else { "ydx sync here Complete" }
  let panel_style = if $dry_run { "yellow" } else { "green" }
  let ok_body = $"Folder: ($dir_info.rel_dir)\nMode: ($mode)($bisync_out.resync_tag)($dry_badge)\nBaseline: ($bisync_out.baseline_source)\nLocal: ($local_summary)\nPeers: ($peer_summary)"
  _ydx-ui-panel $ok_body $panel_title --border-style $panel_style --quiet=$quiet

  let base_rec = {
    rel_dir: $dir_info.rel_dir
    mode: $mode
    resync: $bisync_out.resync
    baseline_source: $bisync_out.baseline_source
    dry_run: $dry_run
    local_ok: true
    local_duration_sec: $bisync_out.local_dur
    local_waited_sec: $lock.waited_sec
    local_skipped: $bisync_out.local_skipped
    targets: $final_targets
  }
  if $has_remote_cmd {
    $base_rec | merge {
      remote_cmd: $remote_cmd
      remote_cmd_skipped: $local_only
    }
  } else {
    $base_rec
  }
}

# Format a byte count using base-2 units matching native `yandex-disk status` output.
export def _ydx-format-bytes [
  bytes: int # Byte count to format
]: nothing -> string {
  if $bytes <= 0 {
    return "0 B"
  }
  let kb = 1024.0
  let mb = $kb * 1024.0
  let gb = $mb * 1024.0
  let tb = $gb * 1024.0
  let b = $bytes | into float
  let pair = if $b >= $tb {
    { val: ($b / $tb), unit: "TB" }
  } else if $b >= $gb {
    { val: ($b / $gb), unit: "GB" }
  } else if $b >= $mb {
    { val: ($b / $mb), unit: "MB" }
  } else if $b >= $kb {
    { val: ($b / $kb), unit: "KB" }
  } else {
    return $"($bytes) B"
  }
  let rounded = $pair.val | math round --precision 2
  let whole = $rounded | math floor | into int
  let frac = (($rounded - $whole) * 100.0 | math round | into int)
  $"($whole).($frac | fill --alignment right --character '0' --width 2) ($pair.unit)"
}

# Convert a byte count to base-2 GiB rounded to 2 decimal places.
export def _ydx-bytes-to-gb [
  bytes: int # Byte count to convert
]: nothing -> float {
  if $bytes <= 0 {
    return 0.0
  }
  (($bytes | into float) / 1073741824.0) | math round --precision 2
}

# Map persisted bisync state.json and active lock status to a widget core status string.
export def _ydx-map-core-status [
  state: record     # Parsed state.json record
  lock_active: bool # True when sync.lock holds a live PID
]: nothing -> string {
  if $lock_active {
    return "syncing"
  }
  let raw_st = $state.status? | default "never_run" | into string
  match $raw_st {
    "ok" => "idle"
    "warning_conflicts" => "conflicts"
    "never_run" => "never_run"
    "" => "never_run"
    _ => "error"
  }
}

# Return true when quota_cache.json has positive total_bytes and age strictly below ttl_sec.
export def _ydx-quota-cache-fresh [
  cache: record  # Parsed quota_cache.json record
  ttl_sec: int   # Maximum allowed age in seconds
  now_epoch: int # Current UNIX epoch seconds
]: nothing -> bool {
  let total = $cache.total_bytes? | default 0 | into int
  let fetched = $cache.fetched_epoch? | default null
  if ($total <= 0) or ($fetched == null) {
    return false
  }
  let age = $now_epoch - ($fetched | into int)
  ($age >= 0) and ($age < $ttl_sec)
}

# Read persisted quota_cache.json or return empty record when missing/unreadable.
def _ydx-read-quota-cache [state_dir: string]: nothing -> record {
  let cache_file = $state_dir | path join "quota_cache.json"
  if not ($cache_file | path exists) {
    return {}
  }
  try {
    open $cache_file
  } catch {
    {}
  }
}

# Atomically persist quota_cache.json with mode 0600 inside state_dir.
def _ydx-write-quota-cache [state_dir: string, cache: record]: nothing -> nothing {
  _ydx-ensure-state-dir $state_dir | ignore
  let cache_file = $state_dir | path join "quota_cache.json"
  let tmp_file = $state_dir | path join $"quota_cache.json.tmp.($nu.pid)"
  $cache | to json | save --force $tmp_file
  ^chmod 600 $tmp_file | complete | ignore
  mv --force $tmp_file $cache_file
}

# Fetch Yandex.Disk storage quota without ever triggering GPG decryption.
# Prefers Yandex REST /v1/disk when an OAuth token is already in memory; falls back to `rclone about --json`.
def _ydx-fetch-quota [remote: string]: nothing -> record {
  let now_epoch = ((date now | into int) / 1_000_000_000 | math floor)
  let now_iso = date now | format date "%Y-%m-%dT%H:%M:%S%:z"
  let tok = $env.MY_ENV_VARS?.api_keys?.yandex_disk? | default "" | into string | str trim

  if ($tok | is-not-empty) {
    let api_res = try {
      http get --max-time 5sec "https://cloud-api.yandex.net/v1/disk" -H {
        Authorization: $"OAuth ($tok)"
        Accept: "application/json"
      }
    } catch {
      {}
    }
    let total = $api_res.total_space? | default 0 | into int
    if $total > 0 {
      let used = $api_res.used_space? | default 0 | into int
      let trash = $api_res.trash_size? | default 0 | into int
      let free = if ($total > $used) { $total - $used } else { 0 }
      return {
        total_bytes: $total
        used_bytes: $used
        free_bytes: $free
        trash_bytes: $trash
        source: "yandex_api"
        fetched_epoch: $now_epoch
        fetched_at: $now_iso
      }
    }
  }

  let rc = ^rclone about $remote --json | complete
  if $rc.exit_code != 0 {
    return-error $"rclone about ($remote) failed: ($rc.stderr | str trim)"
  }
  let parsed = try { $rc.stdout | from json } catch { |e|
    return-error $"Failed to parse rclone about output: ($e.msg)"
  }
  let total = $parsed.total? | default 0 | into int
  if $total <= 0 {
    return-error "rclone about returned invalid total quota."
  }
  let used = $parsed.used? | default 0 | into int
  let free = $parsed.free? | default (if ($total > $used) { $total - $used } else { 0 }) | into int
  {
    total_bytes: $total
    used_bytes: $used
    free_bytes: $free
    trash_bytes: null
    source: "rclone_about"
    fetched_epoch: $now_epoch
    fetched_at: $now_iso
  }
}

# Widget-ready status matching native `ydx status` (core status + cached Total/Used/Free/Trash) without touching `ydx sync status`.
export def "ydx sync widget-status" [
  --state-dir: string = ""     # Override machine-local state directory
  --remote: string = "yandex:" # Remote target for rclone about fallback
  --ttl: int = 900             # Quota cache TTL in seconds (default 15 minutes)
  --refresh-quota (-r)         # Force storage quota refresh
  --no-network                 # Read local state/cache only (never hit network)
  --raw                        # Return structured record
  --json (-j)                  # Emit compact single-line JSON for kira.cloud / Waybar widgets
  --kv                         # Emit 2-line 'Status: ...\nUsage: ...' format matching ydx_status.nu
]: nothing -> any {
  let eff_state = if ($state_dir | is-empty) { _ydx-default-state-dir } else { $state_dir | path expand }
  let st = _ydx-read-state $eff_state
  let lock_file = $eff_state | path join "sync.lock"
  let lock_active = if ($lock_file | path exists) {
    let raw_pid = try { open --raw $lock_file | str trim } catch { "" }
    let pid = try { $raw_pid | into int } catch { -1 }
    _ydx-pid-alive $pid
  } else {
    false
  }

  let core_status = _ydx-map-core-status $st $lock_active
  let now_epoch = ((date now | into int) / 1_000_000_000 | math floor)
  let cached = _ydx-read-quota-cache $eff_state
  let is_fresh = _ydx-quota-cache-fresh $cached $ttl $now_epoch

  mut quota = $cached
  mut quota_cached = false
  mut quota_stale = false

  if ($is_fresh and (not $refresh_quota)) {
    $quota_cached = true
  } else if $no_network {
    $quota_cached = (($cached.total_bytes? | default 0 | into int) > 0)
    $quota_stale = (($cached.total_bytes? | default 0 | into int) > 0) and (not $is_fresh)
  } else {
    let fetched = try { _ydx-fetch-quota $remote } catch { {} }
    if ($fetched.total_bytes? | default 0 | into int) > 0 {
      _ydx-write-quota-cache $eff_state $fetched
      $quota = $fetched
      $quota_cached = false
      $quota_stale = false
    } else if (($cached.total_bytes? | default 0 | into int) > 0) {
      $quota_cached = true
      $quota_stale = true
    } else {
      $quota_cached = false
      $quota_stale = true
    }
  }

  let total_bytes = $quota.total_bytes? | default 0 | into int
  let used_bytes = $quota.used_bytes? | default 0 | into int
  let free_bytes = $quota.free_bytes? | default (if ($total_bytes > $used_bytes) { $total_bytes - $used_bytes } else { 0 }) | into int
  let trash_bytes = $quota.trash_bytes? | default null
  let total_gb = _ydx-bytes-to-gb $total_bytes
  let used_gb = _ydx-bytes-to-gb $used_bytes
  let free_gb = _ydx-bytes-to-gb $free_bytes
  let trash_gb = if $trash_bytes != null { _ydx-bytes-to-gb ($trash_bytes | into int) } else { null }
  let pct = if $total_bytes > 0 { ((($used_bytes | into float) / ($total_bytes | into float)) * 100.0) | math round --precision 1 } else { 0.0 }
  let total_str = _ydx-format-bytes $total_bytes
  let used_str = _ydx-format-bytes $used_bytes
  let free_str = _ydx-format-bytes $free_bytes
  let trash_str = if $trash_bytes != null { _ydx-format-bytes ($trash_bytes | into int) } else { "N/A" }

  let report = {
    status: $core_status
    bisync_status: ($st.status? | default "never_run")
    last_run: ($st.last_run? | default "")
    total_bytes: $total_bytes
    used_bytes: $used_bytes
    free_bytes: $free_bytes
    trash_bytes: $trash_bytes
    total_gb: $total_gb
    used_gb: $used_gb
    free_gb: $free_gb
    trash_gb: $trash_gb
    pct: $pct
    total: $total_str
    used: $used_str
    free: $free_str
    trash: $trash_str
    quota_cached: $quota_cached
    quota_stale: $quota_stale
    quota_fetched_at: ($quota.fetched_at? | default "")
  }

  if $json {
    return ($report | to json --raw)
  }
  if $kv {
    return $"Status: ($core_status)\nUsage: ($used_str) / ($total_str) / ($trash_str)"
  }
  if $raw {
    return $report
  }
  [
    { item: "Synchronization core status", status: $core_status }
    { item: "Total", status: $total_str }
    { item: "Used", status: $used_str }
    { item: "Available", status: $free_str }
    { item: "Trash size", status: $trash_str }
    { item: "Last sync", status: ($st.last_run? | default "") }
  ]
}
