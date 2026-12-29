#update all_likes m3u playlist via gemini
export def update-all-likes [] {
	let prompt = $"convert ($env.MY_ENV_VARS.linux_backup | path join youtube_music_playlists | path join all_likes.json) into a m3u file using the m3u-converter skill. Save the output file in the same directory, overwrite any existing file"
	
	gmn --profile no-mcp --model gemini-4-hydrogen --prompt $prompt
	sleep 2sec
	killnode
}

const skills = [
	"cron-ai-researcher",
	"cron-anime-download-checker",
	"cron-cachyos-iso-checker",
	"cron-conductor-monitor",
	"cron-email-summaries",
	"cron-habitica-todos-summary",
	"cron-iesubb-papers-remaker",
	"cron-iesubb-papers-videos",
	"cron-iesubb-remaker",
	"cron-iesubb-shorts-creator",
	"cron-iesubb-tesis-notebook-sync",
	"cron-iesubb-tesis-videos",
	"cron-iesubb-uploader",
	"cron-iesubb-video-orchestrator",
	"cron-manga-download-checker",
	"cron-manga-page-padding",
	"cron-mpro-seguro-updates",
	"cron-news-feed",
	"cron-nnet-ga-researcher",
	"cron-nvidia-kernel-audit",
	"cron-pbs-spacetime-sync",
	"cron-pixel-wallpapers",
	"cron-research-linkedin-post",
	"cron-software-updates",
	"cron-ubb-notebook-sync",
	"cron-update-presupuesto",
	"longterm-skillopt-optimizer",
]
const gmn_models = ["gemini-4-neon-high", "gemini-4-neon-medium", "gemini-4-neon-low", "gemini-4-carbon-high", "gemini-4-hydrogen-high", "gemini-4-hydrogen", "gemini-4-neon", "gemini-4-carbon", "gemini-4-argon", "gemini-3.8-flash", "gemini-3.6-flash", "gemini-3.5-flash-lite", "gemini-3.1-pro-preview", "qwen2.5-coder:7b", "qwen2.5-coder:32b", "codestral", "llama3.1"]
const profiles = ["no-mcp", "minimal", "standard", "webdev", "research", "googlesuit", "googlesuit-media", "imagen", "websearch", "ollama", "full", "notebooklm", "overleaf"]

# Environment overrides for headless gmn cron runs so context-mode bash nudges never hard-deny deterministic commands
export def build-gmn-cron-env []: nothing -> record {
	{ CONTEXT_MODE_BASH_NUDGE_MIN_COMMAND_BYTES: "100000" }
}

# Build argv list for headless agy --print execution (Branch B: standalone; --use-server reserved for interactive/supported builds)
export def build-agy-cron-args [
	prompt: string
	model?: string
	--use-server(-s)
]: nothing -> list<string> {
	mut args = ["agy"]
	if $use_server {
		$args = $args | append "--server"
	}
	if ($model | is-not-empty) {
		$args = $args | append ["--model", $model]
	}
	$args | append ["--dangerously-skip-permissions", "--print", $prompt]
}

# Detect blocked/pre-tool-denied output even when agy exits 0
export def is-cron-output-blocked [
	stdout: string
	stderr: string = ""
]: nothing -> bool {
	let combined = $"($stdout)\n($stderr)"
	let lower = $combined | str lowercase
	($lower =~ '(?m)^\s*(?:#+\s*|\*\*)blocked(?:\*\*)?\s*:') or ($lower | str contains "tool call denied by pre-tool hook") or ($lower | str contains "blocked by pre-tool hook")
}

# Build notification email subject distinguishing Error, Blocked (exit 0), and normal success
export def build-cron-email-subject [
	skill: string
	output: record
	tool: string = "agy"
]: nothing -> string {
	if $output.exit_code != 0 {
		$"Log ($tool): Error when executing ($skill)"
	} else if (is-cron-output-blocked ($output | get -o stdout | default "") ($output | get -o stderr | default "")) {
		$"Log ($tool): Blocked when executing ($skill)"
	} else {
		$"Log ($tool): ($skill)"
	}
}

# Acquire an atomic directory lock with dead-PID and orphan-lock recovery to serialize gmn profile + agy runs
export def acquire-gmn-cron-lock [
	lock_dir: path = "/tmp/gmn-cron-profile.lock.d"
	--timeout-sec(-t): int = 300
	--poll-ms(-p): int = 500
	--orphan-sec(-o): int = 10
]: nothing -> nothing {
	let start = date now
	let deadline = $start + ($timeout_sec | into duration --unit sec)
	let pid_file = $lock_dir | path join "pid"

	loop {
		let mk = ^mkdir $lock_dir | complete
		if $mk.exit_code == 0 {
			($nu.pid | into string) | save -f $pid_file
			return
		}

		if ($pid_file | path exists) {
			# Check if existing lock belongs to a dead PID (Linux /proc check)
			let holder = try { open --raw $pid_file | str trim } catch { "" }
			if ($holder =~ '^\d+$') and (not ($"/proc/($holder)" | path exists)) {
				rm -rf $lock_dir
				continue
			}
		} else {
			# Recover orphan lock dirs left behind if a process died between mkdir and writing pid
			let mtime = try { ls -D $lock_dir | first | get modified } catch { null }
			if $mtime != null {
				let age = (date now) - $mtime
				if $age >= ($orphan_sec | into duration --unit sec) {
					rm -rf $lock_dir
					continue
				}
			}
		}

		if (date now) >= $deadline {
			error make { msg: $"Timed out waiting for gmn cron lock: ($lock_dir)" }
		}
		sleep ($poll_ms | into duration --unit ms)
	}
}

# Release the atomic directory lock only when owned by the current PID (or missing pid file)
export def release-gmn-cron-lock [
	lock_dir: path = "/tmp/gmn-cron-profile.lock.d"
]: nothing -> nothing {
	if not ($lock_dir | path exists) {
		return
	}
	let pid_file = $lock_dir | path join "pid"
	if not ($pid_file | path exists) {
		rm -rf $lock_dir
		return
	}
	let owner = try { open --raw $pid_file | str trim } catch { "" }
	if ($owner == ($nu.pid | into string)) {
		rm -rf $lock_dir
	}
}

# Resolve the Discord channel for a cron skill.
# News-type skills (name contains "new", e.g. cron-news-feed) go to
# gemini_cli_news; everything else goes to gemini_cli_cron.
# Parameters: skill: string - cron skill name (from the `skills` const)
# Example: cron-discord-channel cron-news-feed  # => gemini_cli_news
export def cron-discord-channel [skill: string] {
  if ($skill =~ "new") { "gemini_cli_news" } else { "gemini_cli_cron" }
}

#run cron gemini skills
export def --env "gmn cron" [
	skill: string@$skills
	--model(-m): string@$gmn_models  # model to use
	--profile(-p): string@$profiles = "minimal" #profile to use (use tab to see options)
	--dont-kill(-d)             #dont kill gemini mcp servers
	--gemini-cli(-g)            #use the legacy gemini-cli instead of agy (antigravity-cli)
] {

	cd $env.MY_ENV_VARS.llms_configs

	let prompt = if $gemini_cli {
		$"run ($skill) skill"
	} else {
		$"/($skill)"
	}

	let tool = if $gemini_cli { "gemini-cli" } else { "agy" }
	acquire-gmn-cron-lock
	try {
		let output = if $gemini_cli {
			gmn profile $profile --gemini-cli
			let gemini_cmd = if ($model | is-not-empty) {
				[gemini --model $model --approval-mode=yolo --output-format json --prompt $prompt]
			} else {
				[gemini --approval-mode=yolo --output-format json --prompt $prompt]
			}
			^$gemini_cmd.0 ...($gemini_cmd | skip 1) | complete
		} else {
			gmn profile $profile
			let agy_cmd = if ($model | is-not-empty) {
				build-agy-cron-args $prompt $model
			} else {
				build-agy-cron-args $prompt
			}
			with-env (build-gmn-cron-env) {
				^$agy_cmd.0 ...($agy_cmd | skip 1) | complete
			}
		}

		dispatch-cron-notifications $skill $output $tool | ignore

		if not $dont_kill {
			sleep 2sec
			killnode
		}
		release-gmn-cron-lock
	} catch { |err|
		release-gmn-cron-lock
		error make { msg: $err.msg }
	}
}

# Free OpenCode Zen and Go model names for --model completions
const opn_normal_models = [
  "opencode/deepseek-v4.1-flash-free"
  "opencode/mimo-v2.6-flash-free"
  "opencode/nemotron-3.5-lightning-free"
  "opencode/nemotron-3-ultra-free"
  "opencode/space-bunny-free"
  "opencode/big-pickle"
  "opencode/deepseek-v4-flash"
  "opencode/deepseek-v4-pro"
  "opencode-go/deepseek-v4-pro"
  "opencode-go/deepseek-v4-flash"
  "opencode-go/deepseek-v4.1-flash"
  "opencode-go/qwen3.7-max"
  "opencode-go/qwen3.7-plus"
]

# Run cron opencode skills
export def --env "opn cron" [
    skill: string@$skills
    --model(-m): string@$opn_normal_models            # model to use
    --profile(-p): string@$profiles = "minimal" #profile to use
    --dont-kill(-d)             #dont kill mcp servers
    --ollama(-o)                #use local ollama models instead of remote
    --build(-b)                 #start in build mode instead of plan mode
] {
  cd $env.MY_ENV_VARS.llms_configs

  let prompt = $"/($skill)"

  # Resolve model before profile call so it can be forwarded
  let actual_model = if (not $ollama) and ($model | is-empty) {
    "opencode/deepseek-v4.1-flash-free"
  } else if ($model | is-not-empty) {
    $model
  } else {
    ""
  }

  let model_value = if (not $ollama) and ($actual_model | is-not-empty) { $actual_model } else { "" }

  if $ollama {
    if $build { opn profile $profile --ollama --build } else { opn profile $profile --ollama }
  } else {
    if $build { opn profile $profile --build --model $model_value } else { opn profile $profile --model $model_value }
  }

  let opn_bin = $env.HOME | path join .opencode bin opencode
  let opn_cmd = if ($actual_model | is-not-empty) {
    [$opn_bin run --model $actual_model --dangerously-skip-permissions $prompt]
  } else {
    [$opn_bin run --dangerously-skip-permissions $prompt]
  }

  let output = ^$opn_cmd.0 ...($opn_cmd | skip 1) | complete

  dispatch-cron-notifications $skill $output "opencode" | ignore

  if not $dont_kill {
    sleep 2sec
    killnode
  }
}

# Helper to extract final report from agent output
def _clean-output [stdout: string] {
	let outer_data = try { $stdout | from json } catch { { "response": $stdout } }

	let model_response = if ($outer_data | describe | str contains "record") and "response" in ($outer_data | columns) {
		$outer_data.response
	} else {
		$stdout
	}

	# Pass through as raw markdown — no JSON wrapping, no truncation
	$model_response | str trim
}


# Dispatch cron email and Discord notifications independently so a failure in one never silences the other or blocks cleanup.
export def dispatch-cron-notifications [
	skill: string
	output: record
	tool: string = "agy"
	--email-fn (-e): any = null
	--discord-fn (-d): any = null
]: nothing -> record {
	let email_res = try {
		if $email_fn != null {
			do $email_fn $skill $output $tool
		} else {
			gmn-cron-email $skill $output $tool
		}
		{ ok: true, error: "" }
	} catch { |err|
		let msg = $err.msg? | default "unknown email error"
		print -e $"Warning: cron email delivery failed for ($skill): ($msg)"
		{ ok: false, error: $msg }
	}

	let discord_channel = cron-discord-channel $skill
	let cleaned_stdout = _clean-output ($output | get -o stdout | default "")
	let discord_payload = if $email_res.ok {
		$cleaned_stdout
	} else {
		let warning = $"⚠️ Cron email delivery failed for ($skill): ($email_res.error)"
		if ($cleaned_stdout | is-empty) { $warning } else { $"($cleaned_stdout)\n\n($warning)" }
	}

	let discord_res = try {
		if $discord_fn != null {
			do $discord_fn $discord_payload $discord_channel
		} else {
			$discord_payload | to-discord -p --process -c $discord_channel
		}
		{ ok: true, error: "" }
	} catch { |err|
		let msg = $err.msg? | default "unknown discord error"
		print -e $"Warning: cron Discord delivery failed for ($skill): ($msg)"
		{ ok: false, error: $msg }
	}

	{
		email_ok: $email_res.ok
		email_error: $email_res.error
		discord_ok: $discord_res.ok
		discord_error: $discord_res.error
		channel: $discord_channel
	}
}

#send cron outputs emails
def gmn-cron-email [
	skill: string
	output: record
	tool: string = "agy"
] {
	let subject = build-cron-email-subject $skill $output $tool

	let body = $"# Exit code\n\n($output.exit_code)\n\n# stdout\n\n($output.stdout)\n\n# stderr\n\n($output.stderr)"

	send-gmail $env.MY_ENV_VARS.mail $subject --body $body
}
