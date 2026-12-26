#rm last
export def rml [] {
  ls | sort-by modified | last | rm-pipe
}

#tokei wrapper
export def tokei [] {
  ^tokei | grep -v '=' | from tsv
}

#keybindings
export def get-keybindings [] {
  $env.config.keybindings
}

#go to nu config dir
export def --env goto-nuconfigdir [] {
  $nu.config-path | goto
} 

#cores temp
export def coretemp [] {
  sensors 
  | grep Core
  | detect columns --no-headers  
  | reject column0 column3 
  | rename core temp
}

#battery stats
export def batstat [] {
  upower -i /org/freedesktop/UPower/devices/battery_BAT0 
  | lines 
  | find state & time & percentage 
  | str trim
  | split column ":" 
  | transpose -r -d 
  | str trim
}

#listen ports
export def listen-ports [] {
  sudo netstat -tunlp | detect columns
}

#ram info
export def ram [] {
  free -h
  | str replace ":" "" -a
  | from ssv 
  | rename type total used free 
  | select type used free total
}

#yewtube
export def ytcli [] {
  yt set show_video True, set fullscreen False, set search_music False, set player mpv, set notifier notify-send, set order date, set user_order date, set playerargs default, set video_format webm, set ddir ($env.MY_ENV_VARS.mps), userpl kurokirasama
}

#adbtasker
export def adbtasker [] {
  adb -s ojprnfson7izpjkv tcpip 5555
  # adb shell pm grant com.fb.fluid android.permission.WRITE_SECURE_SETTINGS
}

#open gmail client (cmdg)
export def --env gmail [] {
  cd $env.MY_ENV_VARS.download_dir

  if "GDK_PIXBUF_MODULE_FILE" in $env {
      hide-env GDK_PIXBUF_MODULE_FILE 
  }
  
  let shell_path = ($env.HOME | path join ".cargo" "bin" "nu")
  let has_image_protocol = (do { ^cmdg -help } | complete | get stderr | str contains "-image_protocol")
  if $has_image_protocol {
    cmdg -image_protocol auto -shell $shell_path
  } else {
    cmdg -shell $shell_path
  }
}

#wrapper for mermaid diagrams
#
#Usage:
#   m -i file.mmd --other_mmcd_options -o pdf/png/svg
export def --wrapped m [
  ...rest #arguments for mmcd
  --output_format(-o):string = "pdf" #png, svg or pdf
] {
  let output = ($rest | str join "::" | split row '-i::' | get 1 | split row '::' | first | path parse | get stem) + "." + $output_format

  mmdc -p $env.MY_ENV_VARS.mermaid_puppetter_config ...$rest -o $output -b transparent
}

#wrapper for timg
export def timg [
  file?
] {
  let file = get-input $in $file
  let type = $file | typeof

  match $type {
    "table" | "list" => {
      $file | each {|f| $f | timg}
    },
    _ => {
      let file = match $type {
          "record" => {$file | get name | ansi strip},
          "string" => {$file | ansi strip}
        }
      

      ^timg $file
    }
  }
}

# Resolve output directory(ies) where subliminal will write subtitles.
export def _subtitle-resolve-target-dirs [
  file_pattern: string # Video path, directory, or glob passed to subtitle-downloader
  rest: list<string>   # Remaining CLI arguments (honors -d, --directory, --directory=)
  cwd?: string         # Optional working directory override for testing
]: nothing -> list<string> {
  let base_cwd = if ($cwd | default "" | str trim | is-not-empty) {
    $cwd | path expand
  } else {
    $env.PWD | path expand
  }

  mut i = 0
  let n = ($rest | length)
  while $i < $n {
    let arg = ($rest | get $i | into string)
    if ($arg == "-d") or ($arg == "--directory") {
      let next_val = ($rest | get --optional ($i + 1) | default "" | into string)
      if ($next_val | is-not-empty) {
        let out = if ($next_val | str starts-with "/") or ($next_val | str starts-with "~") {
          $next_val | path expand
        } else {
          $base_cwd | path join $next_val | path expand
        }
        return [$out]
      }
    } else if ($arg | str starts-with "--directory=") {
      let val = ($arg | str substring 12..)
      if ($val | is-not-empty) {
        let out = if ($val | str starts-with "/") or ($val | str starts-with "~") {
          $val | path expand
        } else {
          $base_cwd | path join $val | path expand
        }
        return [$out]
      }
    }
    $i = $i + 1
  }

  if ($file_pattern | str trim | is-empty) {
    return [$base_cwd]
  }
  let candidate = if ($file_pattern | str starts-with "/") or ($file_pattern | str starts-with "~") {
    $file_pattern
  } else {
    $base_cwd | path join $file_pattern
  }
  if ($candidate | path exists) {
    if ($candidate | path type) == "dir" {
      return [($candidate | path expand)]
    }
    return [($candidate | path dirname | path expand)]
  }

  let matches = try { glob $candidate } catch { [] }
  let resolved_matches = if ($matches | is-not-empty) {
    $matches
  } else {
    let pat_dir = ($candidate | path dirname)
    let pat_base = ($candidate | path basename)
    if ($pat_dir | path exists) and (($pat_dir | path type) == "dir") {
      try {
        ls $pat_dir
        | where { |e|
            let name = ($e.name | path basename)
            if $pat_base == "*" {
              true
            } else if ($pat_base | str starts-with "*.") {
              $name | str ends-with ($pat_base | str substring 1..)
            } else {
              $name == $pat_base
            }
          }
        | get name
      } catch { [] }
    } else {
      []
    }
  }

  if ($resolved_matches | is-not-empty) {
    return (
      $resolved_matches
      | each { |m|
          if ($m | path type) == "dir" {
            $m | path expand
          } else {
            $m | path dirname | path expand
          }
        }
      | uniq
    )
  }

  let fallback = ($candidate | path dirname)
  if ($fallback | path exists) and (($fallback | path type) == "dir") {
    [($fallback | path expand)]
  } else {
    [$base_cwd]
  }
}

# Return true only if a create+unlink probe succeeds in dir (honors POSIX ACLs).
export def _subtitle-check-dir-writable [
  dir: string # Directory path to test for write access
]: nothing -> bool {
  if (not ($dir | path exists)) or (($dir | path type) != "dir") {
    return false
  }
  let probe = $dir | path join $".subliminal-write-probe.($nu.pid)"
  try {
    "" | save --force $probe
    rm --force $probe
    true
  } catch {
    false
  }
}

# Format an actionable PermissionError message with bidirectional setfacl repair instructions.
export def _subtitle-format-permission-error [
  dir: string   # Non-writable target directory
  user?: string # Optional username override for deterministic testing
]: nothing -> string {
  let u = if ($user | default "" | str trim | is-not-empty) {
    $user | str trim
  } else {
    $env.USER? | default "user"
  }
  $"Target directory is not writable: '($dir)'. Fix Transmission POSIX ACLs with:\n  sudo setfacl -R -m \"u:($u):rwx,u:transmission:rwx,g::rwx,m::rwx\" \"($dir)\"\n  sudo setfacl -R -d -m \"u:($u):rwx,u:transmission:rwx,g::rwx,m::rwx\" \"($dir)\"\nOr save subtitles elsewhere with: -d <writable_dir>"
}

#download subtitles via subliminal (pre-flight checks target directory writability)
export def --wrapped subtitle-downloader [
  file_pattern:glob
  ...rest
  --language(-l):string = "es"
] {
  let str_rest = ($rest | each { |x| $x | into string })
  if (not ("-h" in $str_rest)) and (not ("--help" in $str_rest)) {
    let target_dirs = _subtitle-resolve-target-dirs ($file_pattern | into string) $str_rest
    for d in $target_dirs {
      if not (_subtitle-check-dir-writable $d) {
        return-error (_subtitle-format-permission-error $d)
      }
    }
  }
  subliminal download -l $language -s $file_pattern ...$rest
}

#terminal command screenshot
@example "saves the output of ls into output.svg" { ls | termshot }
export def termshot [
    output_file:string = "output"
] {
    termframe -o $"($output_file).svg" --theme dark-pastel --width (term size).columns --height (term size).rows --font-family "Monocraft Nerd Font" --bold-is-bright true --window-style compact
}

#kill mcp node servers running
export def killnode [] {
    psn node | find mcp & exte & gemini & skip | find -v vivaldi | killn
}

#paste text from clipboard
export def paste [] {
    if $env.XDG_CURRENT_DESKTOP == "gnome" {
        xsel --output --clipboard
    } else if $env.XDG_CURRENT_DESKTOP == "Hyprland" {
        wl-paste
    }
    
}

#netspeed graph
export def netspeed [] {
let host = sys host | get hostname
  
  let device = if ($host like $env.MY_ENV_VARS.hosts.2) or ($host like $env.MY_ENV_VARS.hosts.8) {
        sys net | where name =~ '^en' | get name.0
      } else {
        sys net | where name =~ '^wl' | get name.0
      }
      
    nload -u H -U H $device
}


export alias gtes = gtypist --colors 7,0 esp.typ

# Check whether cliamp's provider-ytmusic Wasm plugin is installed and trusted
export def _ycliamp-has-ytmusic-plugin [
  --plugins-dir: string = "" # override plugins directory for testing
]: nothing -> bool {
  let dir = if ($plugins_dir | is-not-empty) {
    $plugins_dir | path expand
  } else {
    $env.HOME | path join ".config" "cliamp" "plugins"
  }
  if not ($dir | path exists) {
    return false
  }
  let has_wasm = try {
    ls $dir
    | where type == file
    | where {|f| ($f.name | path basename) =~ 'ytmusic.*\.wasm$' }
    | is-not-empty
  } catch {
    false
  }
  if not $has_wasm {
    return false
  }
  let trust_file = $dir | path join ".trust.json"
  if not ($trust_file | path exists) {
    return false
  }
  let trust_entry = try {
    open $trust_file | get --optional plugins.ytmusic | default ""
  } catch {
    ""
  }
  $trust_entry | is-not-empty
}

# Build lean CLI arguments for cliamp (defaults live in ~/.config/cliamp/config.toml)
export def _ycliamp-build-args [
  --youtube-music (-m) # use cliamp v3 provider-ytmusic (YouTube Music view)
  --youtube (-y)       # use cliamp v3 provider-ytmusic (YouTube view)
  --playlist: string = "" # playlist file path or URL when neither -m nor -y is set
]: nothing -> list<string> {
  if $youtube_music and $youtube {
    return-error "Cannot combine --youtube-music (-m) and --youtube (-y)"
  }
  if $youtube {
    return ["--provider" "youtube" "--auto-play"]
  }
  if $youtube_music {
    return ["--provider" "ytmusic" "--auto-play"]
  }
  if ($playlist | is-empty) {
    return-error "Playlist path or URL is required when neither -m nor -y is set"
  }
  [$playlist "--auto-play"]
}

# Lean wrapper for cliamp v3 (YouTube/YouTube Music Wasm providers & local playlists)
export def ycliamp [
  --local-youtube-playlist (-l) # select youtube playlist url from list, otherwise all liked music from local playlist
  --youtube-music (-m)          # use cliamp v3 provider-ytmusic (YouTube Music view)
  --youtube (-y)                # use cliamp v3 provider-ytmusic (YouTube view)
] {
  if $youtube_music and $youtube {
    return-error "Cannot combine --youtube-music (-m) and --youtube (-y)"
  }

  if $youtube or $youtube_music {
    if not (_ycliamp-has-ytmusic-plugin) {
      return-error "cliamp plugin 'provider-ytmusic' is not installed or trusted. Run:\n  cliamp plugins install cliamp/provider-ytmusic\n  cliamp setup ytmusic"
    }
    let args = if $youtube {
      _ycliamp-build-args --youtube
    } else {
      _ycliamp-build-args --youtube-music
    }
    ^cliamp ...$args
    return
  }

  let playlist = if $local_youtube_playlist {
    let selected = (
      open ($env.MY_ENV_VARS.linux_backup | path join "youtube_music_playlists" "youtube_playlists_urls.json")
      | input list -fd name (echo-g "Select a playlist:")
    )
    if ($selected | is-empty) {
      return
    }
    $selected.url
  } else {
    $env.MY_ENV_VARS.linux_backup | path join "youtube_music_playlists" "all_likes.m3u"
  }

  let args = _ycliamp-build-args --playlist $playlist
  ^cliamp ...$args
}
