# Hourly bidirectional Yandex.Disk sync workaround via rclone bisync.
# Flat-module compliant: zero internal use/source statements and no hardcoded user/host secrets.

export const YDX_SENTINEL_FILE = "RCLONE_TEST"
export const YDX_CRON_BEGIN = "# YANDEX-RCLONE-SYNC-BEGIN"
export const YDX_CRON_END = "# YANDEX-RCLONE-SYNC-END"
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
