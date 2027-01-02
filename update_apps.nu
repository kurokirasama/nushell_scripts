# Fallback colors when alias_defs.nu is not loaded in scope
def echo-g [str: string] { $"(ansi -e { fg: '#00ff00' attr: b })($str)(ansi reset)" }
def echo-y [str: string] { $"(ansi -e { fg: '#ffff00' attr: b })($str)(ansi reset)" }
def echo-r [str: string] { $"(ansi -e { fg: '#ff0000' attr: b })($str)(ansi reset)" }

# Register a nushell plugin binary into $nu.plugin-path headlessly using the on-disk nu executable
export def register-nu-plugin [
    name_or_path: string # plugin name (e.g. "nu_plugin_inc" or "inc") or full path to plugin binary
] {
    let is_win = (sys host | get name | str lowercase) == "windows"
    let ext = if $is_win { ".exe" } else { "" }
    
    let full_path = if ($name_or_path | path exists) {
        $name_or_path
    } else {
        let clean_name = if ($name_or_path | str starts-with "nu_plugin_") {
            $name_or_path
        } else {
            $"nu_plugin_($name_or_path)"
        }
        let candidate = $"~/.cargo/bin/($clean_name)($ext)" | path expand
        if not ($candidate | path exists) {
            print (echo-y $"Warning: plugin binary not found at ($candidate), skipping registration")
            return false
        }
        $candidate
    }

    let nu_bin = $"~/.cargo/bin/nu($ext)" | path expand
    let nu_exec = if ($nu_bin | path exists) { $nu_bin } else { (which nu | get 0?.path? | default "nu") }
    let reg_file = $nu.plugin-path

    let res = do {
        ^$nu_exec --plugin-config $reg_file -c $"plugin add '($full_path)'"
    } | complete

    if $res.exit_code == 0 {
        print (echo-g $"  ✓ Registered ($full_path | path basename)")
        true
    } else {
        print (echo-r $"  ✗ Failed to register ($full_path | path basename): ($res.stderr)")
        false
    }
}

# Register multiple nushell plugins headlessly
export def register-nu-plugins [...plugins: string] {
    let plugin_list = if ($plugins | is-empty) {
        ["inc" "gstat" "query" "formats" "polars"]
    } else {
        $plugins | flatten
    }
    
    $plugin_list | each {|p| register-nu-plugin $p }
}

# Decide whether the world-executable /usr/local/bin/nu binary should be synced after a Nushell update
export def should-sync-shared-nu [
  os_name: string
  src_exists: bool
  target_exists: bool
  passwd_uses_target: bool
  hashes_differ: bool
]: nothing -> bool {
  if (($os_name | str lowercase) == "windows") or (not $src_exists) {
    return false
  }
  ($target_exists and $hashes_differ) or ((not $target_exists) and $passwd_uses_target)
}

# Keep /usr/local/bin/nu synced with ~/.cargo/bin/nu when shared users (e.g. guest) rely on it
export def sync-shared-nu-binary [
  --source(-s): string = ""
  --target(-t): string = "/usr/local/bin/nu"
] {
  let os_name = sys host | get name | str lowercase
  let src = if ($source | is-not-empty) { $source | path expand } else { "~/.cargo/bin/nu" | path expand }
  let src_exists = $src | path exists
  let target_exists = $target | path exists
  let passwd_uses_target = if ("/etc/passwd" | path exists) {
    open --raw /etc/passwd | lines | any {|l| ($l | split row ":" | get -o 6 | default "") == $target }
  } else {
    false
  }
  let hashes_differ = if ($src_exists and $target_exists) {
    (open --raw $src | hash sha256) != (open --raw $target | hash sha256)
  } else {
    true
  }

  if not (should-sync-shared-nu $os_name $src_exists $target_exists $passwd_uses_target $hashes_differ) {
    return
  }

  let res = do { ^sudo install -m 0755 -o root -g root $src $target } | complete
  if $res.exit_code == 0 {
    try { rich print $"  [bold green]✓[/] Synced shared ($target) from ($src)" } catch { print (echo-g $"  ✓ Synced shared ($target) from ($src)") }
  } else {
    try { rich print $"  [yellow]Warning:[/] Failed to sync ($target): ($res.stderr | str trim)" } catch { print (echo-y $"  Warning: Failed to sync ($target): ($res.stderr | str trim)") }
  }
}

#update nushell (and plugins automatically by default)
export def "apps-update nushell" [
  --repo(-r)         #install from repo instead of cargo
  --force(-f)        #force cargo installation instead of update
  --server(-s)       #ignore polars in oracle/low-memory server
  --no-plugins(-n)   #update only nushell binary without updating/registering plugins
] {
  let nu_dir = ($env.MY_ENV_VARS.nushell_dir? | default "~/software/nushell" | path expand)
  
  if ($nu_dir | path exists) {
    try { rich rule "Step 1/4: Pulling Upstream Nushell & Configs" --style "bold cyan" } catch { print (echo-g "==> Step 1/4: Pulling latest upstream Nushell repo & default configs...") }
    try {
      cd $nu_dir
      ^git pull
    } catch {|err|
      try { rich print $"[yellow]Warning:[/] git pull on nushell repo failed: ($err.msg)" } catch { print (echo-y $"Warning: git pull on nushell repo failed: ($err.msg)") }
    }
  }

  try { rich rule "Step 2/4: Updating Nushell Binary" --style "bold cyan" } catch { print (echo-g "\n==> Step 2/4: Updating nushell binary...") }
  if $repo {
    cd $nu_dir
    bash scripts/install-all-mcp.sh
  } else {
    if $force {
      # cargo install nu --locked --features=mcp
      cargo install nu --locked
    } else {
      cargo install-update nu 
    }
  }

  try { sync-shared-nu-binary } catch {|err|
    try { rich print $"[yellow]Warning:[/] Failed to sync shared /usr/local/bin/nu: ($err.msg)" } catch { print (echo-y $"Warning: Failed to sync shared /usr/local/bin/nu: ($err.msg)") }
  }

  if not $no_plugins {
    try { rich rule "Step 3/4: Updating Official Plugins" --style "bold cyan" } catch { print (echo-g "\n==> Step 3/4: Updating and registering official plugins...") }
    try {
      if $force {
        if $server {
          apps-update nushell-plugins --force --server
        } else {
          apps-update nushell-plugins --force
        }
      } else {
        if $server {
          apps-update nushell-plugins --server
        } else {
          apps-update nushell-plugins
        }
      }
    } catch {|err|
      try { rich print $"[bold red]Failed updating official plugins:[/] ($err.msg)" } catch { print (echo-r $"Failed updating official plugins: ($err.msg)") }
    }

    try { rich rule "Step 4/4: Updating External Plugins & Modules" --style "bold cyan" } catch { print (echo-g "\n==> Step 4/4: Updating and registering external plugins & modules...") }
    try {
      if $force {
        apps-update nushell-plugins-external --force
      } else {
        apps-update nushell-plugins-external
      }
    } catch {|err|
      try { rich print $"[bold red]Failed updating external plugins:[/] ($err.msg)" } catch { print (echo-r $"Failed updating external plugins: ($err.msg)") }
    }
  }

  if $repo and ($nu_dir | path exists) {
    try { rich print "[cyan]Cleaning local repo cargo caches...[/]" } catch { print (echo-g "\n==> Cleaning local repo cargo caches...") }
    try { cd $nu_dir; cargo clean }
  }

  try { rich print "[cyan]Updating config files...[/]" } catch { print (echo-g "\nUpdating config files...") }
  try { update-nu-config } catch { }

  try {
    let syntax_script = "/home/kira/Dropbox/Documentos/Clases/UBB/DataScienceAtNushell/scripts/generate_nu_syntax.nu"
    if ($syntax_script | path exists) {
      try { rich print "[cyan]Updating Pandoc Nushell syntax definitions...[/]" } catch { print (echo-g "\nUpdating Pandoc Nushell syntax definitions...") }
      ^nu $syntax_script
    }
  } catch { }

  try {
    "✓ Nushell binary, official plugins, and external modules updated and registered headlessly!\nNew terminal windows will immediately run the updated version with all plugins loaded."
      | rich panel --title "Nushell Update Complete" --box rounded --border-style green
  } catch {
    print (echo-g "\n✓ Nushell, official plugins, and external modules have been updated and registered headlessly!")
    print (echo-g "New terminal windows will immediately run the updated version with all plugins loaded.")
  }
}

#update nushell default plugins
export def "apps-update nushell-plugins" [
    --force(-f) #force the install
    --server(-s) #ignore polars in oracle server
] {
  print (echo-g "Updating official nushell plugins via cargo...")
  if $force {
    cargo install nu_plugin_inc nu_plugin_gstat nu_plugin_query nu_plugin_formats
    if not $server {
      cargo install nu_plugin_polars --locked
    }
  } else {
    cargo install-update nu_plugin_inc nu_plugin_gstat nu_plugin_query 
    cargo install-update nu_plugin_formats --locked
    if not $server {
      cargo install-update nu_plugin_polars --locked
    }
  }

  print (echo-g "Registering official plugins headlessly...")
  let plugins = if $server {
    ["nu_plugin_inc" "nu_plugin_gstat" "nu_plugin_query" "nu_plugin_formats"]
  } else {
    ["nu_plugin_inc" "nu_plugin_gstat" "nu_plugin_query" "nu_plugin_formats" "nu_plugin_polars"]
  }

  $plugins | each {|p| register-nu-plugin $p }

  print (echo-g "✓ Official nushell plugins updated and registered successfully!")
}

#update nushell 3rd party plugins & modules (nu_plugin_plot, nu_plugin_port_extension, nu_plugin_file, nu-rich)
export def "apps-update nushell-plugins-external" [
    --force(-f) #force reinstall/recompile even if repositories are up to date
] {
    let is_win = (sys host | get name | str lowercase) == "windows"
    let ext = if $is_win { ".exe" } else { "" }
    let base_dir = ($env.APPS_UPDATE_SOFTWARE_DIR? | default "~/software" | path expand)
    if not ($base_dir | path exists) {
        mkdir $base_dir
    }

    let dev_plot_path = ("~/Yandex.Disk/Development/linux/nushell/nu_plugin_plot" | path expand)
    let items = [
        {
            name: "nu_plugin_plot",
            repo: "https://github.com/kurokirasama/nu_plugin_plot.git",
            type: "plugin",
            binary: "nu_plugin_plot",
            custom_path: (if ($dev_plot_path | path exists) { $dev_plot_path } else { null })
        },
        {
            name: "nu_plugin_port_extension",
            repo: "https://github.com/FMotalleb/nu_plugin_port_extension.git",
            type: "plugin",
            binary: "nu_plugin_port_extension",
            custom_path: null,
            locked: true
        },
        {
            name: "nu_plugin_file",
            repo: "https://github.com/fdncred/nu_plugin_file.git",
            type: "plugin",
            binary: "nu_plugin_file",
            custom_path: null
        },
        {
            name: "nu-rich",
            repo: "https://github.com/fdncred/nu-rich.git",
            type: "module",
            binary: null,
            custom_path: null
        }
    ]

    try { rich rule "Checking 3rd-Party Nushell Plugins & Modules" --style "bold cyan" } catch { print (echo-g "==> Checking 3rd-party Nushell plugins & modules...") }

    for item in $items {
        let target_dir = if ($item.custom_path != null) { $item.custom_path } else { ($base_dir | path join $item.name) }
        mut needs_build = false

        if not ($target_dir | path exists) {
            try { rich print $"  [cyan]Cloning[/] [bold]($item.name)[/] from [dim]($item.repo)[/]..." } catch { print (echo-g $"  Cloning ($item.name) from ($item.repo)...") }
            cd $base_dir
            let clone_res = do { ^git clone $item.repo $item.name } | complete
            if $clone_res.exit_code != 0 {
                try { rich print $"  [bold red]✗ Failed to clone ($item.name):[/] ($clone_res.stderr)" } catch { print (echo-r $"  ✗ Failed to clone ($item.name): ($clone_res.stderr)") }
                continue
            }
            $needs_build = true
        } else {
            cd $target_dir
            do { ^git fetch origin } | complete | ignore

            let local_commit = (do { ^git rev-parse HEAD } | complete).stdout | str trim
            let upstream_res = (do { ^git rev-parse "@{u}" } | complete)
            let has_upstream = ($upstream_res.exit_code == 0)
            let remote_commit = if $has_upstream {
                $upstream_res.stdout | str trim
            } else {
                let main_res = (do { ^git rev-parse "origin/main" } | complete)
                if $main_res.exit_code == 0 {
                    $main_res.stdout | str trim
                } else {
                    (do { ^git rev-parse "origin/master" } | complete).stdout | str trim
                }
            }

            let bin_path = if ($item.binary != null) { $"~/.cargo/bin/($item.binary)($ext)" | path expand } else { null }
            let bin_missing = if ($bin_path != null) { not ($bin_path | path exists) } else { false }

            let cargo_toml_path = ($target_dir | path join "Cargo.toml")
            let repo_version = if ($cargo_toml_path | path exists) {
                try { open $cargo_toml_path | get package.version } catch { "" }
            } else {
                ""
            }

            let plugin_short_name = if ($item.binary != null) { ($item.binary | str replace -r "^nu_plugin_" "") } else { "" }
            let installed_version = try {
                let from_list = (try { plugin list | where name == $plugin_short_name or name == $item.binary | get 0.version } catch { "" })
                if ($from_list | is-not-empty) {
                    $from_list
                } else {
                    version | get installed_plugins | split row ", " | parse "{name} {version}" | where name == $plugin_short_name or name == $item.binary | get 0.version
                }
            } catch {
                ""
            }

            let is_up_to_date = if ($item.custom_path != null) {
                # For local dev repo, compare Cargo.toml version against installed plugin version from `ver`
                if ($repo_version | is-not-empty) and ($installed_version | is-not-empty) {
                    ($repo_version == $installed_version) and (not $bin_missing)
                } else {
                    not $bin_missing
                }
            } else {
                ($local_commit == $remote_commit) and ($local_commit | str length) > 0 and (not $bin_missing)
            }

            if $is_up_to_date and (not $force) {
                let ver_suffix = if ($installed_version | is-not-empty) { " (v" + $installed_version + ")" } else { "" }
                try { rich print $"  [bold green]✓[/] [bold]($item.name)[/]($ver_suffix) is already up to date." } catch { print (echo-g $"  ✓ ($item.name)($ver_suffix) is already up to date.") }
            } else {
                if $has_upstream {
                    try { rich print $"  [yellow]Updating[/] [bold]($item.name)[/]..." } catch { print (echo-g $"  Updating ($item.name)...") }
                    let pull_res = do { ^git pull } | complete
                    if $pull_res.exit_code != 0 {
                        try { rich print $"  [yellow]Warning:[/] git pull failed for ($item.name), proceeding with build attempt..." } catch { print (echo-y $"  Warning: git pull failed for ($item.name), proceeding with build attempt...") }
                    }
                } else {
                    let build_reason = if ($repo_version != $installed_version) and ($repo_version | is-not-empty) {
                        $" [Cargo.toml v($repo_version) != installed v($installed_version)]"
                    } else {
                        ""
                    }
                    try { rich print $"  [yellow]Rebuilding[/] local development package [bold]($item.name)[/]($build_reason)..." } catch { print (echo-g $"  Rebuilding local development package ($item.name)($build_reason)...") }
                }
                $needs_build = true
            }
        }

        if $needs_build or $force {
            cd $target_dir
            if $item.type == "plugin" {
                try { rich print $"  [cyan]Building[/] [bold]($item.name)[/] with cargo..." } catch { print (echo-g $"  Building ($item.name) with cargo...") }
                let install_res = do {
                    let lock_flag = ($item.locked? | default false)
                    if $force and $lock_flag {
                        ^cargo install --path . --locked --force
                    } else if $force {
                        ^cargo install --path . --force
                    } else if $lock_flag {
                        ^cargo install --path . --locked
                    } else {
                        ^cargo install --path .
                    }
                } | complete

                if $install_res.exit_code == 0 {
                    register-nu-plugin $item.binary
                    try { rich print $"  [dim]Cleaning build artifacts for ($item.name)...[/]" } catch { print (echo-g $"  Cleaning build artifacts for ($item.name)...") }
                    try { ^cargo clean } catch { }
                } else {
                    try { rich print $"  [bold red]✗ Failed to cargo install ($item.name):[/] ($install_res.stderr)" } catch { print (echo-r $"  ✗ Failed to cargo install ($item.name): ($install_res.stderr)") }
                }
            } else if $item.type == "module" {
                try { rich print $"  [bold green]✓[/] Module [bold]($item.name)[/] is ready." } catch { print (echo-g $"  ✓ Module ($item.name) is ready.") }
            }
        }
    }

    try { rich print "[cyan]Updating config files...[/]" } catch { print (echo-g "Updating config file...") }
    try { update-nu-config } catch { }

    try {
      "✓ 3rd-party Nushell plugins and modules (nu_plugin_plot, nu_plugin_port_extension, nu_plugin_file, nu-rich) updated and registered headlessly!"
        | rich panel --title "External Plugins Complete" --box rounded --border-style green
    } catch {
      print (echo-g "✓ 3rd-party nushell plugins and modules updated and verified successfully!")
    }
}

#alias for apps-update nushell-plugins-external
export alias "apps-update nushell-external-plugins" = apps-update nushell-plugins-external

#update nu-datetime module (date_formats.nu)
export def "apps-update datetime" [--force(-f)] {
  let scripts_dir = $env.MY_ENV_VARS?.nu_scripts? | default "/home/kira/Yandex.Disk/my_scripts/nushell"
  let target_file = $scripts_dir | path join "date_formats.nu"
  let url = "https://raw.githubusercontent.com/fdncred/nu-datetime/main/date-formats.nu"
  print (echo-g "Checking latest date_formats.nu from nu-datetime repository...")
  try {
    let content = http get $url
    if ($target_file | path exists) and (not $force) {
      let local_content = open --raw $target_file
      if $local_content == $content {
        print (echo-g "date_formats.nu is already in its latest version!")
        return
      }
    }
    $content | save -f $target_file
    print (echo-g $"✓ Successfully updated ($target_file)")
  } catch {|err|
    return-error $"Failed to download date_formats.nu: ($err.msg)"
  }
}


#update nu config (after nushell update)
export def update-nu-config [] {
  let nu_dir = ($env.MY_ENV_VARS?.nushell_dir? | default "~/software/nushell" | path expand)
  
  # Direct paths to default sample configs in nushell source tree (instant, zero recursive disk scan)
  let default_config = ($nu_dir | path join "crates" "nu-config" "default_files" "default_config.nu")
  let default_env = ($nu_dir | path join "crates" "nu-config" "default_files" "default_env.nu")

  if ($default_config | path exists) {
    cp -f $default_config $nu.config-path
  } else {
    config nu --default | save -f $nu.config-path
  }

  if ($default_env | path exists) {
    cp -f $default_env $nu.env-path
  } else {
    config env --default | save -f $nu.env-path
  }

  # Generate bootstrap lines directly without external file dependency
  let is_windows = (sys host | get name | str lowercase) == "windows"
  let default_scripts_dir = if $is_windows { "C:\\Users\\kira\\YandexDisk\\my_scripts\\nushell" } else { "~/Yandex.Disk/my_scripts/nushell" | path expand }
  let nu_scripts = ($env.MY_ENV_VARS?.nu_scripts? | default $default_scripts_dir)
  let nu_lines = if $is_windows {
    [
      $"use '($nu_scripts | path join "all.nu")' *"
      $"source-env '($nu_scripts | path join "env_vars.nu")'"
      $"source-env '($nu_scripts | path join "config_win.nu")'"
    ]
  } else {
    [
      "source ~/.cache/carapace/init.nu"
      $"use '($nu_scripts | path join "all.nu")' *"
      $"source-env '($nu_scripts | path join "env_vars.nu")'"
      $"source-env '($nu_scripts | path join "config.nu")'"
    ]
  } | str join "\n"

  let existing_config = if ($nu.config-path | path exists) { open --raw $nu.config-path } else { "" }
  let target_check = if $is_windows { ($nu_scripts | path join "config_win.nu") } else { ($nu_scripts | path join "all.nu") }
  if not ($existing_config | str contains $target_check) {
    $"\n($nu_lines)\n" | save --append $nu.config-path
  }

  if not $is_windows {
    let carapace_installer = ($nu_scripts | path join "install_carapace_init.nu")
    if ($carapace_installer | path exists) {
      try { ^nu $carapace_installer } catch { }
    }
  }

  try {
    rich print "  [bold green]✓[/] Nushell configuration updated successfully."
  } catch {
    print (echo-g "✓ Nushell configuration successfully updated.")
  }
}

# update nerd-fonts repo (sparse checkout with latest font-patcher and glyphs)
export def "patch-font update-repo" [] {
  let nerd_font = ("~/software/nerd-fonts" | path expand)
  print (echo-g "Checking / updating nerd-fonts repository...")
  if not ($nerd_font | path exists) or not (($nerd_font | path join ".git") | path exists) {
    print "Cloning sparse nerd-fonts repository (shallow)..."
    mkdir ("~/software" | path expand)
    cd ("~/software" | path expand)
    try { rm -rf nerd-fonts } catch {}
    ^git clone --depth 1 --filter=blob:none --sparse https://github.com/ryanoasis/nerd-fonts.git nerd-fonts
    cd nerd-fonts
    ^git sparse-checkout init --no-cone
    ^git sparse-checkout set font-patcher "src/glyphs/*" "bin/scripts/*" glyphnames.json package.json 10-nerd-font-symbols.conf
  } else {
    print "Pulling latest changes from nerd-fonts origin..."
    cd $nerd_font
    try { ^git pull origin master } catch {}
  }
  print (echo-g "✓ nerd-fonts repository is up to date.")
}

# patch font with nerd font
export def patch-font [file? = "Monocraft.ttc", --no-update(-n)] {
  let nerd_font = ("~/software/nerd-fonts" | path expand)
  let folder = ($env.MY_ENV_VARS?.appImages? | default ("~/Yandex.Disk/Backups/appimages" | path expand))
  let font_folder = ($env.MY_ENV_VARS?.linux_backup? | default ("~/Yandex.Disk/Backups/linux" | path expand))
  
  if not $no_update {
    patch-font update-repo
  }
  
  cd $folder
 
  let src_file = ($font_folder | path join $file | path expand)
  if ($src_file | path exists) {
    cp -f $src_file .
  }
 
  let patcher = ($nerd_font | path join "font-patcher")
  let target = ($env.PWD | path join $file)
  print (echo-g $"Running font-patcher on ($file)...")
  with-env { PYTHONIOENCODING: "utf-8", LANG: "en_US.UTF-8", LC_ALL: "en_US.UTF-8" } {
    ./fontforge.AppImage -script $patcher $target --complete --careful --outputdir $env.PWD
  }
 
  let latest_ttc = (try { 
    ls *.ttc | where name !~ "-nerd-fonts-patched_by_me" and name != $target | sort-by modified | last | get name 
  } catch { "" })
  if ($latest_ttc | is-not-empty) {
    let patched_name = $"($file | path parse | get stem)-nerd-fonts-patched_by_me.ttc"
    mv -f $latest_ttc $patched_name
    cp -f $patched_name ($font_folder | path expand)
 
    try { sudo cp -f $patched_name /usr/local/share/fonts/Monocraft.ttc } catch {}
    try {
      mkdir ("~/.local/share/fonts" | path expand)
      cp -f $patched_name ("~/.local/share/fonts/Monocraft.ttc" | path expand)
      rm -f ("~/.fonts/Monocraft*.ttc" | path expand)
    } catch {}
    fc-cache -fv; try { sudo fc-cache -fv } catch {}
  }
  try { rm -f $target } catch {}

  # Clean up nerd-fonts temporary files
  try { nerd-fonts-clean } catch {}
  
  print (echo-g "✓ Font patching and cache rebuild complete.")
  print (echo-g "To deploy on remote machines, copy:")
  print (echo-g $"cp ($font_folder)/Monocraft-nerd-fonts-patched_by_me.ttc ~/.local/share/fonts/Monocraft.ttc; fc-cache -fv")
}

# Detect OS via sys host, normalized to lowercase
export def detect-os []: nothing -> string {
  let os_name = sys host | get name | str lowercase
  if ($os_name | str contains "cachyos") {
    "cachyos"
  } else if ($os_name | str contains "ubuntu") {
    "ubuntu"
  } else if ($os_name | str contains "arch") or ($os_name in ["manjaro", "endeavouros", "garuda", "artix"]) {
    "arch"
  } else {
    "unknown"
  }
}

export def is-cachyos []: nothing -> bool {
  (detect-os) == "cachyos"
}

export def is-ubuntu []: nothing -> bool {
  (detect-os) == "ubuntu"
}

export def is-arch-family []: nothing -> bool {
  let os = (detect-os)
  ($os == "cachyos") or ($os == "arch")
}

# Run npm with automatic --allow-remote=all and --dangerously-allow-all-scripts flags if running under npm >= 12
export def --wrapped run-npm [...args: string] {
  let npm_ver = (try { do { ^npm --version } | complete | get stdout | ansi strip | str trim } catch { "" })
  let is_npm_12_plus = if ($npm_ver | is-not-empty) {
    try { (($npm_ver | parse -r '(?P<major>\d+)').0.major | into int) >= 12 } catch { false }
  } else {
    false
  }
  let npm_12_flags = if $is_npm_12_plus { ["--allow-remote=all", "--dangerously-allow-all-scripts"] } else { [] }
  ^npm ...$npm_12_flags ...$args
}

# Return workflow record for given OS
export def get-os-workflow [os: string] {
  match $os {
    "ubuntu" => {
      name: "ubuntu",
      update_cmd: "nala upgrade -y",
      fallback_update_cmd: "apt update && apt upgrade -y",
      cleanup_cmd: "nala autoremove -y",
      fallback_cleanup_cmd: "apt autoremove -y",
      has_nala: true,
      has_custom_pacman: false
    },
    "cachyos" => {
      name: "cachyos",
      update_cmd: "pacman -Syu --noconfirm",
      mirror_cmd: "cachyos-rate-mirrors",
      cache_cleanup_cmd: "paccache -rvk3",
      aur_helpers: ["paru", "yay", "pamac"],
      cleanup_cmd: "pacman -Rns --noconfirm (pacman -Qtdq)",
      has_custom_pacman: true,
      has_cachy_update: true,
      # extended_ops: ["npm-pkgs","go-pkgs","cargo-pkgs","uv-tools","git-tools","r-pkgs","git-repos","ollama-models","fonts","omarchy"] via run-cachyos-* runners (supgrade --all)
    },
    "arch" => {
      name: "arch",
      update_cmd: "pacman -Syu --noconfirm",
      cache_cleanup_cmd: "paccache -rvk3",
      aur_helpers: ["paru", "yay", "pamac"],
      cleanup_cmd: "pacman -Rns --noconfirm (pacman -Qtdq)",
      has_custom_pacman: false
    },
    _ => {
      name: "unknown",
      update_cmd: "",
      fallback_update_cmd: "",
      cleanup_cmd: "",
      has_nala: false,
      has_custom_pacman: false
    }
  }
}

# Helper to run command with dry-run support
def run-with-dry-run [cmd: string, dry_run: bool] {
  if $dry_run {
    print $"[DRY-RUN] Would execute: ($cmd)"
    return true
  }
  try {
    ^bash -c $cmd
    true
  } catch {|e|
    print (echo-r $"Failed: ($cmd) - ($e.msg)")
    false
  }
}

# Classify the outcome of an omarchy update run and inspect its pty log for step failures.
# Parameters:
#   exit_code - process exit status (negative when killed by a signal)
#   signal    - signal name from omarchy-signal-name ("" when the run was not signal-killed)
#   log_path  - omarchy's pty log (defaults to the fixed path its update wrapper uses)
# Example: (omarchy-update-diagnosis 1 "" "/tmp/omarchy-update.log").failed
export def omarchy-update-diagnosis [
  exit_code: int
  signal: string = ""
  log_path: string = "/tmp/omarchy-update.log"
]: nothing -> record {
  let log_text = if ($log_path | path exists) { open --raw $log_path } else { "" }
  let clean_log = ($log_text | ansi strip)
  let interrupted = ($signal | is-not-empty)
  let failed = (not $interrupted) and ($exit_code != 0)

  mut failing_migration = ""
  mut failure_detail = ""
  if $failed and ($clean_log | is-not-empty) {
    let mig_matches = ($clean_log | parse -r 'Running migration \((?P<mig>[^)]+)\)')
    if not ($mig_matches | is-empty) {
      $failing_migration = ($mig_matches | last | get mig)
      let after_mig = ($clean_log | split row $"Running migration \(($failing_migration)\)" | last)
      let error_section = ($after_mig | split row "Something went wrong during the update!" | first | str trim)
      let candidate_lines = ($error_section | lines | where not ($it | str trim | is-empty))
      $failure_detail = if ($candidate_lines | is-not-empty) {
        $candidate_lines | last 5 | str join "\n"
      } else {
        ""
      }
    } else {
      let err_lines = ($clean_log | lines | where $it =~ "(?i)(error:|failed|failure)" | last 3 | str join "\n")
      if ($err_lines | is-not-empty) {
        $failure_detail = $err_lines
      }
    }
  }

  let summary = if $interrupted {
    $"omarchy update interrupted by ($signal) \(system state unknown\) - see ($log_path)"
  } else if $failed {
    if ($failing_migration | is-not-empty) {
      $"omarchy update failed on migration ($failing_migration) \(exit ($exit_code)\) - see ($log_path)"
    } else {
      $"omarchy update failed \(exit ($exit_code)\) - see ($log_path)"
    }
  } else {
    "omarchy update completed"
  }
  # Scope the hook-failure check to the keyring step: its output sits after the
  # "Update Arch signing keys" header and before the system-packages step, so hook
  # failures in later steps are not misattributed to the keyring.
  let keyring_section = (if ($clean_log | str contains "Update Arch signing keys") {
    $clean_log | split row "Update Arch signing keys" | get 1 | split row "Update system packages" | first
  } else {
    ""
  })
  {
    interrupted: $interrupted
    failed: $failed
    keyring_failed: ($keyring_section | str contains "command failed to execute correctly")
    summary: $summary
    log_path: $log_path
    failing_migration: $failing_migration
    failure_detail: $failure_detail
  }
}

# Parse quickshell --private-check-compat exit code and output
export def parse-quickshell-compat-output [exit_code: int, output: string]: nothing -> record {
  let trimmed = ($output | ansi strip | str trim)
  let is_compat = ($exit_code == 0) and not ($trimmed =~ "(?i)compatibility warning")
  {
    compatible: $is_compat
    warning: (if $is_compat { "" } else { $trimmed })
  }
}

# Verify Quickshell Qt ABI compatibility
export def check-quickshell-compat []: nothing -> record {
  if (which quickshell | is-empty) {
    return { installed: false, compatible: true, warning: "" }
  }
  let res = (do { ^quickshell --private-check-compat } | complete)
  let combined = $"($res.stdout)\n($res.stderr)" | ansi strip | str trim
  let parsed = (parse-quickshell-compat-output $res.exit_code $combined)
  {
    installed: true
    compatible: $parsed.compatible
    warning: $parsed.warning
  }
}

# Format a Quickshell compatibility warning without duplicating its prefix.
export def format-quickshell-warning [warning: string]: nothing -> string {
  let trimmed = ($warning | ansi strip | str trim)
  if ($trimmed =~ "(?i)^compatibility warning:") {
    $trimmed
  } else {
    $"COMPATIBILITY WARNING: ($trimmed)"
  }
}

# Parse an LC_ALL=C pacman Build Date string into a Unix epoch timestamp (0 on failure).
export def parse-pacman-date [s: string]: nothing -> int {
  let norm = ($s | str trim | str replace --all --regex '\s+' ' ')
  try {
    $"($norm) +0000" | into datetime --format "%a %b %d %H:%M:%S %Y %z" | format date "%s" | into int
  } catch {
    0
  }
}

# Parse LC_ALL=C pacman -Si quickshell output into repo/version/build metadata rows.
export def parse-pacman-si-quickshell [text: string]: nothing -> table {
  $text
  | str replace --all "\r\n" "\n"
  | str trim
  | split row "\n\n"
  | where {|blk| ($blk | str trim | is-not-empty) }
  | each {|blk|
      mut repo = ""
      mut version = ""
      mut build_date = ""
      for line in ($blk | lines) {
        if ($line =~ '^\s*Repository\s*:') {
          $repo = ($line | str replace --regex '^\s*Repository\s*:\s*' '' | str trim)
        } else if ($line =~ '^\s*Version\s*:') {
          $version = ($line | str replace --regex '^\s*Version\s*:\s*' '' | str trim)
        } else if ($line =~ '^\s*Build Date\s*:') {
          $build_date = ($line | str replace --regex '^\s*Build Date\s*:\s*' '' | str trim)
        }
      }
      {
        repo: $repo
        version: $version
        build_date: $build_date
        build_ts: (parse-pacman-date $build_date)
      }
    }
  | where {|r| ($r.repo | is-not-empty) and ($r.version | is-not-empty) }
}

# Parse LC_ALL=C pacman -Qi <pkg> output into installed package metadata.
export def parse-pacman-qi-package [text: string]: nothing -> record {
  mut repo = ""
  mut name = ""
  mut version = ""
  mut build_date = ""
  for line in ($text | str replace --all "\r\n" "\n" | lines) {
    if ($line =~ '^\s*Installed From\s*:') {
      $repo = ($line | str replace --regex '^\s*Installed From\s*:\s*' '' | str trim)
    } else if ($line =~ '^\s*Name\s*:') {
      $name = ($line | str replace --regex '^\s*Name\s*:\s*' '' | str trim)
    } else if ($line =~ '^\s*Version\s*:') {
      $version = ($line | str replace --regex '^\s*Version\s*:\s*' '' | str trim)
    } else if ($line =~ '^\s*Build Date\s*:') {
      $build_date = ($line | str replace --regex '^\s*Build Date\s*:\s*' '' | str trim)
    }
  }
  {
    repo: $repo
    name: $name
    version: $version
    build_date: $build_date
    build_ts: (parse-pacman-date $build_date)
  }
}

# Return preference rank (lower is preferred) for Quickshell binary repositories.
export def quickshell-repo-rank [repo: string]: nothing -> int {
  match $repo {
    "cachyos-extra-v3" => 0
    "cachyos-extra-v4" => 1
    "cachyos-extra-znver4" => 2
    "extra" => 3
    "omarchy" => 4
    _ => 5
  }
}

# Rank Quickshell binary repo candidates into Tier 1 (>= qt6_build_ts) and Tier 2 (< qt6_build_ts).
export def select-quickshell-remediation-candidates [
  candidates: table
  qt6_build_ts: int
  installed_qs: record
]: nothing -> table {
  let inst_ts = ($installed_qs.build_ts? | default 0)
  let inst_repo = ($installed_qs.repo? | default "")
  let inst_ver = ($installed_qs.version? | default "")

  let eligible = (
    $candidates
    | where {|c|
        let same_broken = ($c.repo == $inst_repo) and ($c.version == $inst_ver)
        let older_or_equal = ($inst_ts > 0) and ($c.build_ts <= $inst_ts)
        ($c.build_ts > 0) and (not $same_broken) and (not $older_or_equal)
      }
  )

  let tier1 = (
    $eligible
    | where {|c| ($qt6_build_ts > 0) and ($c.build_ts >= $qt6_build_ts) }
    | each {|c| $c | merge { tier: 1, repo_rank: (quickshell-repo-rank $c.repo) } }
    | sort-by -r build_ts
    | sort-by repo_rank
  )

  let tier2 = (
    $eligible
    | where {|c| ($qt6_build_ts <= 0) or ($c.build_ts < $qt6_build_ts) }
    | each {|c| $c | merge { tier: 2, repo_rank: (quickshell-repo-rank $c.repo) } }
    | sort-by repo_rank
    | sort-by -r build_ts
  )

  $tier1 ++ $tier2
}

# Best-effort restart of active Quickshell consumers after package remediation.
export def restart-quickshell-consumers []: nothing -> list<string> {
  mut restarted = []
  if (which omarchy-restart-shell | is-not-empty) {
    let om_proc = (do { ^pgrep -f "^(/usr/bin/)?quickshell.*omarchy/shell" } | complete)
    if $om_proc.exit_code == 0 {
      let res = (do { ^omarchy-restart-shell } | complete)
      if $res.exit_code == 0 {
        $restarted = ($restarted | append "omarchy-shell")
      }
    }
  }
  if (which systemctl | is-not-empty) {
    let vox_active = (do { ^systemctl --user is-active voxtype.service } | complete)
    if ($vox_active.stdout | str trim) == "active" {
      let res = (do { ^systemctl --user restart voxtype.service } | complete)
      if $res.exit_code == 0 {
        $restarted = ($restarted | append "voxtype.service")
      }
    }
  }
  $restarted
}

# Detect and auto-remediate Quickshell Qt ABI mismatch using compatible binary repositories.
export def remediate-quickshell-compat [--dry-run]: nothing -> record {
  let qs = (check-quickshell-compat)
  if (not $qs.installed) or $qs.compatible {
    return { status: "compatible", action: "none", installed: $qs.installed, compatible: true, warning: "" }
  }

  print (echo-r (format-quickshell-warning $qs.warning))

  let meta = (with-env { LC_ALL: "C" } {
    let si_res = (do { ^pacman -Si quickshell } | complete)
    let qt_res = (do { ^pacman -Qi qt6-base } | complete)
    let qi_qs_res = (do { ^pacman -Qi quickshell } | complete)
    let inst_pkg = if $qi_qs_res.exit_code == 0 {
      (parse-pacman-qi-package $qi_qs_res.stdout) | insert pkg "quickshell"
    } else {
      let qi_git_res = (do { ^pacman -Qi quickshell-git } | complete)
      if $qi_git_res.exit_code == 0 {
        (parse-pacman-qi-package $qi_git_res.stdout) | insert pkg "quickshell-git"
      } else {
        { repo: "", name: "quickshell", version: "", build_date: "", build_ts: 0, pkg: "quickshell" }
      }
    }
    {
      candidates: (if $si_res.exit_code == 0 { parse-pacman-si-quickshell $si_res.stdout } else { [] })
      qt6: (if $qt_res.exit_code == 0 { parse-pacman-qi-package $qt_res.stdout } else { { build_ts: 0 } })
      installed_qs: $inst_pkg
    }
  })

  let ranked = (select-quickshell-remediation-candidates $meta.candidates $meta.qt6.build_ts $meta.installed_qs)
  if ($ranked | is-empty) {
    print (echo-y "No newer compatible binary repo package is available yet. Rebuild from AUR: 'paru -S --rebuild quickshell-git'")
    return {
      status: "manual_rebuild_required"
      action: "none"
      compatible: false
      recommended_cmd: "paru -S --rebuild quickshell-git"
      candidates: []
    }
  }

  let ask_args = (if ($meta.installed_qs.pkg == "quickshell-git") { ["--ask", "4"] } else { [] })

  if $dry_run {
    let top = $ranked.0
    let cmd_preview = (["sudo", "pacman", "-S", "--noconfirm"] ++ $ask_args ++ [$"($top.repo)/quickshell"] | str join " ")
    print (echo-y $"[DRY-RUN] Would remediate Quickshell ABI via: ($cmd_preview) \(($top.version), built ($top.build_date)\)")
    return {
      status: "dry_run"
      action: "would_install"
      compatible: false
      candidate: $top
      candidates: $ranked
    }
  }

  for cand in $ranked {
    let target = $"($cand.repo)/quickshell"
    print (echo-y $"Attempting Quickshell ABI remediation from ($target) \(($cand.version), built ($cand.build_date)\)...")
    let install_args = (["pacman", "-S", "--noconfirm"] ++ $ask_args ++ [$target])
    let inst_res = (do { ^sudo ...$install_args } | complete)
    if $inst_res.exit_code != 0 {
      print (echo-y $"Install of ($target) failed \(exit ($inst_res.exit_code)\); trying next candidate if available...")
      continue
    }
    let post = (check-quickshell-compat)
    if $post.compatible {
      let restarted = (restart-quickshell-consumers)
      let restart_note = if ($restarted | is-empty) { "" } else { $" \(restarted: ($restarted | str join ', ')\)" }
      print (echo-g $"Quickshell ABI remediated via ($target) \(($cand.version)\)($restart_note).")
      return {
        status: "remediated"
        action: "installed"
        compatible: true
        repo: $cand.repo
        version: $cand.version
        restarted: $restarted
      }
    }
    print (echo-y $"($target) remained ABI-incompatible; trying next candidate if available...")
  }

  print (echo-y "All binary repo candidates remain ABI-incompatible with current Qt. Rebuild from AUR: 'paru -S --rebuild quickshell-git'")
  {
    status: "manual_rebuild_required"
    action: "failed"
    compatible: false
    recommended_cmd: "paru -S --rebuild quickshell-git"
    candidates: $ranked
  }
}

# Check if a reboot is recommended based on log inspection and system markers
export def check-reboot-needed [log_path: string = "/tmp/omarchy-update.log"]: nothing -> record {
  mut needed = false
  mut reasons = []
  if ("/var/run/reboot-required" | path exists) {
    $needed = true
    $reasons = ($reasons | append "System marker /var/run/reboot-required exists")
  }
  if ($log_path | path exists) {
    let log_text = (open --raw $log_path | ansi strip)
    if ($log_text =~ "(?i)(upgraded linux-cachyos|upgraded linux-lts|upgraded linux |reboot is recommended|system reboot is required)") {
      $needed = true
      $reasons = ($reasons | append "Kernel or core system packages were upgraded")
    }
  }
  {
    needed: $needed
    reasons: $reasons
  }
}

# Map an exit status / error message to the interrupting signal name ("" when not signal-killed).
# Example: (omarchy-signal-name -2 "External command was terminated by a signal") -> "SIGINT"
export def omarchy-signal-name [exit_code: int, msg: string = ""]: nothing -> string {
  let terminated = (($exit_code < 0) or ($msg | str contains "terminated by a signal"))
  if not $terminated {
    ""
  } else if $exit_code == -15 {
    "SIGTERM"
  } else if $exit_code < 0 and $exit_code != -2 {
    ["SIG(" (($exit_code * -1) | into string) ")"] | str join
  } else {
    "SIGINT"
  }
}

# Decide where the single omarchy update invocation runs (workflow vs extended installer).
# Parameters:
#   has_omarchy  - whether the omarchy command is installed
#   all          - supgrade --all flag
#   omarchy_flag - supgrade --omarchy flag
# The workflow performs the update whenever omarchy is installed; the extended section
# only needs its installer fallback when omarchy is missing, so --all/--omarchy can never
# trigger a second update (and the system upgrade keeps running first).
export def omarchy-step-plan [has_omarchy: bool, all: bool, omarchy_flag: bool]: nothing -> record {
  {
    workflow_omarchy: $has_omarchy
    extended_omarchy: ((not $has_omarchy) and ($all or $omarchy_flag))
  }
}

# Print the halt banner and return true when a diagnosis reports an interrupted update.
# Example: (omarchy-halt-needed (omarchy-update-diagnosis 254 "SIGINT"))
export def omarchy-halt-needed [result: any]: nothing -> bool {
  # Optional access keeps this safe for null/non-record results (e.g. ubuntu/arch workflows).
  if not ($result.interrupted? | default false) { return false }
  let message = "Omarchy update was interrupted; halting supgrade - system state unknown. Review /tmp/omarchy-update.log and reboot if the system looks degraded."
  # echo-r may be absent in minimal/headless contexts (e.g. standalone test runs).
  print (try { echo-r $message } catch { $message })
  true
}

# Run `omarchy update -y` with live output and report per the continue-always policy.
# Returns the diagnosis record (null in dry-run). Callers halt only on interrupts.
def run-omarchy-update [dry_run: bool]: nothing -> any {
  let cmd = "export PATH=\"/usr/share/omarchy/bin:$PATH\"; omarchy update -y"
  if $dry_run {
    print $"[DRY-RUN] Would execute: ($cmd)"
    return null
  }
  let result = (try {
    ^bash -c $cmd
    {exit_code: 0, msg: ""}
  } catch {|e|
    let raw = (try { $env.LAST_EXIT_CODE } catch { 1 }) | default 1
    # We are inside catch, so an error occurred: a zero or absent code means the
    # command never ran cleanly (e.g. bash missing) - report it as a failure.
    let code = (if $raw == 0 { 1 } else { $raw })
    {exit_code: $code, msg: ($e.msg | default "")}
  })
  let diag = omarchy-update-diagnosis $result.exit_code (omarchy-signal-name $result.exit_code $result.msg)
  if $diag.interrupted {
    print (echo-r $diag.summary)
  } else if $diag.failed {
    print (echo-r $diag.summary)
    if ($diag.failing_migration | is-not-empty) {
      print (echo-r $"Failed migration: ($diag.failing_migration)")
    }
    if ($diag.failure_detail | is-not-empty) {
      print (echo-r $"Error details:\n($diag.failure_detail)")
    }
    print (echo-y "Continuing with the remaining upgrade steps (continue-always policy).")
  } else {
    print (echo-g "omarchy update completed.")
  }
  if $diag.keyring_failed {
    print (echo-y "Warning: ALPM/systemd hooks reported errors ('command failed to execute correctly'). The keyring package may have upgraded while the hooks still failed - inspect the log and reboot if systemd was unreachable.")
  }
  $diag
}

def run-ubuntu-workflow [old: bool, dry_run: bool] {
  if $old {
    run-with-dry-run "sudo apt update -y" $dry_run
    run-with-dry-run "sudo apt upgrade -y" $dry_run
  } else {
    if (which nala | is-not-empty) {
      run-with-dry-run "sudo nala upgrade -y" $dry_run
    } else {
      run-with-dry-run "sudo apt update -y" $dry_run
      run-with-dry-run "sudo apt upgrade -y" $dry_run
    }
  }
  run-with-dry-run "sudo apt autoremove -y" $dry_run
}

def get-cachyos-backups-dir [override: string = ""]: nothing -> string {
  if ($override | is-not-empty) {
    return ($override | path expand)
  }
  let env_backups = try { $env.MY_ENV_VARS.linux_backup } catch { null }
  ($env_backups | default "~/Yandex.Disk/Backups/linux") | path expand
}

# Built-in fallback manifest mirroring Backups/linux/conductor/cachyos_prune_manifest.json.
export def cachyos-default-prune-manifest []: nothing -> record {
  {
    schema_version: 1
    bloat_packages: [
      "cachyos-gaming-applications"
      "heroic-games-launcher"
      "goverlay"
      "moonlight-qt"
      "gamescope"
      "hypnotix"
      "klavaro"
      "alacritty"
      "foot"
      "kdenlive"
      "cachyos-hello"
      "cachyos-packageinstaller"
      "shelly"
      "tensaku"
      "micro"
      "cachyos-micro-settings"
      "glade"
      "gtkdatabox"
      "cachyos-zsh-config"
      "vim"
      "vim-runtime"
      "omarchy-nvim"
      "neovim"
      "pinta"
      "drawing"
      "signal-desktop"
      "obs-studio"
      "meld"
      "xournalpp"
      "zoom"
      "waybar"
      "rofi"
      "eww"
      "evince"
      "sushi"
      "mcomix"
      "herdr"
    ]
    webapp_exec_patterns: [
      "Exec=omarchy-launch-webapp"
      "Exec=omarchy-webapp-handler"
    ]
    webapp_allowlist: []
    ghost_desktops: [
      "Basecamp.desktop"
      "Discord.desktop"
      "Google Contacts.desktop"
      "Google Maps.desktop"
      "Google Messages.desktop"
      "Google Photos.desktop"
      "HEY.desktop"
      "WhatsApp.desktop"
      "X.desktop"
      "YouTube.desktop"
      "Zoom.desktop"
      "jupyter-nbclassic.desktop"
      "Alacritty.desktop"
      "foot.desktop"
      "Herdr.desktop"
    ]
    autostart_files: [
      "cachyos-hello.desktop"
      "Yandex.Disk.desktop"
      "Yandex.Disk.desktop.bak"
      "ghostty.desktop"
      "obsidian.desktop"
      "jdownloader.desktop"
    ]
    fallback_nodisplay_desktops: [
      "/usr/share/applications/kitty.desktop"
      "/usr/share/applications/kitty-open.desktop"
      "/usr/share/applications/org.gnome.Calculator.desktop"
      "/usr/share/applications/org.gnome.TextEditor.desktop"
      "/usr/share/applications/dev.lemmy.swash.desktop"
      "/usr/share/applications/com.interversehq.qView.desktop"
    ]
    mailto_hijack_handlers: [
      "HEY.desktop"
    ]
  }
}

# Load the shared CachyOS prune manifest from Backups/linux, falling back cleanly if missing or invalid.
export def load-cachyos-prune-manifest [
  --manifest-path: string = "" # Optional explicit path to cachyos_prune_manifest.json
  --backups-dir: string = "" # Optional override for Backups/linux directory
]: nothing -> record {
  let defaults = cachyos-default-prune-manifest
  let required_keys = [
    "bloat_packages"
    "webapp_exec_patterns"
    "webapp_allowlist"
    "ghost_desktops"
    "autostart_files"
    "fallback_nodisplay_desktops"
    "mailto_hijack_handlers"
  ]
  let resolved_path = if ($manifest_path | is-not-empty) {
    $manifest_path | path expand
  } else {
    get-cachyos-backups-dir $backups_dir | path join "conductor" "cachyos_prune_manifest.json"
  }

  if not ($resolved_path | path exists) {
    print (echo-y $"Warning: CachyOS prune manifest not found at ($resolved_path); using built-in defaults")
    return ($defaults | upsert manifest_source "fallback" | upsert manifest_path $resolved_path)
  }

  let parsed = try {
    open $resolved_path
  } catch { |err|
    print (echo-y $"Warning: Failed to parse CachyOS prune manifest ($resolved_path): ($err.msg); using built-in defaults")
    return ($defaults | upsert manifest_source "fallback" | upsert manifest_path $resolved_path)
  }

  if not (($parsed | describe) | str starts-with "record") {
    print (echo-y $"Warning: Invalid CachyOS prune manifest format at ($resolved_path); using built-in defaults")
    return ($defaults | upsert manifest_source "fallback" | upsert manifest_path $resolved_path)
  }

  let parsed_cols = $parsed | columns
  for key in $required_keys {
    if not ($key in $parsed_cols) {
      print (echo-y $"Warning: CachyOS prune manifest missing required key '($key)' at ($resolved_path); using built-in defaults")
      return ($defaults | upsert manifest_source "fallback" | upsert manifest_path $resolved_path)
    }
    let val_type = $parsed | get $key | describe
    if not (($val_type | str starts-with "list") or ($val_type == "table")) {
      print (echo-y $"Warning: CachyOS prune manifest key '($key)' must be a list at ($resolved_path); using built-in defaults")
      return ($defaults | upsert manifest_source "fallback" | upsert manifest_path $resolved_path)
    }
  }

  $parsed | upsert manifest_source "file" | upsert manifest_path $resolved_path
}

# Normalize an Omarchy web app display name into its hicolor icon slug.
export def omarchy-webapp-icon-slug [app_name: string]: nothing -> string {
  $app_name
  | str lowercase
  | str replace --all --regex '[^a-z0-9]+' '-'
  | str replace --regex '^-+' ''
  | str replace --regex '-+$' ''
}

# Scan an applications directory for Omarchy web app .desktop files matching exec patterns,
# excluding entries present in the case-insensitive allowlist (filename or stem).
export def find-omarchy-webapps [
  app_dir: string # Path to ~/.local/share/applications
  exec_patterns: list<string> # Substrings identifying Omarchy web app Exec= lines
  allowlist: list<string> # Allowed .desktop filenames or app stems
  home_dir: string # Home directory used to compute companion icon paths
]: nothing -> list<record> {
  if not ($app_dir | path exists) {
    return []
  }

  let allow_lower = $allowlist | each { |item| $item | str trim | str lowercase }
  let hicolor_dir = $home_dir | path join ".local" "share" "icons" "hicolor" "256x256" "apps"
  let old_icon_dir = $home_dir | path join ".local" "share" "applications" "icons"

  let desktop_files = try {
    ls --full-paths $app_dir
    | where type == file
    | where { |f| ($f.name | path basename | str ends-with ".desktop") }
    | sort-by name
  } catch {
    []
  }

  mut matched = []
  for entry in $desktop_files {
    let fname = $entry.name | path basename
    let app_name = $fname | str replace --regex '\.desktop$' ''
    let fname_lower = $fname | str lowercase
    let name_lower = $app_name | str lowercase
    if ($fname_lower in $allow_lower) or ($name_lower in $allow_lower) {
      continue
    }

    let content = try { open --raw $entry.name } catch { continue }
    let is_webapp = $content
      | lines
      | any { |line|
          ($line | str starts-with "Exec=") and ($exec_patterns | any { |pat| $line | str contains $pat })
        }

    if $is_webapp {
      let slug = omarchy-webapp-icon-slug $app_name
      let icon_paths = [
        ($hicolor_dir | path join $"($slug).png")
        ($hicolor_dir | path join $"($app_name).png")
        ($old_icon_dir | path join $"($app_name).png")
      ] | uniq
      $matched = ($matched | append {
        path: $entry.name
        filename: $fname
        app_name: $app_name
        slug: $slug
        icon_paths: $icon_paths
      })
    }
  }

  $matched
}

# Remove hijack handlers (e.g. HEY.desktop) from x-scheme-handler/mailto lines in mimeapps.list
# while leaving legitimate handlers and all other lines/sections untouched.
export def clean-mimeapps-mailto-hijack [
  mimeapps_path: string # Path to ~/.config/mimeapps.list
  hijack_handlers: list<string> # Handler .desktop names to strip from mailto
  --dry-run # Report intended change without mutating mimeapps.list
]: nothing -> record {
  if (not ($mimeapps_path | path exists)) or ($hijack_handlers | is-empty) {
    return {
      changed: false
      removed_handlers: []
      dry_run: $dry_run
    }
  }

  let raw = try {
    open --raw $mimeapps_path
  } catch { |err|
    print (echo-y $"Warning: Could not read ($mimeapps_path): ($err.msg)")
    return {
      changed: false
      removed_handlers: []
      dry_run: $dry_run
    }
  }

  let has_trailing_nl = $raw | str ends-with "\n"
  mut changed = false
  mut removed_handlers = []
  mut new_lines = []

  for line in ($raw | lines) {
    if ($line | str starts-with "x-scheme-handler/mailto=") {
      let rhs = $line | str substring ("x-scheme-handler/mailto=" | str length)..
      let parts = $rhs | split row ";" | str trim | where $it != ""
      let bad = $parts | where { |p| $p in $hijack_handlers }
      if ($bad | is-not-empty) {
        $changed = true
        $removed_handlers = ($removed_handlers | append $bad | uniq)
        let kept = $parts | where { |p| not ($p in $hijack_handlers) }
        if ($kept | is-not-empty) {
          $new_lines = ($new_lines | append $"x-scheme-handler/mailto=($kept | str join ';');")
        }
      } else {
        $new_lines = ($new_lines | append $line)
      }
    } else {
      $new_lines = ($new_lines | append $line)
    }
  }

  if $changed and (not $dry_run) {
    let joined = $new_lines | collect | str join "\n"
    let final_text = if $has_trailing_nl and ($joined | is-not-empty) {
      $"($joined)\n"
    } else {
      $joined
    }
    try {
      $final_text | save --force $mimeapps_path
    } catch { |err|
      print (echo-y $"Warning: Failed updating ($mimeapps_path): ($err.msg)")
      return {
        changed: false
        removed_handlers: []
        dry_run: $dry_run
      }
    }
  }

  {
    changed: $changed
    removed_handlers: $removed_handlers
    dry_run: $dry_run
  }
}

def is-safe-desktop-basename [fname: string]: nothing -> bool {
  (not ($fname in ["" "." ".."])) and (not ($fname | str contains "/")) and (not ($fname | str contains "\\")) and (($fname | path basename) == $fname)
}

# Check whether a .desktop entry sets NoDisplay=true (and not NoDisplay=false) inside [Desktop Entry].
export def desktop-entry-has-nodisplay [content: string]: nothing -> bool {
  mut in_entry = false
  mut has_true = false
  mut has_false = false
  for line in ($content | lines) {
    if ($line =~ '^\[Desktop Entry\]\s*$') {
      $in_entry = true
    } else if ($line =~ '^\[.*\]\s*$') {
      $in_entry = false
    } else if $in_entry {
      if ($line =~ '^NoDisplay=true\s*$') {
        $has_true = true
      } else if ($line =~ '^NoDisplay=false\s*$') {
        $has_false = true
      }
    }
  }
  $has_true and (not $has_false)
}

# Return .desktop content with NoDisplay=true placed inside [Desktop Entry] (preserving action sections).
export def inject-desktop-entry-nodisplay [content: string]: nothing -> string {
  mut in_entry = false
  mut inserted = false
  mut out = []
  for line in ($content | lines) {
    if ($line =~ '^\[Desktop Entry\]\s*$') {
      $in_entry = true
      $out = ($out | append $line)
      if not $inserted {
        $out = ($out | append "NoDisplay=true")
        $inserted = true
      }
    } else if ($line =~ '^\[.*\]\s*$') {
      $in_entry = false
      $out = ($out | append $line)
    } else if $in_entry and ($line =~ '^NoDisplay=') {
      continue
    } else {
      $out = ($out | append $line)
    }
  }
  if not $inserted {
    $out = ($out | append "NoDisplay=true")
  }
  let joined = $out | collect | str join "\n"
  $"($joined)\n"
}

# Prune Omarchy web apps (+ icons), explicit ghost .desktop files, stale autostart files,
# enforce NoDisplay=true fallback overrides idempotently, and clear HEY.desktop mailto hijack.
export def prune-cachyos-desktops [
  manifest: record # Loaded CachyOS prune manifest
  --home: string = "" # Override $env.HOME for sandboxed testing
  --system-app-dir: string = "" # Override /usr/share/applications for sandboxed testing
  --dry-run # Report actions without mutating filesystem or desktop DB
  --skip-desktop-db # Skip invoking update-desktop-database
]: nothing -> record {
  let home_dir = if ($home | is-not-empty) { $home | path expand } else { $env.HOME }
  let app_dir = $home_dir | path join ".local" "share" "applications"
  let autostart_dir = $home_dir | path join ".config" "autostart"
  let mimeapps_path = $home_dir | path join ".config" "mimeapps.list"
  let allow_lower = $manifest.webapp_allowlist | each { |item| $item | str trim | str lowercase }

  let webapps_found = find-omarchy-webapps $app_dir $manifest.webapp_exec_patterns $manifest.webapp_allowlist $home_dir
  let webapp_names = $webapps_found | get filename
  mut removed_icons = []

  for app in $webapps_found {
    if $dry_run {
      print $"[DRY-RUN] Would remove Omarchy web app: ($app.filename)"
    } else {
      try { rm --force $app.path } catch { |err| print (echo-y $"Warning: Failed removing ($app.path): ($err.msg)") }
    }
    for icon_path in $app.icon_paths {
      if ($icon_path | path exists) and (not ($icon_path in $removed_icons)) {
        $removed_icons = ($removed_icons | append $icon_path)
        if $dry_run {
          print $"[DRY-RUN] Would remove web app icon: ($icon_path)"
        } else {
          try { rm --force $icon_path } catch { |err| print (echo-y $"Warning: Failed removing ($icon_path): ($err.msg)") }
        }
      }
    }
  }

  mut ghost_removed = []
  for fname in $manifest.ghost_desktops {
    if not (is-safe-desktop-basename $fname) {
      print (echo-y $"Warning: Skipping unsafe ghost_desktops entry '($fname)'")
      continue
    }
    let stem = $fname | str replace --regex '\.desktop$' ''
    if (($fname | str lowercase) in $allow_lower) or (($stem | str lowercase) in $allow_lower) {
      continue
    }
    if $fname in $webapp_names {
      continue
    }
    let target = $app_dir | path join $fname
    if ($target | path exists) {
      $ghost_removed = ($ghost_removed | append $fname)
      if $dry_run {
        print $"[DRY-RUN] Would remove ghost desktop launcher: ($fname)"
      } else {
        try { rm --force $target } catch { |err| print (echo-y $"Warning: Failed removing ($target): ($err.msg)") }
      }
    }
  }

  mut autostart_removed = []
  for fname in $manifest.autostart_files {
    if not (is-safe-desktop-basename $fname) {
      print (echo-y $"Warning: Skipping unsafe autostart_files entry '($fname)'")
      continue
    }
    let target = $autostart_dir | path join $fname
    if ($target | path exists) {
      $autostart_removed = ($autostart_removed | append $fname)
      if $dry_run {
        print $"[DRY-RUN] Would remove stale autostart file: ($fname)"
      } else {
        try { rm --force $target } catch { |err| print (echo-y $"Warning: Failed removing ($target): ($err.msg)") }
      }
    }
  }

  mut nodisplay_updated = []
  for orig_entry in $manifest.fallback_nodisplay_desktops {
    let fname = $orig_entry | path basename
    let orig = if ($system_app_dir | is-not-empty) {
      $system_app_dir | path join $fname
    } else {
      $orig_entry
    }
    if not ($orig | path exists) {
      continue
    }
    let dest = $app_dir | path join $fname
    let already_compliant = if ($dest | path exists) {
      let dest_raw = try { open --raw $dest } catch { "" }
      desktop-entry-has-nodisplay $dest_raw
    } else {
      false
    }
    if $already_compliant {
      continue
    }
    $nodisplay_updated = ($nodisplay_updated | append $fname)
    if $dry_run {
      print $"[DRY-RUN] Would enforce NoDisplay=true override: ($fname)"
    } else {
      try {
        mkdir $app_dir
        let updated = inject-desktop-entry-nodisplay (open --raw $orig)
        $updated | save --force $dest
      } catch { |err|
        print (echo-y $"Warning: Failed writing NoDisplay=true override for ($fname): ($err.msg)")
      }
    }
  }

  let mailto_res = clean-mimeapps-mailto-hijack $mimeapps_path $manifest.mailto_hijack_handlers --dry-run=$dry_run
  if $mailto_res.changed and $dry_run {
    print $"[DRY-RUN] Would clear mailto hijack handlers from mimeapps.list: ($mailto_res.removed_handlers | str join ', ')"
  }

  let app_dir_mutated = (
    ($webapp_names | is-not-empty)
    or ($removed_icons | is-not-empty)
    or ($ghost_removed | is-not-empty)
    or ($nodisplay_updated | is-not-empty)
  )
  mut desktop_db_refreshed = false
  if $app_dir_mutated and (not $dry_run) and (not $skip_desktop_db) and (which update-desktop-database | is-not-empty) {
    let db_res = try { ^update-desktop-database $app_dir | complete } catch { { exit_code: 1, stdout: "", stderr: "" } }
    $desktop_db_refreshed = ($db_res.exit_code == 0)
  }

  {
    dry_run: $dry_run
    webapps: $webapp_names
    webapp_icons: $removed_icons
    ghost_desktops: $ghost_removed
    autostart_files: $autostart_removed
    nodisplay_overrides: $nodisplay_updated
    mailto_cleaned: $mailto_res.changed
    mailto_removed_handlers: $mailto_res.removed_handlers
    desktop_db_refreshed: $desktop_db_refreshed
  }
}

# Re-check installed pacman packages against manifest bloat_packages and remove matches,
# falling back from bulk removal to per-package removal without aborting supgrade.
export def prune-cachyos-bloat-packages [
  bloat_packages: list<string> # Package names to prune if installed
  --installed-packages: any = null # Optional injected installed package list (for testing)
  --pacman-runner: any = null # Optional closure {|pkgs| {exit_code, stdout, stderr}} (for testing)
  --dry-run # Preview matching bloat packages without invoking pacman
]: nothing -> record {
  let installed = if $installed_packages != null {
    $installed_packages
  } else if (which pacman | is-not-empty) {
    let q_res = try { ^pacman -Qq | complete } catch { { exit_code: 1, stdout: "", stderr: "" } }
    if $q_res.exit_code == 0 {
      $q_res.stdout | lines | str trim | where $it != ""
    } else {
      []
    }
  } else {
    []
  }

  let targets = $bloat_packages | where { |pkg| $pkg in $installed } | uniq
  if ($targets | is-empty) {
    return {
      dry_run: $dry_run
      detected: []
      would_remove: []
      removed: []
      failed: []
    }
  }

  if $dry_run {
    print $"[DRY-RUN] Would remove bloat packages: sudo pacman -Rns --noconfirm ($targets | str join ' ')"
    return {
      dry_run: true
      detected: $targets
      would_remove: $targets
      removed: []
      failed: []
    }
  }

  let exec_pacman = { |pkgs|
    try {
      if $pacman_runner != null {
        do $pacman_runner $pkgs
      } else {
        ^sudo pacman -Rns --noconfirm ...$pkgs | complete
      }
    } catch { |err|
      { exit_code: 1, stdout: "", stderr: ($err.msg | default "pacman runner error") }
    }
  }

  let bulk_res = do $exec_pacman $targets
  if ($bulk_res.exit_code? | default 1) == 0 {
    print (echo-g $"✓ Pruned bloat packages: ($targets | str join ', ')")
    return {
      dry_run: false
      detected: $targets
      would_remove: []
      removed: $targets
      failed: []
    }
  }

  print (echo-y "Warning: Bulk bloat package removal failed; retrying per-package...")
  mut removed = []
  mut failed = []
  for pkg in $targets {
    let pkg_res = do $exec_pacman [$pkg]
    if ($pkg_res.exit_code? | default 1) == 0 {
      $removed = ($removed | append $pkg)
    } else {
      $failed = ($failed | append $pkg)
      let reason = ($pkg_res.stderr? | default "" | str trim)
      print (echo-y $"Warning: Could not remove bloat package '($pkg)': ($reason)")
    }
  }

  {
    dry_run: false
    detected: $targets
    would_remove: []
    removed: $removed
    failed: $failed
  }
}

# Re-enforce Omarchy mise agent cleanup and opn default launcher in an isolated Nushell subshell.
export def prune-cachyos-omarchy-agents [
  --home: string = "" # Override $env.HOME for sandboxed testing
  --backups-dir: string = "" # Override Backups/linux path
  --omarchy-share: string = "" # Override ~/.local/share/omarchy path
  --dry-run # Preview agent cleanup without mutating files or mise
  --skip-mise-cli # Forward --skip-mise-cli to cleanup-unwanted-omarchy-agents
  --skip-system-symlink # Skip touching /usr/local/bin/omarchy-agent-opn symlink
]: nothing -> record {
  let home_dir = if ($home | is-not-empty) { $home | path expand } else { $env.HOME }
  let resolved_backups = get-cachyos-backups-dir $backups_dir
  let helper_script = $resolved_backups | path join "scripts" "omarchy_agent_cleanup.nu"

  if not ($helper_script | path exists) {
    print (echo-y $"Warning: Omarchy agent cleanup helper not found at ($helper_script); skipping")
    return {
      status: "skipped_missing_helper"
      dry_run: $dry_run
      helper_path: $helper_script
      mise_sh_cleaned: false
      opn_launcher_deployed: false
      cleanup_result: null
      error: null
    }
  }

  let share_dir = if ($omarchy_share | is-not-empty) {
    $omarchy_share | path expand
  } else {
    $home_dir | path join ".local" "share" "omarchy"
  }

  let dry_flag = if $dry_run { " --dry-run" } else { "" }
  let mise_flag = if $skip_mise_cli { " --skip-mise-cli" } else { "" }
  let helper_lit = $helper_script | to json
  let home_lit = $home_dir | to json
  let share_lit = $share_dir | to json
  let dry_lit = $dry_run | to json

  let sub_cmd = (
    "use " + $helper_lit + " *; "
    + "let home_dir = " + $home_lit + "; "
    + "let share_dir = " + $share_lit + "; "
    + "let is_dry = " + $dry_lit + "; "
    + "let c = cleanup-unwanted-omarchy-agents --clean-config-dirs --home $home_dir" + $mise_flag + $dry_flag + "; "
    + "mut mise_cleaned = false; mut opn_deployed = false; "
    + "if (not $is_dry) and ($share_dir | path exists) { "
    + "let mise_sh = $share_dir | path join 'install' 'user' 'mise.sh'; "
    + "if ($mise_sh | path exists) { try { let orig = open --raw $mise_sh; let cleaned = strip-unwanted-omarchy-mise-lines $orig; if $cleaned != $orig { $cleaned | collect | save --force $mise_sh; $mise_cleaned = true } } catch { } }; "
    + "let opn_path = $share_dir | path join 'bin' 'omarchy-agent-opn'; "
    + "let expected_opn = build-omarchy-agent-opn-script; "
    + "let opn_stale = if ($opn_path | path exists) { (try { open --raw $opn_path } catch { '' }) != $expected_opn } else { true }; "
    + "let agent_path = $share_dir | path join 'bin' 'omarchy-agent'; "
    + "let agent_stale = if ($agent_path | path exists) { let a_orig = try { open --raw $agent_path } catch { '' }; (patch-omarchy-agent-script $a_orig) != $a_orig } else { false }; "
    + "let def_agent_path = $share_dir | path join 'bin' 'omarchy-default-agent'; "
    + "let def_agent_stale = if ($def_agent_path | path exists) { let d_orig = try { open --raw $def_agent_path } catch { '' }; (patch-omarchy-default-agent-script $d_orig) != $d_orig } else { false }; "
    + "let def_cfg = $home_dir | path join '.config' 'omarchy' 'defaults' 'agent'; "
    + "let def_cfg_stale = if ($def_cfg | path exists) { (try { open --raw $def_cfg } catch { '' }) != \"opencode\\n\" } else { true }; "
    + "let needs_opn_deploy = $opn_stale or $agent_stale or $def_agent_stale or $def_cfg_stale; "
    + "if $needs_opn_deploy { try { deploy-omarchy-opn-launcher $share_dir --home $home_dir --skip-system-symlink; $opn_deployed = true } catch { } } "
    + "}; "
    + "{ cleanup: $c, mise_sh_cleaned: $mise_cleaned, opn_launcher_deployed: $opn_deployed } | to json --raw"
  )

  let res = try {
    ^nu --no-config-file --no-std-lib -c $sub_cmd | complete
  } catch { |err|
    { exit_code: 1, stdout: "", stderr: ($err.msg | default "subshell failed") }
  }

  if $res.exit_code != 0 {
    let err_txt = $res.stderr | str trim
    print (echo-y $"Warning: Omarchy agent cleanup returned exit=($res.exit_code): ($err_txt)")
    return {
      status: "error"
      dry_run: $dry_run
      helper_path: $helper_script
      mise_sh_cleaned: false
      opn_launcher_deployed: false
      cleanup_result: null
      error: $err_txt
    }
  }

  let payload = try {
    $res.stdout | from json
  } catch { |err|
    print (echo-y $"Warning: Failed parsing Omarchy agent cleanup JSON: ($err.msg)")
    return {
      status: "error"
      dry_run: $dry_run
      helper_path: $helper_script
      mise_sh_cleaned: false
      opn_launcher_deployed: false
      cleanup_result: null
      error: $err.msg
    }
  }

  if (not $dry_run) and (not $skip_system_symlink) {
    let opn_launcher = $share_dir | path join "bin" "omarchy-agent-opn"
    let sys_link = "/usr/local/bin/omarchy-agent-opn"
    if ($opn_launcher | path exists) {
      let current_target = try { ^readlink -f $sys_link | complete | get stdout | str trim } catch { "" }
      let expected_target = try { ^readlink -f $opn_launcher | complete | get stdout | str trim } catch { $opn_launcher }
      if $current_target != $expected_target {
        do { ^sudo ln -sfn $opn_launcher $sys_link } | complete | ignore
      }
    }
  }

  {
    status: (if $dry_run { "dry_run" } else { "ok" })
    dry_run: $dry_run
    helper_path: $helper_script
    mise_sh_cleaned: ($payload.mise_sh_cleaned? | default false)
    opn_launcher_deployed: ($payload.opn_launcher_deployed? | default false)
    cleanup_result: ($payload.cleanup? | default null)
    error: null
  }
}

# Orchestrate all CachyOS post-upgrade prune steps with fault isolation across categories.
export def run-cachyos-post-upgrade-prune [
  --dry-run # Preview prune actions without mutating system or files
  --manifest-path: string = "" # Optional explicit path to cachyos_prune_manifest.json
  --backups-dir: string = "" # Optional override for Backups/linux directory
  --home: string = "" # Optional override for $env.HOME (for testing)
  --system-app-dir: string = "" # Optional override for /usr/share/applications (for testing)
  --skip-packages # Skip pacman bloat package re-check
  --skip-agents # Skip Omarchy mise agent cleanup
  --skip-desktop-db # Skip invoking update-desktop-database
]: nothing -> record {
  let manifest = load-cachyos-prune-manifest --manifest-path $manifest_path --backups-dir $backups_dir

  let bloat_res = if $skip_packages {
    { dry_run: $dry_run, detected: [], would_remove: [], removed: [], failed: [] }
  } else {
    try {
      prune-cachyos-bloat-packages $manifest.bloat_packages --dry-run=$dry_run
    } catch { |err|
      print (echo-y $"Warning: Bloat package prune step failed: ($err.msg)")
      { dry_run: $dry_run, detected: [], would_remove: [], removed: [], failed: [] }
    }
  }

  let desktop_res = try {
    prune-cachyos-desktops $manifest --home $home --system-app-dir $system_app_dir --dry-run=$dry_run --skip-desktop-db=$skip_desktop_db
  } catch { |err|
    print (echo-y $"Warning: Desktop/webapp prune step failed: ($err.msg)")
    {
      dry_run: $dry_run
      webapps: []
      webapp_icons: []
      ghost_desktops: []
      autostart_files: []
      nodisplay_overrides: []
      mailto_cleaned: false
      mailto_removed_handlers: []
      desktop_db_refreshed: false
    }
  }

  let agent_res = if $skip_agents {
    { status: "skipped", dry_run: $dry_run, helper_path: "", mise_sh_cleaned: false, opn_launcher_deployed: false, cleanup_result: null, error: null }
  } else {
    try {
      prune-cachyos-omarchy-agents --home $home --backups-dir $backups_dir --dry-run=$dry_run
    } catch { |err|
      print (echo-y $"Warning: Omarchy agent cleanup step failed: ($err.msg)")
      { status: "error", dry_run: $dry_run, helper_path: "", mise_sh_cleaned: false, opn_launcher_deployed: false, cleanup_result: null, error: $err.msg }
    }
  }

  let total_changes = (
    ($bloat_res.detected | length)
    + ($desktop_res.webapps | length)
    + ($desktop_res.webapp_icons | length)
    + ($desktop_res.ghost_desktops | length)
    + ($desktop_res.autostart_files | length)
    + ($desktop_res.nodisplay_overrides | length)
    + (if $desktop_res.mailto_cleaned { 1 } else { 0 })
    + (if ($agent_res.mise_sh_cleaned? | default false) { 1 } else { 0 })
    + (if ($agent_res.opn_launcher_deployed? | default false) { 1 } else { 0 })
  )
  if $dry_run {
    print (echo-g $"[DRY-RUN] CachyOS prune summary: ($total_changes) item\(s\) flagged \(manifest=($manifest.manifest_source)\)")
  } else if $total_changes == 0 {
    print (echo-g $"✓ CachyOS post-upgrade prune clean \(0 mutations, manifest=($manifest.manifest_source)\)")
  } else {
    print (echo-g $"✓ CachyOS post-upgrade prune finished \(($total_changes) item\(s\), manifest=($manifest.manifest_source)\)")
  }

  {
    manifest_source: $manifest.manifest_source
    dry_run: $dry_run
    bloat_packages: $bloat_res
    webapps: $desktop_res.webapps
    webapp_icons: $desktop_res.webapp_icons
    ghost_desktops: $desktop_res.ghost_desktops
    autostart_files: $desktop_res.autostart_files
    nodisplay_overrides: $desktop_res.nodisplay_overrides
    mailto_cleaned: $desktop_res.mailto_cleaned
    omarchy_agents: $agent_res
    desktop_db_refreshed: $desktop_res.desktop_db_refreshed
  }
}

# Determine whether `sudo chwd -a -f` should run to sync CachyOS hardware profiles
# (e.g., migrating to `cachyos-drm-awaiter` or when explicitly requested via `--chwd-sync`).
export def cachyos-chwd-sync-needed [has_chwd: bool, has_drm_awaiter: bool, chwd_sync_flag: bool]: nothing -> bool {
  $has_chwd and ($chwd_sync_flag or (not $has_drm_awaiter))
}

# Determine whether CachyOS post-upgrade re-pruning should run after system/Omarchy updates.
export def cachyos-post-prune-needed [interrupted: bool, skip_prune: bool]: nothing -> bool {
  (not $interrupted) and (not $skip_prune)
}

def run-cachyos-workflow [skip_mirrors: bool, skip_cache_cleanup: bool, skip_aur: bool, dry_run: bool, chwd_sync: bool = false, skip_prune: bool = false]: nothing -> any {
  if not $skip_mirrors {
    let mirror_tool = if (which cachyos-rate-mirrors | is-not-empty) {
      "cachyos-rate-mirrors"
    } else if (which cachy-rate-mirrors | is-not-empty) {
      "cachy-rate-mirrors"
    } else {
      ""
    }
    if ($mirror_tool | is-not-empty) {
      run-with-dry-run $"sudo ($mirror_tool)" $dry_run
    }
  }

  if (which pacman | is-not-empty) {
    run-with-dry-run "sudo pacman -Sy --noconfirm archlinux-keyring cachyos-keyring" $dry_run
  }

  let has_omarchy = (which omarchy | is-not-empty)
  let diag = (if $has_omarchy {
    let omarchy_diag = (run-omarchy-update $dry_run)
    if (not ($omarchy_diag.interrupted? | default false)) and (not $skip_aur) and (which yay | is-empty) and (which paru | is-not-empty) {
      run-with-dry-run "paru -Sua --noconfirm" $dry_run
    }
    $omarchy_diag
  } else {
    run-with-dry-run "sudo pacman -Syu --noconfirm" $dry_run
    if not $skip_cache_cleanup {
      if (which paccache | is-not-empty) {
        run-with-dry-run "sudo paccache -rvk3" $dry_run
      }
    }
    if not $skip_aur {
      for helper in ["paru", "yay", "pamac"] {
        if (which $helper | is-not-empty) {
          run-with-dry-run $"($helper) -Syu --noconfirm" $dry_run
          break
        }
      }
    }
    if (which pacman | is-not-empty) {
      try {
        if $dry_run {
          print $"[DRY-RUN] Would execute: pacman -Rns --noconfirm \(pacman -Qtdq\) [orphans]"
        } else {
          let orphans = ^pacman -Qtdq | complete | get stdout | str trim
          if ($orphans | is-not-empty) {
            ^bash -c "sudo pacman -Rns --noconfirm (pacman -Qtdq)"
          }
        }
      } catch {}
    }
    null
  })

  if not ($diag.interrupted? | default false) {
    let has_chwd = (which chwd | is-not-empty)
    let has_drm_awaiter = if (which pacman | is-not-empty) {
      (^pacman -Q cachyos-drm-awaiter | complete | get exit_code) == 0
    } else {
      true
    }
    if (cachyos-chwd-sync-needed $has_chwd $has_drm_awaiter $chwd_sync) {
      run-with-dry-run "sudo chwd -a -f" $dry_run
    }
    if (cachyos-post-prune-needed ($diag.interrupted? | default false) $skip_prune) {
      print (echo-g "Running CachyOS post-upgrade prune check...")
      try {
        run-cachyos-post-upgrade-prune --dry-run=$dry_run | ignore
      } catch { |err|
        print (echo-y $"Warning: CachyOS post-upgrade prune encountered an issue: ($err.msg)")
      }
    }
  }

  $diag
}

def run-arch-workflow [skip_cache_cleanup: bool, skip_aur: bool, dry_run: bool] {
  run-with-dry-run "sudo pacman -Syu --noconfirm" $dry_run
  if not $skip_cache_cleanup {
    if (which paccache | is-not-empty) {
      run-with-dry-run "sudo paccache -rvk3" $dry_run
    }
  }
  if not $skip_aur {
    for helper in ["paru", "yay", "pamac"] {
      if (which $helper | is-not-empty) {
        run-with-dry-run $"($helper) -Syu --noconfirm" $dry_run
        break
      }
    }
  }
  if (which pacman | is-not-empty) {
    try {
      if $dry_run {
        print $"[DRY-RUN] Would execute: pacman -Rns --noconfirm \(pacman -Qtdq\) [orphans]"
      } else {
        let orphans = ^pacman -Qtdq | complete | get stdout | str trim
        if ($orphans | is-not-empty) {
          ^bash -c "sudo pacman -Rns --noconfirm (pacman -Qtdq)"
        }
      }
    } catch {}
  }
}

# CachyOS category runners (ponytail: simple dispatch, add per-category logic if needed)
export def run-cachyos-npm-pkgs [dry_run: bool]: nothing -> nothing {
  for cmd in ["apps-update gemini", "apps-update mermaid-ascii", "apps-update mermaid-filter", "apps-update mermaid-cli", "apps-update fast-cli", "apps-update tldr", "apps-update context-mode"] {
    if $dry_run { print $"[DRY-RUN] Would execute: ($cmd)" } else { try { nu -c $cmd | ignore } catch {|e| print (echo-y $"Warning ($cmd): ($e.msg)") } }
  }
  for pkg in ["subsync", "puppeteer", "@google/clasp", "pyright", "byterover-cli"] {
    if $dry_run { print $"[DRY-RUN] Would execute: npm update -g ($pkg)" } else { try { run-npm update -g $pkg | ignore } catch {|e| print (echo-y $"Warning npm ($pkg): ($e.msg)") } }
  }
}
export def run-cachyos-go-pkgs [dry_run: bool]: nothing -> nothing {
  for cmd in ["apps-update glow", "apps-update ttt", "apps-update cariddi", "apps-update gowall", "apps-update reader", "apps-update hakrawler", "apps-update draw"] {
    if $dry_run { print $"[DRY-RUN] Would execute: ($cmd)" } else { try { bash -c $cmd | ignore } catch {|e| print (echo-y $"Warning ($cmd): ($e.msg)") } }
  }
  for pkg in ["github.com/ChausseBenjamin/termpicker@latest", "github.com/ThomasHabets/cmdg/cmd/cmdg@latest", "github.com/ThomasHabets/cmdg/cmd/med@latest", "github.com/kurokirasama/cmdg-image-render/cmd/cmdg-image-render@latest"] {
    if $dry_run { print $"[DRY-RUN] Would execute: go install ($pkg)" } else { try { go install $pkg | ignore } catch {|e| print (echo-y $"Warning go ($pkg): ($e.msg)") } }
  }
}
export def run-cachyos-cargo-pkgs [dry_run: bool]: nothing -> nothing {
  for cmd in ["apps-update termframe", "apps-update oxicord", "apps-update ox", "apps-update lstr"] {
    if $dry_run { print $"[DRY-RUN] Would execute: ($cmd)" } else { try { bash -c $cmd | ignore } catch {|e| print (echo-y $"Warning ($cmd): ($e.msg)") } }
  }
  if (which cargo | is-not-empty) {
    if (which cargo-install-update | is-not-empty) {
      run-with-dry-run "cargo install-update -a" $dry_run
    }
    for pkg in ["toktop", "bat", "zoxide", "tokei", "bottom", "simple-http-server", "alass-cli", "cargo-update", "ht", "doxx", "xleak"] {
      if $dry_run { print $"[DRY-RUN] Would execute: cargo install ($pkg)" } else { try { cargo install $pkg | ignore } catch {|e| print (echo-y $"Warning cargo ($pkg): ($e.msg)") } }
    }
  }
}
export def run-cachyos-uv-tools [dry_run: bool]: nothing -> nothing {
  for cmd in ["apps-update linecast", "apps-update subliminal", "apps-update whisper", "apps-update nvitop", "apps-update notebooklm-mcp", "apps-update overleaf-mcp"] {
    if $dry_run { print $"[DRY-RUN] Would execute: ($cmd)" } else { try { bash -c $cmd | ignore } catch {|e| print (echo-y $"Warning ($cmd): ($e.msg)") } }
  }
  for tool in ["termdown", "tldr"] {
    if $dry_run { print $"[DRY-RUN] Would execute: uv tool upgrade ($tool) or pipx upgrade ($tool)" } else {
      if (which uv | is-not-empty) { try { uv tool upgrade $tool | ignore } catch {} } else if (which pipx | is-not-empty) { try { pipx upgrade $tool | ignore } catch {} }
    }
  }
}
export def run-cachyos-git-tools [dry_run: bool]: nothing -> nothing {
  for cmd in ["apps-update ddgr", "apps-update rclone", "apps-update matlab-lsp"] {
    if $dry_run { print $"[DRY-RUN] Would execute: ($cmd)" } else { try { bash -c $cmd | ignore } catch {|e| print (echo-y $"Warning ($cmd): ($e.msg)") } }
  }
}
export def run-cachyos-language-runtimes [dry_run: bool]: nothing -> nothing {
  if (which go | is-not-empty) { run-with-dry-run "go install golang.org/dl/go@latest" $dry_run }
  if (which uv | is-not-empty) { run-with-dry-run "uv self update" $dry_run }
  if (which npm | is-not-empty) { run-with-dry-run "npm update -g npm" $dry_run }
  if (which rustup | is-not-empty) { run-with-dry-run "rustup update" $dry_run }
}

def run-common-operations [dry_run: bool, cargo_aps: bool]: nothing -> nothing {
  if (which snap | is-not-empty) {
    run-with-dry-run "sudo snap refresh" $dry_run
  }
  if (which flatpak | is-not-empty) {
    run-with-dry-run "flatpak update -y" $dry_run
  }
  if (which fwupdmgr | is-not-empty) {
    run-with-dry-run "sudo fwupdmgr update -y || [ $? -eq 2 ]" $dry_run
  }
  if (which rustup | is-not-empty) {
    run-with-dry-run "rustup update" $dry_run
  }
  if (which stack | is-not-empty) {
    run-with-dry-run "stack upgrade" $dry_run
  }
  if $cargo_aps {
    if (which cargo-install-update | is-not-empty) {
      run-with-dry-run "cargo install-update -a" $dry_run
    }
  }
}

# Update and upgrade system packages, auto-detecting OS (Ubuntu/CachyOS/Arch) via sys host.
# Applies the proper workflow: Ubuntu uses nala/apt, CachyOS/Arch use pacman + cachy-rate-mirrors/paccache/AUR helpers.
# Common operations (snap, flatpak, fwupdmgr, rustup, stack, cargo) run on all OSes.
# CachyOS extended: --npm-pkgs, --go-pkgs, --cargo-pkgs, --uv-tools, --git-tools, --r-pkgs, --git-repos, --ollama-models, --fonts, --omarchy, --chwd-sync, --skip-prune, --all
# Flags: --old (Ubuntu apt), --cargo_aps (cargo update), --skip-mirrors/cache-cleanup/aur/prune, --dry-run, --chwd-sync, CachyOS category flags, --all
export def supgrade [--old(-o),--cargo_aps(-c),--skip-mirrors,--skip-cache-cleanup,--skip-aur,--skip-prune,--dry-run, --npm-pkgs, --go-pkgs, --cargo-pkgs, --uv-tools, --git-tools, --r-pkgs, --git-repos, --ollama-models, --fonts, --omarchy, --chwd-sync, --all] {
  let os = detect-os
  print (echo-g $"Detected OS: ($os)")

  mut workflow = get-os-workflow $os
  if $workflow.name == "unknown" {
    print (echo-r $"Unknown OS '($os)', falling back to ubuntu workflow")
    $workflow = get-os-workflow "ubuntu"
  }

  if $dry_run {
    print (echo-g "=== DRY RUN MODE ===")
    print (echo-g $"Would run ($workflow.name) workflow")
  }

  print (echo-g $"Using ($workflow.name) workflow...")

  let workflow_result = (match $workflow.name {
    "ubuntu" => { run-ubuntu-workflow $old $dry_run; null },
    "cachyos" => { run-cachyos-workflow $skip_mirrors $skip_cache_cleanup $skip_aur $dry_run $chwd_sync $skip_prune },
    "arch" => { run-arch-workflow $skip_cache_cleanup $skip_aur $dry_run; null },
    _ => { run-ubuntu-workflow $old $dry_run; null }
  })

  if (omarchy-halt-needed $workflow_result) { return }

  # CachyOS extended category operations (only on cachyos workflow)
  if $workflow.name == "cachyos" {
    if ($all or $npm_pkgs) { print (echo-g "Running npm packages update..."); run-cachyos-npm-pkgs $dry_run }
    if ($all or $go_pkgs) { print (echo-g "Running Go packages update..."); run-cachyos-go-pkgs $dry_run }
    if ($all or $cargo_pkgs) { print (echo-g "Running Cargo packages update..."); run-cachyos-cargo-pkgs $dry_run }
    if ($all or $uv_tools) { print (echo-g "Running UV tools update..."); run-cachyos-uv-tools $dry_run }
    if ($all or $git_tools) { print (echo-g "Running Git tools update..."); run-cachyos-git-tools $dry_run }
    if ($all or $r_pkgs) { print (echo-g "Running R packages update..."); try { if $dry_run { print "[DRY-RUN] Would execute: apps-update r-pkgs" } else { apps-update r-pkgs } } catch {|e| print (echo-y $"apps-update r-pkgs failed: ($e.msg)") } }
    if ($all or $git_repos) { print (echo-g "Running Git repos update..."); try { if $dry_run { print "[DRY-RUN] Would execute: apps-update git-repos" } else { apps-update git-repos } } catch {|e| print (echo-y $"apps-update git-repos failed: ($e.msg)") } }
    if ($all or $ollama_models) { print (echo-g "Running Ollama models update..."); try { if $dry_run { print "[DRY-RUN] Would execute: apps-update ollama-models" } else { apps-update ollama-models } } catch {|e| print (echo-y $"apps-update ollama-models failed: ($e.msg)") } }
    if ($all or $fonts) { print (echo-g "Running fonts update..."); try { if $dry_run { print "[DRY-RUN] Would execute: apps-update fonts-nerd" } else { apps-update fonts-nerd } } catch {|e| print (echo-y $"apps-update fonts-nerd failed: ($e.msg)") } }
    let omarchy_plan = omarchy-step-plan (which omarchy | is-not-empty) $all $omarchy
    if $omarchy_plan.extended_omarchy {
      print (echo-g "Installing Omarchy (fallback installer)...")
      let omarchy_result = (if $dry_run {
        print "[DRY-RUN] Would execute: apps-update omarchy"
        null
      } else {
        try { apps-update omarchy } catch {|e| print (echo-y $"apps-update omarchy failed: ($e.msg)"); null }
      })
      if (omarchy-halt-needed $omarchy_result) { return }
      if (cachyos-post-prune-needed ($omarchy_result.interrupted? | default false) $skip_prune) {
        print (echo-g "Running CachyOS post-upgrade prune check...")
        try {
          run-cachyos-post-upgrade-prune --dry-run=$dry_run | ignore
        } catch { |err|
          print (echo-y $"Warning: CachyOS post-upgrade prune encountered an issue: ($err.msg)")
        }
      }
    }
    if $all { print (echo-g "Running language runtimes update..."); run-cachyos-language-runtimes $dry_run }
  } else {
    if ($all or $npm_pkgs or $go_pkgs or $cargo_pkgs or $uv_tools or $git_tools or $r_pkgs or $git_repos or $ollama_models or $fonts or $omarchy or $chwd_sync or $skip_prune) {
      print (echo-y "Warning: CachyOS-specific flags ignored on non-CachyOS workflow")
    }
  }

  run-common-operations $dry_run $cargo_aps

  if not $dry_run {
    # Post-upgrade health checks (Quickshell compatibility and reboot recommendations)
    let qs = (check-quickshell-compat)
    if $qs.installed and (not $qs.compatible) {
      remediate-quickshell-compat | ignore
    }
    let reboot = (check-reboot-needed)
    if $reboot.needed {
      print (echo-y $"Reboot recommendation: ($reboot.reasons | str join '; '). Please consider rebooting your system.")
    }
    print (echo-g "=== Upgrade Complete ===")
    print (echo-g $"OS: ($os) via ($workflow.name) workflow")
  } else {
    print (echo-g "=== Dry Run Complete ===")
  }
}

#update off-package manager apps
export def apps-update [
  --dry-run # Preview updates without executing
] {
  if $dry_run {
    print (echo-g "[DRY-RUN] Would run full suite of apps-update subcommands:")
    for cmd in ["sejda" "ttyplot" "pandoc" "taskerpermissions" "mpris" "monocraft" "yandex" "earth" "vivaldi" "chrome" "rtk" "datetime" "sober-update"] {
      print $"  - apps-update ($cmd)"
    }
    return
  }
  try {
    apps-update sejda
  } catch {
    print (echo-r "Something went wrong with sejda instalation!")
  }
  try {
    apps-update ttyplot
  } catch {
    print (echo-r "Something went wrong with ttyplot instalation!")
  }
  try {
    apps-update pandoc
  } catch {
    print (echo-r "Something went wrong with pandoc instalation!")
  }
  try {
    apps-update taskerpermissions
  } catch {
    print (echo-r "Something went wrong with taskerpermissions instalation!")
  }
  try {
    apps-update mpris
  } catch {
    print (echo-r "Something went wrong with mpris instalation!")
  }
  try {
    apps-update monocraft
  } catch {
    print (echo-r "Something went wrong with monocraft instalation!")
  }
  try {
    apps-update yandex
  } catch {
    print (echo-r "Something went wrong with yandex instalation!")
  }
  try {
    apps-update earth
  } catch {
    print (echo-r "Something went wrong with earth instalation!")
  }
  try {
    apps-update vivaldi
  } catch {
    print (echo-r "Something went wrong with vivaldi instalation!")
  }
  try {
   apps-update chrome
  } catch {
   print (echo-r "Something went wrong with chrome instalation!")
  }
  try {
    apps-update rtk
  } catch {
    print (echo-r "RTK update failed!")
  }
  try {
    apps-update datetime
  } catch {
    print (echo-r "Datetime update failed!")
  }
  try {
    sober-update
  } catch {
    print (echo-r "Something went wrong with Sober (Roblox) update!")
  }
  # try {
  #   apps-update nmap
  # } catch {
  #   print (echo-r "Something went wrong with nmap instalation!")
  # }
  # try {
  #   apps-update join
  # } catch {
  #   print (echo-r "Something went wrong with taskerpermissions instalation!")
  # }
}

#get latest release info in github repo
export def get-github-latest [
  owner:string
  repo:string
  --file_type(-f):string = "deb"
  --pattern(-p):string
] {
  let git_token = get-api-key "github.api_key"

  let assets_url = {
      scheme: "https",
      host: "api.github.com",
      path: $"/repos/($owner)/($repo)/releases/latest",
    } 
    | url join
    | http get $in -H ["Authorization", $"Bearer ($git_token)"] -H ['Accept', 'application/vnd.github+json']
    | select assets_url tag_name

  let info = http get $assets_url.assets_url -H ["Authorization", $"Bearer ($git_token)"] -H ['Accept', 'application/vnd.github+json']
    | select name browser_download_url
    | upsert version $assets_url.tag_name
    | if ($pattern | is-not-empty) {
    	find -n $pattern
    } else {
    	find -n $file_type 
    }

  if ($info | length) > 0 {
    $info | if ($repo =~ "Monocraft") {
        where name == ($repo + ".ttc") | get 0
    } else {
        get 0
    }
  } else {
    []
  }
}

# Normalize a version string to a three-part semver-compatible string.
# Example: "3.10" -> "3.10.0", "3.10-1" -> "3.10.0"
export def normalize-version [v: string] {
  let clean = ($v | split row "-" | get 0 | ansi strip | str trim)
  let parts = ($clean | split row ".")
  if ($parts | length) == 1 {
    $"($parts.0).0.0"
  } else if ($parts | length) == 2 {
    $"($parts.0).($parts.1).0"
  } else {
    $clean
  }
}

# Compare two normalized semver strings to see if v1 >= v2.
# Since v0.115.1 semver comparisons parse as bool, direct comparison replaces
# the old sort-based workaround.
export def semver-ge [v1: string, v2: string] {
  if $v1 == $v2 { return true }
  try {
    ($v1 | into semver) >= ($v2 | into semver)
  } catch {
    return ($v1 == $v2)
  }
}

# Check if the installed system version is greater than or equal to the latest version.
export def is-system-up-to-date [sys_ver: string, new_ver: string] {
  if ($sys_ver | is-empty) { return false }
  let norm_sys = (normalize-version $sys_ver)
  let norm_new = (normalize-version $new_ver)
  return (semver-ge $norm_sys $norm_new)
}

# Retrieve the installed package/binary version for a given application.
export def get-system-app-version [app: string] {
  let os = (detect-os)
  if ($os == "cachyos") or ($os == "arch") {
    # Check pacman query first on Arch/CachyOS
    let pacman_res = (try { do { ^pacman -Q $app } | complete } catch { { exit_code: 1, stdout: "", stderr: "" } })
    if $pacman_res.exit_code == 0 and ($pacman_res.stdout | is-not-empty) {
      let parts = ($pacman_res.stdout | ansi strip | str trim | split row " ")
      if ($parts | length) >= 2 {
        return ($parts | get 1)
      }
    }
  } else {
    # On Debian/Ubuntu safely check dpkg-query if available
    if (which dpkg-query | is-not-empty) {
      let dpkg_res = (try { do { ^dpkg-query -W -f='${Version}' $app } | complete } catch { { exit_code: 1, stdout: "", stderr: "" } })
      if $dpkg_res.exit_code == 0 and ($dpkg_res.stdout | is-not-empty) {
        return ($dpkg_res.stdout | ansi strip | str trim)
      }
    }
  }
  
  if (which $app | is-not-empty) {
    let ver_res = (try { do { ^$app --version } | complete } catch { try { do { nu -c $"($app) --version" } | complete } catch { { exit_code: 1, stdout: "", stderr: "" } } })
    if $ver_res.exit_code == 0 and ($ver_res.stdout | is-not-empty) {
      let line = ($ver_res.stdout | lines | get 0? | default "" | ansi strip | str trim)
      let match = ($line | parse -r '(?P<ver>\d+(\.\d+)+)')
      if ($match | is-not-empty) {
        return ($match.0.ver)
      }
    }
  }
  
  return ""
}


#update github app release
# if file doesnt have an extension, use the pattern flag
export def github-app-update [
  owner:string
  repo:string
  --file_type(-f):string = "deb"
  --down_dir(-d):string
  --pattern(-p):string
  --alternative_name(-a):string
  --version_from_json(-j)
] {
  let down_dir = if ($down_dir | is-empty) {$env.MY_ENV_VARS.debs} else {$down_dir}
  cd $down_dir

  let info = get-github-latest $owner $repo -f $file_type -p $pattern

  if ($info | is-empty) {return}

  let url = $info | get browser_download_url | ansi strip

  let app = if ($alternative_name | is-empty) {
      $repo
    } else {
      $alternative_name
    }

  let app_file = if $version_from_json {
     [$down_dir $"($app).json"] | path join
    } else {
      ""
    }

  let find_ = $info | get name | find _ | is-empty

  let new_version = if $version_from_json {
      $info | get version
    } else {
      $info 
      | get name
      | path parse
      | get stem
      | split row (if not $find_ {"_"} else {"-"}) 
      | get 1
    }
  
  let exists = (ls | find $app | if ($pattern | is-not-empty) {find -n $pattern} else {find $file_type} | length) > 0

  if $exists {
    let current_version = if $version_from_json {
        open --raw $app_file 
        | from json
        | get version
      } else {
        if ($pattern | is-not-empty) {
        	ls | find -n $pattern
        } else {
        	ls ($"*.($file_type)" | into glob)
        }
        | find -n $app
        | get 0 
        | get name
        | path parse
        | get stem
        | split row (if not $find_ {"_"} else {"-"}) 
        | get 1
      }

    if $current_version == $new_version {
      if $file_type == "deb" {
        let sys_ver = (get-system-app-version $app)
        if (is-system-up-to-date $sys_ver $new_version) {
          print (echo-g $"($repo) is already in its latest version!")
          return
        } else {
          let deb_file_list = (
            if ($pattern | is-not-empty) {
              ls | find -n $pattern
            } else {
              ls ($"*.($file_type)" | into glob)
            }
            | find -n $app
          )
          if ($deb_file_list | is-not-empty) {
            let deb_name = ($deb_file_list.0.name | ansi strip)
            let sys_desc = (if ($sys_ver | is-empty) { "uninstalled" } else { $sys_ver })
            print (echo-g $"($repo) version ($new_version) is already downloaded locally in ($down_dir), but system version is '($sys_desc)'.")
            let install = input (echo-g "Would you like to install it now? (y/n): ")
            if $install == "y" {
              sudo gdebi -n $deb_name
            }
            return
          }
        }
      } else {
        print (echo-g $"($repo) is already in its latest version!")
        return
      }
    }
  }

  # check if the new version is already downloaded locally (regardless of $exists)
  let new_version_file = (
    if ($pattern | is-not-empty) {
      ls | find -n $pattern
    } else {
      ls ($"*.($file_type)" | into glob)
    }
    | find -n $app
    | where {|f|
      let v = $f.name
        | path parse
        | get stem
        | split row (if not $find_ {"_"} else {"-"})
        | get 1
      $v == $new_version
    }
  )
  if ($new_version_file | is-not-empty) {
    print (echo-g $"($repo) version ($new_version) already downloaded locally, skipping download.")
    if $file_type == "deb" {
      let install = input (echo-g "Would you like to install it now? (y/n): ")
      if $install == "y" {
        sudo gdebi -n ($new_version_file.0.name | ansi strip)
      }
    } else {
      print (echo-g "file already downloaded...")
    }
    return
  }

  if $exists {
    print (echo-g $"\nupdating ($repo)...")
    if ($pattern | is-not-empty) {
      rm $app | ignore
    } else {
      rm ($"*.($file_type)" | into glob) | ignore
    }
    aria2c --download-result=hide $url
    
    if $version_from_json {
      open --raw $app_file
      | from json 
      | upsert version $new_version 
      | save -f $app_file
    }

    if $file_type != "deb" {
      print (echo-g "file downloaded...")
      return
    }

    if ($pattern | is-empty) {
      let install = input (echo-g "Would you like to install it now? (y/n): ")
      if $install == "y" {
        sudo gdebi -n ($info.name | ansi strip)
      }
      return
    }

    let install = input (echo-g "Would you like to install it now? (y/n): ")
    if $install == "y" {
      sudo gdebi -n ($info.name | ansi strip)
    }
    return
  } 

  print (echo-g $"\ndownloading ($repo)...")
  aria2c --download-result=hide $url

  if $file_type == "deb" {
    let install = input (echo-g "Would you like to install it now? (y/n): ")
    if $install == "y" {
      sudo gdebi -n ($info.name | ansi strip)
    }
  }
}



#update pandoc
@category sudo
export def "apps-update pandoc" [
  --dry-run # Preview update without executing
] {
  if (is-arch-family) {
    if $dry_run {
      print (echo-g "[DRY-RUN] Would run: paru -S --needed --noconfirm pandoc-cli")
      return
    }
    print (echo-g "Updating pandoc on Arch/CachyOS via paru/pacman...")
    if (which paru | is-not-empty) {
      ^paru -S --needed --noconfirm pandoc-cli
    } else {
      ^sudo pacman -S --needed --noconfirm pandoc-cli
    }
  } else {
    if $dry_run {
      print (echo-g "[DRY-RUN] Would run: github-app-update jgm pandoc")
      return
    }
    github-app-update jgm pandoc
  }
}

#update pandoc cross-ref
@category sudo
export def "apps-update pandoc-cross-ref" [
  --dry-run # Preview update without executing
] {
  if (is-arch-family) {
    if $dry_run {
      print (echo-g "[DRY-RUN] Would run: paru -S --needed --noconfirm pandoc-crossref")
      return
    }
    print (echo-g "Updating pandoc-crossref on Arch/CachyOS via paru/pacman...")
    if (which paru | is-not-empty) {
      ^paru -S --needed --noconfirm pandoc-crossref
    } else {
      ^sudo pacman -S --needed --noconfirm pandoc-crossref
    }
  } else {
    if $dry_run {
      print (echo-g "[DRY-RUN] Would compile pandoc-crossref via stack install")
      return
    }
    cd ~/software/pandoc-crossref
    try {
      git pull
      stack install
    } catch {
      cd ~/software
      rm -rf pandoc-crossref
      git clone https://github.com/lierdakil/pandoc-crossref.git
      cd pandoc-crossref
      stack install
    }
  }
}

#update tasker helper deb
export def "apps-update taskerpermissions" [
  --dry-run # Preview update without executing
] {
  if (is-arch-family) {
    if $dry_run {
      print (echo-g "[DRY-RUN] Tasker-Permissions deb is only applicable to Ubuntu/Debian; skipping on Arch/CachyOS.")
      return
    }
    print (echo-y "Tasker-Permissions deb is only applicable to Ubuntu/Debian; skipping on Arch/CachyOS.")
    return
  }
  if $dry_run {
    print (echo-g "[DRY-RUN] Would run: github-app-update joaomgcd Tasker-Permissions -a taskerpermissions")
    return
  }
  github-app-update joaomgcd Tasker-Permissions -a taskerpermissions
}

#update mpris (for mpv)
export def "apps-update mpris" [] {
  github-app-update hoyon mpv-mpris -f so -d ([$env.MY_ENV_VARS.linux_backup "scripts"] | path join) -a mpris -j
}
  
#update monocraft font
export def "apps-update monocraft" [
  --to-patch(-p) = true     #to patch Monocraft.otf, else to use patched ttf
  --type(-t):string = "ttc"  #"otf" if -p, else "ttf"
] {
  let current_version = open --raw ([$env.MY_ENV_VARS.linux_backup Monocraft.json] | path join) 
    | from json 
    | get version
  
  
  github-app-update IdreesInc Monocraft -f $type -d $env.MY_ENV_VARS.linux_backup -j
  
  let new_version = open ([$env.MY_ENV_VARS.linux_backup Monocraft.json] | path join) | get version

  if $current_version == $new_version {
    return
  }

  if $to_patch {
    print (echo-g "New version of Monocraft downloaded, now patching nerd fonts...")
    patch-font
  } else {
    let font = [$env.MY_ENV_VARS.linux_backup (ls ($"($env.MY_ENV_VARS.linux_backup)/*.($type)" | into glob) | sort-by modified | last | get name | ansi strip)] | path join
    print (echo-g $"New version of Monocraft downloaded, now installing ($font | path parse | get stem)...")
    install-font $font
  }
}

#update chrome
@category sudo
export def "apps-update chrome" [] {
  if (is-arch-family) {
    print (echo-g "Updating google-chrome on Arch/CachyOS via paru...")
    if (which paru | is-not-empty) {
      ^paru -S --needed --noconfirm google-chrome
    } else {
      print (echo-y "Please install google-chrome via paru on Arch/CachyOS")
    }
    return
  }

  cd $env.MY_ENV_VARS.debs

  if (ls *.deb | find chrome | length) > 0 {
    print (echo-g "chrome deb already downloaded locally, skipping download.")
    return
  }
  
  print (echo-g "\ndownloading chrome...")
  aria2c --download-result=hide https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb
}

#update google earth
@category sudo
export def "apps-update earth" [] {
  if (is-arch-family) {
    print (echo-g "Updating google-earth-pro on Arch/CachyOS via paru...")
    if (which paru | is-not-empty) {
      ^paru -S --needed --noconfirm google-earth-pro
    } else {
      print (echo-y "Please install google-earth-pro via paru on Arch/CachyOS")
    }
    return
  }

  cd $env.MY_ENV_VARS.debs

  let new_version = try {
    http get "https://support.google.com/earth/answer/40901#zippy=%2Cearth-version" 
    | lines 
    | find -n version 
    | first
  } catch { "" }
  

  let current_version = open ([$env.MY_ENV_VARS.debs earth.json] | path join) | get version

  if $current_version == $new_version {
    print (echo-g "earth is already in its latest version!")
    return
  }
  
  if (ls *.deb | find earth | length) > 0 {
    print (echo-g "google earth deb already downloaded locally, skipping download.")
    sudo gdebi -n (ls *.deb | find earth | get 0 | get name | ansi strip)
    return
  }
  
  print (echo-g "\ndownloading google earth...")
  aria2c --download-result=hide https://dl.google.com/dl/earth/client/current/google-earth-pro-stable_current_amd64.deb

  sudo gdebi -n google-earth-pro-stable_current_amd64.deb
}

#update yandex disk
@category sudo
export def "apps-update yandex" [] {
  if (is-arch-family) {
    print (echo-g "Updating yandex-disk on Arch/CachyOS via paru...")
    if (which paru | is-not-empty) {
      ^paru -S --needed --noconfirm yandex-disk
    } else {
      print (echo-y "Please install yandex-disk via paru on Arch/CachyOS")
    }
    return
  }

  cd $env.MY_ENV_VARS.debs

  let file = [$env.MY_ENV_VARS.debs yandex.json] | path join
  
  let new_date = http get http://repo.yandex.ru/yandex-disk/?instant=1 
    | lines 
    | find amd64 
    | get 0 
    | split row </a> 
    | last 
    | str trim 
    | split row " " 
    | first 2 
    | str join " " 
    | into datetime
  

  let old_date = open $file | get date | into datetime

  if $old_date >= $new_date {
    print (echo-g "yandex is already in its latest version!")
    return
  }

  if (ls *.deb | find yandex | length) > 0 {
    print (echo-g "yandex deb already downloaded locally, skipping download.")
    sudo gdebi -n yandex-disk_latest_amd64.deb
    open $file
    | upsert date (date now | format date)
    | collect
    | save -f $file
    return
  }
  
  if (ls *.rpm | find yandex | length) > 0 {
    ls *.rpm | find yandex | rm-pipe | ignore
  }

  print (echo-g "\ndownloading yandex...")
  aria2c --download-result=hide http://repo.yandex.ru/yandex-disk/yandex-disk_latest_amd64.deb
  aria2c --download-result=hide https://repo.yandex.ru/yandex-disk/yandex-disk-latest.x86_64.rpm

  sudo gdebi -n yandex-disk_latest_amd64.deb 

  open $file
  | upsert date (date now | format date)
  | collect
  | save -f $file
}

#update sejda deb
@category sudo
export def "apps-update sejda" [
  --dry-run # Preview update without executing
] {
  if (is-arch-family) {
    if $dry_run {
      print (echo-g "[DRY-RUN] Would run: paru -S --needed --noconfirm sejda-desktop")
      return
    }
    print (echo-g "Updating sejda on Arch/CachyOS via paru...")
    if (which paru | is-not-empty) {
      ^paru -S --needed --noconfirm sejda-desktop
    } else {
      print (echo-y "paru not found, please install sejda-desktop manually")
    }
    return
  }

  if $dry_run {
    print (echo-g "[DRY-RUN] Would fetch and install latest sejda deb")
    return
  }

  cd $env.MY_ENV_VARS.debs

  let new_file = http get https://www.sejda.com/es/desktop 
    | lines 
    | find -n linux 
    | find -n deb 
    | find -n sejda
    | str trim 
    | str replace -a "\'" "" 
    | split row ': ' 
    | str replace "," ""
    | get 1
  

  let new_version = $new_file | split row _ | get 1

  let url = $"https://downloads.sejda-cdn.com/($new_file)"

  let sedja = (ls *.deb | find sejda | length) > 0

  if $sedja {
    let current_version = ls *.deb 
      | find -i "sejda" 
      | get 0 
      | get name 
      | split row _ 
      | get 1
    

    if $current_version == $new_version {
      print (echo-g "sedja is already in its latest version!")
      return
    }
    
    # check if the new version is already downloaded
    let existing_new = ls *.deb
      | find -i "sejda"
      | where {|f| ($f.name | split row _ | get 1) == $new_version }
    if ($existing_new | is-not-empty) {
      print (echo-g $"sejda version ($new_version) already downloaded locally, skipping download.")
      sudo gdebi -n ($existing_new.0.name | ansi strip)
      return
    }

    print (echo-g "\nupdating sedja...")
    rm sejda*.deb | ignore
    aria2c --download-result=hide $url
    sudo gdebi -n $new_file
  } else {
    # check if the new version is already downloaded (fresh install)
    let existing_new = ls *.deb
      | find -i "sejda"
      | where {|f| ($f.name | split row _ | get 1) == $new_version }
    if ($existing_new | is-not-empty) {
      print (echo-g $"sejda version ($new_version) already downloaded locally, skipping download.")
      sudo gdebi -n ($existing_new.0.name | ansi strip)
      return
    }

    print (echo-g "\ndownloading sedja...")
    aria2c --download-result=hide $url
    sudo gdebi -n $new_file
  }
}

#update ttyplot
@category sudo
export def "apps-update ttyplot" [
  --dry-run # Preview update without executing
] {
  if (is-arch-family) {
    if $dry_run {
      print (echo-g "[DRY-RUN] Would run: paru -S --needed --noconfirm ttyplot")
      return
    }
    print (echo-g "Updating ttyplot on Arch/CachyOS via paru...")
    if (which paru | is-not-empty) {
      ^paru -S --needed --noconfirm ttyplot
    } else if (which pacman | is-not-empty) {
      ^sudo pacman -S --needed --noconfirm ttyplot
    } else {
      print (echo-y "paru/pacman not found, please install ttyplot manually")
    }
    return
  }

  if $dry_run {
    print (echo-g "[DRY-RUN] Would scrape and install latest ttyplot deb")
    return
  }

  cd $env.MY_ENV_VARS.debs

  let existing_files = ls | find -n tty | get name
  let current_version = if ($existing_files | is-empty) {
    ""
  } else {
    $existing_files | get 0 | split row _ | get 1
  }

  let scraped = try {
    let result = http get https://packages.debian.org/sid/amd64/ttyplot/download
      | lines
      | find ".deb"
      | find http
      | find ttyplot
      | first
      | split row "href=\""
      | last
      | split row "\">"
      | find ttyplot
      | first
      | ansi strip
    { ok: true, url: $result }
  } catch { |e|
    { ok: false, error: $"Failed to fetch ttyplot download URL: ($e.msg)" }
  }

  if not $scraped.ok {
    print (echo-r $scraped.error)
    return
  }

  let url = $scraped.url

  let filename = $url | split row / | last

  let new_version = $filename | split row _ | get 1

  if $current_version == $new_version {
    print (echo-g "ttyplot is already in the latest version!")
    return
  }

  # check if the new version is already downloaded
  let existing_new = ls | find -n tty | where {|f| ($f.name | split row _ | get 1) == $new_version }
  if ($existing_new | is-not-empty) {
    print (echo-g $"ttyplot version ($new_version) already downloaded locally, skipping download.")
    sudo gdebi -n ($existing_new.0.name | ansi strip)
    return
  }

  print (echo-g $"\nupdating ttyplot...")

  let old_debs = glob $"($env.MY_ENV_VARS.debs)/*ttyplot*.deb"
  if not ($old_debs | is-empty) {
    $old_debs | each {|f| rm $f}
  }
  aria2c --download-result=hide $url

  sudo gdebi -n $filename
}

#update vivaldi
@category sudo
export def "apps-update vivaldi" [] {
  if (is-arch-family) {
    print (echo-g "Updating vivaldi on Arch/CachyOS via paru/pacman...")
    if (which paru | is-not-empty) {
      ^paru -S --needed --noconfirm vivaldi vivaldi-ffmpeg-codecs
    } else {
      ^sudo pacman -S --needed --noconfirm vivaldi vivaldi-ffmpeg-codecs
    }
    return
  }

  cd $env.MY_ENV_VARS.debs
  
  let release_url = try {
    http get "https://vivaldi.com/download/"
    | lines 
    | find -n deb 
    | find -n amd64 
    | first
  } catch { "" }
  

  if ($release_url | is-empty) {
    return-error "no releases found!"
  }

  let last_version = $release_url 
    | split row _ 
    | get 1
  

  if (ls | find vivaldi | length) == 0 {
    aria2c --download-result=hide $release_url
    return 
  } 

  let current_version = ls 
    | where name like vivaldi 
    | get 0 
    | get name 
    | split row _ 
    | get 1
  

  if $current_version == $last_version {
    print (echo-g "vivaldi is already in its latest version!")
    return
  }
  
  # check if the new version is already downloaded
  let existing_new = ls | where name like vivaldi | where {|f| ($f.name | split row _ | get 1) == $last_version }
  if ($existing_new | is-not-empty) {
    print (echo-g $"vivaldi version ($last_version) already downloaded locally, skipping download.")
    return
  }
  
  ls | find vivaldi | find deb | rm-pipe | ignore

  print (echo-g "\ndownloading vivaldi...")
  aria2c --download-result=hide $release_url
}

#update cmdg
export def "apps-update cmdg" [
  --official # Clone the official repository
  --mine # Clone the personal fork
] {
  if ($official and $mine) or (not $official and not $mine) {
    error make {msg: "Error: You must specify either --official or --mine."}
  }

  let base_dir = ($env.APPS_UPDATE_SOFTWARE_DIR? | default "~/software" | path expand)
  let target_dir = ($base_dir | path join "cmdg")
  let repo_url = if $mine { "https://github.com/kurokirasama/cmdg" } else { "https://github.com/ThomasHabets/cmdg.git" }
  let target_sub = if $mine { "kurokirasama/cmdg" } else { "ThomasHabets/cmdg" }

  # 1. Install or Update cmdg
  if ($target_dir | path exists) {
    let current_url = (do {
      cd $target_dir
      git remote get-url origin
    } | complete | get stdout | str trim)

    if ($current_url | str contains $target_sub) {
      cd $target_dir
      git pull
    } else {
      print (echo-g $"Repository mismatch in ($target_dir). Deleting and re-cloning...")
      rm -rf $target_dir
      cd $base_dir
      git clone $repo_url
    }
  } else {
    print (echo-g "cmdg not found, cloning and installing...")
    cd $base_dir
    git clone $repo_url
  }

  cd $target_dir
  go install ./cmd/cmdg
  print (echo-g "cmdg updated.")

  # 2. Install or Update cmdg-image-render
  print (echo-g "Updating cmdg-image-render via direct go install...")
  go install github.com/kurokirasama/cmdg-image-render/cmd/cmdg-image-render@latest
  print (echo-g "cmdg-image-render updated.")
}


#upgrade pip3 packages
export def pip3-upgrade [] {
  pip3 list --outdated --format=freeze 
  | lines 
  | split column "==" 
  | each {|pkg| 
      print (echo-g $"upgrading ($pkg.column1)...")
      pip3 install --upgrade $pkg.column1
    }
}

#install font
export def install-font [file: string] {
  let font_path = ($file | path expand)
  if not ($font_path | path exists) {
    print (echo-r $"Font file not found: ($font_path)")
    return
  }
  print (echo-g $"Installing font ($font_path)...")
  try {
    mkdir ("~/.local/share/fonts" | path expand)
    cp -f $font_path ("~/.local/share/fonts/" | path expand)
  } catch {}
  try {
    sudo mkdir -p /usr/local/share/fonts
    sudo cp -f $font_path /usr/local/share/fonts/
  } catch {}
  fc-cache -fv
  try { sudo fc-cache -fv } catch {}
  print (echo-g "✓ Font installed and font cache updated successfully.")
}

#update maestral
export def "apps-update maestral" [] {
  pipx upgrade maestral
}

#update whisper
export def "apps-update whisper" [] {
  if (sys host | get os_version) == "20.04" {
    pip install --upgrade --no-deps --force-reinstall git+https://github.com/openai/whisper.git
  } else {
    pipx install git+https://github.com/openai/whisper.git --force
  }
}

#update yewtube
export def "apps-update yewtube" [] {
    pipx upgrade yewtube
}

#update yt-dlp (youtube-dl fork)
@category sudo
export def "apps-update yt-dlp" [] {
  if (is-arch-family) {
    let helper = if (which paru | is-not-empty) { "paru" } else { "pacman" }
    let flags = ("-S --needed --noconfirm" | split row " ")
    print (echo-g $"Updating yt-dlp on Arch/CachyOS via ($helper)...")
    try {
      if $helper == "paru" {
        ^paru ...$flags yt-dlp
      } else {
        ^sudo pacman ...$flags yt-dlp
      }
    } catch {|e|
      return-error $"yt-dlp update failed: ($e.msg)"
    }
    # The CachyOS installer exposes ~/.local/bin/yt-dlp for mpv's ytdl_hook;
    # repair the symlink if it went missing (user-level, no sudo). Prefer the
    # system binary, excluding the user's own ~/.local/bin entry.
    let link = ($env.HOME | path join ".local" "bin" "yt-dlp")
    let local_bin = ($env.HOME | path join ".local" "bin")
    let candidates = (which yt-dlp | where {|c| ($c.path | path dirname) != $local_bin })
    let system_bin = if ($candidates | is-empty) { "" } else { $candidates | get 0.path }
    if not ($link | path exists) and ($system_bin | is-not-empty) {
      mkdir ($link | path dirname)
      ^ln -sf $system_bin $link
    }
  } else {
    pipx upgrade yt-dlp
  }
}

# PATH for building nchat: prepend the modern Go toolchain when present,
# deduplicating existing occurrences and preserving list vs string type.
def nchat-build-path [
  current_path?: any
  --go-bin: string = "/usr/local/go/bin"
] {
  let path = if ($current_path == null) { $env.PATH } else { $current_path }
  if not ($go_bin | path exists) {
    return $path
  }
  if ($path | describe) == "string" {
    let entries = ($path | split row ":" | where {|p| ($p | is-not-empty) and ($p != $go_bin) })
    [$go_bin] | append $entries | str join ":"
  } else {
    let entries = ($path | where {|p| $p != $go_bin })
    [$go_bin] | append $entries
  }
}

# Cheap detection of root-owned artifacts left by old `sudo make.sh install` runs.
def nchat-root-owned-build-files [build_dir: string] {
  if not ($build_dir | path exists) {
    return []
  }
  let res = do { ^find $build_dir -user root -print -quit } | complete
  if $res.exit_code != 0 {
    return []
  }
  let hit = ($res.stdout | str trim)
  if ($hit | is-empty) { [] } else { [$hit] }
}

# Install from an already-configured CMake build tree without reconfiguring as root,
# then restore user ownership on install_manifest.txt written by cmake_install.cmake.
def nchat-install-build [build_dir: string] {
  let install_res = do { ^sudo cmake --install $build_dir } | complete
  if $install_res.exit_code != 0 {
    let detail = ($install_res.stderr | str trim)
    let fallback = ($install_res.stdout | str trim)
    let msg = if ($detail | is-not-empty) { $detail } else { $fallback }
    return-error $"Failed to install nchat: ($msg)"
  }
  let manifest = ($build_dir | path join "install_manifest.txt")
  if ($manifest | path exists) {
    let uid = (^id -u | str trim)
    let gid = (^id -g | str trim)
    let own_res = do { ^sudo chown $"($uid):($gid)" $manifest } | complete
    if $own_res.exit_code != 0 {
      return-error $"Failed to restore ownership of ($manifest): ($own_res.stderr | str trim)"
    }
  }
}

# Resolve the AUR helper's src cache directory for a package (empty for pacman/unknown).
export def nchat-aur-cache-src-dir [
  helper: string
  pkg: string
  --cache-root: string = ""
]: nothing -> string {
  let root = if ($cache_root | is-not-empty) {
    $cache_root | path expand
  } else if (($env.XDG_CACHE_HOME? | default "") | is-not-empty) {
    $env.XDG_CACHE_HOME | path expand
  } else {
    "~/.cache" | path expand
  }
  match $helper {
    "paru" => ($root | path join "paru" "clone" $pkg "src")
    "yay" => ($root | path join "yay" $pkg "src")
    _ => ""
  }
}

# Recursively restore user write permissions on an AUR src dir so makepkg can clean
# read-only 0555 Go toolchain/module caches created by GOTOOLCHAIN=auto.
export def nchat-unlock-aur-cache [src_dir: string]: nothing -> bool {
  if ($src_dir | is-empty) or (not ($src_dir | path exists)) {
    return false
  }
  let res = do { ^chmod -R u+w $src_dir } | complete
  if $res.exit_code == 0 {
    true
  } else {
    print (echo-y $"Warning: failed to unlock AUR cache at ($src_dir): ($res.stderr | str trim)")
    false
  }
}

# Strip stale /usr/local/go/bin from PATH on Arch/CachyOS when system /usr/bin/go exists,
# preserving list vs string PATH type.
export def nchat-arch-build-path [
  current_path?: any
  --local-go-bin: string = "/usr/local/go/bin"
  --system-go: string = "/usr/bin/go"
] {
  let path = if ($current_path == null) { $env.PATH } else { $current_path }
  if not ($system_go | path exists) {
    return $path
  }
  let target = ($local_go_bin | str trim --right --char "/")
  if ($path | describe) == "string" {
    $path | split row ":" | where {|p| ($p | is-not-empty) and (($p | str trim --right --char "/") != $target) } | str join ":"
  } else {
    $path | where {|p| ($p | str trim --right --char "/") != $target }
  }
}

#update nchat (wsp)
@category sudo
export def "apps-update nchat" [
  --force(-f)    # force reinstall even if up to date
  --dry-run      # simulate execution without making changes
] {
  if (is-arch-family) {
    let helper = if (which paru | is-not-empty) {
      "paru"
    } else if (which yay | is-not-empty) {
      "yay"
    } else {
      "pacman"
    }

    # Determine pkg: prefer currently installed package or default to nchat
    let pkg = if (try { do { ^pacman -Q nchat-bin } | complete | get exit_code } catch { 1 }) == 0 {
      "nchat-bin"
    } else {
      "nchat"
    }

    let install_flag = if $force { "-S --noconfirm" } else { "-S --needed --noconfirm" }
    let cmd = $"($helper) ($install_flag) ($pkg)"

    if $dry_run {
      print $"[DRY-RUN] Would execute: ($cmd)"
      return
    }

    let cache_src = (nchat-aur-cache-src-dir $helper $pkg)
    nchat-unlock-aur-cache $cache_src | ignore

    print (echo-g $"Updating ($pkg) via ($helper)...")
    let res = try {
      with-env { PATH: (nchat-arch-build-path) } {
        do { ^$helper ...($install_flag | split row " ") $pkg } | complete
      }
    } finally {
      nchat-unlock-aur-cache $cache_src | ignore
    }
    if $res.exit_code == 0 {
      print (echo-g $"✓ Successfully updated ($pkg)")
    } else {
      return-error $"Failed to update ($pkg): ($res.stderr)"
    }
  } else {
    # Debian/Ubuntu or other source-build systems
    let software_dir = ("~/software" | path expand)
    let nchat_dir = ($software_dir | path join "nchat")
    let build_dir = ($nchat_dir | path join "build")

    if $dry_run {
      print $"[DRY-RUN] Would update/build nchat from source in ($nchat_dir)"
      return
    }

    if not ($nchat_dir | path exists) {
      if not ($software_dir | path exists) {
        mkdir $software_dir
      }
      print (echo-g "Cloning nchat repository...")
      let clone_res = do { ^git clone https://github.com/d99kris/nchat.git $nchat_dir } | complete
      if $clone_res.exit_code != 0 {
        return-error $"Failed to clone nchat: ($clone_res.stderr | str trim)"
      }
    }

    do {
      cd $nchat_dir

      print (echo-g "Pulling latest changes for nchat...")
      let pull_res = do { ^git pull --ff-only } | complete
      if $pull_res.exit_code != 0 {
        let detail = ($pull_res.stderr | str trim)
        let fallback = ($pull_res.stdout | str trim)
        let msg = if ($detail | is-not-empty) { $detail } else { $fallback }
        return-error $"Failed to pull nchat: ($msg)"
      }

      let root_files = (nchat-root-owned-build-files $build_dir)
      if ($root_files | is-not-empty) {
        print (echo-g "Repairing root-owned build artifacts...")
        let uid = (^id -u | str trim)
        let gid = (^id -g | str trim)
        let fix_res = do { ^sudo chown -R $"($uid):($gid)" $build_dir } | complete
        if $fix_res.exit_code != 0 {
          return-error $"Failed to repair build directory ownership: ($fix_res.stderr | str trim)"
        }
      }

      let needs_deps = (not ($build_dir | path exists)) or $force
      let build_script = ($nchat_dir | path join "make.sh")
      if ($build_script | path exists) {
        if $needs_deps {
          print (echo-g "Installing nchat build dependencies...")
          let deps_res = do { ^bash $build_script -y deps } | complete
          if $deps_res.exit_code != 0 {
            print (echo-y "Warning: dependency installation failed; trying build with the existing toolchain...")
          }
        }

        print (echo-g "Building nchat via make.sh...")
        let build_res = do {
          with-env { PATH: (nchat-build-path) } { ^bash $build_script --no-telegram build }
        } | complete
        if $build_res.exit_code != 0 {
          let detail = ($build_res.stderr | str trim)
          let fallback = ($build_res.stdout | str trim)
          let msg = if ($detail | is-not-empty) { $detail } else { $fallback }
          let hint = if $needs_deps { "" } else { " (try 'apps-update nchat --force' to run deps)" }
          return-error $"Failed to build nchat: ($msg)($hint)"
        }

        nchat-install-build $build_dir
      } else {
        print (echo-g "Building nchat via cmake...")
        ^mkdir -p $build_dir
        let cmake_res = do {
          with-env { PATH: (nchat-build-path) } {
            ^cmake -S $nchat_dir -B $build_dir -DHAS_WHATSAPP=ON -DHAS_TELEGRAM=OFF
          }
        } | complete
        if $cmake_res.exit_code != 0 {
          return-error $"CMake configuration failed: ($cmake_res.stderr | str trim)"
        }
        let make_res = do { ^cmake --build $build_dir } | complete
        if $make_res.exit_code != 0 {
          return-error $"Make build failed: ($make_res.stderr | str trim)"
        }
        nchat-install-build $build_dir
      }
    }
    print (echo-g "✓ nchat updated and installed successfully")
  }
}

#update yt-x (YouTube TUI player)
@category sudo
export def "apps-update yt-x" [
  --force(-f)    # force reinstall even if up to date
  --dry-run      # simulate execution without making changes
] {
  if (is-arch-family) {
    let helper = if (which paru | is-not-empty) {
      "paru"
    } else if (which yay | is-not-empty) {
      "yay"
    } else {
      "pacman"
    }

    # Determine pkg: prefer currently installed package or default to yt-x-git
    let pkg = if (try { do { ^pacman -Q yt-x-git } | complete | get exit_code } catch { 1 }) == 0 {
      "yt-x-git"
    } else if (try { do { ^pacman -Q yt-x } | complete | get exit_code } catch { 1 }) == 0 {
      "yt-x"
    } else {
      "yt-x-git"
    }

    let install_flag = if $force { "-S --noconfirm" } else { "-S --needed --noconfirm" }
    let cmd = $"($helper) ($install_flag) ($pkg)"

    if $dry_run {
      print $"[DRY-RUN] Would execute: ($cmd)"
      return
    }

    print (echo-g $"Updating ($pkg) via ($helper)...")
    let res = do { ^$helper ...($install_flag | split row " ") $pkg } | complete
    if $res.exit_code == 0 {
      print (echo-g $"✓ Successfully updated ($pkg)")
    } else {
      return-error $"Failed to update ($pkg): ($res.stderr)"
    }
  } else {
    # Debian/Ubuntu or standalone release download
    let local_bin = ("~/.local/bin" | path expand)
    let ytx_bin = ($local_bin | path join "yt-x")

    if $dry_run {
      print $"[DRY-RUN] Would download latest yt-x release to ($ytx_bin)"
      return
    }

    if not ($local_bin | path exists) {
      mkdir $local_bin
    }

    print (echo-g "Fetching latest yt-x release from GitHub...")
    let download_url = "https://github.com/Benexl/yt-x/releases/latest/download/yt-x"
    let curl_res = do { ^curl -sL $download_url -o $ytx_bin } | complete
    if $curl_res.exit_code != 0 {
      return-error $"Failed to download yt-x: ($curl_res.stderr)"
    }

    chmod +x $ytx_bin
    print (echo-g $"✓ Successfully installed latest yt-x to ($ytx_bin)")
  }
}

#update ffmpeg with cuda and nv-codec-headers
@category sudo
export def "apps-update myffmpeg" [--force(-f)] {
  # CachyOS ships a CUDA-enabled ffmpeg package; only compile when a custom binary exists.
  if (is-cachyos) and not (($env.HOME | path join "software" "nvidia" "ffmpeg" "ffmpeg") | path exists) {
    ^paru -S --needed --noconfirm ffmpeg
    return
  }

  cd ~/software/nvidia/nv-codec-headers
  let pull = git pull

  if $pull != "Already up to date." or $force {
    print (echo-g "updating nv-codec-headers...")
    git pull
    sudo make install
  } else {
    echo-g "nv-codec-headers already up to date!"
  }

  cd ~/software/nvidia/ffmpeg
  let pull = git pull

  if $pull == "Already up to date." and (not $force) {
    print (echo-g "ffmpeg already up to date!")
    return
  }

  print (echo-g "updating ffmpeg...")
  git pull
  let cuda_root = if ("/opt/cuda/include" | path exists) { "/opt/cuda" } else { "/usr/local/cuda" }
  ./configure --enable-nonfree --enable-cuda-nvcc --enable-libnpp --enable-gpl --enable-libx264 --enable-libx265 $"--extra-cflags=-I($cuda_root)/include" $"--extra-ldflags=-L($cuda_root)/lib64"
  bash -c "make -j $(nproc)"
  ./ffmpeg -h
}

#update mermaid-ascii
export def "apps-update mermaid-ascii" [] {
  run-npm update -g mermaid-ascii
}

#update mermaid filter
export def "apps-update mermaid-filter" [] {
  run-npm install --global mermaid-filter
}

#update mermaid-cli
export def "apps-update mermaid-cli" [] {
  run-npm update -g @mermaid-js/mermaid-cli
}

#update fast-cli
export def "apps-update fast-cli" [] {
  run-npm update -g fast-cli
}

#update tldr
export def "apps-update tldr" [] {
  run-npm update -g tldr
}

#update ddgr (gg)
@category sudo
export def "apps-update ddgr" [] {
  cd ~/software/ddgr
  git pull
  sudo make install
}

# rclone install.sh exits with 3 when the installed version is already up to date,
# which is a success condition, not an error
def is-rclone-update-success [exit_code: int] {
  $exit_code == 0 or $exit_code == 3
}

#update rclone
@category sudo
export def "apps-update rclone" [] {
  try {
    bash -c "sudo -v ; curl -s# https://rclone.org/install.sh | sudo bash"
  } catch { }
  if $env.LAST_EXIT_CODE == 3 {
    print "rclone is already up to date."
  } else if (not (is-rclone-update-success $env.LAST_EXIT_CODE)) {
    return-error $"rclone update failed with exit code ($env.LAST_EXIT_CODE)"
  }
}

#update matlab lsp server
export def "apps-update matlab-lsp" [] {
  cd ~/software/MATLAB-language-server
  git reset --hard
  git pull 
  if ("build/projectInstall.js" | path exists) {
    npm run project-install
  } else {
    npm install
  }
  npm run compile
  npm run package
}


#update glow
export def "apps-update glow" [] {
  go install github.com/charmbracelet/glow@latest
}

#update ttt (Terminal Text Tool)
export def "apps-update ttt" [] {
  if (which ttt | is-empty) {
    print (echo-g "ttt is not installed. Installing...")
  } else {
    print (echo-g "Updating ttt...")
  }
  go install github.com/eugenioenko/ttt/cmd/ttt@latest
}

#update obsidian
@category sudo
export def "apps-update obsidian" [] {
  if (is-arch-family) {
    print (echo-g "Updating obsidian on Arch/CachyOS via paru/pacman...")
    try {
      if (which paru | is-not-empty) {
        ^paru -S --needed --noconfirm obsidian
      } else {
        ^sudo pacman -S --needed --noconfirm obsidian
      }
    } catch {|e|
      return-error $"obsidian update failed: ($e.msg)"
    }
  } else {
    github-app-update obsidianmd obsidian-releases -a obsidian
  }
}

#update ox
export def "apps-update ox" [] {
  cargo install --git https://github.com/curlpipe/ox ox
}

#update rustc
export def "apps-update rustc" [] {
  rustup default stable-x86_64-unknown-linux-gnu
  rustup override set stable-x86_64-unknown-linux-gnu
  rustup update
  # rustup self uninstall
}

#update ollama
export def "apps-update ollama" [] {
  curl -fsSL https://ollama.com/install.sh | sh
}

#update r packages (CRAN + GitHub from Rpackages.R)
export def "apps-update r-pkgs" [--dry-run]: nothing -> nothing {
  if $dry_run {
    print "[DRY-RUN] Would update R packages from Rpackages.R and GitHub sources"
    return
  }
  let candidates = [
    ($env.MY_ENV_VARS.linux_backup? | default "~/Yandex.Disk/Backups/linux" | path expand | path join "Rpackages.R")
    ("~/Yandex.Disk/Backups/linux/Rpackages.R" | path expand)
    ("./Rpackages.R" | path expand)
  ]
  mut rpackages_file = ""
  for c in $candidates {
    if ($c | path exists) { $rpackages_file = $c; break }
  }
  if ($rpackages_file | is-empty) {
    print (echo-y "Rpackages.R not found, skipping")
    return
  }
  print (echo-g $"Updating R packages from ($rpackages_file)...")
  try {
    ^mkdir -p ~/R/library
    ^R --vanilla -f $rpackages_file
  } catch {|e| print (echo-y $"Warning R CRAN install: ($e.msg)")}
  try {
    R --vanilla -e ".libPaths(c('~/R/library', .libPaths())); if (!'lobstr' %in% rownames(installed.packages())) install.packages('lobstr', repos='https://cloud.r-project.org/', lib='~/R/library'); if (!'sloop' %in% rownames(installed.packages())) install.packages('sloop', repos='https://cloud.r-project.org/', lib='~/R/library')"
  } catch {|e| print (echo-y $"Warning lobstr/sloop: ($e.msg)")}
  for pkg in ["jeroenjanssens/rush", "coolbutuseless/devout", "coolbutuseless/miniansi", "coolbutuseless/devoutansi", "jeroenjanssens/tmuxr", "jeroenjanssens/knitractive", "jeroenjanssens/rexpect"] {
    try {
      let r_code = (["remotes::install_github(\"", $pkg, "\", dependencies=TRUE, force=TRUE)"] | str join)
      ^R --vanilla -e $r_code
    } catch {|e| print (echo-y $"Warning GitHub ($pkg): ($e.msg)")}
  }
  print (echo-g "R packages update complete")
}

#update git repositories (all known from install_cachyos_02.nu)
export def "apps-update git-repos" [--dry-run]: nothing -> nothing {
  if $dry_run {
    print "[DRY-RUN] Would git pull all known repositories in ~/software"
    return
  }
  let repos = [
    "cachyos_semiautomatic_install", "obsidian-mcp-server", "markdownify-mcp", "dalle-mcp", "imagen-3.0-generate-google-mcp-server", "google-sheets-mcp", "google-forms-mcp", "Proton-Community-Updater", "ddgr", "pandoc-theorem", "mermaid-ascii", "ox.wiki", "nv-codec-headers", "nu-rich", "nu_plugin_file", "nu_plugin_plot", "nu_plugin_port_extension", "delogo", "Logodetect", "private-gpt", "exo", "MATLAB-language-server", "cmdg-image-render", "nerd-fonts"
  ]
  cd ~/software
  for repo in $repos {
    if ($repo | path exists) {
      try {
        print (echo-g $"Updating ($repo)...")
        cd $repo; git pull; cd ~/software
      } catch {|e| print (echo-y $"Warning pulling ($repo): ($e.msg)"); try { cd ~/software } catch {} }
    } else {
      print (echo-y $"Skipping ($repo): not found in ~/software")
    }
  }
  let nu_bin = if ("~/.cargo/bin/nu" | path expand | path exists) { "~/.cargo/bin/nu" | path expand } else { which nu | get 0?.path? | default "nu" }
  for p in (try { ls ~/.cargo/bin/nu_plugin_* | get name } catch { [] }) {
    try { do { ^$nu_bin -c $"plugin add '($p)'" } | complete } catch {}
  }
  print (echo-g "Git repositories update complete")
}

#update ollama models (pull latest for each installed model)
export def "apps-update ollama-models" [--dry-run]: nothing -> nothing {
  if $dry_run {
    print "[DRY-RUN] Would pull latest for all installed Ollama models"
    return
  }
  if (which ollama | is-empty) { print (echo-y "ollama not installed"); return }
  let models = try { ollama list | lines | skip 1 | each {|l| $l | split column " " --collapse-empty | get column1.0? | default "" | str trim } | where {|x| $x | is-not-empty } } catch {|e| [] }
  if ($models | is-empty) { print (echo-y "No ollama models found"); return }
  for m in $models {
    try {
      print (echo-g $"Pulling Ollama model ($m)...")
      ollama pull $m
    } catch {|e| print (echo-y $"Warning pulling ($m): ($e.msg)")}
  }
  print (echo-g "Ollama models update complete")
}

#update nerd fonts, hack, ubuntu fonts
@category sudo
export def "apps-update fonts-nerd" [--dry-run]: nothing -> nothing {
  if $dry_run {
    print "[DRY-RUN] Would update Nerd Fonts, Hack, Ubuntu fonts and rebuild cache"
    return
  }
  cd ~/software
  if not ("nerd-fonts" | path exists) {
    try { git clone --depth 1 https://github.com/ryanoasis/nerd-fonts.git } catch {|e| print (echo-y $"clone nerd-fonts failed: ($e.msg)")}
  }
  if ("nerd-fonts" | path exists) {
    try {
      cd nerd-fonts; git pull; chmod +x font-patcher
      bash -c 'find . -type f \( -name "*.otf" -o -name "*Symbol*" \) -exec cp {} ~/.local/share/fonts/ \; 2>/dev/null || true'
      cd ~/software
    } catch {|e| print (echo-y $"nerd-fonts update failed: ($e.msg)")}
  }
  let backup_dir = ($env.MY_ENV_VARS.linux_backup? | default "~/Yandex.Disk/Backups/linux" | path expand)
  if ($backup_dir | path join "Hack-Font.7z" | path exists) {
    try { 7z x ($backup_dir | path join "Hack-Font.7z") -o($env.HOME | path join "temp_fonts") -y | ignore } catch {}
  }
  if ($backup_dir | path join "ubuntu-fonts.7z" | path exists) {
    try { 7z x ($backup_dir | path join "ubuntu-fonts.7z") -o($env.HOME | path join "temp_fonts") -y | ignore } catch {}
  }
  if ($env.HOME | path join "temp_fonts" | path exists) {
    bash -c "sudo mv ~/temp_fonts/* /usr/local/share/fonts/ 2>/dev/null || true; rm -rf ~/temp_fonts 2>/dev/null || true"
  }
  try { ^mkdir -p ~/.local/share/fonts } catch {}
  fc-cache -fv | ignore; try { sudo fc-cache -fv | ignore } catch {}
  if (which omarchy | is-not-empty) { try { ^omarchy font set "Monocraft Nerd Font" | ignore } catch {} }
  print (echo-g "Fonts update complete")
}

# Prune unwanted Omarchy web apps, ghost/autostart launchers, bloat packages, NoDisplay overrides, and Omarchy mise agents on CachyOS
export def "apps-update cachyos-prune" [
  --dry-run # Preview prune actions without mutating system or files
  --manifest-path: string = "" # Optional override path to cachyos_prune_manifest.json
]: nothing -> record {
  run-cachyos-post-upgrade-prune --dry-run=$dry_run --manifest-path $manifest_path
}

#update omarchy framework
@category sudo
export def "apps-update omarchy" [--dry-run]: nothing -> any {
  if $dry_run {
    print "[DRY-RUN] Would update Omarchy framework"
    return null
  }
  if (which omarchy | is-not-empty) {
    return (run-omarchy-update false)
  }
  let omarchy_tmp = "/tmp/omarchy_cachyos"
  try { rm -rf $omarchy_tmp } catch {}
  try {
    git clone https://github.com/mroboff/omarchy-on-cachyos.git $omarchy_tmp
    cd ($omarchy_tmp | path join "bin")
    chmod +x fetch-omarchy.sh install-omarchy-on-cachyos.sh nvidia.sh
    bash -c "sed -i 's|\\$SCRIPT_DIR/../../omarchy|\\$SCRIPT_DIR/../omarchy|g' fetch-omarchy.sh install-omarchy-on-cachyos.sh"
    bash -c "sed -i 's/read -r OMARCHY_USER_NAME/[ -z \"\\$OMARCHY_USER_NAME\" ] \\&\\& read -r OMARCHY_USER_NAME/' install-omarchy-on-cachyos.sh"
    bash -c "sed -i 's/read -r OMARCHY_USER_EMAIL/[ -z \"\\$OMARCHY_USER_EMAIL\" ] \\&\\& read -r OMARCHY_USER_EMAIL/' install-omarchy-on-cachyos.sh"
    bash -c "sed -i 's/sudo pacman -Syu/sudo pacman -Sy --noconfirm/' install-omarchy-on-cachyos.sh"
    bash -c "printf '2\\ny\\n' | ./fetch-omarchy.sh"
    bash -c "sed -i 's|./fetch-omarchy.sh|# ./fetch-omarchy.sh|' install-omarchy-on-cachyos.sh"
    bash -c "sed -i 's|chmod +x install.sh|# chmod +x install.sh|' install-omarchy-on-cachyos.sh"
    bash -c "sed -i 's|./install.sh|bash install/config/all.sh 2>/dev/null; bash install/user/all.sh 2>/dev/null|' install-omarchy-on-cachyos.sh"
    $env.OMARCHY_USER_NAME = (try { $env.SUDO_USER } catch { $env.USER })
    $env.OMARCHY_USER_EMAIL = "kurapika666@gmail.com"
    bash -c "printf '\\n\\n\\n' | ./install-omarchy-on-cachyos.sh"
    print (echo-g "Omarchy update completed")
  } catch {|e| print (echo-r $"Omarchy update failed: ($e.msg)")}
}

# Install or update OpenCode to v2 via the official v2 installer.
export def "apps-update open-code" [] {
  let old_version = try { (^opencode --version | str trim) } catch { "not installed" }
  print $"Current OpenCode version: ($old_version)"
  print "Updating OpenCode to v2 via https://opencode.ai/v2/install ..."

  let node_check = try {
    do { ^node -e 'const [a,b]=process.versions.node.split(".").map(Number); if(a<24||(a===24&&b<15)){process.exit(1)}' } | complete
  } catch { { exit_code: 1 } }
  if $node_check.exit_code != 0 {
    error make {msg: "Node >=24.15.0 is required for the OpenCode v2 context-mode plugin"}
  }

  let install_res = try {
    do { ^bash -c "curl -fsSL https://opencode.ai/v2/install | bash" } | complete
  } catch {|e|
    error make {msg: $"OpenCode v2 install failed: ($e.msg)"}
  }
  if $install_res.exit_code != 0 {
    error make {msg: $"OpenCode v2 installation failed: ($install_res.stderr)"}
  }

  let bin = if ("~/.opencode/bin/opencode" | path expand | path exists) {
    ("~/.opencode/bin/opencode" | path expand)
  } else {
    "opencode"
  }
  let new_version = try { (^$bin --version | str trim) } catch { "install failed" }
  print $"New OpenCode version: ($new_version)"
  if not (($new_version =~ '^(?i)opencode v2\.') or ($new_version =~ '^(?i)2\.')) {
    error make {msg: $"Unexpected OpenCode version after v2 install: ($new_version)"}
  }
  let user_bin = ("~/.local/bin/opencode" | path expand)
  let target_bin = ("~/.opencode/bin/opencode" | path expand)
  let kind = (try { $user_bin | path type } catch { "" })
  if ($kind == "symlink") {
    let current_target = (try { ^readlink -f $user_bin | str trim } catch { "" })
    if $current_target != $target_bin {
      try { rm -f $user_bin; ln -s $target_bin $user_bin } catch {}
    }
  } else if not ($user_bin | path exists) {
    try { mkdir ($user_bin | path dirname); ln -s $target_bin $user_bin } catch {}
  }
}
#update rtk (AI orchestrator)
export def "apps-update rtk" [
  --force(-f)   #force reinstall even if same version
  --skip-init   #skip agent re-initialization after update
] {
  let arch = (^uname -m | str trim)
  let target = if $arch == "x86_64" {
    "x86_64-unknown-linux-musl"
  } else if $arch == "aarch64" {
    "aarch64-unknown-linux-gnu"
  } else {
    error make {msg: $"Unsupported architecture: ($arch)"}
  }

  let current_version = try {
    (^rtk --version | str trim | split row " " | last)
  } catch {
    error make {msg: "RTK is not installed. Run the install script first."}
  }

  print $"Current RTK version: ($current_version)"

  let latest_info = try {
    http get https://api.github.com/repos/rtk-ai/rtk/releases/latest -H [Accept, application/vnd.github+json]
  } catch { |err|
    error make {msg: $"Failed to fetch latest version: ($err.msg)"}
  }

  let latest_version = ($latest_info | get tag_name | str trim -c "v")
  print $"Latest RTK version: ($latest_version)"

  if not $force {
    if ($current_version | into semver) >= ($latest_version | into semver) {
      print (echo-g "RTK is already at the latest version!")
      return
    }
  }

  print (echo-g $"Updating RTK to v($latest_version)...")
  let temp_dir = (^mktemp -d | str trim)

  let archive_url = $"https://github.com/rtk-ai/rtk/releases/download/v($latest_version)/rtk-($target).tar.gz"
  let checksums_url = $"https://github.com/rtk-ai/rtk/releases/download/v($latest_version)/checksums.txt"
  let archive_path = ($temp_dir | path join "rtk.tar.gz")
  let checksums_path = ($temp_dir | path join "checksums.txt")

  print (echo-g "Downloading binary...")
  aria2c --download-result=hide --dir $temp_dir --out "rtk.tar.gz" $archive_url
  aria2c --download-result=hide --dir $temp_dir --out "checksums.txt" $checksums_url

  print (echo-g "Verifying SHA-256 checksum...")
  let asset_name = $"rtk-($target).tar.gz"
  let expected_hash = (open --raw $checksums_path
    | lines
    | find -n $asset_name
    | first
    | split row "  "
    | first
    | str trim)
  let actual_hash = (^sha256sum $archive_path | split row " " | first)

  if $expected_hash != $actual_hash {
    rm -rf $temp_dir
    error make {msg: $"Checksum mismatch! Expected ($expected_hash)"}
  }

  print (echo-g "Checksum verified. Extracting...")
  tar -xzf $archive_path -C $temp_dir

  let install_dir = ("~/.local/bin" | path expand)
  ^mkdir -p $install_dir
  mv -f ($temp_dir | path join "rtk") ($install_dir | path join "rtk")
  chmod +x ($install_dir | path join "rtk")

  rm -rf $temp_dir

  print (echo-g $"RTK updated to v($latest_version)!")

  # Phase 3: Agent re-initialization
  if not $skip_init {
    print (echo-g "Re-initializing RTK agents...")
    let init_commands = [
      {cmd: "rtk init -g", label: "global initialization"},
      {cmd: "rtk init -g --gemini", label: "Gemini CLI configuration"},
      {cmd: "rtk init -g --opencode", label: "OpenCode configuration"},
      {cmd: "rtk init --agent antigravity", label: "Antigravity CLI configuration"},
    ]
    let results = ($init_commands | each { |init|
      try {
        ^nu -c $init.cmd o+e>| null
        {label: $init.label, ok: true}
      } catch {
        {label: $init.label, ok: false}
      }
    })
    let init_ok = ($results | where ok == true | length)
    let init_fail = ($results | where ok == false | length)
    for r in $results {
      if $r.ok {
        print (echo-g $"  - ($r.label): OK")
      } else {
        print (echo-y $"  - ($r.label): FAILED")
      }
    }
    print (echo-g $"Init complete: ($init_ok) succeeded, ($init_fail) failed")
  }
}

#update reader
export def "apps-update reader" [] {
  try { go install xn--gckvb8fzb.com/reader@latest } catch {|e| print (echo-r $"reader update failed: ($e.msg)") }
}

#update mega-get
@category sudo
export def "apps-update mega-get" [
  --dry-run # Preview update without executing
] {
  if (is-arch-family) {
    if $dry_run {
      print (echo-g "[DRY-RUN] Would run: paru -S --needed --noconfirm megacmd-bin")
      return
    }
    print (echo-g "Updating mega-get on Arch/CachyOS via paru...")
    if (which paru | is-not-empty) {
      ^paru -S --needed --noconfirm megacmd-bin
    } else {
      print (echo-y "paru not found, please install megacmd-bin manually")
    }
    return
  }

  if $dry_run {
    print (echo-g "[DRY-RUN] Would download and install mega-get deb")
    return
  }

  cd ~/Downloads/
  if (sys host | get os_version) == "20.04" {
    let deb_file = "megacmd-xUbuntu_20.04_amd64.deb"
    if ($deb_file | path exists) or ([$env.MY_ENV_VARS.debs $deb_file] | path join | path exists) {
      print (echo-g "mega-get deb already downloaded locally, skipping download.")
      sudo apt install -y ($deb_file | path expand)
      return
    }
    aria2c https://mega.nz/linux/repo/xUbuntu_20.04/amd64/$deb_file
    sudo apt install -y ("megacmd-xUbuntu_20.04_amd64.deb" | path expand)
    mv -u megacmd-xUbuntu_20.04_amd64.deb $env.MY_ENV_VARS.debs

    return
  } 
  
  let deb_file = "megacmd-xUbuntu_24.04_amd64.deb"
  if ($deb_file | path exists) or ([$env.MY_ENV_VARS.debs $deb_file] | path join | path exists) {
    print (echo-g "mega-get deb already downloaded locally, skipping download.")
    sudo apt install -y ($deb_file | path expand)
    return
  }
  aria2c https://mega.nz/linux/repo/xUbuntu_24.04/amd64/$deb_file
  sudo apt install -y ("megacmd-xUbuntu_24.04_amd64.deb" | path expand)
  mv -u megacmd-xUbuntu_24.04_amd64.deb $env.MY_ENV_VARS.debs
}

#update timg
@category sudo
export def "apps-update timg" [] {
  cd ~/software/timg
  git pull
  ^mkdir -p build
  cd build 
  cmake ../ -DWITH_OPENSLIDE_SUPPORT=On
  make
  sudo make install
}

#update subliminal
export def "apps-update subliminal" [] {
  let uv_installed = (if (which uv | is-not-empty) {
    try { (uv tool list | lines | any { $in =~ "^subliminal " }) } catch { false }
  } else { false })

  let pipx_installed = (if (which pipx | is-not-empty) {
    try { (pipx list --short | lines | any { $in =~ "^subliminal " }) } catch { false }
  } else { false })

  if $uv_installed {
    uv tool upgrade subliminal
  } else if $pipx_installed {
    pipx upgrade subliminal
  } else if (which uv | is-not-empty) {
    uv tool upgrade subliminal
  } else if (which pipx | is-not-empty) {
    pipx upgrade subliminal
  } else {
    pip install -U subliminal
  }
}

#update nvitop
export def "apps-update nvitop" [] {
  pipx install "git+https://github.com/XuehaiPan/nvitop.git#egg=nvitop" --force
}

#update scrcpy
@category sudo
export def "apps-update scrcpy" [] {
  # CachyOS: native package (cachyos-extra-v3 ships 4.1); no source build needed
  if (is-cachyos) {
    ^paru -S --needed --noconfirm scrcpy
    return
  }
  cd ~/software/scrcpy
  git pull

  # scrcpy 4.0+ requires SDL3, which is not in Ubuntu 24.04 repos
  if ((sys host | get name | str lowercase) in ["linux" "ubuntu"]) and (lsb_release -rs | str trim) == "24.04" {
    let sdl3_path = $env.HOME | path join "software/scrcpy/app/deps/work/install/linux-native-shared/lib/pkgconfig"
    
    let sdl3_exists = with-env { PKG_CONFIG_PATH: $sdl3_path } { 
      pkg-config --exists sdl3 
      $env.LAST_EXIT_CODE == 0
    }

    if not $sdl3_exists {
      print (echo-g "SDL3 not found or check failed, attempting to build from source...")
      # Ensure dependencies for SDL3 are present
      sudo nala install -y libasound2-dev libpulse-dev libx11-dev libwayland-dev libxext-dev libxrandr-dev libxcursor-dev libxi-dev libxinerama-dev libxss-dev libxkbcommon-dev libdrm-dev libgbm-dev libgl1-mesa-dev libgles2-mesa-dev libegl1-mesa-dev libdbus-1-dev libibus-1.0-dev libudev-dev libpipewire-0.3-dev
      
      bash app/deps/sdl.sh linux native shared
    }
    
    with-env { PKG_CONFIG_PATH: ([$sdl3_path ($env.PKG_CONFIG_PATH? | default "")] | str join (char esep)) } {
      ./install_release.sh
    }
  } else {
    ./install_release.sh
  }
}

#update antigravity-cli
export def "apps-update agy" [] {
  agy update
}

#update/install antigravity remote control headless daemon (agy-daemon)
#
# Remote Control Linking:
# To link this machine to https://antigravity.google.com:
# 1. Run `agy --remote-control` interactively in your terminal once.
# 2. Open the printed Google sign-in link, authenticate, and paste the code.
# 3. The token is saved to `~/.gemini/jetski-standalone-oauth-token` and your machine appears on https://antigravity.google.com.
# 4. Restart or manage the background service via `apps-update agy-daemon`.
export def "apps-update agy-daemon" [
  --install(-i)   # install and configure systemd user service if missing or requested
  --uninstall(-u) # stop, disable, and uninstall systemd user service and daemon files
] {
  let service_file = ("~/.config/systemd/user/agy-remote-control.service" | path expand)
  let wrapper_file = ("~/.antigravity/bin/run_agy_remote_control.sh" | path expand)
  let timer_file = ("~/.config/systemd/user/agy-remote-control-update.timer" | path expand)
  let update_svc_file = ("~/.config/systemd/user/agy-remote-control-update.service" | path expand)
  let token_file = ("~/.gemini/jetski-standalone-oauth-token" | path expand)

  if $uninstall {
    try { rich rule "Uninstalling Antigravity Remote Control Daemon" --style "bold cyan" } catch { print (echo-g "==> Uninstalling Antigravity Remote Control Headless Daemon...") }
    do { ^systemctl --user stop agy-remote-control.service } | complete | ignore
    do { ^systemctl --user stop agy-remote-control-update.timer } | complete | ignore
    do { ^systemctl --user stop agy-remote-control-update.service } | complete | ignore
    do { ^systemctl --user disable agy-remote-control.service } | complete | ignore
    do { ^systemctl --user disable agy-remote-control-update.timer } | complete | ignore
    rm -f $service_file
    rm -f $update_svc_file
    rm -f $timer_file
    rm -rf ("~/.antigravity" | path expand)
    do { ^systemctl --user daemon-reload } | complete | ignore
    do { ^systemctl --user reset-failed } | complete | ignore
    try { rich print "[bold green]✓ agy-daemon stopped, disabled, and uninstalled successfully![/]" } catch { print (echo-g "✓ agy-daemon stopped, disabled, and uninstalled successfully!") }
    return
  }

  let is_installed = ($service_file | path exists) and ($wrapper_file | path exists)

  if (not $is_installed) and (not $install) {
    try { rich print "[bold yellow]⚠ agy-daemon systemd service is not installed.[/]" } catch { print (echo-y "⚠ agy-daemon systemd service is not installed.") }
    try { rich print "[cyan]To install and configure agy-daemon, run:[/]" } catch { print (echo-g "To install and configure agy-daemon, run:") }
    try { rich print "  [bold green]apps-update agy-daemon --install[/]" } catch { print (echo-g "  apps-update agy-daemon --install") }
    return
  }

  if $install or (not $is_installed) {
    try { rich rule "Installing Antigravity Remote Control Daemon (agy-daemon)" --style "bold cyan" } catch { print (echo-g "==> Installing Antigravity Remote Control Headless Daemon (agy-daemon)...") }
    mkdir ("~/.antigravity/bin" | path expand)
    mkdir ("~/.config/systemd/user" | path expand)

    let wrapper_content = "#!/usr/bin/env bash
# Antigravity Remote Control Daemon Launcher
set -euo pipefail

export PATH=\"$HOME/.local/bin:$HOME/bin:$PATH\"
export USER=\"${USER:-$(whoami)}\"
export HOME=\"${HOME:-$(getent passwd \"$USER\" | cut -d: -f6)}\"

mkdir -p \"$HOME/.antigravity\"
AGY_BIN=\"$HOME/.local/bin/agy\"
[[ -x \"$AGY_BIN\" ]] || AGY_BIN=$(command -v agy)
exec \"$AGY_BIN\" --remote-control \"$@\"
"
    $wrapper_content | save -f $wrapper_file
    ^chmod +x $wrapper_file

    let service_content = "[Unit]
Description=Antigravity Remote Control Headless Daemon
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=%h/.antigravity/bin/run_agy_remote_control.sh
Restart=always
RestartSec=10
StandardOutput=append:%h/.antigravity/agy_daemon.log
StandardError=append:%h/.antigravity/agy_daemon.log

[Install]
WantedBy=default.target
"
    $service_content | save -f $service_file

    let update_svc_content = "[Unit]
Description=Update Antigravity Remote Control Daemon
After=network-online.target

[Service]
Type=oneshot
ExecStart=%h/.local/bin/agy update
ExecStartPost=/usr/bin/systemctl --user restart agy-remote-control.service
"
    $update_svc_content | save -f $update_svc_file

    let timer_content = "[Unit]
Description=Daily update timer for Antigravity Remote Control Daemon

[Timer]
OnCalendar=daily
Persistent=true
RandomizedDelaySec=1800

[Install]
WantedBy=timers.target
"
    $timer_content | save -f $timer_file

    do { ^systemctl --user daemon-reload } | complete | ignore
    try { ^loginctl enable-linger $env.USER } catch { }
    do { ^systemctl --user enable agy-remote-control.service } | complete | ignore
    do { ^systemctl --user enable agy-remote-control-update.timer } | complete | ignore
    do { ^systemctl --user start agy-remote-control-update.timer } | complete | ignore
    do { ^systemctl --user restart agy-remote-control.service } | complete | ignore

    try { rich print "[bold green]✓ agy-daemon systemd user service and auto-update timer installed and started successfully![/]" } catch { print (echo-g "✓ agy-daemon systemd user service and auto-update timer installed and started successfully!") }

    if not ($token_file | path exists) {
      print ""
      try { rich print "[bold yellow]⚠ One-Time Remote Control Linking Required:[/]" } catch { print (echo-y "⚠ One-Time Remote Control Linking Required:") }
      try { rich print "  To link this machine to [bold cyan]https://antigravity.google.com[/]:" } catch { print (echo-g "  To link this machine to https://antigravity.google.com:") }
      try { rich print "  1. Run [bold green]agy --remote-control[/] in your terminal once." } catch { print (echo-g "  1. Run agy --remote-control in your terminal once.") }
      try { rich print "  2. Complete Google sign-in to save [dim]~/.gemini/jetski-standalone-oauth-token[/]." } catch { print (echo-g "  2. Complete Google sign-in to save ~/.gemini/jetski-standalone-oauth-token.") }
      try { rich print "  3. Your machine will appear in the dashboard at [bold cyan]https://antigravity.google.com[/]!" } catch { print (echo-g "  3. Your machine will appear in the dashboard at https://antigravity.google.com!") }
    }
    return
  }

  try { rich rule "Updating Antigravity Remote Control Daemon" --style "bold cyan" } catch { print (echo-g "==> Updating agy binary and restarting agy-daemon...") }
  agy update
  do { ^systemctl --user restart agy-remote-control.service } | complete | ignore
  try { rich print "[bold green]✓ agy binary updated and agy-remote-control.service restarted successfully![/]" } catch { print (echo-g "✓ agy binary updated and agy-remote-control.service restarted successfully!") }

  if not ($token_file | path exists) {
    print ""
    try { rich print "[bold yellow]⚠ Notice: Machine not yet linked to https://antigravity.google.com[/]" } catch { print (echo-y "⚠ Notice: Machine not yet linked to https://antigravity.google.com") }
    try { rich print "  Run [bold green]agy --remote-control[/] interactively once to complete one-time Google sign-in." } catch { print (echo-g "  Run agy --remote-control interactively once to complete one-time Google sign-in.") }
  }
}

#update gemini-cli
export def "apps-update gemini" [] {
  run-npm install --engine-strict -g @google/gemini-cli@latest
}

#update cariddi
export def "apps-update cariddi" [] {
    go install github.com/edoardottt/cariddi/cmd/cariddi@latest
}

#update termframe
export def "apps-update termframe" [] {
    cargo install --git https://github.com/pamburus/termframe.git --locked termframe
}

#update gowall
export def "apps-update gowall" [] {
    go install github.com/Achno/gowall@latest
}

#update linecast
export def "apps-update linecast" [] {
  if (which uv | is-not-empty) {
    uv tool upgrade linecast
  } else if (which pipx | is-not-empty) {
    pipx upgrade linecast
  } else {
    pip install -U linecast
  }
}

#update gemini-notebook-mcp-cli
export def "apps-update notebooklm-mcp" [] {
  if (which uv | is-not-empty) {
    let installed = (try { (uv tool list | lines | any { $in =~ "^notebooklm-mcp-cli " }) } catch { false })
    if $installed {
      uv tool upgrade notebooklm-mcp-cli
    } else {
      uv tool install notebooklm-mcp-cli
    }
  } else if (which pipx | is-not-empty) {
    pipx upgrade notebooklm-mcp-cli
  } else {
    pip install -U notebooklm-mcp-cli
  }
}

#update overleaf-latex-mcp and overleaf-sync
export def "apps-update overleaf-mcp" [] {
  for pkg in ["overleaf-latex-mcp", "overleaf-sync"] {
    if (which uv | is-not-empty) {
      if $pkg == "overleaf-latex-mcp" {
        uv tool install --upgrade --with "mcp<2" $pkg
      } else {
        let installed = (try { (uv tool list | lines | any { $in =~ $"^($pkg) " }) } catch { false })
        if $installed {
          uv tool upgrade $pkg
        } else {
          uv tool install $pkg
        }
      }
    } else if (which pipx | is-not-empty) {
      let pipx_installed = (try { (pipx list --short | lines | any { $in =~ $"^($pkg) " }) } catch { false })
      if $pipx_installed {
        pipx upgrade $pkg
      } else {
        pipx install $pkg
      }
      if $pkg == "overleaf-latex-mcp" {
        try { pipx inject overleaf-latex-mcp "mcp<2" } catch {}
      }
    } else {
      if $pkg == "overleaf-latex-mcp" {
        pip install -U $pkg "mcp<2"
      } else {
        pip install -U $pkg
      }
    }
  }
}

#update windows zed
export def "apps-update zed-windows" [] {
    let path = "~/rclone" | path join $env.MY_ENV_VARS.gdrive_mount_point | path join "Public/Software" | path expand
    let mounted = $path | path exists
    if not $mounted {
      print (echo-g "mounting gdrive...")
      rmount $env.MY_ENV_VARS.gdrive_mount_point
      sleep 2sec
    }
    
    cd ~/Downloads/
    aria2c https://zed.dev/api/releases/stable/latest/Zed-x86_64.exe
    cp -pf Zed-x86_64.exe $path
    rm Zed-x86_64.exe
}

# Check whether any cliamp Wasm plugins (.wasm) are installed in the plugins directory
export def _cliamp-has-installed-plugins [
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
  try {
    ls $dir
    | where type == file
    | where {|f| ($f.name | path basename) =~ '\.wasm$' }
    | is-not-empty
  } catch {
    false
  }
}

#update cliamp and installed Wasm plugins
@category sudo
export def "apps-update cliamp" [] {
  ^sudo cliamp upgrade
  if (_cliamp-has-installed-plugins) {
    print (echo-g "Updating cliamp Wasm plugins...")
    let res = (^cliamp plugins update --all --yes | complete)
    if $res.exit_code != 0 {
      print (echo-y $"Warning: cliamp plugins update exited ($res.exit_code): ($res.stderr | str trim)")
    }
  }
}

#update ghostty terminal
@category sudo
export def "apps-update ghostty" [] {
  if (is-arch-family) {
    print (echo-g "Updating ghostty on Arch/CachyOS via paru/pacman...")
    if (which paru | is-not-empty) {
      ^paru -S --needed --noconfirm ghostty
    } else {
      ^sudo pacman -S --needed --noconfirm ghostty
    }
  } else {
    print (echo-y "Ghostty on Ubuntu is managed via custom binary or build.")
  }
}

#update wallust
@category sudo
export def "apps-update wallust" [] {
  if (is-arch-family) {
    # the CachyOS install scripts use the AUR wallust-git variant; keep whichever is installed
    let git_installed = (^pacman -Q wallust-git | complete | get exit_code) == 0
    let pkg = if $git_installed { "wallust-git" } else { "wallust" }
    print (echo-g $"Updating ($pkg) on Arch/CachyOS via paru/pacman...")
    if (which paru | is-not-empty) {
      ^paru -S --needed --noconfirm $pkg
    } else {
      ^sudo pacman -S --needed --noconfirm $pkg
    }
  } else {
    print (echo-g "Updating wallust via cargo...")
    cargo install --locked wallust
  }
}

#update hyprlock
@category sudo
export def "apps-update hyprlock" [] {
  if (is-arch-family) {
    print (echo-g "Updating hyprlock on Arch/CachyOS via paru/pacman...")
    if (which paru | is-not-empty) {
      ^paru -S --needed --noconfirm hyprlock
    } else {
      ^sudo pacman -S --needed --noconfirm hyprlock
    }
  } else {
    print (echo-y "Hyprlock is an Arch/CachyOS Wayland package.")
  }
}

#update awww wallpaper daemon
@category sudo
export def "apps-update awww" [] {
  if (is-arch-family) {
    print (echo-g "Updating awww on Arch/CachyOS via paru/pacman...")
    if (which paru | is-not-empty) {
      ^paru -S --needed --noconfirm awww
    } else {
      ^sudo pacman -S --needed --noconfirm awww
    }
  } else {
    print (echo-y "awww is a Wayland wallpaper daemon package for Arch/CachyOS.")
  }
}

#update cachyos_semiautomatic_install repo
export def "apps-update cachyos_semiautomatic_install" [] {
  let paths = [
    ("~/software/cachyos_semiautomatic_install" | path expand),
    ("~/Downloads/linux_backup_and_install" | path expand),
    ($env.MY_ENV_VARS.linux_backup? | default "")
  ]
  let target = ($paths | where { |p| ($p | is-not-empty) and ($p | path exists) and (($p | path join ".git") | path exists) } | first)
  if ($target | is-not-empty) {
    print (echo-g $"Updating cachyos_semiautomatic_install in ($target)...")
    cd $target
    git pull
  } else {
    print (echo-y "cachyos_semiautomatic_install repository not found in standard locations.")
  }
}

#update cachyos-installer alias
export def "apps-update cachyos-semiautomatic-install" [] {
  apps-update cachyos_semiautomatic_install
}

#update ripgrep
@category sudo
export def "apps-update ripgrep" [] {
  if (is-arch-family) {
    if (which paru | is-not-empty) {
      ^paru -S --needed --noconfirm ripgrep
    } else {
      ^sudo pacman -S --needed --noconfirm ripgrep
    }
  } else {
    cargo install ripgrep
  }
}

#update bat
@category sudo
export def "apps-update bat" [] {
  if (is-arch-family) {
    # the CachyOS install scripts install bat via cargo; ~/.cargo/bin shadows /usr/bin
    if ("~/.cargo/bin/bat" | path expand | path exists) {
      print (echo-g "Updating bat via cargo (cargo-installed binary detected)...")
      cargo install --locked bat
    } else if (which paru | is-not-empty) {
      ^paru -S --needed --noconfirm bat
    } else {
      ^sudo pacman -S --needed --noconfirm bat
    }
  } else {
    cargo install --locked bat
  }
}

#update fd
@category sudo
export def "apps-update fd" [] {
  if (is-arch-family) {
    if (which paru | is-not-empty) {
      ^paru -S --needed --noconfirm fd
    } else {
      ^sudo pacman -S --needed --noconfirm fd
    }
  } else {
    cargo install fd-find
  }
}

#update eza
@category sudo
export def "apps-update eza" [] {
  if (is-arch-family) {
    if (which paru | is-not-empty) {
      ^paru -S --needed --noconfirm eza
    } else {
      ^sudo pacman -S --needed --noconfirm eza
    }
  } else {
    cargo install eza
  }
}


const CONTEXT_MODE_V1_VERSION = "1.0.169"

# Merge context-mode config template routing rules into gemini-bak.md
export def merge-context-mode-rules [
  npm_root: path
  bak_path: path
]: nothing -> bool {
  let agy_rules_path = $npm_root | path join "context-mode" "configs" "antigravity" "GEMINI.md"
  let gemini_rules_path = $npm_root | path join "context-mode" "configs" "gemini-cli" "GEMINI.md"

  if not ($agy_rules_path | path exists) or not ($gemini_rules_path | path exists) {
    print (echo-y $"context-mode v2 no longer ships config templates in ($npm_root); keeping existing routing rules.")
    return false
  }

  let agy_rules = (open --raw $agy_rules_path)
  let gemini_rules = (open --raw $gemini_rules_path)
  let start_marker = "## Session Continuity"
  let end_marker = "## ctx commands"
  let start_idx = ($gemini_rules | str index-of $start_marker)
  let end_idx = ($gemini_rules | str index-of $end_marker)

  if $start_idx == -1 or $end_idx == -1 {
    print (echo-y "context-mode rule markers changed; keeping existing routing rules.")
    return false
  }

  let memory_rules = ($gemini_rules | str substring $start_idx..$end_idx)
  let insert_marker = "## Output constraints"
  let insert_idx = ($agy_rules | str index-of $insert_marker)

  let unified_rules = if $insert_idx == -1 {
    let alt_idx = ($agy_rules | str index-of "## ctx commands")
    if $alt_idx == -1 {
      $agy_rules + "\n\n" + $memory_rules
    } else {
      ($agy_rules | str substring 0..$alt_idx) + "\n" + $memory_rules + "\n" + ($agy_rules | str substring $alt_idx..)
    }
  } else {
    ($agy_rules | str substring 0..$insert_idx) + "\n" + $memory_rules + "\n" + ($agy_rules | str substring $insert_idx..)
  }

  let bak_content = (open --raw $bak_path)
  let rule_marker = "# context-mode — MANDATORY routing rules"
  let rule_idx = ($bak_content | str index-of $rule_marker)
  if $rule_idx == -1 {
    print (echo-y $"Could not find '($rule_marker)' in ($bak_path); keeping existing routing rules.")
    return false
  }

  (($bak_content | str substring 0..$rule_idx) + $unified_rules) | save -f $bak_path
  true
}

# Ensure context-mode v1 is installed in isolated directory for agy
export def ensure-context-mode-v1 []: nothing -> path {
  let prefix = ("~/.local/share/context-mode-v1" | path expand)
  let cli = ($prefix | path join "node_modules" "context-mode" "cli.bundle.mjs")

  if not ($cli | path exists) {
    print (echo-g $"Installing context-mode v($CONTEXT_MODE_V1_VERSION) for agy...")
    if not ($prefix | path exists) {
      mkdir $prefix
    }
    run-npm install --prefix $prefix $"context-mode@($CONTEXT_MODE_V1_VERSION)"
  }

  if not ($cli | path exists) {
    error make {msg: $"Failed to install context-mode v($CONTEXT_MODE_V1_VERSION) at ($prefix)"}
  }

  $cli
}

# Patch a single agy hooks.json file to use isolated v1 CLI and flat event schemas
def _patch-agy-hooks-file [
  cli: path
  hooks_path: path
]: nothing -> nothing {
  mut hooks = open $hooks_path
  if ("hooks" in ($hooks | columns)) {
    $hooks = $hooks | upsert "context-mode" ($hooks | get hooks) | reject hooks
  }

  let cm = $hooks | get -o "context-mode"
  if ($cm | is-not-empty) {
    mut updated_cm = $cm
    # Rewrite un-isolated "context-mode hook" commands without risking double-prefixing
    for ev in ["PreToolUse", "PostToolUse"] {
      let groups = $updated_cm | get -o $ev
      if ($groups | is-not-empty) {
        let patched_groups = $groups | each { |grp|
          let inner = $grp | get -o hooks
          if ($inner | is-not-empty) {
            let patched_inner = $inner | each { |h|
              let cmd = $h | get -o command | default ""
              if ($cmd | str starts-with "context-mode hook") {
                $h | upsert command ($cmd | str replace "context-mode hook" $"node ($cli) hook")
              } else {
                $h
              }
            }
            $grp | upsert hooks $patched_inner
          } else {
            $grp
          }
        }
        $updated_cm = $updated_cm | upsert $ev $patched_groups
      }
    }

    # In agy, SessionStart, PreInvocation, PostInvocation, and Stop are flat lists of handler objects
    for ev in ["SessionStart", "PreInvocation", "PostInvocation", "Stop"] {
      let flat_events = $updated_cm | get -o $ev
      if ($flat_events | is-not-empty) {
        let flattened = if ($flat_events | first | get -o hooks | is-not-empty) {
          $flat_events | each { |item| $item.hooks } | flatten
        } else {
          $flat_events
        }
        let patched_flat = $flattened | each { |h|
          let cmd = $h | get -o command | default ""
          if ($cmd | str starts-with "context-mode hook") {
            $h | upsert command ($cmd | str replace "context-mode hook" $"node ($cli) hook")
          } else {
            $h
          }
        }
        $updated_cm = $updated_cm | upsert $ev $patched_flat
      }
    }

    $hooks = $hooks | upsert "context-mode" $updated_cm
  }

  $hooks | to json | save -f $hooks_path
}

# Patch the agy context-mode plugin to use isolated v1 CLI and agy-compatible schemas
export def patch-context-mode-agy-plugin [
  cli: path
  plugin_dir: path
]: nothing -> nothing {
  let mcp_path = $plugin_dir | path join "mcp_config.json"
  if ($mcp_path | path exists) {
    open $mcp_path
      | upsert mcpServers."context-mode".command "node"
      | upsert mcpServers."context-mode".args [$cli]
      | save -f $mcp_path
  }

  for hooks_path in [($plugin_dir | path join "hooks.json"), ($plugin_dir | path join "hooks" "hooks.json")] {
    if ($hooks_path | path exists) {
      _patch-agy-hooks-file $cli $hooks_path
    }
  }

  let rule_path = $plugin_dir | path join "rules" "context-mode.md"
  if ($rule_path | path exists) and not ((open --raw $rule_path) | str starts-with "---") {
    let body = open --raw $rule_path
    $"---\ntrigger: always_on\n---\n\n($body)" | save -f $rule_path
  }
}

# Move stale OpenCode 1.x context-mode package caches into a timestamped backup dir.
export def cleanup-stale-opencode-context-mode-cache [
  --cache-dir: string = ""
  --backup-dir: string = ""
]: nothing -> record<moved: int, backup_dir: string> {
  let cache = if ($cache_dir | is-empty) { "~/.cache/opencode/packages" | path expand } else { $cache_dir }
  if not ($cache | path exists) { return { moved: 0, backup_dir: "" } }
  let stale = (glob ($cache | path join "context-mode*"))
  if ($stale | is-empty) { return { moved: 0, backup_dir: "" } }
  let bk = if ($backup_dir | is-empty) {
    let stamp = (date now | format date '%Y%m%d%H%M%S')
    "~/.context-mode/backups" | path expand | path join $"opencode-packages-($stamp)"
  } else { $backup_dir }
  mkdir $bk
  mut moved = 0
  for d in $stale {
    let res = (do { ^mv $d ($bk | path join ($d | path basename)) } | complete)
    if $res.exit_code == 0 { $moved = $moved + 1 }
  }
  { moved: $moved, backup_dir: $bk }
}

# Ensure OpenCode v2 has context-mode under mcp.servers with host node/server paths.
export def ensure-opencode-context-mode-mcp-entry [
  --config-path: string = ""
  --node-bin: string = ""
  --server-path: string = ""
]: nothing -> bool {
  let cfg = if ($config_path | is-empty) { "~/.config/opencode/opencode.json" | path expand } else { $config_path }
  if not ($cfg | path exists) { return false }
  let node = if ($node_bin | is-not-empty) { $node_bin } else {
    try { which node | get -o 0.path | default "" } catch { "" }
  }
  let server = if ($server_path | is-not-empty) { $server_path } else {
    let root = (try { ^npm root -g | str trim } catch { "" })
    if ($root | is-not-empty) { $root | path join "context-mode" "server.mjs" } else { "" }
  }
  if ($node | is-empty) or ($server | is-empty) or (not ($server | path exists)) { return false }
  let raw = (open --raw $cfg)
  let doc = (try { $raw | from json } catch { return false })
  let mcp = ($doc | get -o mcp | default {})
  let servers = ($mcp | get -o servers | default {})
  let legacy = ($mcp | get -o context-mode | default null)
  let existing = ($servers | get -o context-mode | default null)
  let base_entry = if ($existing != null) { $existing } else if ($legacy != null) { $legacy } else { { type: "local", enabled: true } }
  let entry = ($base_entry | upsert command [$node $server "--agent" "opencode"] | upsert type "local")
  let mcp_without_legacy = if ("context-mode" in ($mcp | columns)) { $mcp | reject context-mode } else { $mcp }
  let updated_doc = ($doc | upsert mcp ($mcp_without_legacy | upsert servers ($servers | upsert context-mode $entry)))
  let new_raw = ($updated_doc | to json)
  if ($new_raw != $raw) {
    $new_raw | save -f $cfg
    true
  } else {
    false
  }
}

# Update and verify the context-mode plugin inside OpenCode v2.
export def update-opencode-context-mode-plugin [] {
  if (which opencode | is-empty) { return false }
  let upd = (do { ^opencode plugin update context-mode } | complete)
  if $upd.exit_code != 0 {
    print (echo-y $"Warning updating OpenCode context-mode plugin: ($upd.stderr | str trim)")
  }
  let chk = (do { ^opencode plugin check } | complete)
  if $chk.exit_code != 0 {
    print (echo-y $"Warning: opencode plugin check failed: ($chk.stderr | str trim)")
  }
  $upd.exit_code == 0
}

# Update context-mode MCP server
export def "apps-update context-mode" [] {
  run-npm update -g context-mode

  # Update/Reinstall context-mode plugin for agy (Antigravity CLI)
  if (which agy | is-not-empty) {
    print (echo-g "Updating context-mode plugin for agy...")
    try {
      let v1_cli = (ensure-context-mode-v1)
      ^agy plugin install $"https://github.com/mksglu/context-mode/tree/v($CONTEXT_MODE_V1_VERSION)/configs/antigravity-cli"
      for dir in ["~/.gemini/config/plugins/context-mode", "~/.gemini/antigravity-cli/plugins/context-mode"] {
        let pdir = ($dir | path expand)
        if ($pdir | path exists) {
          patch-context-mode-agy-plugin $v1_cli $pdir
        }
      }
      print (echo-g "context-mode plugin for agy updated and patched.")
    } catch { |err|
      print (echo-y $"Warning: Could not update context-mode plugin for agy: ($err.msg)")
    }
  }

  # Ensure context-mode is registered in the OpenCode plugin array before updating the plugin
  let opencode_config = "~/.config/opencode/opencode.json" | path expand
  if ($opencode_config | path exists) {
    try {
      let config = open $opencode_config
      let plugins = $config | get -o plugins | default []
      if not ("context-mode" in $plugins) {
        $config | upsert plugins ($plugins | append "context-mode") | save -f $opencode_config
        print "context-mode plugin registered in ~/.config/opencode/opencode.json"
      }
    } catch { |err| print (echo-y $"Warning registering context-mode plugin: ($err.msg)") }
  }

  # Update context-mode plugin inside OpenCode v2, ensure MCP entry, clean stale package cache and reload service
  try {
    update-opencode-context-mode-plugin | ignore
    ensure-opencode-context-mode-mcp-entry | ignore
    let cleaned = (cleanup-stale-opencode-context-mode-cache)
    if $cleaned.moved > 0 {
      print (echo-g $"Moved ($cleaned.moved) stale OpenCode context-mode cache dir(s) to ($cleaned.backup_dir)")
    }
    let svc_status = (do { ^opencode service status } | complete)
    if $svc_status.exit_code == 0 {
      do { ^opencode service restart } | complete | ignore
    }
  } catch { |err|
    print (echo-y $"Warning: OpenCode context-mode plugin update/cleanup failed: ($err.msg)")
  }

  # Run context-mode repair non-interactively
  try {
    context-mode setup --repair --yes
  } catch { |err|
    print (echo-y $"Warning: context-mode setup --repair failed: ($err.msg)")
  }

  let npm_root = (try { npm root -g | str trim | path expand } catch { "" })
  let bak_path = ("/home/kira/Yandex.Disk/llms_configs/gemini-bak.md" | path expand)
  if ($npm_root | is-not-empty) {
    merge-context-mode-rules $npm_root $bak_path | ignore
  }

  # Sync the files
  update-gemini-md
  print "Global GEMINI.md and AGENTS.md files synchronized."
}

#update markdonify-mcp
export def "apps-update markdonify-mcp" [] {
  cd ~/software/markdownify-mcp
  git pull
  pnpm install
  pnpm run build
}

# Run a matlab subcommand with GNU timeout, capturing stdout.
# Handles exit 124 (timeout) as empty string; forwards stdout on other exits for parsing.
# timeout_sec: seconds before SIGTERM; verbose: print command, exit code, and stdout preview
# ponytail: uses GNU timeout (coreutils) for minimal diff; pure nushell job-spawn fallback if timeout missing
# Example: run-matlab-with-timeout ["-batch", "disp(matlabroot)"] 15 false
export def run-matlab-with-timeout [args: list<string>, timeout_sec: int, verbose: bool] {
  if $verbose {
    try { print (echo-c $"  → Trying: matlab ($args | str join ' ') \(timeout ($timeout_sec)s\)" "yellow") } catch { print $"  → Trying: matlab ($args | str join ' ') \(timeout ($timeout_sec)s\)" }
  }
  let result = try {
    with-env { DISPLAY: "", WAYLAND_DISPLAY: "", QT_QPA_PLATFORM: "xcb" } {
      run-external "timeout" $"($timeout_sec)s" "matlab" ...$args | complete
    }
  } catch {|e|
    {stdout: "", stderr: $e.msg, exit_code: 1}
  }
  if $verbose {
    print $"    exit: ($result.exit_code) stdout: ($result.stdout | str length) chars stderr: ($result.stderr | str length) chars"
    if ($result.stdout | str trim | is-not-empty) {
      print $"    stdout preview: ($result.stdout | str trim | lines | last | str trim)"
    }
  }
  if $result.exit_code == 124 {
    # timeout — but matlab may have printed root just before kill; check stdout
    let maybe = $result.stdout | str trim | lines | last | default "" | str trim
    if ($maybe | is-not-empty) and ($maybe | path exists) {
      if $verbose { try { print (echo-c $"    timed out after ($timeout_sec)s but stdout has valid root: ($maybe) — using it" "yellow") } catch { print $"    timed out after ($timeout_sec)s but stdout has root: ($maybe)" } }
      return $result.stdout | str trim
    }
    if $verbose { try { print (echo-c $"    timed out after ($timeout_sec)s" "yellow") } catch { print $"    timed out after ($timeout_sec)s" } }
    ""
  } else if $result.exit_code != 0 {
    if $verbose { try { print (echo-c $"    failed exit ($result.exit_code): ($result.stderr | str trim | lines | first | default '' | str trim)" "yellow") } catch { print $"    failed exit ($result.exit_code)" } }
    $result.stdout | str trim
  } else {
    $result.stdout | str trim
  }
}

# Detect MATLAB root with fast-path filesystem check, followed by batch/nosplash fallbacks.
# Tries: which matlab -> realpath -> parent of bin/, common R* paths, matlab -batch (timeout), retry 2x, matlab -nosplash -nodesktop (30s)
# --matlab-timeout: seconds for batch attempt if filesystem fast-paths fail (default 15); --verbose: print each attempt and preview
# Example: detect-matlab-root --matlab-timeout 15 --verbose
export def detect-matlab-root [--matlab-timeout: int = 15, --verbose] {
  # --- Fast-path 1: which matlab -> resolve symlink -> parent of bin/ ---
  if $verbose { try { print (echo-c "  → Fast-path: which matlab" "yellow") } catch { print "  → Fast-path: which matlab" } }
  let matlab_path = try { which matlab | get path.0 | str trim } catch { "" }
  if ($matlab_path | is-not-empty) {
    if $verbose { print $"    which: ($matlab_path)" }
    let real = try { run-external "realpath" $matlab_path | complete | get stdout | str trim } catch { $matlab_path }
    let real_trim = if ($real | is-empty) { $matlab_path } else { $real | str trim }
    if $verbose { print $"    realpath: ($real_trim)" }
    let candidate = ($real_trim | path dirname | path dirname)
    if $verbose { print $"    candidate root: ($candidate)" }
    if ($candidate | path exists) and (($candidate | path join "bin/matlab" | path exists) or ($candidate | path join "bin/glnxa64/MATLAB" | path exists)) {
      if $verbose { try { print (echo-g $"  ✓ Found via which: ($candidate)") } catch { print $"  ✓ Found via which: ($candidate)" } }
      return $candidate
    }
    # also try direct parent without realpath (in case realpath failed)
    let candidate2 = ($matlab_path | path dirname | path dirname)
    if ($candidate2 != $candidate) and ($candidate2 | path exists) and (($candidate2 | path join "bin/matlab" | path exists)) {
      if $verbose { try { print (echo-g $"  ✓ Found via which \(direct\): ($candidate2)") } catch { print $"  ✓ Found via which \(direct\): ($candidate2)" } }
      return $candidate2
    }
  } else {
    if $verbose { try { print (echo-c "    which matlab: not found" "yellow") } catch { print "    which matlab: not found" } }
  }

  # --- Fast-path 2: common install paths + glob for any R* ---
  if $verbose { try { print (echo-c "  → Fast-path: common install paths" "yellow") } catch { print "  → Fast-path: common install paths" } }
  mut candidates = [
    ("/usr/local/MATLAB/R2026a" | path expand)
    ("/opt/MATLAB/R2026a" | path expand)
    ("~/MATLAB/R2026a" | path expand)
  ]
  for g in ["/usr/local/MATLAB/R*", "/opt/MATLAB/R*", "~/MATLAB/R*"] {
    try {
      let expanded = glob ($g | path expand) | where {|p| ($p | path join "bin/matlab" | path exists) } | sort | reverse
      for p in $expanded { if $p not-in $candidates { $candidates = $candidates | append $p } }
    } catch {}
  }
  for c in $candidates {
    if $verbose { print $"    checking: ($c)" }
    if ($c | path exists) and ($c | path join "bin/matlab" | path exists) {
      if $verbose { try { print (echo-g $"  ✓ Found via common path: ($c)") } catch { print $"  ✓ Found via common path: ($c)" } }
      return $c
    }
  }

  # --- Fallback 1: matlab -nodisplay -batch with configured timeout ---
  if $verbose { try { print (echo-c "  → Fallback: matlab -nodisplay -batch" "yellow") } catch { print "  → Fallback: matlab -nodisplay -batch" } }
  let batch_cmd = "setenv('SHELL','/bin/bash'); disp(matlabroot)"
  let out1 = run-matlab-with-timeout ["-nodisplay", "-batch", $batch_cmd] $matlab_timeout $verbose
  let root1 = if ($out1 | is-empty) { "" } else { $out1 | str trim | lines | last | str trim }
  if ($root1 | is-not-empty) and ($root1 | path exists) {
    if $verbose { try { print (echo-g $"  ✓ Found via batch: ($root1)") } catch { print $"  ✓ Found via batch: ($root1)" } } else { try { print (echo-g $"  ✓ Found via batch fallback: ($root1)") } catch { print $"  ✓ Found via batch fallback: ($root1)" } }
    return $root1
  }
  if $verbose and ($root1 | is-not-empty) {
    try { print (echo-c $"  ⚠ Batch returned non-existent path: ($root1)" "yellow") } catch { print $"  ⚠ Batch returned non-existent path: ($root1)" }
  }

  # --- Fallback 2: Retry matlab -nodisplay -batch with 2x timeout ---
  let retry_timeout = $matlab_timeout * 2
  try { print (echo-c $"  ⚠ Timeout or empty after ($matlab_timeout)s, retrying with ($retry_timeout)s..." "yellow") } catch { print $"  ⚠ Timeout or empty after ($matlab_timeout)s, retrying with ($retry_timeout)s..." }
  let out2 = run-matlab-with-timeout ["-nodisplay", "-batch", $batch_cmd] $retry_timeout $verbose
  let root2 = if ($out2 | is-empty) { "" } else { $out2 | str trim | lines | last | str trim }
  if ($root2 | is-not-empty) and ($root2 | path exists) {
    if $verbose { try { print (echo-g $"  ✓ Found via batch retry: ($root2)") } catch { print $"  ✓ Found via batch retry: ($root2)" } } else { try { print (echo-g $"  ✓ Found via batch retry fallback: ($root2)") } catch { print $"  ✓ Found via batch retry fallback: ($root2)" } }
    return $root2
  }

  # --- Fallback 3: matlab -nosplash -nodisplay -r with 30s timeout ---
  if $verbose { try { print (echo-c "  → Fallback: matlab -nosplash -nodisplay (30s)" "yellow") } catch { print "  → Fallback: matlab -nosplash -nodisplay (30s)" } } else { try { print (echo-c "  → Fallback: matlab -nosplash -nodisplay..." "yellow") } catch { print "  → Fallback: matlab -nosplash -nodisplay..." } }
  let r_cmd = "setenv('SHELL','/bin/bash'); disp(matlabroot); quit"
  let out3 = run-matlab-with-timeout ["-nosplash", "-nodisplay", "-r", $r_cmd] 30 $verbose
  let root3 = if ($out3 | is-empty) { "" } else { $out3 | str trim | lines | last | str trim }
  if ($root3 | is-not-empty) and ($root3 | path exists) {
    if $verbose { try { print (echo-g $"  ✓ Found via nosplash: ($root3)") } catch { print $"  ✓ Found via nosplash: ($root3)" } } else { try { print (echo-g $"  ✓ Found via nosplash fallback: ($root3)") } catch { print $"  ✓ Found via nosplash fallback: ($root3)" } }
    return $root3
  }

  # --- All failed ---
  ""
}

# Normalizes MATLAB MCP args/command arrays to enforce lazy startup and disable telemetry
export def normalize-matlab-mcp-args [
	args: list<string>
	matlab_root: string = ""
]: nothing -> list<string> {
	mut out = []
	mut skip_next = false
	mut replace_root_next = false
	mut saw_startup = false
	mut saw_telemetry = false

	for token in $args {
		if $skip_next {
			$skip_next = false
			if not ($token | str starts-with "-") {
				continue
			}
		}
		if $replace_root_next {
			$out = ($out | append $matlab_root)
			$replace_root_next = false
			continue
		}
		if ($token | str starts-with "--matlab-root=") and ($matlab_root | is-not-empty) {
			$out = ($out | append $"--matlab-root=($matlab_root)")
			continue
		}
		if ($token == "--matlab-root") and ($matlab_root | is-not-empty) {
			$out = ($out | append $token)
			$replace_root_next = true
			continue
		}
		if ($token | str starts-with "--initialize-matlab-on-startup=") {
			if not $saw_startup {
				$out = ($out | append "--initialize-matlab-on-startup=false")
				$saw_startup = true
			}
			continue
		}
		if $token == "--initialize-matlab-on-startup" {
			$skip_next = true
			if not $saw_startup {
				$out = ($out | append "--initialize-matlab-on-startup=false")
				$saw_startup = true
			}
			continue
		}
		if ($token | str starts-with "--disable-telemetry=") {
			if not $saw_telemetry {
				$out = ($out | append "--disable-telemetry=true")
				$saw_telemetry = true
			}
			continue
		}
		if $token == "--disable-telemetry" {
			$skip_next = true
			if not $saw_telemetry {
				$out = ($out | append "--disable-telemetry=true")
				$saw_telemetry = true
			}
			continue
		}
		$out = ($out | append $token)
	}

	if not $saw_startup {
		$out = ($out | append "--initialize-matlab-on-startup=false")
	}
	if not $saw_telemetry {
		$out = ($out | append "--disable-telemetry=true")
	}
	$out
}

# Normalizes existing matlab MCP entries in live agent configs without injecting where absent
export def patch-matlab-mcp-live-configs [
	home_dir: string = ""
	matlab_root: string = ""
]: nothing -> list<record> {
	let base = if ($home_dir | is-not-empty) {
		$home_dir | path expand
	} else {
		"~" | path expand
	}
	let targets = [
		{ path: ($base | path join ".gemini" "settings.json"),                   style: "mcpServers" }
		{ path: ($base | path join ".gemini" "antigravity-cli" "settings.json"), style: "mcpServers" }
		{ path: ($base | path join ".gemini" "config" "mcp_config.json"),        style: "mcpServers" }
		{ path: ($base | path join ".gemini" "antigravity" "mcp_config.json"),   style: "mcpServers" }
		{ path: ($base | path join ".config" "opencode" "opencode.json"),        style: "mcp" }
		{ path: ($base | path join ".claude.json"),                              style: "mcpServers" }
	]
	$targets | each { |t|
		if not ($t.path | path exists) {
			null
		} else {
			try {
				let data = (open $t.path)
				if $t.style == "mcpServers" {
					if ($data | get -o mcpServers.matlab.args | is-not-empty) {
						let old_args = ($data | get mcpServers.matlab.args)
						let new_args = (normalize-matlab-mcp-args $old_args $matlab_root)
						if $new_args != $old_args {
							$data | update mcpServers.matlab.args $new_args | collect | save --force $t.path
							{ path: $t.path, status: "updated" }
						} else {
							{ path: $t.path, status: "unchanged" }
						}
					} else {
						null
					}
				} else {
					if ($data | get -o mcp.servers.matlab.command | is-not-empty) {
						let old_cmd = ($data | get mcp.servers.matlab.command)
						let new_cmd = (normalize-matlab-mcp-args $old_cmd $matlab_root)
						if $new_cmd != $old_cmd {
							$data | update mcp.servers.matlab.command $new_cmd | collect | save --force $t.path
							{ path: $t.path, status: "updated" }
						} else {
							{ path: $t.path, status: "unchanged" }
						}
					} else if ($data | get -o mcp.matlab.command | is-not-empty) {
						let old_cmd = ($data | get mcp.matlab.command)
						let new_cmd = (normalize-matlab-mcp-args $old_cmd $matlab_root)
						if $new_cmd != $old_cmd {
							$data | update mcp.matlab.command $new_cmd | collect | save --force $t.path
							{ path: $t.path, status: "updated" }
						} else {
							{ path: $t.path, status: "unchanged" }
						}
					} else {
						null
					}
				}
			} catch { |err|
				{ path: $t.path, status: $"error: ($err.msg)" }
			}
		}
	} | compact
}

#update/install matlab-agentic-toolkit (new method: simulink-agentic-toolkit.mltbx)
export def "apps-update matlab-agentic-toolkit" [
	--matlab-timeout: int = 15,
	--interactive(-i),
	--non-interactive(-n),
	--verbose(-v)
] {
	let linux_backup = $env.MY_ENV_VARS.linux_backup
	let mcp_bin_dir      = ("~/.matlab/agentic-toolkits/bin" | path expand)
	let mcp_binary       = ($mcp_bin_dir | path join "matlab-mcp-server")
	let mcp_binary_tmp   = "/tmp/matlab-mcp-server"
	let mcp_bin_url      = "https://github.com/matlab/matlab-mcp-server/releases/latest/download/matlab-mcp-server-linux-x64"
	let mcp_toolbox_url  = "https://github.com/matlab/matlab-mcp-server/releases/latest/download/MATLABMCPServerToolbox.mltbx"
	let mcp_toolbox_tmp  = "/tmp/MATLABMCPServerToolbox.mltbx"
	let mcp_releases_api = "https://api.github.com/repos/matlab/matlab-mcp-server/releases/latest"
	let config_json      = ("~/.matlab/agentic-toolkits/config.json" | path expand)
	let installer_url    = "https://github.com/matlab/simulink-agentic-toolkit/releases/latest/download/simulink-agentic-toolkit.mltbx"
	let installer_tmp    = "/tmp/simulink-agentic-toolkit.mltbx"
	let old_clone        = ("~/software/matlab-agentic-toolkit" | path expand)

	# Agent settings files to manage (key: file name, value: mcp key style)
	let agent_files = [
		{file: "settings_gemini.json",      style: "mcpServers"}
		{file: "settings_antigravity.json", style: "mcpServers"}
		{file: "settings_claude.json",      style: "mcpServers"}
		{file: "settings_opencode.json",    style: "mcp"}
	]

	# --- FR1: Dynamic MATLAB root detection (with timeout, retry, fallback) ---
	print (echo-c "\n⚙  Detecting MATLAB root..." "cyan")
	if $verbose { print (echo-c $"  timeout: ($matlab_timeout)s, verbose: on" "cyan") }
	let matlab_root = if $verbose {
	  detect-matlab-root --matlab-timeout $matlab_timeout --verbose
	} else {
	  detect-matlab-root --matlab-timeout $matlab_timeout
	}
	if ($matlab_root | is-empty) {
		let t2 = $matlab_timeout * 2
		return-error $"MATLAB root detection failed. Tried: batch 1 (($matlab_timeout)s), batch retry (($t2)s), which matlab, common paths \(/usr/local/MATLAB/R*, /opt/MATLAB/R*, ~/MATLAB/R*\), nosplash \(30s\). Check: 'matlab' in PATH, license server reachable, run 'matlab -nodesktop' manually for diagnostics. Use -v for verbose output."
	}
	print (echo-g $"   → MATLAB root: ($matlab_root)")

	# --- FR2: Download installer add-on and MCP toolbox ---
	print (echo-c "\n⬇  Downloading simulink-agentic-toolkit.mltbx..." "cyan")
	try {
		http get $installer_url | save --force $installer_tmp
	} catch {
		return-error $"Failed to download installer from ($installer_url). Check your internet connection."
	}

	print (echo-c "\n⬇  Downloading MATLABMCPServerToolbox.mltbx..." "cyan")
	try {
		http get $mcp_toolbox_url | save --force $mcp_toolbox_tmp
	} catch {
		return-error $"Failed to download MCP toolbox from ($mcp_toolbox_url). Check your internet connection."
	}

	# --- FR2.1: Ensure MCP binary is staged before calling setupAgenticToolkit ---
	# Staged to /tmp/matlab-mcp-server so MATLAB copyfile source and destination are unique
	if not ($mcp_binary_tmp | path exists) {
		if ($mcp_binary | path exists) {
			try { cp --force $mcp_binary $mcp_binary_tmp } catch {}
		} else {
			print (echo-c "\n⬇  MCP binary not found — downloading before setup..." "cyan")
			try {
				http get $mcp_bin_url | save --force $mcp_binary_tmp
				run-external "chmod" "+x" $mcp_binary_tmp
				print (echo-g $"   → Staged MCP binary to ($mcp_binary_tmp)")
			} catch {
				return-error $"Failed to download MCP binary from ($mcp_bin_url). Check internet connection."
			}
		}
	}

	# --- FR3: setupAgenticToolkit — defaults to non-interactive mode ---
	# Skills install to ~/.agents/skills/ system-wide — available to ALL agents.
	let is_installed = ($config_json | path exists)
	let action = if $is_installed { "update" } else { "install" }
	let prompt_param = if ($interactive and not $non_interactive) { "Prompt=true, " } else { "Prompt=false, " }

	# Clear stale Extensible Platform Framework runtime caches to prevent futex deadlocks
	try {
		let stale_caches = (glob "~/.matlab/R*/epfwk_cache*.json")
		for c in $stale_caches {
			try { rm --force $c } catch {}
		}
	} catch {}

	let shebang = "setenv('SHELL','/bin/bash'); "
	let base_matlab_cmd = (
		$shebang +
		"matlab.addons.install('" + $installer_tmp + "', true); " +
		"setupAgenticToolkit('" + $action + "', " +
		$prompt_param +
		"MCPServerLocation='" + $mcp_binary_tmp + "', " +
		"MCPToolboxLocation='" + $mcp_toolbox_tmp + "');"
	)

	if ($interactive and not $non_interactive) {
		print (echo-c $"\n🔧  Running setupAgenticToolkit\('($action)'\) interactively in terminal..." "cyan")
		print (echo-c "    Select skill groups when prompted (Enter = all)." "yellow")
		let setup_cmd = ($base_matlab_cmd + " exit")
		with-env { DISPLAY: "", WAYLAND_DISPLAY: "", QT_QPA_PLATFORM: "xcb" } {
			run-external "matlab" "-nosplash" "-nodisplay" "-r" $setup_cmd
		}
	} else {
		print (echo-c $"\n🔧  Running setupAgenticToolkit\('($action)'\) non-interactively to refresh skills..." "cyan")
		let setup_cmd = $base_matlab_cmd
		with-env { DISPLAY: "", WAYLAND_DISPLAY: "", QT_QPA_PLATFORM: "xcb" } {
			run-external "matlab" "-nodisplay" "-batch" $setup_cmd
		}
	}

	try { rm $installer_tmp } catch {}
	try { rm $mcp_toolbox_tmp } catch {}
	try { rm $mcp_binary_tmp } catch {}



	# --- FR2.5: MCP binary version check / update ---
	# (Binary is guaranteed present at this point via FR2.1 or prior run)
	print (echo-c "\n📦  Checking MATLAB MCP Server binary version..." "cyan")

	# Fetch latest version tag from GitHub API
	let latest_tag = try {
		http get $mcp_releases_api | get tag_name | str trim
	} catch {
		print (echo-c "   ⚠ Could not fetch latest MCP server version from GitHub (rate limit or offline). Skipping remote check." "yellow")
		""
	}

	let current_ver = try {
		run-external $mcp_binary "--version" | complete | get stdout | str trim
	} catch { "" }

	if ($latest_tag | is-not-empty) and ($current_ver | is-not-empty) {
		# Extract version number from output (e.g. "matlab-mcp-server v0.11.2" → "v0.11.2")
		let current_tag = ($current_ver | split row " " | last | str trim)
		print (echo-g $"   Current: ($current_tag)  Latest: ($latest_tag)")

		if $current_tag != $latest_tag {
			print (echo-c ("   ⬆ Update available: " + $current_tag + " → " + $latest_tag + ". Updating...") "yellow")
			try {
				http get $mcp_bin_url | save --force $mcp_binary
				run-external "chmod" "+x" $mcp_binary
				print (echo-g $"   → MCP server binary updated to ($latest_tag)")
			} catch {
				print (echo-c $"   ⚠ Failed to download updated binary. Keeping current ($current_tag)." "yellow")
			}
		} else {
			print (echo-g $"   ✓ MCP server binary is up to date ($current_tag)")
		}
	} else if ($current_ver | is-not-empty) {
		let current_tag = ($current_ver | split row " " | last | str trim)
		print (echo-g $"   ✓ Binary present at ($mcp_binary) \(version: ($current_tag)\). Remote check was skipped.")
	} else {
		print (echo-c $"   ⚠ Binary present at ($mcp_binary), but could not determine version." "yellow")
	}

	# --- FR1 (post-install): Re-detect MATLAB root in case version changed ---
	let matlab_root_final = if $verbose {
	  detect-matlab-root --matlab-timeout $matlab_timeout --verbose
	} else {
	  detect-matlab-root --matlab-timeout $matlab_timeout
	}
	let active_root = if ($matlab_root_final | is-empty) { $matlab_root } else { $matlab_root_final }

	# --- FR4: MCP configuration verification & update ---
	print (echo-c "\n🔍  Checking MCP configuration in agent settings files..." "cyan")

	mut mcp_summary = []

	for row in $agent_files {
		let file_path = ($linux_backup | path join $row.file)
		if not ($file_path | path exists) {
			$mcp_summary = ($mcp_summary | append {file: $row.file, status: "⚠ FILE NOT FOUND"})
			continue
		}

		let data = open $file_path

		if $row.style == "mcpServers" {
			# Format: { mcpServers: { matlab: { command: "...", args: ["--matlab-root", "<root>", ...] } } }
			if ($data | get -o mcpServers.matlab | is-not-empty) {
				let old_args = ($data | get mcpServers.matlab.args)
				let final_args = (normalize-matlab-mcp-args $old_args $active_root)
				$data | update mcpServers.matlab.args $final_args | collect | save --force $file_path
				$mcp_summary = ($mcp_summary | append {file: $row.file, status: "✓ Updated (startup=false, telemetry disabled)"})
			} else {
				# Add fresh entry
				let new_entry = {
					command: $mcp_binary
					args: [
						"--matlab-root", $active_root,
						"--initialize-matlab-on-startup=false",
						"--matlab-display-mode=nodesktop",
						"--matlab-session-mode=auto",
						"--disable-telemetry=true",
						"--initial-working-folder=${PWD}"
					]
				}
				$data | upsert mcpServers.matlab $new_entry | save --force $file_path
				$mcp_summary = ($mcp_summary | append {file: $row.file, status: "✓ Added matlab MCP entry"})
			}
		} else {
			# opencode canonical format: mcp.servers.matlab (legacy flat mcp.matlab fallback)
			let mcp_cols = ($data | get -o mcp | default {} | columns)
			let nested = (($mcp_cols | is-empty) or ("servers" in $mcp_cols))
			let existing = if $nested { $data | get -o mcp.servers.matlab } else { $data | get -o mcp.matlab }
			if ($existing | is-not-empty) {
				let old_cmd = ($existing | get -o command | default [])
				let final_cmd = (normalize-matlab-mcp-args $old_cmd $active_root)
				if $nested {
					$data | update mcp.servers.matlab.command $final_cmd | collect | save --force $file_path
				} else {
					$data | update mcp.matlab.command $final_cmd | collect | save --force $file_path
				}
				$mcp_summary = ($mcp_summary | append {file: $row.file, status: "✓ Updated (startup=false, telemetry disabled)"})
			} else {
				# Add fresh entry
				let new_entry = {
					type: "local"
					command: [
						$mcp_binary,
						"--matlab-root", $active_root,
						"--initialize-matlab-on-startup=false",
						"--matlab-display-mode=nodesktop",
						"--matlab-session-mode=auto",
						"--disable-telemetry=true",
						"--initial-working-folder=${PWD}"
					]
					enabled: true
				}
				if $nested {
					$data | upsert mcp.servers.matlab $new_entry | save --force $file_path
				} else {
					$data | upsert mcp.matlab $new_entry | save --force $file_path
				}
				$mcp_summary = ($mcp_summary | append {file: $row.file, status: "✓ Added matlab MCP entry"})
			}
		}
	}

	# --- FR4.1: Normalize existing live agent configs written/touched by setupAgenticToolkit ---
	let live_patched = (patch-matlab-mcp-live-configs "" $active_root)
	for r in $live_patched {
		if $r.status == "updated" {
			print (echo-g $"   → ($r.path): normalized matlab MCP flags \(startup=false, telemetry disabled\)")
		} else if $r.status == "unchanged" {
			print (echo-g $"   → ($r.path): matlab MCP flags already normalized")
		}
	}

	# --- FR5: Final status message ---
	print (echo-c "\n╔═══════════════════════════════════════╗" "green")
	print (echo-c $"║  MATLAB Agentic Toolkit — ($action | str uppercase) done  " "green")
	print (echo-c "╚═══════════════════════════════════════╝" "green")
	print (echo-g $"\n  MATLAB root : ($active_root)")
	print (echo-g $"  Action      : ($action)")
	print (echo-c "\n  MCP Settings:" "cyan")
	for s in $mcp_summary {
		print (echo-g $"    ($s.file) → ($s.status)")
	}

}

#configure MATLAB Agentic Toolkit skill groups and agent platforms interactively
#runs setupAgenticToolkit('configure') in -nodisplay mode to select agents and skill groups
#without re-downloading or re-installing the full toolkit
export def "matlab configure-skills" [] {
	let mcp_binary     = ("~/.matlab/agentic-toolkits/bin/matlab-mcp-server" | path expand)
	let mcp_toolbox    = ("~/.matlab/agentic-toolkits/toolbox/MATLABMCPServerToolbox.mltbx" | path expand)

	# Verify setupAgenticToolkit is available (toolkit must be installed first)
	let config_json = ("~/.matlab/agentic-toolkits/config.json" | path expand)
	if not ($config_json | path exists) {
		return-error "MATLAB Agentic Toolkit not installed yet. Run `apps-update matlab-agentic-toolkit` first."
	}

	# Clear stale Extensible Platform Framework runtime caches to prevent futex deadlocks
	try {
		let stale_caches = (glob "~/.matlab/R*/epfwk_cache*.json")
		for c in $stale_caches {
			try { rm --force $c } catch {}
		}
	} catch {}

	# Build the configure command — pass local binary/toolbox paths to avoid re-downloading
	let configure_cmd = (
		"setenv('SHELL', '/bin/bash'); " +
		"setupAgenticToolkit('configure'" +
		(if ($mcp_binary | path exists) { ", MCPServerLocation='" + $mcp_binary + "'" } else { "" }) +
		(if ($mcp_toolbox | path exists) { ", MCPToolboxLocation='" + $mcp_toolbox + "'" } else { "" }) +
		"); exit"
	)

	print (echo-c "\n🔧  Running setupAgenticToolkit('configure') interactively in terminal..." "cyan")
	print (echo-c "    Select agent platforms and skill groups when prompted." "yellow")
	print (echo-c "    (select Gemini CLI and OpenCode/Antigravity when prompted)\n" "yellow")

	with-env { DISPLAY: "", WAYLAND_DISPLAY: "", QT_QPA_PLATFORM: "xcb" } {
		run-external "matlab" "-nosplash" "-nodisplay" "-r" $configure_cmd
	}

	# Re-apply lazy startup & telemetry flags across live agent configs (setupAgenticToolkit may reset them)
	let live_patched = (patch-matlab-mcp-live-configs)
	for r in $live_patched {
		if $r.status == "updated" {
			print (echo-g $"\n   → ($r.path): normalized matlab MCP flags \(startup=false, telemetry disabled\)")
		}
	}

	print (echo-g "\n✓  Skill group configuration complete.")
}


# Extract candidate app name from todo text
def get-app-name-from-todo [text: string] {
  let parts = $text | str lowercase | split row -r '[\s\-_:(),\+]+'
  let ignore_words = ["release", "releases", "released", "version", "update", "updates", "updated", "of", "new", "deb", "cli", "font", "to", "for", "and", "the", "a", "app", "software", "from", "github", "mcp", "server", "lsp", "stable", "latest", "current", "amd64"]
  let candidates = $parts | where {|w| (($w | str trim) != "") and ($w not-in $ignore_words) and ($w !~ '^\d+(\.\d+)*$') and ($w !~ '^v\d+') }
  $candidates
}

# Check if an app is installed on the system
# Exported for testability (used by apps-update from-todos and tests).
export def is-app-installed [app_name: string]: nothing -> bool {
  let mappings = {
    chrome: ["google-chrome", "google-chrome-stable", "chrome"]
    earth: ["google-earth-pro", "google-earth"]
    nushell: ["nu", "nushell"]
    yandex: ["yandex-disk", "yandex-browser", "yandex"]
    taskerpermissions: ["adb"]
    myffmpeg: ["ffmpeg"]
    gemini: ["gemini"]
    agy: ["agy", "antigravity", "antigravity-cli"]
    agy-daemon: ["agy-daemon", "agy-remote-control"]
    rtk: ["rtk"]
    pandoc: ["pandoc", "pandoc-cli"]
    ripgrep: ["rg", "ripgrep"]
    fd: ["fd", "fdfind"]
    bat: ["bat", "batcat"]
    eza: ["eza"]
    zed: ["zed", "zed-editor"]
    ghostty: ["ghostty"]
    wallust: ["wallust"]
    hyprlock: ["hyprlock"]
    awww: ["awww"]
    "open-code": ["opencode", "open-code"]
    "mermaid-cli": ["mmdc", "mermaid-cli"]
    "mermaid-ascii": ["mermaid-ascii", "mmdc"]
    "pandoc-cross-ref": ["pandoc-crossref", "pandoc-cross-ref"]
    "ollama-models": ["ollama"]
    "fast-cli": ["fast"]
    mpris: ["playerctl", "mpris"]
    matlab: ["matlab"]
    "matlab-lsp": ["matlab_ls", "matlab-lsp", "mlsp"]
    scrcpy: ["scrcpy"]
    ddgr: ["ddgr"]
    rclone: ["rclone"]
    fzf: ["fzf"]
    glow: ["glow"]
    tldr: ["tldr", "tealdeer"]
    ttyplot: ["ttyplot"]
    obsidian: ["obsidian"]
    ox: ["ox"]
    ollama: ["ollama"]
    timg: ["timg"]
    cariddi: ["cariddi"]
    gowall: ["gowall"]
    linecast: ["linecast"]
    nvitop: ["nvitop"]
    termframe: ["termframe"]
    vivaldi: ["vivaldi", "vivaldi-stable"]
    cliamp: ["cliamp"]
    sejda: ["sejda-console", "sejda"]
    cmdg: ["cmdg"]
    reader: ["reader"]
    subliminal: ["subliminal"]
    yewtube: ["yt", "yewtube"]
    maestral: ["maestral"]
    nchat: ["nchat"]
    oxicord: ["oxicord"]
    "context-mode": ["ctx", "context-mode"]
    "markdonify-mcp": ["markdonify", "markdonify-mcp"]
    "matlab-agentic-toolkit": ["mat", "matlab-agentic-toolkit"]
    "notebooklm-mcp": ["notebooklm-mcp", "nlm"]
    "gemini-notebook-mcp": ["notebooklm-mcp", "nlm"]
    "gemini-notebook-mcp-cli": ["notebooklm-mcp", "nlm"]
    "overleaf-mcp": ["overleaf-latex-mcp", "ols", "overleaf-mcp-launcher"]
    "overleaf-latex-mcp": ["overleaf-latex-mcp", "ols", "overleaf-mcp-launcher"]
    "overleaf-sync": ["ols"]
    "yt-x": ["yt-x", "ytx"]
  }

  if $app_name == "agy-daemon" or $app_name == "agy-remote-control" {
    if ("~/.config/systemd/user/agy-remote-control.service" | path exists) and (which agy | is-not-empty) {
      return true
    }
  }

  let candidates = if ($app_name in ($mappings | columns)) {
    $mappings | get $app_name
  } else {
    [$app_name]
  }

  for c in $candidates {
    if (which $c | is-not-empty) {
      return true
    }
  }

  for c in $candidates {
    if (help commands | get name | where {|n| ($n == $c) and (not ($n | str starts-with "apps-update "))} | is-not-empty) {
      return true
    }
  }

  if $app_name == "matlab-lsp" and ("~/software/MATLAB-language-server" | path exists) {
    return true
  }

  false
}

# Patterns that mean an update failed because the app (or a prerequisite) is absent.
# Keep these specific: a bare "not installed" also appears in install attempts that
# later fail for unrelated reasons (e.g. "ttt is not installed. Installing...").
const NOT_INSTALLED_SIGNATURES = [
  "unable to locate package"
  "has no installation candidate"
  "no installation candidate"
  "target not found"
  "package not found"
  "could not find package"
  "no such package"
  "cannot find package"
  "could not find `"
  "could not find a version that satisfies"
  "not found - get"
  "command not found"
  "matlab root detection failed"
]

# Returns the matched not-installed signature (audit trail) or "" when unrelated.
export def not-installed-failure [log: string]: nothing -> string {
  let haystack = ($log | str lowercase)
  $NOT_INSTALLED_SIGNATURES | where {|sig| $haystack | str contains $sig } | first | default ""
}

const NON_APP_TODO_PATTERNS = [
  '^review cachyos drift draft\b'
  '^failed to update\b'
  '^link-skills(\s|$)'
  '^quemar iso\b'
]

# Return true for operational or manual-review Habitica todos that share the
# software-updates-<host> tag but are not app update notifications.
export def is-non-app-todo [text: string]: nothing -> bool {
  let norm = ($text | str trim | str lowercase)
  if ($norm | is-empty) { return false }
  $NON_APP_TODO_PATTERNS | any {|pat| $norm =~ $pat }
}

# Return true only when an unmatched todo explicitly looks like a software
# update or release notification (safe to auto-complete when absent).
export def is-software-update-todo [text: string]: nothing -> bool {
  let norm = ($text | str trim | str lowercase)
  if ($norm | is-empty) { return false }
  (
    ($norm | str contains "apps-update ")
    or ($norm =~ '\[[^\]]+/[^\]]+\]')
    or ($norm =~ '\brelease(s|d)?\b')
    or ($norm =~ '^(update|upgrade)\s+')
  )
}

# Pure decision classifier for unmatched todos in apps-update from-todos.
export def classify-unmatched-todo [text: string, app_installed: bool]: nothing -> string {
  if (is-non-app-todo $text) {
    "skip-non-app"
  } else if $app_installed {
    "unmatched-installed"
  } else if (is-software-update-todo $text) {
    "complete-not-installed"
  } else {
    "leave-unrecognized"
  }
}

#update apps from habitica todos
export def "apps-update from-todos" [--dry-run, --skip-sudo] {
  let hostname = sys host | get hostname
  let label = $"software-updates-($hostname)"

  let todos = h ls todos | select _id text tags label_name completed | flatten | where completed == false

  let label_todos = $todos | where label_name =~ $label

  let release_todos = $todos | where text =~ "Release" and label_name !~ $label

  if ($label_todos | is-empty) and ($release_todos | is-empty) {
    print "No pending software update todos found."
    return
  }

  let all_todos = $label_todos | append $release_todos

  # Get apps-update commands name and description
  let commands_info = help commands | find -n "apps-update " | select name description
    | where {|c| $c.name !~ "install" and $c.name != "apps-update help" and $c.name != "apps-update"}
    | each {|c|
        let sub_name = $c.name | ansi strip | str replace "apps-update " ""
        let desc = $c.description | default "" | ansi strip | str lowercase
        let clean_desc = ($desc
          | str replace -r '^(update/install|update|install|upgrade)\s+' ''
          | str replace -r '\s*\(.*?\)' ''
          | str replace -r '\s+(deb|cli|font|lsp server|mcp server|server)$' ''
          | str trim)
        {name: $sub_name, clean_desc: $clean_desc}
      }

  # Match todos against command name and description
  mut matched = []
  mut unmatched_installed = []
  mut skipped_non_app = []

  for todo in $all_todos {
    if (is-non-app-todo $todo.text) {
      $skipped_non_app = ($skipped_non_app | append $todo)
      continue
    }

    let text_lower = $todo.text | str lowercase
    let found = $commands_info | where {|c|
      let n = $c.name
      let d = $c.clean_desc
      (($text_lower | str contains $n) or ($text_lower | str contains ($n | str replace -a "-" " ")) or ($text_lower | str contains ($n | str replace -a "-" "")) or (($text_lower | str replace -a "-" "") | str contains $n) or (($text_lower | str replace -a "-" " ") | str contains $n) or ($d != "" and (($text_lower | str contains $d) or ($text_lower | str contains ($d | str replace -a "-" " ")) or ($text_lower | str contains ($d | str replace -a "-" "")) or (($text_lower | str replace -a "-" "") | str contains $d) or (($text_lower | str replace -a "-" " ") | str contains $d))))
    } | sort-by {|c| $c.name | str length} --reverse

    if ($found | is-not-empty) {
      let matched_cmd = $found | first
      let cmd_name = $matched_cmd.name
      
      # Check if the app is installed
      if (is-app-installed $cmd_name) {
        $matched = $matched | append {todo_text: $todo.text, todo_id: $todo._id, update_command: $cmd_name}
      } else {
        if not $dry_run {
          print $"(ansi yellow)App '($cmd_name)' is not installed on this system. Marking todo '($todo.text)' as completed.(ansi reset)"
          h complete-todos --ids [$todo._id]
        } else {
          print $"(ansi yellow)[Dry Run] App '($cmd_name)' is not installed. Would mark todo '($todo.text)' as completed.(ansi reset)"
        }
      }
    } else {
      # Unmatched todo: extract candidate app names
      let candidates = get-app-name-from-todo $todo.text
      mut app_installed = false
      for cand in $candidates {
        if (is-app-installed $cand) {
          $app_installed = true
          break
        }
      }

      match (classify-unmatched-todo $todo.text $app_installed) {
        "unmatched-installed" => {
          $unmatched_installed = ($unmatched_installed | append $todo)
        }
        "complete-not-installed" => {
          # App is not installed on the system, mark the todo as done
          if not $dry_run {
            print $"(ansi yellow)App is not installed on this system. Marking todo '($todo.text)' as completed.(ansi reset)"
            h complete-todos --ids [$todo._id]
          } else {
            print $"(ansi yellow)[Dry Run] App is not installed. Would mark todo '($todo.text)' as completed.(ansi reset)"
          }
        }
        _ => {
          $skipped_non_app = ($skipped_non_app | append $todo)
        }
      }
    }
  }

  $matched = $matched | uniq-by update_command

  if $skip_sudo {
    let sudo_cmds = (help commands
      | where {|c| ($c.name =~ '^apps-update ') and (($c.category? | default '') == 'sudo')}
      | get name
      | each {|n| $n | str replace 'apps-update ' ''})
    $matched = ($matched | where update_command not-in $sudo_cmds)
  }

  if ($matched | is-empty) {
    if ($unmatched_installed | is-not-empty) {
      print "Found software update todos but no matching update commands."
      print "Pending updates for installed apps without a command:"
      print ($unmatched_installed | select text | table)
    } else {
      print "No pending software update todos for installed apps found."
    }
    if ($skipped_non_app | is-not-empty) {
      print "\nSkipped non-app / unrecognized todos (left pending on Habitica):"
      print ($skipped_non_app | select text | table)
    }
    return
  }

  if $dry_run {
    print $"\nDry run — ($matched | length) (if ($matched | length) == 1 { "update" } else { "updates" }) matched:"
    print ($matched | select todo_text update_command | table)
    if ($skipped_non_app | is-not-empty) {
      print "\nSkipped non-app / unrecognized todos (left pending on Habitica):"
      print ($skipped_non_app | select text | table)
    }
    return
  }

  mut results = []
  for todo in $matched {
    print $"(ansi green)Updating ($todo.update_command)...(ansi reset)"
    let temp_file = mktemp
    let log_file = mktemp
    # Wrap the apps-update call with try/catch and explicit exit so the nu process
    # exit code reliably reflects success (0) or failure (1). Without this, the
    # nu process may exit non-zero even after a successful update when the last
    # external command in the subcommand returns a non-zero status code.
    let nu_script = ("try { apps-update " + $todo.update_command + "; exit 0 } catch { exit 1 }")
    # tee keeps the live output while capturing it for failure classification;
    # ${PIPESTATUS[0]} preserves the nu exit code ($? would be tee's status).
    let update_cmd = ("nu --config ~/.config/nushell/config.nu --env-config ~/.config/nushell/env.nu -c '" + $nu_script + "' 2>&1 | tee " + $log_file + "; echo ${PIPESTATUS[0]} > " + $temp_file)
    run-external "bash" "-c" $update_cmd
    let exit_code = try { open $temp_file | str trim | into int } catch { 1 }
    let failure_log = if $exit_code == 0 { "" } else { try { open --raw $log_file } catch { "" } }
    try { rm -f $temp_file $log_file } catch {}

    if $exit_code == 0 {
      let marked = (h complete-todos --ids [$todo.todo_id])
      let todo_done = (($marked | get -o failed | default 0) == 0)
      if not $todo_done { print ((ansi red) + "warning: update succeeded but the todo could not be completed" + (ansi reset)) }
      print "done"
      $results = $results | append {todo_text: $todo.todo_text, update_command: $todo.update_command, status: "completed", todo_completed: $todo_done}
    } else {
      let reason = (not-installed-failure $failure_log)
      if ($reason | is-not-empty) {
        let marked = (h complete-todos --ids [$todo.todo_id])
        let todo_done = (($marked | get -o failed | default 0) == 0)
        if not $todo_done { print ((ansi red) + "warning: the todo could not be completed" + (ansi reset)) }
        print ((ansi yellow) + "Not installed (" + $reason + "). Todo completed." + (ansi reset))
        $results = $results | append {todo_text: $todo.todo_text, update_command: $todo.update_command, status: "not-installed", todo_completed: $todo_done}
      } else {
        print $"(ansi red)failed(ansi reset)"
        $results = $results | append {todo_text: $todo.todo_text, update_command: $todo.update_command, status: "failed"}
      }
    }
  }

  let completed = $results | where status == "completed" | length
  let not_installed = $results | where status == "not-installed" | length
  let failed = $results | where status == "failed" | length
  let completion_failures = $results | where {|r| ($r.todo_completed? | default true) == false } | length

  print $"\nSummary: ($completed) completed, ($not_installed) not installed \(completed\), ($failed) failed"
  if $completion_failures > 0 {
    print $"(ansi red)($completion_failures) update\(s\) succeeded but their Habitica todos could not be completed.(ansi reset)"
  }
  if $not_installed > 0 {
    print "\nNot installed (todos completed):"
    print ($results | where status == "not-installed" | select todo_text update_command | table)
  }
  if $failed > 0 {
    print "\nFailed updates:"
    print ($results | where status == "failed" | select todo_text update_command | table)
  }
  if ($skipped_non_app | is-not-empty) {
    print "\nSkipped non-app / unrecognized todos (left pending on Habitica):"
    print ($skipped_non_app | select text | table)
  }
}


# Update MComix GTK4 (twwn/mcomix) inside its virtual environment
@search-terms mcomix comic reader gtk4 venv
export def "apps-update mcomix" [
  --force(-f)   # Reinstall even when already at the latest version
  --dry-run     # Show the planned action without changing anything
] {
  let venv = ($env.HOME | path join ".local" "share" "mcomix" "venv")
  let exe = ($env.HOME | path join ".local" "bin" "mcomix")
  let py = ($venv | path join "bin" "python")
  let pip = ($venv | path join "bin" "pip")

  if not ($venv | path exists) {
    error make { msg: $"MComix venv not found at ($venv). Run the installer first." }
  }

  let current = (try {
    ^$py -c "import importlib.metadata as m; print(m.version('mcomix'))" | str trim
  } catch { "" })

  let rel = (http get "https://api.github.com/repos/twwn/mcomix/releases/latest" -H ['Accept', 'application/vnd.github+json'])
  let latest = ($rel.tag_name | str trim | str trim -c "v")

  print $"Current MComix: (if ($current | is-empty) { 'not installed' } else { $current })"
  print $"Latest MComix:  ($latest)"

  if (not $force) and ($current == $latest) {
    print (echo-g $"MComix ($current) is already up to date.")
    return
  }

  if $dry_run {
    print $"[DRY-RUN] Would upgrade MComix ($current) -> ($latest) in ($venv)"
    return
  }

  let tmp = (^mktemp -d | str trim)
  try {
    let asset = $"mcomix-($latest).tar.xz"
    let base = $"https://github.com/twwn/mcomix/releases/download/($latest)"
    let archive = ($tmp | path join $asset)

    print (echo-g "Downloading MComix...")
    ^curl -fsSL -o $archive $"($base)/($asset)"
    ^curl -fsSL -o ($tmp | path join "SHA256SUMS") $"($base)/SHA256SUMS"

    print (echo-g "Verifying SHA-256 checksum...")
    let expected = (open --raw ($tmp | path join "SHA256SUMS")
      | lines
      | find -n $asset
      | first
      | split row " "
      | where { |p| $p | is-not-empty }
      | first)
    let actual = (^sha256sum $archive | split row " " | first)
    if $expected != $actual {
      error make { msg: $"Checksum mismatch for ($asset)" }
    }

    print (echo-g "Installing into the virtual environment...")
    let res = (do { ^$pip install --upgrade $"($archive)[fileformats]" } | complete)
    if $res.exit_code != 0 {
      error make { msg: ($res.stderr | str trim | str substring 0..400) }
    }

    # refresh desktop integration in the user data dir (no sudo needed)
    ^tar -xf $archive -C $tmp
    let share_dirs = (^find $tmp -maxdepth 2 -type d -name share | lines)
    if not ($share_dirs | is-empty) {
      ^cp -r $"($share_dirs | first)/." ($env.HOME | path join ".local" "share")
    }

    ^ln -sfn $"($venv)/bin/mcomix" $exe
    let installed = (^$py -c "import importlib.metadata as m; print(m.version('mcomix'))" | str trim)
    print (echo-g $"MComix updated: ($current) -> ($installed)")
  } catch { |err|
    error make { msg: $"MComix update failed: ($err.msg)" }
  } finally {
    ^rm -rf $tmp
  }
}


export def "apps-update help" [] {
    scope commands 
    | where name starts-with "apps-update "
    | select name description 
    | update name {|c| $c.name | split row " " | last} 
    | where name != "help" and name != "apps-update"
    | sort-by name
    | rename subcommand
}

#update fzf
export def "apps-update fzf" [] {
  let fzf_dir = ("~/.fzf" | path expand)
  if not ($fzf_dir | path exists) {
    print (echo-g "cloning fzf...")
    git clone --depth 1 https://github.com/junegunn/fzf.git $fzf_dir
  } else {
    print (echo-g "updating fzf...")
    cd $fzf_dir
    git pull
  }
  
  print (echo-g "installing fzf...")
  cd $fzf_dir
  ./install --all
}

#update carapace completer
export def "apps-update carapace" [] {
  let is_windows = (sys host | get name | str lowercase) == "windows"
  if $is_windows {
    return
  }
  let default_scripts_dir = ("~/Yandex.Disk/my_scripts/nushell" | path expand)
  let nu_scripts = ($env.MY_ENV_VARS?.nu_scripts? | default $default_scripts_dir)
  let installer = ($nu_scripts | path join "install_carapace_init.nu")
  if ($installer | path exists) {
    try {
      ^nu $installer
    } catch {|e|
      print (echo-r $"Failed to update carapace init: ($e.msg)")
    }
  }
}

#update oxicord
export def "apps-update oxicord" [] {
	cargo install oxicord --git https://github.com/linuxmobile/oxicord.git
}

#update science-skills repo and link skills
export def "apps-update science-skills" [] {
    let repo = $env.MY_ENV_VARS.llms_configs | path join skills science-skills
    cd $repo
    ^git pull
    link-skills
}

#update gemini-skills repo and link skills
export def "apps-update gemini-skills" [] {
    let repo = $env.MY_ENV_VARS.llms_configs | path join skills gemini-api-skills gemini-skills
    cd $repo
    ^git pull
    link-skills
}

#update ponytail extension across AI tools
export def "apps-update ponytail" [] {
  print (echo-g "Checking and updating Ponytail ruleset extension...")

  # 1. Gemini / Antigravity (agy)
  if (which gemini | is-not-empty) {
    print (echo-g "Updating Ponytail for Gemini CLI / agy...")
    try {
      let is_installed = ("~/.gemini/extensions/ponytail" | path expand | path exists)
      if $is_installed {
        try {
          "Y\n" | ^gemini extensions update ponytail
        } catch {
          let integrity = "~/.gemini/extension_integrity.json" | path expand
          if ($integrity | path exists) { rm -f $integrity }
          "Y\n" | ^gemini extensions update ponytail
        }
      } else {
        "Y\n" | ^gemini extensions install https://github.com/DietrichGebert/ponytail
      }
      print (echo-g "Gemini/agy Ponytail update complete.")
    } catch { |err|
      print (echo-r $"Failed to update Ponytail for Gemini/agy: ($err.msg)")
    }
  } else {
    print (echo-y "Gemini CLI not found, skipping.")
  }

  # 2. OpenCode
  let opencode_config = "~/.config/opencode/opencode.json" | path expand
  if ($opencode_config | path exists) {
    print (echo-g "Registering Ponytail in OpenCode config...")
    try {
      let config = open $opencode_config
      let plugins = $config | get -o plugins | default []
      if not ("@dietrichgebert/ponytail" in $plugins) {
        let updated_plugins = $plugins | append "@dietrichgebert/ponytail"
        $config | upsert plugins $updated_plugins | save -f $opencode_config
        print (echo-g "Ponytail registered in ~/.config/opencode/opencode.json")
      } else {
        print (echo-g "Ponytail already registered in OpenCode config.")
      }
    } catch { |err|
      print (echo-r $"Failed to update OpenCode config for Ponytail: ($err.msg)")
    }
  } else {
    print (echo-y "OpenCode config not found, skipping.")
  }

}

# Install Sober (Roblox player) Flatpak on Ubuntu or CachyOS
export def install-sober [] {
  let is_cachyos = is-cachyos
  if $is_cachyos {
    print (echo-g "Installing flatpak via pacman...")
    sudo pacman -S --noconfirm --needed flatpak
  } else {
    print (echo-g "Installing flatpak via nala/apt...")
    if (which nala | is-not-empty) {
      sudo nala install -y flatpak
    } else {
      sudo apt install -y flatpak
    }
  }

  print (echo-g "Adding Flathub remote...")
  flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo

  print (echo-g "Installing Sober (org.vinegarhq.Sober) from Flathub...")
  flatpak install -y flathub org.vinegarhq.Sober
}

# Update Sober (Roblox player) Flatpak package
export def sober-update [] {
  print (echo-g "Updating Sober (Roblox player) Flatpak package...")
  flatpak update -y org.vinegarhq.Sober
}

# Alias for sober-update
export alias "apps-update sober" = sober-update
