def echo-g [str: string] { $"(ansi -e { fg: '#00ff00' attr: b })($str)(ansi reset)" }
def echo-y [str: string] { $"(ansi -e { fg: '#ffff00' attr: b })($str)(ansi reset)" }
def echo-r [str: string] { $"(ansi -e { fg: '#ff0000' attr: b })($str)(ansi reset)" }

# Resolve target operating system (cachyos vs ubuntu) with explicit override or auto-detection
export def resolve-backup-os [explicit_os: string = ""]: nothing -> string {
  if ($explicit_os | is-not-empty) {
    let normalized = ($explicit_os | str lowercase | str trim)
    if $normalized in ["cachyos", "cachy", "arch"] {
      "cachyos"
    } else if $normalized in ["ubuntu", "debian"] {
      "ubuntu"
    } else {
      $normalized
    }
  } else if (is-cachyos) {
    "cachyos"
  } else {
    "ubuntu"
  }
}

#backup sublime settings
@category backup
@search-terms sublime
export def "subl backup" [--os: string = ""] {
  cd $env.MY_ENV_VARS.linux_backup

  let source_dir = "~/.config/sublime-text"

  7z max sublime-Packages.7z ($source_dir | path join Packages | path expand)
  7z max sublime-installedPackages.7z ($source_dir | path join "Installed Packages" | path expand)
}

#restore sublime settings
@category backup
@search-terms sublime
export def "subl restore" [--os: string = ""] {
  cd $env.MY_ENV_VARS.linux_backup

  let dest = ($env.HOME | path join ".config" "sublime-text")
  mkdir $dest
  7z x sublime-installedPackages.7z $"-o($dest)/" -y
  7z x sublime-Packages.7z $"-o($dest)/" -y
}

# Resolve nchat's active config dir (nchat keeps using legacy ~/.nchat if present)
def _nchat-active-config-dir []: nothing -> string {
  let legacy = ($env.HOME | path join ".nchat")
  if ($legacy | path exists) { $legacy } else { $env.HOME | path join ".config" "nchat" }
}

#backup nchat settings
@category backup
@search-terms nchat
export def "nchat backup" [--os: string = ""] {
  cd $env.MY_ENV_VARS.linux_backup

  let source_dir = _nchat-active-config-dir
  if not ($source_dir | path exists) {
    return-error $"nchat config directory not found at ($source_dir)"
  }

  7z max nchat_config.7z ($source_dir + "/*.conf")
}

#restore nchat settings
@category backup
@search-terms nchat
export def "nchat restore" [--os: string = ""] {
  cd $env.MY_ENV_VARS.linux_backup

  let dest = _nchat-active-config-dir
  mkdir $dest
  ^7z x nchat_config.7z $"-o($dest)" "*.conf" "-x!nchat_config" -y
}

#backup gnome extensions settings
@category backup
@search-terms gnome
export def "gnome-extensions backup" [
  output_file: string = "gnome_shell_extensions_backup_24.04.txt"
  --os: string = ""
] {
  let target_os = (resolve-backup-os $os)
  if $target_os == "cachyos" {
    let has_gnome = (which gnome-shell | is-not-empty)
    if not $has_gnome {
      print (echo-y "Notice: GNOME Shell is not active. On CachyOS with Hyprland/Omarchy, use 'hyprlnd backup'. Skipping.")
      return
    }
  }

  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  let file = ($backup_dir | path join extensions | path join 24.04 | path join $output_file)
  mkdir ($file | path dirname)
  dconf dump /org/gnome/shell/extensions/ | save -f $file
  print (echo-g $"✓ Saved GNOME extensions to ($file)")
}

#restore gnome extensions settings
@category backup
@search-terms gnome
export def "gnome-extensions restore" [
  output_file: string = "gnome_shell_extensions_backup_24.04.txt"
  --os: string = ""
] {
  let target_os = (resolve-backup-os $os)
  if $target_os == "cachyos" {
    let has_gnome = (which gnome-shell | is-not-empty)
    if not $has_gnome {
      print (echo-y "Notice: GNOME Shell is not active. On CachyOS with Hyprland/Omarchy, use 'hyprlnd restore'. Skipping.")
      return
    }
  }

  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  let file = ($backup_dir | path join extensions | path join 24.04 | path join $output_file)
  if ($file | path exists) {
    bash -c $"dconf load /org/gnome/shell/extensions/ < ($file)"
    print (echo-g "✓ Restored GNOME extensions")
  } else {
    print (echo-y $"Notice: extensions backup not found at ($file)")
  }
}

#backup libre office settings
@category backup
@search-terms libreoffice
export def "libreoff backup" [--os: string = ""] {
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  let src = ($env.HOME | path join ".config" "libreoffice")
  let dst = ($backup_dir | path join "libreoffice")
  mkdir $dst
  if ($src | path exists) {
    try { cp -r ($src | path join "*") $dst } catch { cp -r $src $backup_dir }
    print (echo-g "✓ LibreOffice settings backed up")
  }
}

#restore libre office settings
@category backup
@search-terms libreoffice
export def "libreoff restore" [--os: string = ""] {
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  let src = ($backup_dir | path join "libreoffice")
  let dest = ($env.HOME | path join ".config" "libreoffice")
  if ($src | path exists) {
    mkdir $dest
    try { cp -r ($src | path join "*") $dest } catch { cp -r $src ($env.HOME | path join ".config") }
    print (echo-g "✓ Restored LibreOffice configuration")
  } else {
    print (echo-y $"Notice: LibreOffice backup not found at ($src)")
  }
}

#filter commands for sublime syntax file
@category utility
@search-terms filter
export def filter-command [type_of_command:string] {
  scope commands
  | where type == $type_of_command
  | get name
  | each {|com|
      $com | split row " " | get 0
    }
  | uniq
  | str join " | "
}

#update nushell sublime syntax
@category utility
@search-terms nushell sublime
export def "nushell-syntax-2-sublime" [
 --push(-p) #push changes in submile syntax repo
] {
  let builtin = filter-command built-in
  let plugins = filter-command plugin
  let custom = filter-command custom
  let keywords = filter-command keyword

  let aliases = scope aliases
      | get name
      | uniq
      | str join " | "

  let personal_external = $env.PATH
    | find -n bash & nushell
    | get 0
    | path expand
    | ls $in
    | find -v Readme
    | get name
    | path parse
    | get stem
    | str join " | "

  let operators = help operators | get operator | find -r "[a-z]" | str join " | "

  let extra_keywords = " | else | catch"
  let builtin = "    (?x: " + $builtin + ")"
  let plugins = "    (?x: " + $plugins + ")"
  let custom = "    (?x: " + $custom + ")"
  let keywords = "    (?x: " + $keywords + $extra_keywords + ")"
  let aliases = "    (?x: " + $aliases + ")"
  let personal_external = "    (?x: " + $personal_external + ")"
  let operators = "    (?x: " + $operators + ")"

  let new_commands = [] ++ [$builtin] ++ [$custom] ++ [$plugins] ++ [$keywords] ++ [$aliases] ++ [$personal_external] ++ [$operators]

  mut file = open ~/.config/sublime-text/Packages/User/nushell.sublime-syntax | lines
  let idx = $file | indexify | find '(?x:' | get index | drop | enumerate

  for i in $idx {
    $file = $file | upsert $i.item ($new_commands | get $i.index)
  }

  $file | save -f ~/.config/sublime-text/Packages/User/nushell.sublime-syntax

  cp ~/.config/sublime-text/Packages/User/nushell.sublime-syntax $env.MY_ENV_VARS.nushell_syntax_public

  if $push {
    cd $env.MY_ENV_VARS.nushell_syntax_public
    ai git-push -G
  }
}

#backup nushell history
@category backup
@search-terms history backup
export def "history backup" [
  output?: string = "hist" #output filename
  --os: string = ""
] {
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  let target = ($backup_dir | path join $"($output).db")
  open $nu.history-path | query db $"vacuum main into '($target)'"
  print (echo-g $"✓ Backed up Nushell history to ($target)")
}

#restore nushell history
@category backup
@search-terms history restore
export def "history restore" [
  input?: string = "hist" #input filename stem
  --os: string = ""
] {
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  let src = ($backup_dir | path join $"($input).db")
  if ($src | path exists) {
    cp -f $src $nu.history-path
    print (echo-g $"✓ Restored Nushell history from ($src)")
  } else {
    print (echo-y $"Notice: history database not found at ($src)")
  }
}

#export rclone config
@category backup
@search-terms rclone config export
export def "rclone export" [] {
  cd ~/.config/rclone
  nu-crypt -e -n rclone.conf
  mv rclone.conf.asc $env.MY_ENV_VARS.linux_backup
}

#import rclone config
@category backup
@search-terms rclone config import
export def "rclone import" [] {
  cd $env.MY_ENV_VARS.linux_backup
  nu-crypt -d -n rclone.conf.asc | save -f ~/.config/rclone/rclone.conf
  rclone listremotes
}

#backup guake settings
@category backup
@search-terms guake backup
export def "guake backup" [--os: string = ""] {
  let target_os = (resolve-backup-os $os)
  if $target_os == "cachyos" {
    let has_guake = (which guake | is-not-empty)
    if not $has_guake {
      print (echo-y "Notice: Guake is not installed. On CachyOS with Hyprland/Omarchy, terminal configuration is managed via ghostty. Skipping.")
      return
    }
  }

  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  guake --save-preferences ($backup_dir | path join guakesettings.txt)
  print (echo-g "✓ Guake preferences backed up")
}

#restore guake settings
@category backup
@search-terms guake restore
export def "guake restore" [--os: string = ""] {
  let target_os = (resolve-backup-os $os)
  if $target_os == "cachyos" {
    let has_guake = (which guake | is-not-empty)
    if not $has_guake {
      print (echo-y "Notice: Guake is not installed. On CachyOS with Hyprland/Omarchy, terminal configuration is managed via ghostty. Skipping.")
      return
    }
  }

  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  let target_file = ($backup_dir | path join guakesettings.txt)
  if ($target_file | path exists) {
    guake --restore-preferences $target_file
    print (echo-g "✓ Guake preferences restored")
  } else {
    print (echo-y $"Notice: Guake preferences backup not found at ($target_file)")
  }
}

#export zoxide database
@category backup
@search-terms zoxide backup
export def "zoxide backup" [--os: string = ""] {
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  let src = ($env.HOME | path join ".local" "share" "zoxide" "db.zo")
  if ($src | path exists) {
    cp -f $src $backup_dir
    print (echo-g $"✓ Saved zoxide database to ($backup_dir)/db.zo")
  } else {
    print (echo-y $"Notice: zoxide database not found at ($src)")
  }
}

#restore zoxide database
@category backup
@search-terms zoxide restore
export def "zoxide restore" [--os: string = ""] {
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  let src = ($backup_dir | path join "db.zo")
  let dst_dir = ($env.HOME | path join ".local" "share" "zoxide")
  if ($src | path exists) {
    mkdir $dst_dir
    cp -f $src ($dst_dir | path join "db.zo")
    print (echo-g $"✓ Restored zoxide database to ($dst_dir)/db.zo")
  } else {
    print (echo-y $"Notice: zoxide backup not found at ($src)")
  }
}

#backup zed settings
@category backup
@search-terms zed backup
export def "zed-backup" [--os: string = ""] {
  let target_os = (resolve-backup-os $os)
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  cd $backup_dir
  try { rm -f zed_config.7z }
  7z max zed_config ("~/.config/zed" | path expand) "-xr!context-mode" "-xr!*.bak" "-xr!*backup*"
  print (echo-g "✓ Archived Zed configuration to zed_config.7z")

  if $target_os == "cachyos" {
    let hypr_dir = ($backup_dir | path join "cachyos-omarchy-hyperland")
    if ($hypr_dir | path exists) and (($backup_dir | path join "zed_config.7z") | path exists) {
      cp -f ($backup_dir | path join "zed_config.7z") ($hypr_dir | path join "zed.7z")
      print (echo-g "✓ Synchronized zed.7z to cachyos-omarchy-hyperland")
    }
  }
}

#restore zed settings
@category backup
@search-terms zed restore
export def "zed-restore" [--os: string = ""] {
  let target_os = (resolve-backup-os $os)
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  cd $backup_dir
  let dest = ($env.HOME | path join ".config")
  let archive = if $target_os == "cachyos" and not (($backup_dir | path join "zed_config.7z") | path exists) and (($backup_dir | path join "cachyos-omarchy-hyperland" "zed.7z") | path exists) {
    $backup_dir | path join "cachyos-omarchy-hyperland" "zed.7z"
  } else {
    $backup_dir | path join "zed_config.7z"
  }
  if ($archive | path exists) {
    7z x $archive $"-o($dest)/" -y
    print (echo-g "✓ Restored Zed configuration to ~/.config/zed")
  } else {
    print (echo-y $"Notice: zed archive not found at ($archive)")
  }

  # Ensure ~/.local/bin/opencode exists if ~/.opencode/bin/opencode is present
  let user_opencode = ($env.HOME | path join ".opencode" "bin" "opencode")
  let local_bin_opencode = ($env.HOME | path join ".local" "bin" "opencode")
  if ($user_opencode | path exists) and not ($local_bin_opencode | path exists) {
    let local_bin_dir = ($env.HOME | path join ".local" "bin")
    if not ($local_bin_dir | path exists) {
      mkdir $local_bin_dir
    }
    try { ln -sf $user_opencode $local_bin_opencode } catch {}
    print (echo-g "✓ Created ~/.local/bin/opencode symlink")
  }

  let zed_settings = ($dest | path join "zed" "settings.json")
  if ($zed_settings | path exists) {
    try {
      let conf = (open $zed_settings)
      let current_opencode = ($conf | get -o agent_servers.opencode)
      let opencode_bin = if ($local_bin_opencode | path exists) {
        $local_bin_opencode
      } else if ($user_opencode | path exists) {
        $user_opencode
      } else {
        ""
      }
      if ($opencode_bin | is-not-empty) {
        if ($current_opencode | is-empty) or ($current_opencode | get -o type) != "custom" or ($current_opencode | get -o command) != $opencode_bin {
          let updated = ($conf | upsert agent_servers.opencode {
            type: "custom",
            command: $opencode_bin,
            args: ["acp"]
          })
          $updated | save -f $zed_settings
          print (echo-g $"✓ Configured custom opencode agent server in Zed settings \(($target_os)\)")
        }
      }
    } catch { |err|
      print (echo-y $"Notice configuring Zed OpenCode agent: ($err.msg)")
    }
  }
}

#backup ghostty settings
@category backup
@search-terms ghostty backup
export def "ghostty backup" [--os: string = ""] {
  let target_os = (resolve-backup-os $os)
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  cd $backup_dir
  7z max ghostty_config ("~/.config/ghostty" | path expand)
  print (echo-g "✓ Archived Ghostty configuration to ghostty_config.7z")

  if $target_os == "cachyos" {
    let hypr_dir = ($backup_dir | path join "cachyos-omarchy-hyperland")
    if ($hypr_dir | path exists) and (($backup_dir | path join "ghostty_config.7z") | path exists) {
      cp -f ($backup_dir | path join "ghostty_config.7z") ($hypr_dir | path join "ghostty.7z")
      print (echo-g "✓ Synchronized ghostty.7z to cachyos-omarchy-hyperland")
    }
  }
}

#restore ghostty settings
@category backup
@search-terms ghostty restore
export def "ghostty restore" [--os: string = ""] {
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  cd $backup_dir
  let dest = ($env.HOME | path join ".config")
  let archive = if (($backup_dir | path join "ghostty_config.7z") | path exists) {
    $backup_dir | path join "ghostty_config.7z"
  } else if (($backup_dir | path join "cachyos-omarchy-hyperland" "ghostty.7z") | path exists) {
    $backup_dir | path join "cachyos-omarchy-hyperland" "ghostty.7z"
  } else {
    ""
  }
  if ($archive | is-not-empty) and ($archive | path exists) {
    7z x $archive $"-o($dest)/" -y
    print (echo-g "✓ Restored Ghostty configuration to ~/.config/ghostty")
  } else {
    print (echo-y $"Notice: ghostty archive not found in ($backup_dir)")
  }
}

# Move legacy plugin credential files from plugins/ to the cliamp config root (cliamp v3 reads them there)
export def cliamp-migrate-legacy-credentials [
  --config-dir: string = "" # override cliamp config directory for testing
]: nothing -> list<string> {
  let cfg_dir = if ($config_dir | is-empty) {
    $env.HOME | path join ".config" "cliamp"
  } else {
    $config_dir | path expand
  }
  let plugins_dir = ($cfg_dir | path join "plugins")
  if not ($plugins_dir | path exists) {
    return []
  }

  mut migrated = []
  for file in (glob ($plugins_dir | path join "plugin_*_credentials.json") | sort) {
    let dest = ($cfg_dir | path join ($file | path basename))
    if ($dest | path exists) {
      ^chmod 600 $dest
      if ((open --raw $file) == (open --raw $dest)) {
        rm -f $file
      } else {
        print (echo-y $"Warning: keeping existing ($dest); legacy credential left at ($file)")
      }
      continue
    }
    ^mv -f $file $dest
    ^chmod 600 $dest
    $migrated = ($migrated | append $dest)
  }
  $migrated
}

#backup cliamp settings (including v3 Wasm plugins and trust metadata)
@category backup
@search-terms cliamp backup
export def "cliamp-backup" [] {
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  let src_dir = ($env.HOME | path join ".config" "cliamp")
  if not ($src_dir | path exists) {
    return-error $"cliamp config directory not found at ($src_dir)"
  }
  cliamp-migrate-legacy-credentials | ignore
  let archive = ($backup_dir | path join "cliamp_config.7z")
  mkdir $backup_dir
  let staging = (mktemp -d -t cliamp_backup_XXXXXX)
  let staged = ($staging | path join "cliamp_config.7z")
  try {
    let res = (do {
      ^7z a -t7z -snl -m0=lzma2 -mx=9 -ms=on -mmt=on $staged $src_dir "-xr!*.log" "-xr!*.sock" "-xr!*.sock.lock" "-xr!*.pid" "-xr!*.lock"
    } | complete)
    if ($res.exit_code == 0) and ($staged | path exists) {
      mv -f $staged $archive
    } else {
      return-error $"Failed to archive ($src_dir) \(exit ($res.exit_code)\): ($res.stderr | str trim)"
    }
  } finally {
    try { rm -rf $staging } catch {}
  }
}

#restore cliamp settings (preserving v3 Wasm plugins and trust metadata)
@category backup
@search-terms cliamp restore
export def "cliamp-restore" [--os: string = ""] {
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  let cliamp_7z = if (($backup_dir | path join "cliamp_config.7z") | path exists) {
    $backup_dir | path join "cliamp_config.7z"
  } else if (($backup_dir | path join "cliamp.7z") | path exists) {
    $backup_dir | path join "cliamp.7z"
  } else {
    ""
  }

  let dest = ($env.HOME | path join ".config")
  mkdir ($dest | path join "cliamp")
  if ($cliamp_7z | is-not-empty) and ($cliamp_7z | path exists) {
    7z x $cliamp_7z $"-o($dest)/" -y
    print (echo-g "✓ Restored cliamp configuration")
  } else {
    print (echo-y $"Notice: cliamp archive not found in ($backup_dir)")
  }

  let migrated = (cliamp-migrate-legacy-credentials)
  if ($migrated | is-not-empty) {
    print (echo-g $"✓ Migrated legacy cliamp plugin credentials: ($migrated | length)")
  }

  let plugins_dir = ($dest | path join "cliamp" "plugins")
  let has_ytmusic = if ($plugins_dir | path exists) {
    try {
      ls $plugins_dir
      | where type == file
      | where {|f| ($f.name | path basename) =~ 'ytmusic.*\.wasm$' }
      | is-not-empty
    } catch {
      false
    }
  } else {
    false
  }
  let trust_file = ($plugins_dir | path join ".trust.json")
  let is_trusted = if ($trust_file | path exists) {
    try {
      open $trust_file | get --optional plugins.ytmusic | default "" | is-not-empty
    } catch {
      false
    }
  } else {
    false
  }
  if not ($has_ytmusic and $is_trusted) {
    print (echo-y "Notice: cliamp plugin 'provider-ytmusic' is missing or untrusted. Run: cliamp plugins install cliamp/provider-ytmusic && cliamp setup ytmusic")
  }
}

const NON_CONFIG_ARCHIVES = ["omarchy-share-overlay.7z" "systemd-user.7z" "themes-user.7z"]
const OMARCHY_COLLECTORS = ["omarchy-agent-usage-agy" "omarchy-agent-usage-opencode"]
const OMARCHY_QML_PANELS = [
    { repo: "omarchy-agents-Panel.qml", rel: "shell/plugins/agents/Panel.qml" }
    { repo: "omarchy-monitor-Panel.qml", rel: "shell/plugins/panels/monitor/Panel.qml" }
]
const HYPR_HOST_SPECIFIC_FILES = [
    "hypr/hyprmoncfg-monitors.lua"
    "hypr/monitors.lua"
    "hypr/monitors.conf"
    "hypr/wallpaper_effects/.wallpaper_current"
    "hypr/wallust/wallust-hyprland.conf"
]

# 7z exclude flags for host-specific/stateful Hyprland files in shared hypr.7z
def _hypr-host-specific-exclude-flags []: nothing -> list<string> {
    $HYPR_HOST_SPECIFIC_FILES | each {|p| $"-xr!($p)" }
}

# Helper to archive <src_dir>/systemd/user into <dst_dir>/systemd-user.7z preserving symlinks
def _archive-systemd-user [src_dir: string, dst_dir: string, staging_dir: string] {
    let sd_src = ($src_dir | path join "systemd" "user")
    if ($sd_src | path exists) {
        let sd_arch = ($staging_dir | path join "systemd-user.7z")
        try {
            let res = (do {
                cd $sd_src
                ^7z a -t7z -snl -m0=lzma2 -mx=9 -ms=on -mmt=on "-xr!*.bak" $sd_arch "."
            } | complete)
            if $res.exit_code == 0 and ($sd_arch | path exists) {
                mv -f $sd_arch ($dst_dir | path join "systemd-user.7z")
            } else {
                print $"Warning archiving systemd/user \(exit ($res.exit_code)\): ($res.stderr | str trim)"
            }
        } catch { |err|
            print $"Warning archiving systemd/user: ($err.msg)"
        }
    }
}

# Helper to extract <src_dir>/systemd-user.7z into <dst_dir>/systemd/user preserving symlinks
def _restore-systemd-user [src_dir: string, dst_dir: string] {
    let sd_arch = ($src_dir | path join "systemd-user.7z")
    if ($sd_arch | path exists) {
        let sd_dst = ($dst_dir | path join "systemd" "user")
        mkdir $sd_dst
        try {
            do { ^7z x -snl $sd_arch $"-o($sd_dst)" -y } | complete
        } catch { |err|
            print $"Warning extracting systemd-user.7z: ($err.msg)"
        }
    }
}

# Return greeter.toml content with [user].default updated to $active_user (leaving [session].default untouched)
def _adapt-greeter-user [greeter_src: string, active_user: string] {
    let content = (open --raw $greeter_src)
    if ($active_user | is-empty) {
        return $content
    }
    $content | str replace -r '(?m)(\[user\]\r?\n\s*default\s*=\s*")[^"]+(")' ('${1}' + $active_user + '${2}')
}

# Return noctalia-greeter.conf content with u:<old>: ACL entries adapted to $target_user
def _adapt-greeter-tmpfiles-user [conf_path: string, target_user: string]: nothing -> string {
    let raw = (open --raw $conf_path)
    let safe_user = if ($target_user | is-not-empty) and ($target_user =~ '^[a-z_][a-z0-9_-]*$') and ($target_user not-in ["root" "greeter" "guest"]) {
        $target_user
    } else {
        "kira"
    }
    $raw | str replace --regex --all 'u:[a-z_][a-z0-9_-]*:' $"u:($safe_user):"
}

# Run curated app backup suite with fault isolation
def _run-app-backup-suite [target_os: string] {
    let steps = [
        { app: "agy", fn: { agy backup --os $target_os } }
        { app: "opn", fn: { opn backup --os $target_os } }
        { app: "subl", fn: { subl backup --os $target_os } }
        { app: "nchat", fn: { nchat backup --os $target_os } }
        { app: "libreoff", fn: { libreoff backup --os $target_os } }
        { app: "yt-x", fn: { yt-x backup --os $target_os } }
        { app: "yt-dlp", fn: { yt-dlp backup --os $target_os } }
        { app: "cliamp", fn: { cliamp-backup } }
        { app: "ttt", fn: { ttt-backup --os $target_os } }
        { app: "cmdg", fn: { cmdg backup --os $target_os } }
        { app: "vivaldi", fn: { vivaldi-backup --os $target_os } }
        { app: "zoxide", fn: { zoxide backup --os $target_os } }
        { app: "history", fn: { history backup } }
    ]
    let all_steps = if $target_os == "ubuntu" {
        $steps | append { app: "guake", fn: { guake backup --os $target_os } }
    } else {
        $steps
    }
    let summary = ($all_steps | each { |s|
        try {
            do $s.fn
            { app: $s.app, status: "ok", detail: "backed up" }
        } catch { |err|
            { app: $s.app, status: "failed", detail: ($err.msg? | default "error") }
        }
    })
    print (echo-g "=== App Backup Summary ===")
    print $summary
}

# Run curated app restore suite with fault isolation
def _run-app-restore-suite [target_os: string] {
    let steps = [
        { app: "agy", fn: { agy restore --os $target_os } }
        { app: "opn", fn: { opn restore --os $target_os } }
        { app: "subl", fn: { subl restore --os $target_os } }
        { app: "nchat", fn: { nchat restore --os $target_os } }
        { app: "libreoff", fn: { libreoff restore --os $target_os } }
        { app: "yt-x", fn: { yt-x restore --os $target_os } }
        { app: "yt-dlp", fn: { yt-dlp restore --os $target_os } }
        { app: "cliamp", fn: { cliamp-restore --os $target_os } }
        { app: "ttt", fn: { ttt-restore --os $target_os } }
        { app: "cmdg", fn: { cmdg restore --os $target_os } }
        { app: "vivaldi", fn: { vivaldi-restore --os $target_os } }
        { app: "zoxide", fn: { zoxide restore --os $target_os } }
        { app: "history", fn: { history restore } }
    ]
    let all_steps = if $target_os == "ubuntu" {
        $steps | append { app: "guake", fn: { guake restore --os $target_os } }
    } else {
        $steps
    }
    let summary = ($all_steps | each { |s|
        try {
            do $s.fn
            { app: $s.app, status: "ok", detail: "restored" }
        } catch { |err|
            { app: $s.app, status: "failed", detail: ($err.msg? | default "error") }
        }
    })
    print (echo-g "=== App Restore Summary ===")
    print $summary
}

# Internal helper for modular and testable OS/desktop & Hyprland backup
export def perform-hyprland-backup [
    --source-dir: string = ""
    --target-dir: string = ""
    --os: string = ""
    --with-apps
    --linux-backup-dir: string = ""
    --omarchy-share-dir: string = ""
    --greeter-dir: string = ""
    --tmpfiles-dir: string = ""
    --cronie-dropin-dir: string = ""
    --home-dir: string = ""
    --skip-system
    --dry-run
] {
    let target_os = (resolve-backup-os $os)
    let cachyos = ($target_os == "cachyos")
    let sandboxed = (
        ($source_dir | is-not-empty)
        or ($target_dir | is-not-empty)
        or ($linux_backup_dir | is-not-empty)
        or ($omarchy_share_dir | is-not-empty)
        or ($greeter_dir | is-not-empty)
        or ($tmpfiles_dir | is-not-empty)
        or ($cronie_dropin_dir | is-not-empty)
        or ($home_dir | is-not-empty)
    )
    let eff_home = if ($home_dir | is-not-empty) { $home_dir | path expand } else { $env.HOME }
    let src_dir = if ($source_dir | is-not-empty) { $source_dir } else { ($eff_home | path join ".config") }
    let linux_backup = if ($linux_backup_dir | is-not-empty) {
        $linux_backup_dir | path expand
    } else {
        (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
    }
    let dst_dir = if ($target_dir | is-empty) {
        if $cachyos {
            $linux_backup | path join "cachyos-omarchy-hyperland"
        } else {
            $linux_backup | path join "ubuntu-desktop"
        }
    } else {
        $target_dir
    }

    if $dry_run {
        print (echo-g $"[DRY-RUN] Would backup ($target_os) configurations from ($src_dir) to ($dst_dir)")
        if $cachyos {
            print "  Directories: hypr, omarchy, fontconfig, wallust, eww, wlogout, waybar, swaync, rofi, walker, mako, gtk-3.0, gtk-4.0, qt6ct, qt5ct, environment.d, ghostty, xkb, voxtype, zathura, zed, mise, systemd/user"
            print "  Omarchy share overlay: omarchy-share-overlay.7z (excluding .git, themes, *.bak)"
            print "  Repo assets: omarchy-agent-usage-agy, omarchy-agent-usage-opencode, omarchy-agents-Panel.qml, omarchy-monitor-Panel.qml"
            print "  Standalone files: .gtkrc-2.0, mimeapps.list, xdg-terminals.list, screensaver.txt, sync-bar-theming.sh, hypridle.conf, voxtype_config.toml, auto-power-profile, greeter.toml, sync.toml, noctalia-greeter.conf, cronie-allow-v8-jit.conf"
            if (($src_dir | path join "hyprmoncfg") | path exists) {
                let hostname = (sys host | get hostname)
                print $"  Machine-specific: hyprmoncfg/($hostname).7z - display profiles stored host-keyed"
            }
        } else {
            print "  Desktop dirs (ubuntu-desktop/): gtk-3.0, gtk-4.0, fontconfig, zathura, ghostty, conky, environment.d, systemd/user, plus optional hypr, waybar, wlogout, swaync, rofi, wallust"
            print "  Standalone & themes: .gtkrc-2.0, .conkyrc, mimeapps.list, ~/.themes -> themes-user.7z"
            print "  GNOME settings: gnome-extensions (extensions/24.04/), gnome3-keybind-backup/ (keybindings.dconf, custom-keys.dconf, custom-values.dconf)"
        }
        if $with_apps {
            let app_list = if $cachyos {
                "agy, opn, subl, nchat, libreoff, yt-x, yt-dlp, cliamp, ttt, cmdg, vivaldi, zoxide, history"
            } else {
                "agy, opn, subl, nchat, libreoff, yt-x, yt-dlp, cliamp, ttt, cmdg, vivaldi, zoxide, history, guake"
            }
            print $"  App backups (--with-apps): ($app_list)"
        }
        return
    }

    mkdir $dst_dir
    let staging_dir = (mktemp -d -t cachy_hypr_backup_XXXXXX)

    try {
        if $cachyos {
            let cachy_dirs = [
                { dir: "hypr", arch: "hypr" },
                { dir: "omarchy", arch: "omarchy" },
                { dir: "fontconfig", arch: "fontconfig" },
                { dir: "wallust", arch: "wallust" },
                { dir: "eww", arch: "eww" },
                { dir: "wlogout", arch: "wlogout" },
                { dir: "waybar", arch: "waybar" },
                { dir: "swaync", arch: "swaync" },
                { dir: "rofi", arch: "rofi" },
                { dir: "walker", arch: "walker" },
                { dir: "mako", arch: "mako" },
                { dir: "gtk-3.0", arch: "gtk-3.0" },
                { dir: "gtk-4.0", arch: "gtk-4.0" },
                { dir: "qt6ct", arch: "qt6ct" },
                { dir: "qt5ct", arch: "qt5ct" },
                { dir: "environment.d", arch: "environment" },
                { dir: "ghostty", arch: "ghostty" },
                { dir: "xkb", arch: "xkb" },
                { dir: "voxtype", arch: "voxtype" },
                { dir: "zathura", arch: "zathura" },
                { dir: "zed", arch: "zed" },
                { dir: "mise", arch: "mise" }
            ]

            for item in $cachy_dirs {
                let comp_path = ($src_dir | path join $item.dir)
                if ($comp_path | path exists) {
                    let arch_file = ($staging_dir | path join $"($item.arch).7z")
                    let extra_excludes = if ($item.dir == "hypr") { _hypr-host-specific-exclude-flags } else { [] }
                    try {
                        let res = (do { ^7z a -t7z -snl -m0=lzma2 -mx=9 -ms=on -mmt=on "-xr!*.bak" ...$extra_excludes $arch_file $comp_path } | complete)
                        if $res.exit_code == 0 and ($arch_file | path exists) {
                            mv -f $arch_file ($dst_dir | path join $"($item.arch).7z")
                        } else {
                            print $"Warning archiving ($item.dir) \(exit ($res.exit_code)\): ($res.stderr | str trim)"
                        }
                    } catch { |err|
                        print $"Warning archiving ($item.dir): ($err.msg)"
                    }
                }
            }

            # User systemd units (stored relative to systemd/user, preserving unit symlinks/masks)
            _archive-systemd-user $src_dir $dst_dir $staging_dir

            # Omarchy share overlay (~/.local/share/omarchy -> omarchy-share-overlay.7z, excluding .git/themes)
            let share_dir = if ($omarchy_share_dir | is-not-empty) {
                $omarchy_share_dir | path expand
            } else if not $sandboxed {
                ($eff_home | path join ".local" "share" "omarchy")
            } else {
                ""
            }
            if ($share_dir | is-not-empty) and ($share_dir | path exists) {
                let overlay_arch = ($staging_dir | path join "omarchy-share-overlay.7z")
                try {
                    let res = (do {
                        cd $share_dir
                        ^7z a -t7z -snl -m0=lzma2 -mx=9 -ms=on -mmt=on "-xr!.git" "-xr!themes" "-xr!*.bak" $overlay_arch "."
                    } | complete)
                    if $res.exit_code == 0 and ($overlay_arch | path exists) {
                        mv -f $overlay_arch ($dst_dir | path join "omarchy-share-overlay.7z")
                    } else {
                        print $"Warning archiving omarchy-share-overlay \(exit ($res.exit_code)\): ($res.stderr | str trim)"
                    }
                } catch { |err|
                    print $"Warning archiving omarchy-share-overlay: ($err.msg)"
                }

                # Sync live collectors & custom QML panels into linux_backup root (when not sandboxed without --linux-backup-dir)
                if (not $sandboxed) or ($linux_backup_dir | is-not-empty) {
                    for collector in $OMARCHY_COLLECTORS {
                        let c_local = ($share_dir | path join "bin" $collector)
                        let c_sys = if (not $sandboxed) and (not $skip_system) { ("/usr/share/omarchy/bin" | path join $collector) } else { "" }
                        let c_src = if ($c_local | path exists) { $c_local } else if ($c_sys | is-not-empty) and ($c_sys | path exists) { $c_sys } else { "" }
                        if ($c_src | is-not-empty) {
                            try { cp -f $c_src ($linux_backup | path join $collector) } catch {}
                        }
                    }

                    for panel in $OMARCHY_QML_PANELS {
                        let p_local = ($share_dir | path join $panel.rel)
                        let p_sys = if (not $sandboxed) and (not $skip_system) { ("/usr/share/omarchy" | path join $panel.rel) } else { "" }
                        let p_src = if ($p_local | path exists) { $p_local } else if ($p_sys | is-not-empty) and ($p_sys | path exists) { $p_sys } else { "" }
                        if ($p_src | is-not-empty) {
                            try { cp -f $p_src ($linux_backup | path join $panel.repo) } catch {}
                        }
                    }
                }
            }

            # Machine-specific hyprmoncfg display profiles (host-keyed archive)
            let hmc_src = ($src_dir | path join "hyprmoncfg")
            if ($hmc_src | path exists) {
                let hostname = (sys host | get hostname)
                let hmc_dst_dir = ($dst_dir | path join "hyprmoncfg")
                mkdir $hmc_dst_dir
                let arch_file = ($staging_dir | path join $"($hostname).7z")
                try {
                    let res = (do { ^7z a -t7z -snl -m0=lzma2 -mx=9 -ms=on -mmt=on $arch_file $hmc_src } | complete)
                    if $res.exit_code == 0 and ($arch_file | path exists) {
                        mv -f $arch_file ($hmc_dst_dir | path join $"($hostname).7z")
                        print (echo-g $"✓ Backed up hyprmoncfg profiles -> hyprmoncfg/($hostname).7z")
                    } else {
                        print $"Warning archiving hyprmoncfg \(exit ($res.exit_code)\): ($res.stderr | str trim)"
                    }
                } catch { |err|
                    print $"Warning archiving hyprmoncfg: ($err.msg)"
                }
            }

            # Standalone files
            let gtkrc_src = if ($source_dir | is-empty) { ($eff_home | path join ".gtkrc-2.0") } else { ($src_dir | path join ".gtkrc-2.0") }
            if ($gtkrc_src | path exists) {
                cp -f $gtkrc_src ($dst_dir | path join ".gtkrc-2.0")
            }

            let mime_src = ($src_dir | path join "mimeapps.list")
            if ($mime_src | path exists) {
                cp -f $mime_src ($dst_dir | path join "mimeapps.list")
            }

            let xdg_src = ($src_dir | path join "xdg-terminals.list")
            if ($xdg_src | path exists) {
                cp -f $xdg_src ($dst_dir | path join "xdg-terminals.list")
            }

            let screensaver_candidates = [
                ($src_dir | path join "omarchy" "branding" "screensaver.txt"),
                ($src_dir | path join "omarchy" "screensaver.txt"),
                ($src_dir | path join "screensaver.txt")
            ]
            for c in $screensaver_candidates {
                if ($c | path exists) {
                    cp -f $c ($dst_dir | path join "screensaver.txt")
                    break
                }
            }

            let sync_bar_candidates = [
                ($src_dir | path join "omarchy" "hooks" "theme-set.d" "sync-bar-theming.sh"),
                ($src_dir | path join "sync-bar-theming.sh")
            ]
            for c in $sync_bar_candidates {
                if ($c | path exists) {
                    cp -f $c ($dst_dir | path join "sync-bar-theming.sh")
                    break
                }
            }

            let hypridle_candidates = [
                ($src_dir | path join "hypr" "hypridle.conf"),
                ($src_dir | path join "hypridle.conf")
            ]
            for c in $hypridle_candidates {
                if ($c | path exists) {
                    cp -f $c ($dst_dir | path join "hypridle.conf")
                    break
                }
            }

            let voxtype_candidates = [
                ($src_dir | path join "voxtype" "config.toml"),
                ($src_dir | path join "voxtype_config.toml")
            ]
            for c in $voxtype_candidates {
                if ($c | path exists) {
                    cp -f $c ($dst_dir | path join "voxtype_config.toml")
                    break
                }
            }

            # System files (auto-power-profile & Noctalia greeter / greetd fallback)
            if (not $sandboxed) and (not $skip_system) {
                if ("/usr/local/bin/auto-power-profile" | path exists) {
                    try { cp -f "/usr/local/bin/auto-power-profile" ($dst_dir | path join "auto-power-profile") } catch {}
                }
            }
            let g_dir = if ($greeter_dir | is-not-empty) {
                $greeter_dir | path expand
            } else if (not $sandboxed) and (not $skip_system) {
                if ("/var/lib/noctalia-greeter" | path exists) { "/var/lib/noctalia-greeter" } else { "/etc/greetd" }
            } else {
                ""
            }
            if ($g_dir | is-not-empty) and ($g_dir | path exists) {
                for g_cand in [($g_dir | path join "greeter.toml") ($g_dir | path join "hyprland.toml")] {
                    if ($g_cand | path exists) {
                        try { cp -f $g_cand ($dst_dir | path join "greeter.toml") } catch {}
                        break
                    }
                }
                let sync_cand = ($g_dir | path join "sync.toml")
                if ($sync_cand | path exists) {
                    try { cp -f $sync_cand ($dst_dir | path join "sync.toml") } catch {}
                }
            }
            let t_dir = if ($tmpfiles_dir | is-not-empty) {
                $tmpfiles_dir | path expand
            } else if (not $sandboxed) and (not $skip_system) {
                "/etc/tmpfiles.d"
            } else {
                ""
            }
            if ($t_dir | is-not-empty) {
                let tf_cand = ($t_dir | path join "noctalia-greeter.conf")
                if ($tf_cand | path exists) {
                    try { cp -f $tf_cand ($dst_dir | path join "noctalia-greeter.conf") } catch {}
                }
            }
            let c_dir = if ($cronie_dropin_dir | is-not-empty) {
                $cronie_dropin_dir | path expand
            } else if (not $sandboxed) and (not $skip_system) {
                "/etc/systemd/system/cronie.service.d"
            } else {
                ""
            }
            if ($c_dir | is-not-empty) {
                let cronie_cand = ($c_dir | path join "allow-v8-jit.conf")
                if ($cronie_cand | path exists) {
                    try { cp -f $cronie_cand ($dst_dir | path join "cronie-allow-v8-jit.conf") } catch {}
                }
            }
        } else {
            let ubu_dirs = [
                { dir: "gtk-3.0", arch: "gtk-3.0" },
                { dir: "gtk-4.0", arch: "gtk-4.0" },
                { dir: "fontconfig", arch: "fontconfig" },
                { dir: "zathura", arch: "zathura" },
                { dir: "ghostty", arch: "ghostty" },
                { dir: "conky", arch: "conky" },
                { dir: "environment.d", arch: "environment" },
                { dir: "waybar", arch: "waybar" },
                { dir: "hypr", arch: "hypr" },
                { dir: "wlogout", arch: "wlogout" },
                { dir: "swaync", arch: "swaync" },
                { dir: "rofi", arch: "rofi" },
                { dir: "wallust", arch: "wallust" }
            ]
            for item in $ubu_dirs {
                let comp_path = ($src_dir | path join $item.dir)
                if ($comp_path | path exists) {
                    let arch_file = ($staging_dir | path join $"($item.arch).7z")
                    try {
                        let res = (do { ^7z a -t7z -snl -m0=lzma2 -mx=9 -ms=on -mmt=on "-xr!*.bak" "-xr!.git" $arch_file $comp_path } | complete)
                        if $res.exit_code == 0 and ($arch_file | path exists) {
                            mv -f $arch_file ($dst_dir | path join $"($item.arch).7z")
                        } else {
                            print $"Warning archiving ($item.dir) \(exit ($res.exit_code)\): ($res.stderr | str trim)"
                        }
                    } catch { |err|
                        print $"Warning archiving ($item.dir): ($err.msg)"
                    }
                }
            }

            _archive-systemd-user $src_dir $dst_dir $staging_dir

            # Standalone Ubuntu desktop files
            let gtkrc_src = if (($eff_home | path join ".gtkrc-2.0") | path exists) {
                ($eff_home | path join ".gtkrc-2.0")
            } else {
                ($src_dir | path join ".gtkrc-2.0")
            }
            if ($gtkrc_src | path exists) {
                cp -f $gtkrc_src ($dst_dir | path join ".gtkrc-2.0")
            }

            let conkyrc_src = if (($eff_home | path join ".conkyrc") | path exists) {
                ($eff_home | path join ".conkyrc")
            } else {
                ($src_dir | path join ".conkyrc")
            }
            if ($conkyrc_src | path exists) {
                cp -f $conkyrc_src ($dst_dir | path join ".conkyrc")
            }

            let mime_src = ($src_dir | path join "mimeapps.list")
            if ($mime_src | path exists) {
                cp -f $mime_src ($dst_dir | path join "mimeapps.list")
            }

            let themes_src = ($eff_home | path join ".themes")
            if ($themes_src | path exists) {
                let th_arch = ($staging_dir | path join "themes-user.7z")
                try {
                    let res = (do {
                        cd $themes_src
                        ^7z a -t7z -snl -m0=lzma2 -mx=9 -ms=on -mmt=on "-xr!*.bak" $th_arch "."
                    } | complete)
                    if $res.exit_code == 0 and ($th_arch | path exists) {
                        mv -f $th_arch ($dst_dir | path join "themes-user.7z")
                    } else {
                        print $"Warning archiving ~/.themes \(exit ($res.exit_code)\): ($res.stderr | str trim)"
                    }
                } catch { |err|
                    print $"Warning archiving ~/.themes: ($err.msg)"
                }
            }

            if (not $sandboxed) and (not $skip_system) {
                if (which dconf | is-not-empty) {
                    try { gnome-extensions backup --os ubuntu } catch {}
                    let kb_dir = ($linux_backup | path join "gnome3-keybind-backup")
                    mkdir $kb_dir
                    try { ^dconf dump /org/gnome/desktop/wm/keybindings/ | save -f ($kb_dir | path join "keybindings.dconf") } catch {}
                    try { ^dconf dump /org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/ | save -f ($kb_dir | path join "custom-values.dconf") } catch {}
                    try { ^dconf read /org/gnome/settings-daemon/plugins/media-keys/custom-keybindings | save -f ($kb_dir | path join "custom-keys.dconf") } catch {}
                }
            }
        }
    } finally {
        try { rm -rf $staging_dir } catch {}
    }

    if $with_apps and (not $sandboxed) {
        _run-app-backup-suite $target_os
    }
}

# Internal helper for modular and testable OS/desktop & Hyprland restore
export def perform-hyprland-restore [
    --source-dir: string = ""
    --target-dir: string = ""
    --os: string = ""
    --with-apps
    --linux-backup-dir: string = ""
    --omarchy-share-dir: string = ""
    --greeter-dir: string = ""
    --tmpfiles-dir: string = ""
    --cronie-dropin-dir: string = ""
    --home-dir: string = ""
    --skip-system
    --dry-run
] {
    let target_os = (resolve-backup-os $os)
    let cachyos = ($target_os == "cachyos")
    let sandboxed = (
        ($source_dir | is-not-empty)
        or ($target_dir | is-not-empty)
        or ($linux_backup_dir | is-not-empty)
        or ($omarchy_share_dir | is-not-empty)
        or ($greeter_dir | is-not-empty)
        or ($tmpfiles_dir | is-not-empty)
        or ($cronie_dropin_dir | is-not-empty)
        or ($home_dir | is-not-empty)
    )
    let eff_home = if ($home_dir | is-not-empty) { $home_dir | path expand } else { $env.HOME }
    let linux_backup = if ($linux_backup_dir | is-not-empty) {
        $linux_backup_dir | path expand
    } else {
        (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
    }
    let src_dir = if ($source_dir | is-empty) {
        if $cachyos {
            $linux_backup | path join "cachyos-omarchy-hyperland"
        } else {
            let ubu_src = ($linux_backup | path join "ubuntu-desktop")
            let leg_src = ($linux_backup | path join "hyprland")
            if ($ubu_src | path exists) { $ubu_src } else if ($leg_src | path exists) { $leg_src } else { $ubu_src }
        }
    } else {
        $source_dir
    }
    let dst_dir = if ($target_dir | is-empty) { ($eff_home | path join ".config") } else { $target_dir }

    if $dry_run {
        print (echo-g $"[DRY-RUN] Would restore ($target_os) configurations from ($src_dir) to ($dst_dir)")
        let archives = if ($src_dir | path exists) { glob ($src_dir | path join "*.7z") } else { [] }
        let src_note = if ($src_dir | path exists) { "" } else { " \(not yet created\)" }
        print $"  Found ($archives | length) archives in ($src_dir)($src_note)"
        if $cachyos {
            print "  Omarchy share overlay: omarchy-share-overlay.7z -> ~/.local/share/omarchy (excluded from ~/.config)"
            print "  Repo assets: omarchy-agent-usage-agy, omarchy-agent-usage-opencode, omarchy-agents-Panel.qml, omarchy-monitor-Panel.qml"
            print "  Greeter: /var/lib/noctalia-greeter/{greeter,sync}.toml, /etc/tmpfiles.d/noctalia-greeter.conf (or /etc/greetd fallback), /etc/systemd/system/cronie.service.d/allow-v8-jit.conf"
            let hmc_hostname = (sys host | get hostname)
            let hmc_arch = ($src_dir | path join "hyprmoncfg" $"($hmc_hostname).7z")
            let hmc_state = if ($hmc_arch | path exists) { "present" } else { "absent" }
            print $"  Machine-specific archive: hyprmoncfg/($hmc_hostname).7z - ($hmc_state)"
        } else {
            print "  Ubuntu desktop: .conkyrc -> ~/.conkyrc, themes-user.7z -> ~/.themes, gnome-extensions (extensions/24.04/), gnome3-keybind-backup/"
        }
        if $with_apps {
            let app_list = if $cachyos {
                "agy, opn, subl, nchat, libreoff, yt-x, yt-dlp, cliamp, ttt, cmdg, vivaldi, zoxide, history"
            } else {
                "agy, opn, subl, nchat, libreoff, yt-x, yt-dlp, cliamp, ttt, cmdg, vivaldi, zoxide, history, guake"
            }
            print $"  App restores (--with-apps): ($app_list)"
        }
        return
    }

    if not ($src_dir | path exists) {
        if $cachyos or ($source_dir | is-not-empty) {
            error make { msg: $"Backup folder ($src_dir) does not exist." }
        }
    }

    mkdir $dst_dir

    if ($src_dir | path exists) {
        for archive in (glob ($src_dir | path join "*.7z")) {
            let base = ($archive | path basename)
            if $base in $NON_CONFIG_ARCHIVES { continue }
            let exclude_flags = if $cachyos { _hypr-host-specific-exclude-flags } else { [] }
            try {
                do { ^7z x -snl $archive $"-o($dst_dir)" -y ...$exclude_flags } | complete
            } catch { |err|
                print $"Warning extracting ($archive): ($err.msg)"
            }
        }
    }

    # Restore systemd/user units cleanly into <dst_dir>/systemd/user
    _restore-systemd-user $src_dir $dst_dir

    # Machine-specific hyprmoncfg display profiles & Omarchy assets (CachyOS)
    if $cachyos {
        let hmc_restore_hostname = (sys host | get hostname)
        let hmc_restore_arch = ($src_dir | path join "hyprmoncfg" $"($hmc_restore_hostname).7z")
        if ($hmc_restore_arch | path exists) {
            try {
                do { ^7z x -snl $hmc_restore_arch $"-o($dst_dir)" -y } | complete
                print (echo-g $"✓ Restored machine-specific hyprmoncfg profiles for ($hmc_restore_hostname)")
            } catch { |err|
                print (echo-y $"Warning restoring hyprmoncfg profiles: ($err.msg)")
            }
        } else {
            print (echo-y $"Notice: no machine-specific hyprmoncfg archive for ($hmc_restore_hostname) - skipping")
        }

        let share_dir = if ($omarchy_share_dir | is-not-empty) {
            $omarchy_share_dir | path expand
        } else if not $sandboxed {
            ($eff_home | path join ".local" "share" "omarchy")
        } else {
            ""
        }
        if ($share_dir | is-not-empty) {
            let overlay_arch = ($src_dir | path join "omarchy-share-overlay.7z")
            if ($overlay_arch | path exists) {
                mkdir $share_dir
                try {
                    do { ^7z x -snl $overlay_arch $"-o($share_dir)" -y } | complete
                } catch { |err|
                    print $"Warning extracting omarchy-share-overlay.7z: ($err.msg)"
                }
                for bin_item in (glob ($share_dir | path join "bin" "*")) {
                    if (($bin_item | path type) == "file") {
                        try { chmod +x $bin_item } catch {}
                    }
                }
                if (not $sandboxed) and (not $skip_system) {
                    for bin_name in ["omarchy-agent-opn", "omarchy-agent", "omarchy-default-agent"] {
                        let b_path = ($share_dir | path join "bin" $bin_name)
                        if ($b_path | path exists) {
                            try {
                                do { ^sudo ln -sfn $b_path ("/usr/local/bin" | path join $bin_name) } | complete
                            } catch {}
                        }
                    }
                    let cleanup_mod = ($linux_backup | path join "scripts" "omarchy_agent_cleanup.nu")
                    if ($cleanup_mod | path exists) {
                        try {
                            let nu_cmd = $"use '($cleanup_mod)' [cleanup-unwanted-omarchy-agents]; cleanup-unwanted-omarchy-agents --clean-config-dirs | ignore"
                            do { ^nu --no-config-file --no-std-lib -c $nu_cmd } | complete
                        } catch {}
                    }
                }
            }

            if (not $sandboxed) or ($linux_backup_dir | is-not-empty) {
                for collector in $OMARCHY_COLLECTORS {
                    let c_repo = ($linux_backup | path join $collector)
                    if ($c_repo | path exists) {
                        let c_local_dir = ($share_dir | path join "bin")
                        mkdir $c_local_dir
                        let c_local = ($c_local_dir | path join $collector)
                        try {
                            cp -f $c_repo $c_local
                            chmod 755 $c_local
                        } catch {}
                        if (not $sandboxed) and (not $skip_system) {
                            let sys_share = "/usr/share/omarchy"
                            if ($sys_share | path exists) {
                                let same_share = (try { (($sys_share | path expand) == ($share_dir | path expand)) } catch { false })
                                if not $same_share {
                                    let c_sys = ($sys_share | path join "bin" $collector)
                                    try {
                                        sudo mkdir -p ($c_sys | path dirname)
                                        sudo cp -f $c_repo $c_sys
                                        sudo chmod 755 $c_sys
                                    } catch {}
                                }
                            }
                            try {
                                do { ^sudo ln -sfn $c_local ("/usr/local/bin" | path join $collector) } | complete
                            } catch {}
                        }
                    }
                }

                for panel in $OMARCHY_QML_PANELS {
                    let p_repo = ($linux_backup | path join $panel.repo)
                    if ($p_repo | path exists) {
                        let p_local = ($share_dir | path join $panel.rel)
                        mkdir ($p_local | path dirname)
                        try { cp -f $p_repo $p_local } catch {}
                        if (not $sandboxed) and (not $skip_system) {
                            let sys_share = "/usr/share/omarchy"
                            if ($sys_share | path exists) {
                                let same_share = (try { (($sys_share | path expand) == ($share_dir | path expand)) } catch { false })
                                if not $same_share {
                                    let p_sys = ($sys_share | path join $panel.rel)
                                    try {
                                        sudo mkdir -p ($p_sys | path dirname)
                                        sudo cp -f $p_repo $p_sys
                                    } catch {}
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    # Restore standalone files
    let gtkrc_b = ($src_dir | path join ".gtkrc-2.0")
    if ($gtkrc_b | path exists) {
        if ($target_dir | is-empty) {
            try { cp -f $gtkrc_b ($eff_home | path join ".gtkrc-2.0") } catch {}
        } else {
            try { cp -f $gtkrc_b ($dst_dir | path join ".gtkrc-2.0") } catch {}
        }
    }

    if (not $cachyos) {
        let conkyrc_b = ($src_dir | path join ".conkyrc")
        if ($conkyrc_b | path exists) {
            if ($target_dir | is-empty) or ($home_dir | is-not-empty) {
                try { cp -f $conkyrc_b ($eff_home | path join ".conkyrc") } catch {}
            } else {
                try { cp -f $conkyrc_b ($dst_dir | path join ".conkyrc") } catch {}
            }
        }
    }

    let mimeapps = ($src_dir | path join "mimeapps.list")
    if ($mimeapps | path exists) {
        try { cp -f $mimeapps ($dst_dir | path join "mimeapps.list") } catch {}
    }

    let xdg_terminals = ($src_dir | path join "xdg-terminals.list")
    if ($xdg_terminals | path exists) {
        try { cp -f $xdg_terminals ($dst_dir | path join "xdg-terminals.list") } catch {}
    }

    let screensaver = ($src_dir | path join "screensaver.txt")
    if ($screensaver | path exists) {
        let omarchy_dest = ($dst_dir | path join "omarchy")
        let branding_dest = ($omarchy_dest | path join "branding")
        mkdir $omarchy_dest $branding_dest
        try { cp -f $screensaver ($omarchy_dest | path join "screensaver.txt") } catch {}
        try { cp -f $screensaver ($branding_dest | path join "screensaver.txt") } catch {}
        if ($target_dir | is-not-empty) {
            try { cp -f $screensaver ($dst_dir | path join "screensaver.txt") } catch {}
        }
    }

    let sync_bar = ($src_dir | path join "sync-bar-theming.sh")
    if ($sync_bar | path exists) {
        let sync_hook_dir = ($dst_dir | path join "omarchy" "hooks" "theme-set.d")
        mkdir $sync_hook_dir
        let sync_hook_dst = ($sync_hook_dir | path join "sync-bar-theming.sh")
        try {
            cp -f $sync_bar $sync_hook_dst
            chmod +x $sync_hook_dst
        } catch {}
    }

    let hypridle = ($src_dir | path join "hypridle.conf")
    if ($hypridle | path exists) {
        let hypr_dest = ($dst_dir | path join "hypr")
        mkdir $hypr_dest
        try { cp -f $hypridle ($hypr_dest | path join "hypridle.conf") } catch {}
    }

    let voxtype_cfg = ($src_dir | path join "voxtype_config.toml")
    if ($voxtype_cfg | path exists) {
        let voxtype_dest = ($dst_dir | path join "voxtype")
        mkdir $voxtype_dest
        try { cp -f $voxtype_cfg ($voxtype_dest | path join "config.toml") } catch {}
    }

    # Restore Noctalia greeter (or sandbox --greeter-dir) and system files
    let active_user = if ($home_dir | is-not-empty) {
        ($eff_home | path basename)
    } else {
        ($env.USER? | default (try { ^whoami | str trim } catch { "" }))
    }
    if ($tmpfiles_dir | is-not-empty) {
        let tf_src = ($src_dir | path join "noctalia-greeter.conf")
        if ($tf_src | path exists) {
            let t_dst = ($tmpfiles_dir | path expand)
            mkdir $t_dst
            try { _adapt-greeter-tmpfiles-user $tf_src $active_user | save -f ($t_dst | path join "noctalia-greeter.conf") } catch {}
        }
    }
    if ($cronie_dropin_dir | is-not-empty) {
        let cronie_src = ($src_dir | path join "cronie-allow-v8-jit.conf")
        if ($cronie_src | path exists) {
            let c_dst = ($cronie_dropin_dir | path expand)
            mkdir $c_dst
            try { cp -f $cronie_src ($c_dst | path join "allow-v8-jit.conf") } catch {}
        }
    }
    if ($greeter_dir | is-not-empty) {
        let g_dst = ($greeter_dir | path expand)
        mkdir $g_dst
        let greeter = ($src_dir | path join "greeter.toml")
        if ($greeter | path exists) {
            try { _adapt-greeter-user $greeter $active_user | save -f ($g_dst | path join "greeter.toml") } catch {}
        }
        let sync_toml = ($src_dir | path join "sync.toml")
        if ($sync_toml | path exists) {
            try { cp -f $sync_toml ($g_dst | path join "sync.toml") } catch {}
        }
    } else if $cachyos and (not $sandboxed) and (not $skip_system) {
        let auto_power = ($src_dir | path join "auto-power-profile")
        if ($auto_power | path exists) {
            try {
                sudo cp -f $auto_power /usr/local/bin/auto-power-profile
                sudo chmod +x /usr/local/bin/auto-power-profile
            } catch {
                print (echo-y "Notice: /usr/local/bin/auto-power-profile could not be restored automatically without sudo.")
            }
        }

        let cronie_src = ($src_dir | path join "cronie-allow-v8-jit.conf")
        if ($cronie_src | path exists) {
            try {
                sudo mkdir -p /etc/systemd/system/cronie.service.d
                sudo install -m 644 $cronie_src /etc/systemd/system/cronie.service.d/allow-v8-jit.conf
                do { ^sudo systemctl daemon-reload } | complete | ignore
                if ((do { ^systemctl is-active --quiet cronie.service } | complete).exit_code == 0) {
                    do { ^sudo systemctl restart cronie.service } | complete | ignore
                }
            } catch {
                print (echo-y "Notice: /etc/systemd/system/cronie.service.d/allow-v8-jit.conf could not be restored automatically without sudo.")
            }
        }

        let greeter = ($src_dir | path join "greeter.toml")
        let sync_toml = ($src_dir | path join "sync.toml")
        if ("/var/lib/noctalia-greeter" | path exists) {
            if ($greeter | path exists) {
                let tmp_g = (mktemp -t noctalia_greeter_XXXXXX)
                try {
                    _adapt-greeter-user $greeter $active_user | save -f $tmp_g
                    sudo install -o greeter -g greeter -m 644 $tmp_g /var/lib/noctalia-greeter/greeter.toml
                } catch {
                    print (echo-y "Notice: /var/lib/noctalia-greeter/greeter.toml could not be restored automatically without sudo.")
                } finally {
                    if ($tmp_g | path exists) { rm -f $tmp_g }
                }
            }
            if ($sync_toml | path exists) {
                try { sudo install -o greeter -g greeter -m 664 $sync_toml /var/lib/noctalia-greeter/sync.toml } catch {
                    print (echo-y "Notice: /var/lib/noctalia-greeter/sync.toml could not be restored automatically without sudo.")
                }
            }
            let tf_src = ($src_dir | path join "noctalia-greeter.conf")
            if ($tf_src | path exists) {
                let tmp_tf = (mktemp -t noctalia_tmpfiles_XXXXXX)
                try {
                    _adapt-greeter-tmpfiles-user $tf_src $active_user | save -f $tmp_tf
                    sudo mkdir -p /etc/tmpfiles.d
                    sudo install -m 644 $tmp_tf /etc/tmpfiles.d/noctalia-greeter.conf
                    do { ^sudo systemd-tmpfiles --create /etc/tmpfiles.d/noctalia-greeter.conf } | complete | ignore
                } catch {
                    print (echo-y "Notice: /etc/tmpfiles.d/noctalia-greeter.conf could not be restored automatically without sudo.")
                } finally {
                    if ($tmp_tf | path exists) { rm -f $tmp_tf }
                }
            }
            try {
                if ((do { ^systemctl is-active --quiet noctalia-greeter.service } | complete).exit_code == 0) {
                    do { ^sudo systemctl reload noctalia-greeter.service } | complete
                }
            } catch {}
        } else if ("/etc/greetd" | path exists) {
            if ($greeter | path exists) {
                let tmp_g = (mktemp -t noctalia_greeter_XXXXXX)
                try {
                    _adapt-greeter-user $greeter $active_user | save -f $tmp_g
                    sudo install -m 644 $tmp_g /etc/greetd/hyprland.toml
                } catch {
                    print (echo-y "Notice: /etc/greetd/hyprland.toml could not be restored automatically without sudo.")
                } finally {
                    if ($tmp_g | path exists) { rm -f $tmp_g }
                }
            }
            if ($sync_toml | path exists) {
                try { sudo cp -f $sync_toml /etc/greetd/sync.toml } catch {
                    print (echo-y "Notice: /etc/greetd/sync.toml could not be restored automatically without sudo.")
                }
            }
        }
    }

    # Parameterize legacy home path in extracted CachyOS configs
    if $cachyos and ((not $sandboxed) or ($home_dir | is-not-empty)) {
        let legacy_home = ("/home" | path join "kira")
        if $eff_home != $legacy_home {
            for cfg in [
                ($dst_dir | path join "qt5ct" "qt5ct.conf")
                ($dst_dir | path join "qt6ct" "qt6ct.conf")
                ($dst_dir | path join "gtk-3.0" "bookmarks")
                ($dst_dir | path join "wallust" "wallust.toml")
            ] {
                if ($cfg | path exists) {
                    try {
                        let content = (open --raw $cfg)
                        let updated = ($content | str replace --all $legacy_home $eff_home)
                        if $updated != $content { $updated | save -f $cfg }
                    } catch {}
                }
            }
        }
    }

    # Rewrite kira.* user plugin IDs if running under a different username
    if $cachyos and (not $sandboxed) and (not $skip_system) {
        let active_user = (try { $env.USER } catch { "kira" })
        if $active_user != "kira" {
            for plug in ["notifications" "habitica" "cloud" "sysinfo" "power" "agents" "torrents"] {
                let kira_plug = ($dst_dir | path join "omarchy" "plugins" $"kira.($plug)")
                let user_plug = ($dst_dir | path join "omarchy" "plugins" $"($active_user).($plug)")
                if ($kira_plug | path exists) and not ($user_plug | path exists) {
                    try { cp -r $kira_plug $user_plug } catch {}
                    let mf = ($user_plug | path join "manifest.json")
                    if ($mf | path exists) {
                        try {
                            open $mf | upsert id $"($active_user).($plug)" | collect | save -f $mf
                        } catch {}
                    }
                }
            }
            let sj = ($dst_dir | path join "omarchy" "shell.json")
            if ($sj | path exists) {
                try {
                    let raw_sj = (open --raw $sj)
                    let replaced_sj = ($raw_sj | str replace --all "kira." $"($active_user).")
                    if $replaced_sj != $raw_sj { $replaced_sj | save -f $sj }
                } catch {}
            }
        }
    }

    # Permissions enforcement on scripts
    for script_file in (glob ($dst_dir | path join "hypr" "scripts" "*.nu")) {
        try { chmod +x $script_file } catch {}
    }
    for script_file in (glob ($dst_dir | path join "hypr" "scripts" "*.sh")) {
        try { chmod +x $script_file } catch {}
    }
    for hook_file in (glob ($dst_dir | path join "omarchy" "hooks" "*" "*.sh")) {
        try { chmod +x $hook_file } catch {}
    }
    for plugin_script in (glob ($dst_dir | path join "omarchy" "plugins" "*" "scripts" "*")) {
        try { chmod +x $plugin_script } catch {}
    }
    for conky_script in (glob ($dst_dir | path join "conky" "scripts" "*.nu")) {
        try { chmod +x $conky_script } catch {}
    }

    # Ubuntu themes & GNOME settings restore
    if (not $cachyos) {
        let themes_arch = ($src_dir | path join "themes-user.7z")
        if ($themes_arch | path exists) {
            let themes_dst = ($eff_home | path join ".themes")
            mkdir $themes_dst
            try {
                do { ^7z x -snl $themes_arch $"-o($themes_dst)" -y } | complete
            } catch { |err|
                print $"Warning extracting themes-user.7z: ($err.msg)"
            }
        }

        if (not $sandboxed) and (not $skip_system) and (which dconf | is-not-empty) {
            try { gnome-extensions restore --os ubuntu } catch {}
            let kb_dir = ($linux_backup | path join "gnome3-keybind-backup")
            let kb_file = ($kb_dir | path join "keybindings.dconf")
            if ($kb_file | path exists) {
                try { open --raw $kb_file | ^dconf load /org/gnome/desktop/wm/keybindings/ } catch {}
            }
            let cv_file = ($kb_dir | path join "custom-values.dconf")
            if ($cv_file | path exists) {
                try { open --raw $cv_file | ^dconf load /org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/ } catch {}
            }
            let ck_file = ($kb_dir | path join "custom-keys.dconf")
            if ($ck_file | path exists) {
                try { ^dconf write /org/gnome/settings-daemon/plugins/media-keys/custom-keybindings (open --raw $ck_file | str trim) } catch {}
            }
        }
    }

    # Live-only service & widget refreshes
    if $cachyos and (not $sandboxed) and (not $skip_system) {
        try { do { ^systemctl --user daemon-reload } | complete } catch {}
        if (which hyprmoncfg | is-not-empty) {
            try { do { ^hyprmoncfg manage } | complete } catch {}
        }
        if (which omarchy-agent-usage-update | is-not-empty) {
            for agent_id in ["agy" "opencode"] {
                try { do { ^omarchy-agent-usage-update --force $agent_id } | complete } catch {}
            }
        }
    }

    if $with_apps and (not $sandboxed) {
        _run-app-restore-suite $target_os
    }
}

#backup OS/desktop and Hyprland configs
@category backup
@search-terms hyprland omarchy ubuntu os backup
export def "hyprlnd backup" [
    --dry-run            # Preview actions without modifying filesystem
    --os: string = ""    # Target OS override (cachyos|ubuntu; auto-detected when omitted)
    --with-apps          # Also run individual app backups after OS/desktop configs
] {
    perform-hyprland-backup --dry-run=$dry_run --os $os --with-apps=$with_apps
}

#restore OS/desktop and Hyprland configs
@category backup
@search-terms hyprland omarchy ubuntu os restore
export def "hyprlnd restore" [
    --dry-run            # Preview actions without modifying filesystem
    --os: string = ""    # Target OS override (cachyos|ubuntu; auto-detected when omitted)
    --with-apps          # Also run individual app restores after OS/desktop configs
] {
    perform-hyprland-restore --dry-run=$dry_run --os $os --with-apps=$with_apps
}

export alias "os-config backup" = hyprlnd backup
export alias "os-config restore" = hyprlnd restore

#backup ttt settings
@category backup
@search-terms ttt backup
export def "ttt-backup" [--os: string = ""] {
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  cd $backup_dir
  7z max ttt_config ("~/.config/ttt" | path expand)
}

#restore ttt settings
@category backup
@search-terms ttt restore
export def "ttt-restore" [--os: string = ""] {
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  cd $backup_dir
  let dest = ($env.HOME | path join ".config")
  let archive = ($backup_dir | path join "ttt_config.7z")
  if ($archive | path exists) {
    7z x $archive $"-o($dest)/" -y
    print (echo-g "✓ Restored ttt configuration")
  } else {
    print (echo-y $"Notice: ttt archive not found at ($archive)")
  }
}

#backup yt-x settings
@category backup
@search-terms yt-x backup
export def "yt-x backup" [--os: string = ""] {
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  cd $backup_dir
  7z max yt-x_config.7z ("~/.config/yt-x" | path expand)
}

#restore yt-x settings
@category backup
@search-terms yt-x restore
export def "yt-x restore" [--os: string = ""] {
  let target_os = (resolve-backup-os $os)
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  cd $backup_dir
  let dest = ($env.HOME | path join ".config")
  let archive = ($backup_dir | path join "yt-x_config.7z")
  if ($archive | path exists) {
    7z x $archive $"-o($dest)/" -y
    print (echo-g "✓ Restored yt-x configuration")
  } else {
    print (echo-y $"Notice: yt-x archive not found at ($archive)")
  }

  if $target_os == "cachyos" {
    # Ensure mpv.conf has dynamic ytdl_hook path and ~/.local/bin/yt-dlp symlink exists
    try {
      let mpv_conf = ($env.HOME | path join ".config" "mpv" "mpv.conf")
      if ($mpv_conf | path exists) {
        let mpv_text = (open --raw $mpv_conf)
        if ($mpv_text =~ "ytdl_hook-ytdl_path=") and not ($mpv_text =~ "ytdl_hook-ytdl_path=yt-dlp") {
          $mpv_text | str replace -r 'script-opts=ytdl_hook-ytdl_path=.*' 'script-opts=ytdl_hook-ytdl_path=yt-dlp' | save -f $mpv_conf
          print (echo-g "✓ Updated mpv.conf ytdl_hook path to yt-dlp")
        }
      }
      let ytdlp_symlink = ($env.HOME | path join ".local" "bin" "yt-dlp")
      if not ($ytdlp_symlink | path exists) {
        let ytdlp_sys = (which yt-dlp | get 0?.path? | default "")
        if ($ytdlp_sys | is-not-empty) {
          mkdir ($env.HOME | path join ".local" "bin")
          ln -sf $ytdlp_sys $ytdlp_symlink
          print (echo-g $"✓ Created yt-dlp symlink at ($ytdlp_symlink)")
        }
      }
    } catch {}
  }
}

#backup yt-dlp settings
@category backup
@search-terms yt-dlp backup
export def "yt-dlp backup" [--os: string = ""] {
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  cd $backup_dir
  7z max yt-dlp_config.7z ("~/.config/yt-dlp" | path expand)
}

#restore yt-dlp settings
@category backup
@search-terms yt-dlp restore
export def "yt-dlp restore" [--os: string = ""] {
  let target_os = (resolve-backup-os $os)
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  cd $backup_dir
  let dest = ($env.HOME | path join ".config")
  let archive = ($backup_dir | path join "yt-dlp_config.7z")
  if ($archive | path exists) {
    7z x $archive $"-o($dest)/" -y
    print (echo-g "✓ Restored yt-dlp configuration")
  } else {
    print (echo-y $"Notice: yt-dlp archive not found at ($archive)")
  }

  if $target_os == "cachyos" {
    let ytdlp_symlink = ($env.HOME | path join ".local" "bin" "yt-dlp")
    if not ($ytdlp_symlink | path exists) {
      let ytdlp_sys = (which yt-dlp | get 0?.path? | default "")
      if ($ytdlp_sys | is-not-empty) {
        mkdir ($env.HOME | path join ".local" "bin")
        ln -sf $ytdlp_sys $ytdlp_symlink
        print (echo-g $"✓ Created yt-dlp symlink at ($ytdlp_symlink)")
      }
    }
  }
}

#backup antigravity (gemini cli) settings and plugins
@category backup
@search-terms antigravity agy gmn gemini backup
export def "agy backup" [--os: string = ""] {
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  cd $backup_dir

  # 1. Back up live settings.json if present
  let live_settings = [
    ("~/.gemini/antigravity-cli/settings.json" | path expand),
    ("~/.gemini/settings.json" | path expand)
  ] | where { |p| $p | path exists }
  if ($live_settings | is-not-empty) {
    let src = $live_settings | first
    cp -f $src ($backup_dir | path join "settings_antigravity.json")
    print (echo-g $"✓ Saved live Antigravity settings to ($backup_dir)/settings_antigravity.json")
  }

  # 2. Archive plugins directory
  let plugin_dirs = [
    ("~/.gemini/config/plugins" | path expand),
    ("~/.gemini/antigravity-cli/plugins" | path expand)
  ] | where { |p| $p | path exists }
  if ($plugin_dirs | is-not-empty) {
    let p_src = $plugin_dirs | first
    try { 7z max antigravity_plugins.7z $p_src } catch {}
    print (echo-g "✓ Archived Antigravity plugins to antigravity_plugins.7z")
  }

  # 3. Conductor skills backup
  let conductor_src = [
    ("~/.gemini/config/plugins/conductor/skills" | path expand),
    ("~/.gemini/antigravity-cli/plugins/conductor/skills" | path expand)
  ] | where { |p| $p | path exists }
  if ($conductor_src | is-not-empty) {
    let c_dest = (try { $env.MY_ENV_VARS.llms_configs } catch { "~/Yandex.Disk/llms_configs" } | path expand | path join "conductor_skills_backup" "agy")
    mkdir $c_dest
    for s in (glob (($conductor_src | first) | path join "*")) {
      cp -r $s $c_dest
    }
    print (echo-g "✓ Backed up Conductor AGY skills to llms_configs/conductor_skills_backup/agy")
  }
}

#restore antigravity (gemini cli) settings and plugins
@category backup
@search-terms antigravity agy gmn gemini restore
export def "agy restore" [--os: string = ""] {
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  cd $backup_dir

  # 1. Restore plugins archive
  let archive = ($backup_dir | path join "antigravity_plugins.7z")
  if ($archive | path exists) {
    let dest1 = ("~/.gemini/config" | path expand)
    let dest2 = ("~/.gemini/antigravity-cli" | path expand)
    mkdir $dest1 $dest2
    try { 7z x $archive -o($dest1) -y } catch {}
    try { 7z x $archive -o($dest2) -y } catch {}
    print (echo-g "✓ Restored Antigravity plugins")
  }

  # 2. Restore settings
  let settings_src = ($backup_dir | path join "settings_antigravity.json")
  if ($settings_src | path exists) {
    let s_dest1 = ("~/.gemini/antigravity-cli/settings.json" | path expand)
    let s_dest2 = ("~/.gemini/settings.json" | path expand)
    mkdir ("~/.gemini/antigravity-cli" | path expand) ("~/.gemini" | path expand)
    cp -f $settings_src $s_dest1
    cp -f $settings_src $s_dest2
    print (echo-g "✓ Restored Antigravity settings")
  }

  # 3. Synchronize skills & rules
  try {
    link-skills
    update-gemini-md
  } catch {}
}

# Aliases for agy backup / restore
export alias "gmn backup" = agy backup
export alias "gmn restore" = agy restore

#backup opencode settings and config
@category backup
@search-terms opencode opn backup
export def "opn backup" [--os: string = ""] {
  let target_os = (resolve-backup-os $os)
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  cd $backup_dir

  let opencode_dir = ("~/.config/opencode" | path expand)
  let opencode_json = ($opencode_dir | path join "opencode.json")
  let legacy_config = ($opencode_dir | path join "config.json")

  let live_config = if ($opencode_json | path exists) {
    $opencode_json
  } else if ($legacy_config | path exists) {
    $legacy_config
  } else {
    ""
  }

  if ($live_config | is-not-empty) and ($live_config | path exists) {
    cp -f $live_config ($backup_dir | path join "settings_opencode.json")
    print (echo-g $"✓ Saved OpenCode config from ($live_config | path basename) to ($backup_dir)/settings_opencode.json")
  }

  if ($opencode_dir | path exists) {
    try { 7z max opencode_config.7z $opencode_dir "-xr!skills" "-xr!agents" "-xr!node_modules" "-xr!marketplaces" "-xr!*.db" "-xr!*.db-wal" "-xr!*.db-shm" "-xr!*.log" "-xr!cache" "-xr!sessions" "-xr!traces" } catch {}
    print (echo-g "✓ Archived OpenCode configuration to opencode_config.7z")
  }
}

#restore opencode settings and config
@category backup
@search-terms opencode opn restore
export def "opn restore" [--os: string = ""] {
  let target_os = (resolve-backup-os $os)
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  cd $backup_dir

  let settings_src = ($backup_dir | path join "settings_opencode.json")
  let opencode_dir = ("~/.config/opencode" | path expand)
  mkdir $opencode_dir

  if ($settings_src | path exists) {
    if $target_os == "cachyos" {
      cp -f $settings_src ($opencode_dir | path join "opencode.json")
      try { rm -f ($opencode_dir | path join "config.json") } catch {}
      print (echo-g "✓ Restored OpenCode settings to opencode.json (CachyOS format)")
    } else {
      cp -f $settings_src ($opencode_dir | path join "config.json")
      print (echo-g "✓ Restored OpenCode settings to config.json (Ubuntu format)")
    }
  }

  let archive = ($backup_dir | path join "opencode_config.7z")
  if ($archive | path exists) {
    try { 7z x $archive -o($env.HOME | path join ".config") -y } catch {}
  }

  if $target_os == "cachyos" {
    let user_opencode = ("~/.opencode/bin/opencode" | path expand)
    if ($user_opencode | path exists) {
      mkdir ($env.HOME | path join ".local" "bin")
      try { ln -sf $user_opencode ("~/.local/bin/opencode" | path expand) } catch {}
    }
  }

  try {
    link-skills
    link-agents
    update-gemini-md
  } catch {}
}

export alias "opencode backup" = opn backup
export alias "opencode restore" = opn restore

#backup cmdg settings and credentials
@category backup
@search-terms cmdg backup gmail
export def "cmdg backup" [--os: string = ""] {
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  let cmdg_conf = ("~/.cmdg/cmdg.conf" | path expand)

  if not ($cmdg_conf | path exists) {
    print (echo-r $"cmdg config file not found at ($cmdg_conf)")
    return
  }

  do {
    cd ("~/.cmdg" | path expand)
    nu-crypt -e -n "cmdg.conf"
    let asc_file = ("~/.cmdg/cmdg.conf.asc" | path expand)
    if ($asc_file | path exists) {
      mv -f $asc_file ($backup_dir | path join "cmdg.conf.asc")
      print (echo-g $"✓ Encrypted and backed up cmdg config to ($backup_dir)/cmdg.conf.asc")
    }
  }

  let sig_file = ("~/.signature" | path expand)
  if ($sig_file | path exists) {
    cp -f $sig_file ($backup_dir | path join "cmdg_signature")
    print (echo-g $"✓ Saved cmdg signature to ($backup_dir)/cmdg_signature")
  }
}

#restore cmdg settings and credentials
@category backup
@search-terms cmdg restore gmail
export def "cmdg restore" [--os: string = ""] {
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  let backup_conf = ($backup_dir | path join "cmdg.conf.asc")
  let target_dir = ("~/.cmdg" | path expand)
  let target_conf = ($target_dir | path join "cmdg.conf")

  if ($backup_conf | path exists) {
    mkdir $target_dir
    chmod 700 $target_dir
    nu-crypt -d -n $backup_conf | save -f $target_conf
    chmod 600 $target_conf
    print (echo-g $"✓ Restored cmdg config to ($target_conf)")
  } else {
    print (echo-y $"Notice: cmdg backup not found at ($backup_conf)")
  }

  let backup_sig = ($backup_dir | path join "cmdg_signature")
  if ($backup_sig | path exists) {
    cp -f $backup_sig ("~/.signature" | path expand)
    print (echo-g "✓ Restored cmdg signature to ~/.signature")
  }
}

#backup vivaldi browser settings and extension configurations
@category backup
@search-terms vivaldi browser backup
export def vivaldi-backup [--os: string = ""] {
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  let vivaldi_src = ("~/.config/vivaldi" | path expand)

  if not ($vivaldi_src | path exists) {
    print (echo-r $"Vivaldi config directory not found at ($vivaldi_src)")
    return
  }

  let archive = ($backup_dir | path join "vivaldi_config.7z")
  print (echo-g $"Archiving Vivaldi configuration to ($archive)...")

  do {
    cd ("~/.config" | path expand)
    ^7z a -snl -t7z -m0=lzma2 -mx=5 -ms=on -mmt=on $archive vivaldi ...[
      "-xr!IndexedDB"
      "-xr!Service Worker"
      "-xr!File System"
      "-xr!Cache"
      "-xr!GPUCache"
      "-xr!Code Cache"
      "-xr!DawnWebGPUCache"
      "-xr!Crash Reports"
      "-xr!Singleton*"
      "-xr!*.lock"
      "-xr!LOCK"
      "-xr!Login Data*"
      "-xr!WidevineCdm"
      "-xr!component_crx_cache"
      "-xr!extensions_crx_cache"
    ]
  }

  if ($archive | path exists) {
    print (echo-g $"✓ Vivaldi configuration backed up successfully to ($archive)")
  } else {
    print (echo-r "Failed to create Vivaldi backup archive.")
  }
}

#restore vivaldi browser settings and extension configurations
@category backup
@search-terms vivaldi browser restore
export def vivaldi-restore [--os: string = ""] {
  let target_os = (resolve-backup-os $os)
  let backup_dir = (try { $env.MY_ENV_VARS.linux_backup } catch { "~/Yandex.Disk/Backups/linux" } | path expand)
  let archive = ($backup_dir | path join "vivaldi_config.7z")

  if not ($archive | path exists) {
    print (echo-r $"Vivaldi backup archive not found at ($archive)")
    return
  }

  # Close any running Vivaldi instances to prevent overwriting or lock contention
  let running = (try { ps | where name =~ "vivaldi" } catch { [] })
  if ($running | is-not-empty) {
    print (echo-y "Closing running Vivaldi instances before restoring...")
    try { ^pkill -x vivaldi-bin } catch {}
    sleep 1sec
  }

  let dest_dir = ("~/.config" | path expand)
  print (echo-g $"Restoring Vivaldi configuration to ($dest_dir)/vivaldi...")
  ^7z x $archive $"-o($dest_dir)" -y

  if $target_os == "cachyos" {
    # Ensure Vivaldi uses GNOME Keyring under Hyprland (fixes secure keystore dialog)
    try {
      let vivaldi_conf = ($env.HOME | path join ".config" "vivaldi-stable.conf")
      let conf_content = if ($vivaldi_conf | path exists) { open $vivaldi_conf | into string } else { "" }
      if not ($conf_content =~ "password-store=gnome-libsecret") {
        ($conf_content | str trim) + "\n--password-store=gnome-libsecret\n" | save -f $vivaldi_conf
        print (echo-g "✓ Configured --password-store=gnome-libsecret in vivaldi-stable.conf")
      }

      # Deploy desktop launcher with --password-store=gnome-libsecret
      let vivaldi_desktop = ($backup_dir | path join "vivaldi-stable.desktop")
      if ($vivaldi_desktop | path exists) {
        let apps_dir = ($env.HOME | path join ".local" "share" "applications")
        mkdir $apps_dir
        cp -f $vivaldi_desktop ($apps_dir | path join "vivaldi-stable.desktop")
        print (echo-g "✓ Deployed vivaldi-stable.desktop launcher for CachyOS")
      }
    } catch { |err| print (echo-y $"Notice Vivaldi keyring integration: ($err.msg)") }
  }

  print (echo-g "✓ Vivaldi configuration restored successfully to ~/.config/vivaldi")
}

export alias "vivaldi backup" = vivaldi-backup
export alias "vivaldi restore" = vivaldi-restore