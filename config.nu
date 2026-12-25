#color config
$env.config.color_config.shape_internalcall = if TERMINUS_SUBLIME in $env {
        "light_cyan_bold"
    } else { 
        fg: "#00b7ff" attr: b
    }

$env.config.color_config.shape_external = if TERMINUS_SUBLIME in $env {"xterm_skyblue2"} else {"#00b7ff"}
$env.config.color_config.shape_external_resolved = { fg: blue attr: b }
$env.config.color_config.filesize = {|e| 
    if $e == 0b {
        'white'
    } else if $e < 1mb {
        'cyan'
    } else if $e < 1gb {
        'cyan_bold'
    } else {
        'blue'
    }
}

#table config
$env.config.table.trim.wrapping_try_keep_words = false
$env.config.table.mode = if TERMINUS_SUBLIME in $env {"ascii_rounded"} else {"rounded"}
$env.config.table.show_empty = false
$env.config.table.trim = {
    methodology: "truncating", # wrapping
    wrapping_try_keep_words: true,
    truncating_suffix: "❱" #...
  }

#tui config
$env.config.tui = ($env.config.tui? | default {} | merge {
    title_bar: { fg: "#000000", bg: "#00ff00", attr: "b" }
    button: { fg: "#000000", bg: "#00ff00" }
    status_bar: { fg: "#ffffff", bg: "dark_gray" }
})

#miscelaneous
$env.config.history.sync_on_enter = true
$env.config.history.file_format = "sqlite"
$env.config.history.ignore_space_prefixed = true
$env.config.auto_cd_implicit = false
$env.config.show_banner = false
$env.config.ls.clickable_links = false
$env.config.use_kitty_protocol = true
$env.config.recursion_limit = 500
$env.config.completions.algorithm = "prefix" #fuzzy, substring
$env.config.completions.use_ls_colors = true
$env.config.float_precision = 4;
$env.config.filesize.unit = "metric"
$env.config.cursor_shape.emacs = "blink_line"
$env.config.edit_mode = "emacs" # Editing mode: "emacs" (default), "vi", "helix" (v0.115.0+)
$env.config.highlight_resolved_externals = true
$env.config.table.missing_value_symbol = (char -u e374)
$env.config.plugin_gc.plugins.gstat = { enabled: true, stop_after: 10min }
# $env.config.auto_pairs.enable = true # Opt-in bracket/quote auto-pairing (Nushell 0.118.0+)
# $env.config.max_last_result_size = 1024mb # Stores up to 1024mb of last REPL pipeline output in $ans.last (uncomment in v0.115.0+)

#hooks
let hooks = {
    pre_prompt: [
        {||
            let startup_shown = ($env.__NU_STARTUP_SHOWN? | default false | into bool --relaxed)
            if (not $startup_shown) and (($nu.startup-time? | default 0ns) > 0ns) {
                $env.__NU_STARTUP_SHOWN = true
                rich print $"[green]⚡ Startup time:[/] [bold cyan]($nu.startup-time)[/]"
            }
        },
        {||
            let pending = ($env.PWD_SIZE_PENDING? | default "")
            if ($pending | is-not-empty) and ($pending == $env.PWD) {
                let pwd_sizes_path = ($env.HOME | path join ".pwd_sizes.json")
                let rec = (try { open $pwd_sizes_path } catch { [] } | where directory == $env.PWD | last)
                if ($rec | is-not-empty) {
                    $env.PWD_SIZE = $rec.size
                    $env.PWD_SIZE_PENDING = ""
                }
            }
        },
        {||
            $env.CLOUD = if $env.PWD like "rclone/" {
                    match ($env.PWD | split row "/rclone/" | get 1 | split row "/" | get 0) {
                        $s if ($s | str starts-with "g") => {"f2df"},
                        "onedrive" => {"f8c9"},
                        "photos" => {"fbdb"}, 
                        "yandex" => {"f662"}, 
                        "box" => {"f5d3"}, 
                        "mega" => {"e673"}, 
                        _ => {"f4ac"}
                    }
                } else {
                    match (sys host | get name) {
                        $p if $p like "Debian*" => {"f306"},
                        "Windows" => {"f17a"},
                        "Ubuntu"  => {"f31b"},
                        "CentOs" => {"f304"},
                        "RedHat" => {"ef5d"},
                        "Rocky Linux" => {"f32b"},
                        $p if ($p =~ "(?i)cachyos") => {"f385"},
                        $p if ($p =~ "(?i)arch") => {"f303"},
                        _ => {"e712"}
                    } 
                } 
        },
        {
            condition: {".git" | path exists},
            code: "let m = (get-git-metrics-cached); $env.GIT_BRANCH = $m.branch; $env.GIT_AHEAD = $m.ahead; $env.GIT_BEHIND = $m.behind; $env.GIT_STAGED = $m.staged; $env.GIT_MODIFIED = $m.modified; $env.GIT_DELETED = $m.deleted; $env.GIT_UNTRACKED = $m.untracked"
        },
        {
            condition: {not (".git" | path exists)},
            code: "$env.GIT_BRANCH = ''; $env.GIT_AHEAD = 0; $env.GIT_BEHIND = 0; $env.GIT_STAGED = 0; $env.GIT_MODIFIED = 0; $env.GIT_DELETED = 0; $env.GIT_UNTRACKED = 0"
        }
    ]
    pre_execution: [
        {||
            let maintenance_path = ($env.HOME | path join ".pre_execution_maintenance.json")
            let interval = 12hr
            let now = (date now)
            let maintenance_content = if ($maintenance_path | path exists) {
                try { open $maintenance_path | default {} } catch { {} }
            } else {
                {}
            }
            let update = try {
                (($maintenance_content | get updated? | default "1970-01-01" | into datetime) + $interval) < $now
            } catch {
                true
            }

            if $update and ((sys host | get hostname) != "rayen") {
                $maintenance_content
                | upsert updated $now
                | save -f $maintenance_path

                try {
                    print (echo $"(ansi -e { fg: '#00ff00' attr: b })These are today's dailys:(ansi reset)")
                    print (h ls dailys -pi | get text)
                    print (echo $"(ansi -e { fg: '#00ff00' attr: b })These are latest todos:(ansi reset)")
                    print (h ls todos -i | last 15 | get text)

                    if (h ls dailys -ni | where text =~ supgrade | length) > 0 {
                        print (echo $"(ansi -e { fg: '#FFA500' attr: b })You have to upgrade your system today!(ansi reset)")
                    }
                } catch { |err|
                    print (echo-r $"[Habitica] Reminder check warning: ($err.msg)")
                }

                try {
                    print (echo $"(ansi -e { fg: '#00ff00' attr: b })Checking pending software updates...(ansi reset)")
                    apps-update from-todos
                } catch { |err|
                    print (echo-r $"[apps-update] Software updates check warning: ($err.msg)")
                }

                for account in ["iesubb" "kurokirasama"] {
                    try {
                        let health = (check-token-health $account)
                        if not ($health.valid? | default false) {
                            print (echo-r $"[YouTube OAuth] ($health.message)")
                            yt-oauth-login $account
                        }
                    } catch { |err|
                        print (echo-r $"[YouTube OAuth] ($account) check warning: ($err.msg)")
                    }
                }
            }
        }
    ]
    env_change: {
      PWD: [
        {|before, after|
            let pwd_sizes_path = ($env.HOME | path join ".pwd_sizes.json")
            #checking existence of data file
            if not ($pwd_sizes_path | path exists) {
                if (($env.MY_ENV_VARS.linux_backup? | default "" | path join pwd_sizes.json) | path exists) {
                    cp ($env.MY_ENV_VARS.linux_backup | path join pwd_sizes.json) $pwd_sizes_path
                }
            }

            let interval = 12hr
            let last_record = (open $pwd_sizes_path | default []) | where directory == $env.PWD
            let now = date now
            let not_gdrive = not ($env.PWD like rclone)
            let fresh = if ($last_record | length) == 0 {
                false
            } else {
                (($last_record | get updated | get 0 | into datetime) + $interval > $now)
            }

            if $not_gdrive {
                if $fresh {
                    $env.PWD_SIZE = ($last_record | get size | get 0)
                    $env.PWD_SIZE_PENDING = ""
                } else {
                    $env.PWD_SIZE = if ($last_record | length) > 0 {
                        $last_record | get size | get 0
                    } else {
                        "…"
                    }
                    let target_pwd = $env.PWD
                    if ($env.PWD_SIZE_PENDING? | default "") != $target_pwd {
                        $env.PWD_SIZE_PENDING = $target_pwd
                        job spawn { update-pwd-size-async $target_pwd $pwd_sizes_path }
                    }
                }
            } else {
                $env.PWD_SIZE = ""
                $env.PWD_SIZE_PENDING = ""
            }
        },
        {|before, after| 
            try { print (ls | sort-by -i type name | grid -ci name) } catch { $env.LAST_EXIT_CODE = 0 }
        },
        {|_, after|
            zoxide add -- $after
        },
        {
            condition: {"autouse.nu" | path exists},
            code: "source autouse.nu"
        },
        {
            condition: {"venv" | path exists},
            code: "overlay use venv/bin/activate.nu"
        }
        ,
        {
            condition: {".venv" | path exists},
            code: "overlay use .venv/bin/activate.nu"
        }
      ]
    }
    display_output: {table}
  }

$env.config.hooks = $hooks

#prompt (Nushell 0.118.0+)
$env.config.prompt.left = {|| [
  (if ($env.LAST_EXIT_CODE? | default 0) == 0 {
    if "TERMINUS_SUBLIME" in $env {
      (ansi -e { fg: '#000000' bg: '#00ff00'})
    } else {
      (ansi -e { fg: '#000000' bg: '#00ff00' attr: b })
    }
  } else {
    if "TERMINUS_SUBLIME" in $env {
      (ansi -e { fg: '#ffffff' bg: '#ff0000'})
    } else {
      (ansi -e { fg: '#ffffff' bg: '#ff0000' attr: b })
    }
  })
  (let git_branch = (if ($env.GIT_BRANCH? | default "" | is-not-empty) { [$"(char -u e0a0)" ($env.GIT_BRANCH)] | str join } else { "" });
   let git_ahead = (if ($env.GIT_AHEAD? | default 0 | into int) > 0 { [$"(char -u f176)" ($env.GIT_AHEAD)] | str join } else { "" });
   # GIT_BEHIND set by pre_prompt hook in config.nu (same pattern as GIT_AHEAD et al.)
   let git_behind = (if ($env.GIT_BEHIND? | default 0 | into int) > 0 { [$"(char -u f175)" ($env.GIT_BEHIND)] | str join } else { "" });
   let git_staged = (if ($env.GIT_STAGED? | default 0 | into int) > 0 { [$"(char -u f12f1)" ($env.GIT_STAGED)] | str join } else { "" });
   let git_modified = (if ($env.GIT_MODIFIED? | default 0 | into int) > 0 { [$"(char -u eafc)" ($env.GIT_MODIFIED)] | str join } else { "" });
   let git_deleted = (if ($env.GIT_DELETED? | default 0 | into int) > 0 { [$"(char -u f12f1)" ($env.GIT_DELETED)] | str join } else { "" });
   let git_untracked = (if ($env.GIT_UNTRACKED? | default 0 | into int) > 0 { [$"(char -u f1238)" ($env.GIT_UNTRACKED)] | str join } else { "" });
   let git_prompt = ([$git_branch $git_ahead $git_behind $git_staged $git_modified $git_deleted $git_untracked] | where ($it | is-not-empty) | str join "");

   if $env.PWD == $env.HOME {
    if ($git_prompt | is-empty) {
      [$"(char -u ($env.CLOUD? | default 'e712')) (char -u ($env.HOST_GLYPH? | default 'f2c0')) (char -u e0b3)" ($env.PWD_SIZE? | default "")] | str join
    } else {
      [$"(char -u ($env.CLOUD? | default 'e712')) (char -u ($env.HOST_GLYPH? | default 'f2c0')) (char -u e0b3)" ($env.PWD_SIZE? | default "") $git_prompt] | str join
    }
   } else {
    let separator = (if ("autouse.nu" | path exists) { $"(char -u f120)" } else { $"(char -u e0b1)" });
    if ($git_prompt | is-empty) {
      [$"(char -u ($env.CLOUD? | default 'e712')) (char -u ($env.HOST_GLYPH? | default 'f2c0')) (char -u e0b3)" ($env.PWD_SIZE? | default "") $separator (left_prompt)] | str join
    } else {
      [$"(char -u ($env.CLOUD? | default 'e712')) (char -u ($env.HOST_GLYPH? | default 'f2c0')) (char -u e0b3)" ($env.PWD_SIZE? | default "") $git_prompt $separator (left_prompt)] | str join
    }
   }
  )
  (ansi reset)] | str join
}

$env.config.prompt.right = {||
  if (try { (term size).columns } catch { 0 }) >= 80 {
    let wp = (get-weather-prompt)
    [(if "TERMINUS_SUBLIME" in $env {
        (ansi -e { fg: $wp.color})
      } else {
        (ansi -e { fg: $wp.color attr: b})
      })
    $wp.weather
    (ansi reset)
    (ansi -e { fg: '#00ff00'})
    (char -u e0b3)
    $"(($env.CMD_DURATION_MS? | default 0 | into float) / 1000 | math round -p 3)s"
    (ansi reset)]
    | str join
  } else { "" }
}

$env.config.prompt.indicator = {|| [
  (if ($env.LAST_EXIT_CODE? | default 0) == 0 {
    if "TERMINUS_SUBLIME" in $env {
      (ansi -e { fg: '#00ff00'})
    } else {
      (ansi -e { fg: '#00ff00' attr: b })
    }
  } else {
    if "TERMINUS_SUBLIME" in $env {
      (ansi -e { fg: '#ff0000'})
    } else {
      (ansi -e { fg: '#ff0000' attr: b })
    }
  })
  $"(char -u e0b0) "
  (ansi reset)
  ] | str join
}

#menus
let new_menus_names = ["alias_menu" "my_history_menu"]
let menus = [ {
        name: alias_menu
        only_buffer_difference: false
        marker: "👀 "
        type: {
          layout: columnar
          columns: 1
          col_width: 20
          col_padding: 2
        }
        style: {
          text: green
          selected_text: green_reverse
          description_text: yellow
        }
        source: { |buffer, position|
          scope aliases
          | where name == $buffer
          | each { |item| {value: $item.expansion }}
        }
    },
]

$env.config.menus = $env.config.menus | where name not-in $new_menus_names | append $menus

#keybindings
let new_keybinds_names = ["alias_menu" 
    "reload_config" 
    "update_right_prompt" 
    "insert_newline" 
    "insert_last_argument" 
    "insert_sudo" 
    "completion_menu" 
    "ide_completion_menu"
    "copy_command"
    "select_file"
    "select_file_recursive"
    "select_file_recursive_alt_f"
    "change_dir"
    "history_search"
    "delete_one_word_backward"
    "insert_view_code"
    "insert_let"
    "help"
    "leave_insert_mode"
]

let new_keybinds = [
    {
        name: alias_menu
        modifier: alt
        keycode: char_a
        mode: [emacs, vi_normal, vi_insert]
        event: [
            { send: menu name: alias_menu }
            { edit: insertchar, value: ' '}
        ]
     },
    {
        name: reload_config
        modifier: alt
        keycode: char_x
        mode: emacs
        event: {
          send: executehostcommand,
          cmd: $"source ($nu.config-path)"
        }
    },
    {
        name: update_right_prompt
        modifier: alt
        keycode: char_p
        mode: emacs
        event: {
          send: executehostcommand,
          cmd: '$env.MY_ENV_VARS.l_prompt = if not ($env.MY_ENV_VARS | is-column l_prompt) {"short"} else if ($env.MY_ENV_VARS.l_prompt | is-empty) or ($env.MY_ENV_VARS.l_prompt == "short") {"long"} else {"short"}'
        }        
    },
    {
        name: insert_newline
        modifier: alt
        keycode: enter
        mode: emacs
        event: { edit: insertnewline }
    },
    {
        name: insert_last_argument
        modifier: alt
        keycode: char_i
        mode: [emacs vi_insert vi_normal]
        event: {
            send: ExecuteHostCommand,
            cmd: r##'
                let cmd = history | last | get command
                let arg = ast --flatten $cmd | last | get content
                commandline edit --insert $arg
            '##
        }
    },
    {
        name: insert_sudo
        modifier: alt
        keycode: char_s
        mode: [emacs, vi_insert, vi_normal]
        event: [
                { edit: MoveToStart }
                { edit: InsertString,
                  value: "sudo "
                }
                { send: Enter }
               ]
    },
    {
        name: completion_menu
        modifier: none
        keycode: tab
        mode: [emacs vi_normal vi_insert]
        event: {
            until: [
                { send: menu name: completion_menu }
                { send: menunext }
                { edit: complete }
            ]
        }
    },
    {
        name: ide_completion_menu
        modifier: control
        keycode: char_i
        mode: [emacs vi_normal vi_insert]
        event: {
            until: [
                { send: menu name: ide_completion_menu }
                { send: menunext }
                { edit: complete }
            ]
        }
    },
    {
        name: copy_command
        modifier: control_alt
        keycode: char_c
        mode: [emacs, vi_normal, vi_insert]
        event: {
            send: executehostcommand
            cmd: "commandline | copy; commandline edit --append ' # copied'"
        }
    },
    {
        name: select_file
        modifier: alt
        keycode: char_f
        mode: [emacs, vi_normal, vi_insert]
        event: [
            {
                send: executehostcommand
                cmd: "let f = (keybind-list-files | input list -f (echo-g 'Select file:')); if ($f | is-not-empty) { commandline edit --append (keybind-format-arg $f); commandline set-cursor --end }"
            }
        ]
    },
    {
        name: select_file_recursive
        modifier: alt_shift
        keycode: char_f
        mode: [emacs, vi_normal, vi_insert]
        event: [
            {
                send: executehostcommand
                cmd: "let f = (keybind-list-files-recursive | input list -f (echo-g 'Select file (recursive):')); if ($f | is-not-empty) { commandline edit --append (keybind-format-arg $f); commandline set-cursor --end }"
            }
        ]
    },
    {
        name: select_file_recursive_alt_f
        modifier: alt
        keycode: char_F
        mode: [emacs, vi_normal, vi_insert]
        event: [
            {
                send: executehostcommand
                cmd: "let f = (keybind-list-files-recursive | input list -f (echo-g 'Select file (recursive):')); if ($f | is-not-empty) { commandline edit --append (keybind-format-arg $f); commandline set-cursor --end }"
            }
        ]
    },
    {
        name: change_dir
        modifier: alt
        keycode: char_c
        mode: [emacs, vi_normal, vi_insert]
        event: {
            send: executehostcommand
            cmd: "let d = (keybind-list-dirs | input list -f (echo-g 'Select dir:')); if ($d | is-not-empty) { cd $d }"
        }
    },
    {
        name: history_search
        modifier: control
        keycode: char_r
        mode: [emacs, vi_normal, vi_insert]
        event: {
            send: executehostcommand
            cmd: "let c = (keybind-list-history | input list -f (echo-g 'Search history:')); if ($c | is-not-empty) { commandline edit --replace $c; commandline set-cursor --end }"
        }
    },
    {
        name: delete_one_word_backward
        modifier: alt
        keycode: backspace
        mode: [emacs, vi_insert, vi_normal]
        event: { edit: backspaceword }
    },
    {
        name: insert_view_code
        modifier: alt
        keycode: char_v
        mode: [emacs, vi_insert, vi_normal]
        event: [
                { edit: MoveToStart }
                { edit: InsertString,
                  value: "view-code "
                }
                { send: Enter }
               ]
    },
    {
        name: insert_let
        modifier: alt
        keycode: char_l
        mode: [emacs, vi_insert, vi_normal]
        event: [
                { edit: MoveToStart }
                { edit: InsertString,
                  value: "let "
                }
                { edit: MoveToEnd }
               ]
    },
    {
        name: help
        modifier: alt
        keycode: char_q
        mode: [emacs, vi_insert, vi_normal]
        event: [
                { edit: MoveToStart }
                { edit: InsertString,
                  value: "? "
                }
                { send: Enter }
               ]
    },
    {
        name: leave_insert_mode
        modifier: control
        keycode: char_g
        mode: [vi_insert, helix_insert]
        event: { until: [
            { send: ViChangeMode, mode: normal }
            { send: HelixChangeMode, mode: normal }
        ] }
    },
]

$env.config.keybindings = $env.config.keybindings | where name not-in $new_keybinds_names | append $new_keybinds

