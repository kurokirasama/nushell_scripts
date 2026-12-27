# Master loader for personal Nushell productivity toolkit
export use std
export use std-rfc
export use ~/software/nu-rich/rich *

export use ./date_formats.nu *
export use ./linecast_completions.nu *
export use ./aliases.nu *
export use ./string_manipulation.nu *
export use ./progress_bar.nu *
export use ./table_manipulation.nu *
export use ./files.nu *
export use ./crypt.nu *
export use ./def_data.nu *
export use ./def_system.nu *
export use ./python.nu *
export use ./def_app.nu *
export use ./def_file_compilers.nu *
export use ./def_dev.nu *
export use ./maths.nu *
export use ./system.nu *
export use ./apis.nu *
export use ./tasker.nu *
export use ./gcal.nu *
export use ./media.nu *
export use ./obsidian_utils.nu *
export use ./habitica.nu *
export use ./network.nu *
export use ./transmission.nu *
export use ./yandex.nu *
export use ./yandex_rclone_sync.nu *
export use ./yt_api.nu *
export use ./periodic_maintenance.nu *
export use ./plots.nu *
export use ./zoxide.nu *
export use ./alias_defs.nu *
export use ./ai_google.nu *
export use ./weather_tomorrow.nu *
export use ./ai_chatpdf.nu *
export use ./ai_claude.nu *
export use ./ai_elevenlabs.nu *
export use ./ai_ollama.nu *
export use ./ai_openai.nu *
export use ./ai_stablediffusion.nu *
export use ./ai_deepl.nu *
export use ./ai_tools.nu *
export use ./cachyos_drift_auditor.nu *
export use ./ai_privategpt.nu *
# update_apps.nu must load before backups.nu: backups.nu resolves the shared OS-detection
# helpers (is-cachyos) at parse time, so they have to be in scope when it is parsed.
export use ./update_apps.nu *
export use ./backups.nu *
export use ./quota_fetch.nu *
export use ./agents.nu *
export use ./github.nu *
export use ./gmn_automatons.nu *
export use ./git_tools.nu *
export use ./dataestado.nu *
export use ./ghome.nu *
export use ./appimages.nu *
export use ./ghome_cron.nu *
export use ./agents_longterm_memory.nu *
export use ./tv_calendar.nu *
export use ./manga.nu *
export use ./keybinding_helpers.nu *
export use ./tui.nu *
export use ./vm-cachyos.nu *