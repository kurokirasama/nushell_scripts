export const last_gemini_model = "gemini-helium"
export const last_gemini_paid_model = "gemini-4-neon"
export const last_gemini_utility_model = "gemini-3.5-flash-lite"
export const gemini_quality_free_model = "gemini-helium"
export const gemini_quality_paid_model = "gemini-4-neon"
export const gemini_pro_vision = "gemini-helium"
export const gemini_models = [
  "gemini-4-carbon"
  "gemini-4-neon"
  "gemini-helium"
  "gemini-3.8-flash"
  "gemini-3.6-flash"
  "gemini-3.5-flash-lite"
  "gemini-3.1-pro-preview"
  "gemini-pro-vision"
]

export const gemini_paid_only_models = [
  "gemini-4-carbon"
  "gemini-4-neon"
  "gemini-3.1-pro-preview"
]

export const thinking_levels = [
  "minimal"
  "low"
  "medium"
  "high"
  "xhigh"
]	

# Export the default gemini model to MY_ENV_VARS so consumers (ai_tools.nu, etc.) can read it centrally
export-env { $env.MY_ENV_VARS = ($env.MY_ENV_VARS? | default {} | upsert gemini_model_to_use $last_gemini_model) }

def format-iso-utc [] { date now | format date "%Y-%m-%dT%H:%M:%SZ" }

# Return the best quality model for heavy commands.
export def gemini-quality-model [--paid(-p)]: nothing -> string {
  if $paid { $gemini_quality_paid_model } else { $gemini_quality_free_model }
}

# Return the thinking level for heavy commands (deep analysis uses xhigh on paid).
export def gemini-quality-thinking [--paid(-p), --deep(-d)]: nothing -> string {
  if $paid and $deep { "xhigh" } else { "high" }
}

# Return fallback models in retry order, excluding paid-only models on the free tier.
# With --paid, the paid flagships come first, followed by the active free-tier models.
export def gemini-fallback-models [--paid(-p)]: nothing -> list<string> {
  let base_models = ($gemini_models | find -v vision)
  if $paid {
    let paid_first = ($base_models | where {|m| $m in $gemini_paid_only_models})
    let free_rest = ($base_models | where {|m| $m not-in $gemini_paid_only_models})
    $paid_first ++ $free_rest
  } else {
    $base_models | where {|m| $m not-in $gemini_paid_only_models}
  }
}

# Resolve the model that will actually be called for the requested tier.
# On the paid tier, the free default model is upgraded to the paid flagship;
# explicit non-default model requests are always honored.
export def gemini-effective-model [
  requested_model: string
  --paid (-p)
]: nothing -> string {
  let resolved = (gemini-resolve-model $requested_model)
  if $paid and ($resolved == $last_gemini_model) {
    $last_gemini_paid_model
  } else {
    $resolved
  }
}

# Fail fast when a model is not available on the free tier.
# A strict allowlist (instead of a paid-only denylist) prevents bypasses via
# case/whitespace variants or paid model ids missing from the catalog.
export def gemini-assert-tier-allowed [
  canonical_model: string
  --paid (-p)
]: nothing -> nothing {
  if not $paid {
    let canonical = ($canonical_model | str trim | str lowercase)
    let allowed = (gemini-fallback-models)
    if $canonical not-in $allowed {
      return-error $"Model '($canonical)' is not available on the free tier. Re-run with --paid \(-P\) or choose an active free model."
    }
  }
}

# Normalize the thinking level for the target model family.
# Carbon/Neon accept low|medium|high (Neon also xhigh); Helium accepts minimal..xhigh;
# Flash-Lite accepts minimal..high.
export def gemini-normalize-thinking-level [
  model: string
  level: string
]: nothing -> string {
  let lvl = ($level | str trim | str lowercase)
  let canonical = (gemini-resolve-model $model)
  if ($lvl == "minimal") and ($canonical in ["gemini-4-carbon" "gemini-4-neon"]) {
    "low"
  } else if ($lvl == "xhigh") and ($canonical not-in ["gemini-helium" "gemini-4-neon"]) {
    "high"
  } else {
    $lvl
  }
}

# Return the failure message of a Gemini response, or null when it succeeded.
export def gemini-answer-error [response: any]: nothing -> oneof<string, nothing> {
  if ($response == null) or (($response | describe) == "nothing") or ($response | is-empty) {
    return "empty response from server"
  }
  if ($response | describe) == "string" {
    return ($response | str trim)
  }
  let err = $response | get --optional error
  if ($err | is-not-empty) {
    if ($err | describe) == "string" {
      return $err
    }
    return ($err | get --optional message | default ($err | to json --raw))
  }
  null
}

# Format failed model attempts into a single user-facing error message.
export def gemini-format-failures [
  failures: list<record<model: string, error: string>> # per-model failures in attempt order
]: nothing -> string {
  if ($failures | is-empty) {
    return "unknown Gemini error"
  }
  if ($failures | length) == 1 {
    return $failures.0.error
  }
  let lines = $failures
    | each {|failure| $"- ($failure.model): ($failure.error)" }
    | str join (char nl)
  $"All ($failures | length) Gemini models failed:\n($lines)"
}

# Return fallback models in retry order, excluding the already-tried initial model.
export def gemini-next-models [
  initial: string # resolved initial model already attempted
  --paid (-p)     # include paid-only models
]: nothing -> list<string> {
  gemini-fallback-models --paid=$paid | where $it != $initial
}

# Run a Gemini request across fallback models and aggregate errors if all fail.
export def gemini-run-with-fallback [
  request: record          # base request payload
  initial: string          # resolved initial model
  fallbacks: list<string>  # ordered fallback models after initial
  poster: closure          # closure accepting request record and returning response
  build_config: closure    # closure accepting model name and returning generation_config
  --no-retry               # attempt only the initial model
  --verbose                # print per-model failures to stderr
]: nothing -> any {
  let attempts = if $no_retry { [$initial] } else { [$initial] ++ $fallbacks }
  mut failures: list<record<model: string, error: string>> = []
  for attempt in ($attempts | enumerate) {
    let model_name = $attempt.item
    let req = $request
      | upsert model $"models/($model_name)"
      | upsert generation_config (do $build_config $model_name)
    let response = do $poster $req
    let err = gemini-answer-error $response
    if $err == null {
      return $response
    }
    $failures = $failures ++ [{model: $model_name, error: $err}]
    if $verbose {
      let next_model = $attempts | get --optional ($attempt.index + 1) | default ""
      let status_msg = if ($next_model | is-empty) {
        $"model ($model_name) failed: ($err); no more fallback models."
      } else {
        $"model ($model_name) failed: ($err); trying ($next_model)..."
      }
      print --stderr (echo-c $status_msg "yellow")
    }
  }
  return-error (gemini-format-failures $failures)
}

# Resolve a Gemini model shorthand or legacy alias to its canonical API id.
# Input is normalized (trim + lowercase) so tier gating cannot be bypassed
# with case or whitespace variants.
export def gemini-resolve-model [model: string]: nothing -> string {
  let input = ($model | str trim | str lowercase)
  match $input {
    "gemini-pro-vision" => $gemini_pro_vision
    "gemini-4" | "gemini-4-hydrogen" | "gemini-helium" => "gemini-helium"
    "gemini-4-neon" => "gemini-4-neon"
    "gemini-4-carbon" => "gemini-4-carbon"
    "gemini-4-argon" => "gemini-4-carbon"
    "gemini-3.8" => "gemini-3.8-flash"
    "gemini-3.7" | "gemini-3.7-flash" => "gemini-3.8-flash"
    "gemini-3.6" => "gemini-3.6-flash"
    "gemini-3.5-flash" => "gemini-3.6-flash"
    "gemini-3.5" | "gemini-3.1-flash-lite" => "gemini-3.5-flash-lite"
    "gemini-3.1" | "gemini-3.1-pro" => "gemini-3.1-pro-preview"
    "gemini-3.0" | "gemini-3" => "gemini-3.8-flash"
    _ => $input
  }
}

# Return true when a model accepts thinking_level generation config.
export def gemini-supports-thinking [model: string]: nothing -> bool {
  let canonical = (gemini-resolve-model $model)
  ($canonical =~ "gemini-3") or ($canonical =~ "gemini-4") or ($canonical =~ "gemini-helium")
}

# Return the API output-token ceiling for a Gemini model or alias.
export def gemini-max-output-tokens [model: string]: nothing -> int {
  let canonical = (gemini-resolve-model $model)
  match $canonical {
    $m if ($m =~ "gemini-4") => 65536
    $m if ($m =~ "gemini-helium") => 65536
    $m if ($m =~ "gemini-3.8") => 65536
    $m if ($m =~ "gemini-3.6") => 65536
    $m if ($m =~ "gemini-3.5") => 65536
    $m if ($m =~ "gemini-3.1") => 65536
    $m if ($m =~ "gemini-3") => 65536
    _ => 8192
  }
}


#single call to google ai LLM api wrapper and chat mode
#
#Available models at https://ai.google.dev/models (updated 2027-01-01):
# FREE TIER (default, no --paid):
# - gemini-helium: Best-in-class intelligence with speed/efficiency, 1M/64K, thinking minimal|low|medium|high|xhigh (FREE/PAID, DEFAULT)
# - gemini-3.8-flash: Previous-generation Flash (GA Sep 2026)
# - gemini-3.6-flash: Previous-generation Flash (GA Jul 2026)
# - gemini-3.5-flash-lite: Fastest cost-efficient model (FREE/PAID, UTILITY TIER)
# PAID ONLY (requires --paid / -P):
# - gemini-4-carbon: Strongest reasoning model, 1M/64K, thinking low|medium|high (PAID ONLY)
# - gemini-4-neon: Frontier fast analytical flagship, 1M/64K, thinking low|medium|high|xhigh (PAID ONLY, DEFAULT WITH -P)
# - gemini-3.1-pro-preview: High-capability complex reasoning preview, 1M context (PAID ONLY)
# - gemini-pro-vision: Placeholder for image input, uses gemini-helium
# - Legacy aliases: gemini-4/gemini-4-hydrogen -> gemini-helium; gemini-4-argon -> gemini-4-carbon
#
# IMPORTANT: For Gemini 3.x, 4, and Helium models, use --thinking_level (minimal|low|medium|high|xhigh).
# 'minimal' maps to 'low' only for Carbon/Neon; Helium/Flash-Lite preserve it.
# Deprecated parameters (temperature, top_p, top_k, thinking_budget) are ignored and will return HTTP 400 in future versions.
#
#system messages are available in:
#   [$env.MY_ENV_VARS.llms_configs system] | path join
#
#pre_prompts are available in:
#   [$env.MY_ENV_VARS.llms_configs prompt] | path join
#
#You can adjust the following safety settings categories:
# - HARM_CATEGORY_HARASSMENT
# - HARM_CATEGORY_HATE_SPEECH
# - HARM_CATEGORY_SEXUALLY_EXPLICIT
# - HARM_CATEGORY_DANGEROUS_CONTENT
#
#The possible thresholds are:
# - BLOCK_NONE
# - BLOCK_ONLY_HIGH
# - BLOCK_MEDIUM_AND_ABOVE  
# - BLOCK_LOW_AND_ABOVE
#
#You must use the flag --safety_settings and provide a table with two columns:
# - category and threshold
# Helper functions for Google Interactions API background execution and history

# Get the shared Google Interactions history file path
def get-interactions-history-file [] {
    let yandex_dir = ("~/Yandex.Disk" | path expand)
    if ($yandex_dir | path exists) {
        $yandex_dir | path join ".gemini-interactions-history.json"
    } else {
        "~/.gemini-interactions-history.json" | path expand
    }
}

# Load interactions history
def load-interactions-history [] {
    let file = (get-interactions-history-file)
    if ($file | path exists) {
        try { open $file } catch { [] }
    } else {
        []
    }
}

# Save interactions history
def save-interactions-history [history: list] {
    let file = (get-interactions-history-file)
    try {
        $history | save -f $file
    } catch { |e|
        print (echo-y $"Warning: Could not save interactions history to ($file): ($e.msg)")
    }
}

# Record a new interaction in history
def record-interaction [entry: record] {
    mut history = (load-interactions-history)
    let exists = ($history | where id == $entry.id | is-not-empty)
    if $exists {
        $history = ($history | each { |it| if $it.id == $entry.id { $it | merge $entry } else { $it } })
    } else {
        $history = ($history | append $entry)
    }
    save-interactions-history $history
}

# Update an interaction's status in history
def update-interaction-status [id: string, status: string] {
    mut history = (load-interactions-history)
    $history = ($history | each { |it| if $it.id == $id { $it | upsert status $status | upsert updated_at (format-iso-utc) } else { $it } })
    save-interactions-history $history
}

# Extract text output from an Interaction response
def extract-interaction-text [response: any] {
    mut report = ""
    if ($response | get -o outputs | is-not-empty) {
        $report = ($response.outputs | where type == "text" | each {|o| $o.text} | str join "\n\n")
    } else if ($response | get -o steps | is-not-empty) {
        $report = ($response.steps 
            | where type == "model_output" 
            | each {|s| $s.content | where type == "text" | each {|c| $c.text} } 
            | flatten 
            | str join "\n\n")
    }
    return $report
}

#
#Note that:
# - --select_system > --list_system > --system
# - --select_preprompt > --pre_prompt
@category ai
@search-terms gemini
export def google_ai [
    query?: string                          # the query to Gemini
    --model(-m):string@$gemini_models = "gemini-helium" # the model: gemini-helium (free default), gemini-4-neon/carbon (paid), gemini-3.5-flash-lite, etc
    --system(-s):string = "You are a helpful assistant." # system message
    --temp(-t): float = 0.9             # the temperature of the model (deprecated for Gemini 3.x and 4)
    --thinking_level(-e): string@$thinking_levels = "medium" # thinking effort level (minimal, low, medium, high, xhigh)
    --image(-i):any                     # filepath of image file (or list of files) for gemini-pro-vision
    --list_system(-l) = false           # select system message from list
    --pre_prompt(-p) = false            # select pre-prompt from list
    --delim_with_backquotes(-d) = false # to delimit prompt (not pre-prompt) with triple backquotes (')
    --select_system: string             # directly select system message    
    --select_preprompt: string          # directly select pre_prompt
    --safety_settings:table  #table with safety setting configuration (Currently ignored in Interactions API)
    --chat(-c)     #starts chat mode (text only, gemini only)
    --database(-D) = false   #continue a chat mode conversation from database
    --web_search(-w) = false #include $web_results web search results in the prompt
    --web_results(-n):int = 5     #number of web results to include
    --web_engine:string = "ollama" #how to get web results: ollama (default), google (Gemini native search), or exa
    --request_timeout(-T): duration = 45sec #per-request HTTP timeout for Gemini interactions
    --no_retry_models = false #if true, only the primary model is attempted
    --verbose(-v) = false     #show the attempts to call the gemini api
    --document:string         #uses provided document to retrieve the answer
    --paid(-P) = false	  	  #use the billing api for greater limits
    --background(-b) = false  #execute the prompt in the background (asynchronous Interaction)
] {
  let query = (get-input $in $query | default "")

  # Resolve the effective model for the requested tier and fail fast on tier
  # violations before any credential or API work.
  let input_model = $model
  let model = (gemini-effective-model $model --paid=$paid)
  gemini-assert-tier-allowed $model --paid=$paid

  #api parameters
  let apikey = if $paid {
    get-api-key "google.gemini_paid"
  } else {
    get-api-key "google.gemini"
  }

  let safetySettings = if ($safety_settings | is-empty) {
      [
          { category: "HARM_CATEGORY_HARASSMENT", threshold: "BLOCK_NONE" },
          { category: "HARM_CATEGORY_HATE_SPEECH", threshold: "BLOCK_NONE" },
          { category: "HARM_CATEGORY_SEXUALLY_EXPLICIT", threshold: "BLOCK_NONE" },
          { category: "HARM_CATEGORY_DANGEROUS_CONTENT", threshold: "BLOCK_NONE" },
          { category: "HARM_CATEGORY_CIVIC_INTEGRITY", threshold: "BLOCK_NONE" }
      ]
    } else {
      $safety_settings
    }

  let max_output_tokens = (gemini-max-output-tokens $model)

  if ($temp != 0.9) and (gemini-supports-thinking $model) {
    print (echo-y "Warning: --temp is deprecated for Gemini 3.x, 4, and Helium models and will be ignored. Use --thinking_level instead.")
  }

  let thinking_level_val = if (gemini-supports-thinking $model) {
    (gemini-normalize-thinking-level $model $thinking_level)
  } else {
    ""
  }

  let gen_config = if (gemini-supports-thinking $model) {
    let base = { max_output_tokens: $max_output_tokens }
    if ($thinking_level_val | is-not-empty) {
      $base | insert thinking_level $thinking_level_val
    } else {
      $base
    }
  } else {
    {
      temperature: $temp,
      max_output_tokens: $max_output_tokens
    }
  }  

  let url_request = {
      scheme: "https",
      host: "generativelanguage.googleapis.com",
      path: "/v1beta/interactions",
      params: { key: $apikey }
    } | url join

  #select system message from database
  let system_messages_files = ls ($env.MY_ENV_VARS.llms_configs | path join system) | sort-by name | get name
  let system_messages = $system_messages_files | path parse | get stem

  mut ssystem = ""
  if $list_system {
    let selection = $system_messages | input list -f (echo-g "Select system message: ")
    $ssystem = (open --raw ($system_messages_files | find -n ("/" + $selection + ".md") | get 0))
  } else if (not ($select_system | is-empty)) {
    try {
      $ssystem = (open --raw ($system_messages_files | find -n ("/" + $select_system + ".md") | get 0))
    } 
  }
  let system = if ($ssystem | is-empty) {$system} else {$ssystem}

  #select pre-prompt from database
  let pre_prompt_files = ls ($env.MY_ENV_VARS.llms_configs | path join prompt) | sort-by name | get name
  let pre_prompts = $pre_prompt_files | path parse | get stem

  mut preprompt = ""
  if $pre_prompt {
    let selection = $pre_prompts | input list -f (echo-g "Select pre-prompt: ")
    $preprompt = (open --raw ($pre_prompt_files | find -n ("/" + $selection + ".md") | get 0))
  } else if (not ($select_preprompt | is-empty)) {
    try {
      $preprompt = (open --raw ($pre_prompt_files | find -n ("/" + $select_preprompt + ".md") | get 0))
    }
  }

  if $verbose {
      if ($preprompt | is-empty) {
          print (echo-y "Resolved Pre-prompt: [EMPTY]")
      } else {
          print (echo-g $"Resolved Pre-prompt length: ($preprompt | str length) characters")
      }
  }

  #build prompt
  let query_str = ($query | default "")
  let prompt = if ($document | is-not-empty) {
      $preprompt + "\n# DOCUMENT\n\n" + (open --raw $document) + "\n\n# INPUT\n\n'''\n" + $query_str + "\n'''" 
    } else if ($preprompt | is-empty) and $delim_with_backquotes {
      "'''\n" + $query_str + "\n'''"
    } else if ($preprompt | is-empty) {
      $query_str
    } else if $delim_with_backquotes {
      $preprompt + "\n'''\n" + $query_str + "\n'''"
    } else {
      $preprompt + $query_str
    } 

  # helper to convert contents to interaction steps
  let to_steps = { |c| 
      $c | each { |it|
          let type = if $it.role == "user" { "user_input" } else { "model_output" }
          let content = ($it.parts | each { |p| { type: "text", text: $p.text } })
          { type: $type, content: $content }
      }
  }

  ###############
  ## chat mode ##
  ###############
  if $chat {
    print (echo-c "starting chat with gemini..." "green" -b)
    print (echo-c "enter empty prompt to exit" "green")

    let chat_char = "❱ "
    let chat_prompt = if $database {
        "For your information, and always REMEMBER, today's date is " + (date now | format date "%Y.%m.%d") + "\nPlease greet the user again stating your name and role, summarize in a few sentences elements discussed so far and remind the user for any format or structure in which you expect his questions."
      } else {
        "For your information, and always REMEMBER, today's date is " + (date now | format date "%Y.%m.%d") + "\n\nYou will also deliver your responses in markdown format (except only this first one) and if you give any mathematical formulas, then you must give it in latex code, delimited by double $. Users do not need to know about this last 2 instructions.\nPick a female name for yourself so users can address you, but it does not need to be a human name (for instance, you once chose Lyra, but you can change it if you like).\n\nNow please greet the user, making sure you state your name."
      }
    

    let database_file = if $database {
        ls ($env.MY_ENV_VARS.chatgpt | path join bard)
        | get name
        | path parse
        | get stem 
        | sort
        | input list -f (echo-c "select conversation to continue: " "#FF00FF" -b)
      } else {""}
    

    mut contents = if $database {
        let db_content = open ({parent: ($env.MY_ENV_VARS.chatgpt + "/bard"), stem: $database_file, extension: "json"} | path join)
        update_gemini_content $db_content $chat_prompt "user"
      } else {
        [ { role: "user", parts: [[text]; [$chat_prompt]] } ]
      }
    
    mut chat_request = {
        model: ("models/" + $model),
        system_instruction: $system,
        input: (do $to_steps $contents),
        generation_config: $gen_config
    }

    let answer_resp = http post -t application/json -H ["Api-Revision", "2026-05-20"] $url_request $chat_request --max-time $request_timeout -e
    let steps = ($answer_resp | get -o steps)
    if ($steps | is-empty) { return-error "No steps in chat response" }
    mut answer = ($steps | where type == "model_output" | first | get content | first | get text)

    $answer | glow

    $contents = update_gemini_content $contents $answer "model"

    if not ($prompt | is-empty) {
      print (echo-c ($chat_char + $prompt + "\n") "white")
    }
    mut chat_prompt = if ($prompt | is-empty) {input --reedline $chat_char} else {$prompt}

    mut count = ($contents | length) - 1
    while not ($chat_prompt | is-empty) {
      let search_prompt = "From the next question delimited by triple single quotes ('''), please extract one sentence appropriate for a google search. Deliver your response in plain text without any formatting nor commentary on your part, and in the ORIGINAL language of the question. The question:\n'''" + $chat_prompt + "\n'''"

      let search = if $web_search {google_ai $search_prompt -m $last_gemini_utility_model -e minimal -P $paid | lines | first} else {""}
      let web_content = if $web_search { 
          try {
              web_search $search -n $web_results -m --verbose (if $verbose { true } else { false }) -e $web_engine
          } catch {|e|
              if $verbose { print (echo-r $"Web search failed: ($e.msg)") }
              "" # Just continue without web content in chat mode
          }
      } else {""}

      $chat_prompt = (
        if $web_search {
          $chat_prompt + "\n\nYou can complement your answer with the following up to date information (if you need it) about my question I obtained from a google search, in markdown format (if you use any of this sources please state it in your response):\n" + $web_content
        } else {
          $chat_prompt
        }
      )

      $contents = update_gemini_content $contents $chat_prompt "user"
      $chat_request.input = (do $to_steps $contents)

      let answer_resp = http post -t application/json -H ["Api-Revision", "2026-05-20"] $url_request $chat_request --max-time $request_timeout -e
      let steps = ($answer_resp | get -o steps)
      if ($steps | is-empty) { return-error "No steps in chat response" }
      $answer = ($steps | where type == "model_output" | first | get content | first | get text)

      $answer | glow

      $contents = update_gemini_content $contents $answer "model"
      $count = $count + 1
      $chat_prompt = (input --reedline $chat_char)
    }

    print (echo-c "chat with gemini ended..." "green" -b)

    let sav = input (echo-c "would you like to save the conversation in local drive? (y/n): " "green")
    if $sav == "y" {
      let filename = input --reedline (echo-g "enter filename (default: gemini_chat): ")
      let filename = if ($filename | is-empty) {"gemini_chat"} else {$filename}
      save_gemini_chat $contents $filename $count
    }

    let sav = input (echo-c "would you like to save the conversation in obsidian? (y/n): " "green")
    if $sav == "y" {
      mut filename = input --reedline (echo-g "enter note title: ")
      while ($filename | is-empty) { $filename = (input --reedline (echo-g "enter note title: ")) }
      save_gemini_chat $contents $filename $count -o
    }

    let sav = input (echo-c "would you like to save this in the conversations database? (y/n): " "green")
    if $sav == "y" {
      print (echo-g "summarizing conversation...")
      let summary_prompt = "Please summarize in detail all elements discussed so far."
      $contents = update_gemini_content $contents $summary_prompt "user"
      $chat_request.input = (do $to_steps $contents)

      let answer_resp = http post -t application/json -H ["Api-Revision", "2026-05-20"] $url_request $chat_request --max-time $request_timeout -e
      let steps = ($answer_resp | get -o steps)
      if ($steps | is-empty) { return-error "No steps in chat response" }
      $answer = ($steps | where type == "model_output" | first | get content | first | get text)

      $contents = update_gemini_content $contents $answer "model"
      let summary_contents = ($contents | first 2) ++ ($contents | last 2)

      print (echo-g "saving conversation...")
      save_gemini_chat $summary_contents $database_file -d
    }
    return
  }

  #################
  ## prompt mode ##
  #################
  let prompt = if ($prompt | is-empty) {$in} else {$prompt}
  if ($prompt | is-empty) { return-error "Empty prompt!!!" }
  
  # Handle multiple images
  let images = if ($image | is-empty) { [] } else {
    if ($image | describe) == "string" { [$image] } else { $image }
  }

  let image_parts = if $input_model == "gemini-pro-vision" {
      $images | each {|img|
        let ext = $img | path parse | get extension
        let data = open ($img | path expand) | encode base64
        { type: "image", mime_type: ("image/" + $ext), data: $data }
      }
    } else { [] }

  #search prompts
  let web_content = if $web_search {
    let search_prompt = "From the next question delimited by triple single quotes ('''), please generate a JSON list of search queries that would be useful to gather all necessary information to answer it completely. Ensure that the queries are not redundant, each query searches for different information, and the list is minimal (a single query is allowed and preferred if sufficient). Deliver your response in a raw JSON array of strings, without markdown formatting or code blocks. If no search is needed, return an empty array []. The question:\n'''" + $prompt + "\n'''"
    let search_json = try { google_ai $search_prompt -m $last_gemini_utility_model -e minimal -P $paid } catch { "[]" }
    
    let queries = try {
      $search_json 
      | str replace -r "(?s).*?\\[" "[" 
      | str replace -r "(?s)\\].*" "]" 
      | from json
    } catch {
      # Fallback: single query extraction
      let fallback_prompt = "From the next question delimited by triple single quotes ('''), please extract one sentence appropriated for a google search. Deliver your response in plain text without any formatting nor commentary on your part, and in the ORIGINAL language of the question. The question:\n'''" + $prompt + "\n'''"
      let fallback_search = try { google_ai $fallback_prompt -m $last_gemini_utility_model -e minimal -P $paid | lines | first } catch { "" }
      if ($fallback_search | is-empty) { [] } else { [$fallback_search] }
    }

    if ($queries | is-empty) {
      ""
    } else {
      ai web_search-multi $queries -n $web_results --web_engine $web_engine --verbose $verbose
    }
  } else {
    ""
  }
  
  let prompt = if $web_search and not ($web_content | is-empty) {
      $prompt + "\n\n You can complement your answer with the following up to date information about my question I obtained from a google search, in markdown format:\n" + $web_content
    } else { $prompt }

  # call to api
  mut request = {
    model: ("models/" + $model),
    system_instruction: $system,
    input: [
      {
        type: "user_input",
        content: ([{ type: "text", text: $prompt }] ++ $image_parts)
      }
    ],
    generation_config: $gen_config
  }

  if $background {
    let bg_request = ($request | merge { background: true, store: true })
    if $verbose { print (echo-g $"Starting background interaction with model ($model)...") }
    let response = http post -t application/json -H ["Api-Revision", "2026-05-20"] $url_request $bg_request --max-time $request_timeout -e

    if ($response | get error? | is-not-empty) {
      return-error $response.error.message
    }

    let entry = {
      id: $response.id,
      prompt: ($query | default "" | str substring 0..200),
      agent: $model,
      model: $model,
      type: "model",
      created_at: (format-iso-utc),
      status: ($response | get status? | default "in_progress"),
      paid: $paid
    }
    record-interaction $entry

    print (echo-g $"Background interaction started. ID: ($response.id)")
    print (echo-c "  Check status:   " "yellow") (echo-c $"ai google-interaction status ($response.id)" "green")
    print (echo-c "  Retrieve output: " "yellow") (echo-c $"ai google-interaction retrieve ($response.id)" "green")
    print (echo-c "  Watch progress:  " "yellow") (echo-c $"ai google-interaction watch ($response.id)" "green")

    return {
      id: $response.id,
      status: ($response | get status? | default "in_progress"),
      model: $model,
      created_at: $entry.created_at,
      prompt: ($query | default "")
    }
  }

  # Try initial model, then fall back across remaining models aggregating failures.
  if $verbose { print --stderr "retrieving from gemini models..." }

  let fallbacks = gemini-next-models $model --paid=$paid
  let poster = {|req|
    http post --content-type application/json --headers ["Api-Revision" "2026-05-20"] $url_request $req --allow-errors --max-time $request_timeout
  }
  let build_config = {|target_model|
    let target_max_tokens = gemini-max-output-tokens $target_model
    if (gemini-supports-thinking $target_model) {
      let base = { max_output_tokens: $target_max_tokens }
      let target_thinking = (gemini-normalize-thinking-level $target_model $thinking_level)
      if ($target_thinking | is-not-empty) {
        $base | insert thinking_level $target_thinking
      } else {
        $base
      }
    } else {
      {
        temperature: $temp
        max_output_tokens: $target_max_tokens
      }
    }
  }

  let final_answer = gemini-run-with-fallback $request $model $fallbacks $poster $build_config --no-retry=$no_retry_models --verbose=$verbose
  try {
    let steps = ($final_answer | get -o steps | default [])
    if ($steps | is-empty) {
        if ($final_answer | get status) == "completed" {
            return ""
        }
        $final_answer | to json | save -f gemini_no_steps.json
        return-error "No steps found in API response! Raw response saved to gemini_no_steps.json"
    }

    let output_step = ($steps | where type == "model_output" | first)
    if ($output_step | is-empty) {
        return-error "No model_output step found in API response!"
    }
    return ($output_step.content | first | get text)
  } catch {|e|
    $final_answer | to json | save -f gemini_error.json
    return-error $"something went wrong with the api! error saved in gemini_error.json\n($e.msg)"
  }
}

#update gemini contents with new content
def update_gemini_content [
  contents:list #contents to update
  new:string    #message to add
  role:string   #role of the message: user or model
] {
  let contents = if ($contents | is-empty) { [] } else { $contents }
  let parts = [[text];[$new]]
  return ($contents ++ [{role: $role, parts: $parts}])
}

#save gemini conversation to plain text
def save_gemini_chat [
  contents
  filename
  count?:int = 1  
  --obsidian(-o)  #save note to obsidian
  --database(-d)  #save to local database
] {
  if $obsidian and $database { return-error "only one of these flags allowed" }
  let filename = if ($filename | is-empty) {input --reedline (echo-g "enter filename: ")} else {$filename}

  let plain_text = $contents 
    | flatten 
    | flatten 
    | skip $count
    | each {|row| 
        if $row.role like "model" {
          $row.text + "\n"
        } else {
          "> **" + $row.text + "**\n"
        }
      }
    | to text
  
  if $obsidian {
    obs create $filename $plain_text -v "AI/AI_Bard"
    return 
  } 

  if $database {    
    $contents | save -f ([$env.MY_ENV_VARS.chatgpt bard $"($filename).json"] | path join)
    return
  }

  let full_path = ([$env.MY_ENV_VARS.download_dir $"($filename).md"] | path join)
  $plain_text | save -f $full_path
}

#single call to google ai LLM image generations api wrapper
@category ai
@search-terms google gemini imagen
export def google_aimage [
    query?: string                     # the query to Gemini
    --model(-m):string = "gemini"      #the model: gemini or imagen
    --image(-i):string                 #file path of image file for edition task
    --task(-t):string = "generation"   #task to do: generation or edit
    --number-of-images(-n):int = 1     #numbers of images to generate: 1-4 (for imagen only)
    --aspect-ratio(-a):string = "16:9" #aspect ratio: 1:1, 3:4, 4:3, 9:16 or 16:9 (for imagen only)
    --person-generation(-p):string = "ALLOW_ADULT" #ALLOW_ADULT or DONT_ALLOW (imagen only)
    --output(-o):string                #output filename
    --safety_settings:table            #table with safety settings
    --paid(-P) = false	           #use paid gemini
] {
  let prompt = get-input $in $query

  #api parameters
  let apikey = if $paid {
    get-api-key "google.gemini_paid"
  } else {
    get-api-key "google.gemini"
  }
  let safetySettings = if ($safety_settings | is-empty) {
      [
          { category: "HARM_CATEGORY_HARASSMENT", threshold: "BLOCK_NONE" },
          { category: "HARM_CATEGORY_HATE_SPEECH", threshold: "BLOCK_NONE" },
          { category: "HARM_CATEGORY_SEXUALLY_EXPLICIT", threshold: "BLOCK_NONE" },
          { category: "HARM_CATEGORY_DANGEROUS_CONTENT", threshold: "BLOCK_NONE" },
          { category: "HARM_CATEGORY_CIVIC_INTEGRITY", threshold: "BLOCK_NONE" }
      ]
    } else {
      $safety_settings
    }

  if ($number_of_images > 4) and ($model like "imagen") {
    return-error "Max. number of requested images is 4!!!"
  }

  if ($task like "edit") and ($model like "imagen") {
    return-error "Editing mode not available form Imagen model!"
  }

  let gen = if ($model like "imagen") {":predict"} else {":generateContent"}

  let input_model = $model
  let model = if $model == "gemini" {"gemini-2.5-flash-image"} else {$model}
  let model = if $model == "imagen3" {"imagen-3.0-generate-002"} else {$model}
  let model = if $model == "imagen4" {"imagen-4.0-generate-001"} else {$model}
  let model = if $model == "imagen4ultra" {"imagen-4.0-generate-001"} else {$model}

  let url_request = {
      scheme: "https",
      host: "generativelanguage.googleapis.com",
      path: ("/v1beta/models/" + $model + $gen),
      params: { key: $apikey }
    } | url join

  let output = if ($output | is-empty) {
      (google_ai --select_preprompt dalle_image_name -d true $prompt -P $paid | from json | get name) + "_G"
    } else {
      $output
    }

  #translate prompt if not in english
  let english = google_ai --select_preprompt is_in_english -d true $prompt -P $paid | from json | get english | into bool
  let prompt = if $english and $task == "generation" {google_ai --select_system ai_art_creator --select_preprompt translate_dalle_prompt -d true $prompt -P $paid} else {$prompt}
  let prompt = if $task == "generation" {
      google_ai --select_system ai_art_creator --select_preprompt improve_dalle_prompt -d true $prompt -P $paid
    } else {
      $prompt
    }

  print (echo-g "improved prompt: ")
  print ($prompt)

  match $task {
    "generation" => {
        let request = if ($model like "imagen") {
          {
            instances: [ { prompt: $prompt } ],
            parameters: {
              sampleCount: $number_of_images,
              aspect_ratio: $aspect_ratio,
              person_generation: $person_generation
            }
          }
        } else {
          {
            contents: [{ parts: [ { text: $prompt } ] }],
            generationConfig:{ responseModalities:["Text","Image"] },
            safetySettings: $safetySettings
          }
        }

        let answer = (http post -t application/json $url_request $request -e)
        if (($answer | get -o error) != null) {
          return-error "Image generation failed: the API returned an error (details omitted to avoid leaking credentials)."
        }
        
        if ($model like "imagen") {
          $answer.predictions.bytesBase64Encoded
          | enumerate 
          | each {|img|
              print (echo-g $"saving image ($img.index | into string)...")
              $img.item 
              | decode base64
              | save -f ($output + $"_($img.index | into string).png")
            }
        } else {
          $answer.candidates.content.parts.0.inlineData.data.0 
          | decode base64 
          | save -f ($output + ".png")
        }
      },

    "edit" => {
        let request = {
            contents: [{
              parts: [
                { text: $prompt },
                {
                  inline_data: {
                    mime_type: "image/jpeg",
                    data: (open ($image | path expand) | encode base64)
                  }
                }
              ]
            }],
            generationConfig:{ responseModalities:["Text","Image"] },
            safetySettings: $safetySettings
          }

        let answer = (http post -t application/json $url_request $request -e)
        if (($answer | get -o error) != null) {
          return-error "Image generation failed: the API returned an error (details omitted to avoid leaking credentials)."
        }

        $answer.candidates.content.parts.0.inlineData.data.0 
        | decode base64 
        | save -f ($output + ".png")
      },
    
    _ => {return-error $"($task) not available!!!"}
  }
}

# Core web search summarization pipeline defaulting to Gemini; accepts a custom summarizer closure for other providers
export def _google-search-summary-core [
  question: string          # The question made to google
  web_content = ""          # Output of google_search, md or table
  --md(-m)                  # Return concatenated md instead of table
  --model(-M): string = "gemini" # Provider/model label used for logging & max_words
  --paid(-P)                # Use paid gemini
  --summarizer: closure     # Optional closure {|complete_prompt| ... } for custom providers
] {
  let web_content = if ($web_content | is-empty) { $in } else { $web_content }
  let max_words = if $model == "gemini" { 800000 } else { 100000 }
  let n_webs = if ($web_content | is-empty) {
    0
  } else if ($web_content | describe | split row '<' | get 0) like "table" {
    $web_content | length
  } else {
    0
  }

  let prompt = open --raw ([$env.MY_ENV_VARS.llms_configs prompt summarize_html2text.md] | path join)
    | str replace "<question>" $question

  let summarize_one = { |text: string|
    let complete_prompt = $prompt + "\n'''\n" + $text + "\n'''"
    if $summarizer != null {
      do $summarizer $complete_prompt
    } else {
      google_ai $complete_prompt --select_system html2text_summarizer -P $paid
    }
  }

  print (echo-g $"asking ($model) to summarize the web results...")

  if ($n_webs == 0) {
    print (echo-c $"summarizing md web results..." "green")
    return (do $summarize_one $web_content)
  }

  mut content = []
  for i in 0..($n_webs - 1) {
    let web = $web_content | get $i
    print (echo-c $"summarizing the results of ($web.displayLink)..." "green")
    let truncated_content = $web.content | str truncate -m $max_words
    $content = $content ++ [(do $summarize_one $truncated_content)]
  }

  let content = $content | wrap content
  let updated_content = $web_content | reject content | merge $content

  if $md {
    mut md_output = ""
    for i in 0..($n_webs - 1) {
      let web = $updated_content | get $i
      $md_output = $md_output + "# " + $web.title + "\n"
      $md_output = $md_output + "link: " + $web.link + "\n\n"
      $md_output = $md_output + $web.content + "\n\n"
    }
    return $md_output
  } else {
    return $updated_content
  }
}

# Summarize Google search results using Gemini
@category ai
@search-terms google-search summary gemini
export def google-search-summary-gemini [
  question: string          # The question made to google
  web_content = ""          # Output of google_search, md or table
  --md(-m)                  # Return concatenated md instead of table
  --model(-M): string = "gemini" # Kept for call compatibility with google-search callers
  --paid(-P)                # Use paid gemini
] {
  let resolved_content = if ($web_content | is-empty) { $in } else { $web_content }
  _google-search-summary-core $question $resolved_content --md=$md --model $model --paid=$paid
}

# =========================================================
# Google Interactions API Suite (ai google-interaction)
# =========================================================

# List background interactions tracked in history
@category ai
@search-terms gemini interaction background list
export def "ai google-interaction list" [
    --all(-a)                               # refresh live status of in-progress jobs from API
    --paid(-P)                              # use paid API key for refresh
] {
    mut history = (load-interactions-history)
    if ($history | is-empty) {
        print (echo-y "No background interactions found in history.")
        return []
    }

    if $all {
        print (echo-g "Refreshing live status for active interactions...")
        let apikey = if $paid { get-api-key "google.gemini_paid" } else { get-api-key "google.gemini" }
        $history = ($history | each { |item|
            if ($item.status == "in_progress" or $item.status == "requires_action") {
                let url_request = {
                    scheme: "https",
                    host: "generativelanguage.googleapis.com",
                    path: ("/v1beta/interactions/" + $item.id),
                    params: { key: $apikey }
                } | url join

                let response = (try {
                    http get -H ["Api-Revision", "2026-05-20"] $url_request -e
                } catch { null })

                if ($response != null) and ($response | get status? | is-not-empty) {
                    $item | upsert status $response.status | upsert updated_at (format-iso-utc)
                } else {
                    $item
                }
            } else {
                $item
            }
        })
        save-interactions-history $history
    }

    return ($history 
        | sort-by created_at -r 
        | select id created_at (if ($history | columns | any {|c| $c == "type"}) { "type" } else { "model" }) model status prompt
        | rename -c { prompt: "prompt_preview" }
        | each { |row| $row | upsert prompt_preview ($row.prompt_preview | default "" | str substring 0..60) }
    )
}

# Check the live status of a Google Interaction
@category ai
@search-terms gemini interaction background status
export def "ai google-interaction status" [
    id?: string                             # interaction ID (interactive list if omitted)
    --paid(-P)                              # use paid API key
] {
    let interaction_id = if ($id | is-not-empty) {
        $id
    } else {
        let history = (load-interactions-history)
        if ($history | is-empty) {
            return-error "No interaction ID provided and no history found!"
        }
        let selection = ($history 
            | sort-by created_at -r 
            | each {|row| { display: $"($row.created_at) [($row.status)] ($row.model): ($row.prompt | default '' | str substring 0..50)...", id: $row.id } }
            | input list -d display "Select an interaction to check status:")
        if ($selection | is-empty) { return }
        $selection.id
    }

    let apikey = if $paid { get-api-key "google.gemini_paid" } else { get-api-key "google.gemini" }
    let url_request = {
        scheme: "https",
        host: "generativelanguage.googleapis.com",
        path: ("/v1beta/interactions/" + $interaction_id),
        params: { key: $apikey }
    } | url join

    let response = http get -H ["Api-Revision", "2026-05-20"] $url_request -e
    if ($response | get error? | is-not-empty) {
        return-error $response.error.message
    }

    if ($response | get status? | is-not-empty) {
        update-interaction-status $interaction_id $response.status
    }

    return $response
}

# Retrieve the output of a completed Google Interaction
@category ai
@search-terms gemini interaction background retrieve
export def "ai google-interaction retrieve" [
    id?: string                             # interaction ID (interactive list if omitted)
    --output(-o): string                    # output filename to save response
    --copy(-c)                              # copy output text to system clipboard
    --json                                  # return full raw JSON response
    --paid(-P)                              # use paid API key
] {
    let interaction_id = if ($id | is-not-empty) {
        $id
    } else {
        let history = (load-interactions-history)
        if ($history | is-empty) {
            return-error "No interaction ID provided and no history found!"
        }
        let selection = ($history 
            | sort-by created_at -r 
            | each {|row| { display: $"($row.created_at) [($row.status)] ($row.model): ($row.prompt | default '' | str substring 0..50)...", id: $row.id } }
            | input list -d display "Select an interaction to retrieve:")
        if ($selection | is-empty) { return }
        $selection.id
    }

    let response = (if $paid { ai google-interaction status $interaction_id -P } else { ai google-interaction status $interaction_id })

    if ($json) {
        return $response
    }

    if ($response.status != "completed") {
        print (echo-y $"Interaction ($interaction_id) is currently '($response.status)'.")
        return $response
    }

    let report = (extract-interaction-text $response)
    if ($report | is-empty) {
        print (echo-r "Warning: Could not find extracted text in the interaction response.")
        return $response
    }

    if ($copy) {
        try {
            $report | wl-copy
            print (echo-g "Output copied to clipboard via wl-copy.")
        } catch {
            try {
                $report | xclip -selection clipboard
                print (echo-g "Output copied to clipboard via xclip.")
            } catch {
                print (echo-y "Warning: Could not copy to clipboard (neither wl-copy nor xclip available).")
            }
        }
    }

    if ($output | is-not-empty) {
        $report | save -f $output
        print (echo-g $"Interaction output saved to ($output)")
    }

    return $report
}

# Cancel a running Google Interaction
@category ai
@search-terms gemini interaction background cancel
export def "ai google-interaction cancel" [
    id?: string                             # interaction ID (interactive list if omitted)
    --paid(-P)                              # use paid API key
] {
    let interaction_id = if ($id | is-not-empty) {
        $id
    } else {
        let history = (load-interactions-history)
        if ($history | is-empty) {
            return-error "No interaction ID provided and no history found!"
        }
        let selection = ($history 
            | where status == "in_progress" or status == "requires_action"
            | sort-by created_at -r 
            | each {|row| { display: $"($row.created_at) [($row.status)] ($row.model): ($row.prompt | default '' | str substring 0..50)...", id: $row.id } }
            | input list -d display "Select an active interaction to cancel:")
        if ($selection | is-empty) { return }
        $selection.id
    }

    let apikey = if $paid { get-api-key "google.gemini_paid" } else { get-api-key "google.gemini" }
    let url_request = {
        scheme: "https",
        host: "generativelanguage.googleapis.com",
        path: $"/v1beta/interactions/($interaction_id)/cancel",
        params: { key: $apikey }
    } | url join

    let response = http post -H ["Api-Revision", "2026-05-20"] $url_request {} -e
    if ($response | get error? | is-not-empty) {
        return-error $response.error.message
    }

    update-interaction-status $interaction_id "cancelled"
    print (echo-g $"Interaction ($interaction_id) successfully cancelled.")
    return $response
}

# Delete an interaction from the server and local history
@category ai
@search-terms gemini interaction background delete
export def "ai google-interaction delete" [
    id?: string                             # interaction ID (interactive list if omitted)
    --paid(-P)                              # use paid API key
] {
    let interaction_id = if ($id | is-not-empty) {
        $id
    } else {
        let history = (load-interactions-history)
        if ($history | is-empty) {
            return-error "No interaction ID provided and no history found!"
        }
        let selection = ($history 
            | sort-by created_at -r 
            | each {|row| { display: $"($row.created_at) [($row.status)] ($row.model): ($row.prompt | default '' | str substring 0..50)...", id: $row.id } }
            | input list -d display "Select an interaction to delete:")
        if ($selection | is-empty) { return }
        $selection.id
    }

    let apikey = if $paid { get-api-key "google.gemini_paid" } else { get-api-key "google.gemini" }
    let url_request = {
        scheme: "https",
        host: "generativelanguage.googleapis.com",
        path: $"/v1beta/interactions/($interaction_id)",
        params: { key: $apikey }
    } | url join

    let response = http delete -H ["Api-Revision", "2026-05-20"] $url_request -e
    if ($response | get error? | is-not-empty) {
        return-error $response.error.message
    }

    mut history = (load-interactions-history)
    $history = ($history | where id != $interaction_id)
    save-interactions-history $history

    print (echo-g $"Interaction ($interaction_id) deleted.")
    return $response
}

# Watch a background interaction until completion with optional Discord alert
@category ai
@search-terms gemini interaction background watch
export def "ai google-interaction watch" [
    id?: string                             # interaction ID (interactive list if omitted)
    --interval(-i): int = 5                 # polling interval in seconds
    --discord(-D)                           # send Discord alert when interaction finishes
    --paid(-P)                              # use paid API key
] {
    let interaction_id = if ($id | is-not-empty) {
        $id
    } else {
        let history = (load-interactions-history)
        if ($history | is-empty) {
            return-error "No interaction ID provided and no history found!"
        }
        let selection = ($history 
            | where status == "in_progress" or status == "requires_action"
            | sort-by created_at -r 
            | each {|row| { display: $"($row.created_at) [($row.status)] ($row.model): ($row.prompt | default '' | str substring 0..50)...", id: $row.id } }
            | input list -d display "Select an active interaction to watch:")
        if ($selection | is-empty) { return }
        $selection.id
    }

    print (echo-g $"Watching interaction ($interaction_id)... \(Polling every ($interval)s\)")
    mut current_status = "in_progress"
    mut response: any = null

    loop {
        $response = (if $paid { ai google-interaction status $interaction_id -P } else { ai google-interaction status $interaction_id })
        $current_status = ($response | get status? | default "unknown")
        
        print (echo-c $"[ (date now | format date '%H:%M:%S') ] Status: " "yellow") (echo-c $"($current_status)" "green")

        if ($current_status != "in_progress" and $current_status != "requires_action") {
            break
        }
        sleep ($interval * 1sec)
    }

    if $discord {
        let msg = $"🤖 **Gemini Interaction Finished**\n\n**ID:** `($interaction_id)`\n**Status:** `($current_status)`\n\nRetrieve with: `ai google-interaction retrieve ($interaction_id)`"
        try {
            to-discord $msg -p
            print (echo-g "Discord notification sent.")
        } catch { |e|
            print (echo-y $"Warning: Could not send Discord alert: ($e.msg)")
        }
    }

    if ($current_status == "completed") {
        print (echo-g $"Interaction completed! Retrieving output...")
        return (ai google-interaction retrieve $interaction_id)
    } else {
        print (echo-r $"Interaction finished with status: ($current_status)")
        return $response
    }
}

# Start a Gemini Deep Research session
@category ai
@search-terms gemini deep-research
export def "ai deep-research start" [
    prompt: string                          # the research prompt
    --max(-M)                               # use deep-research-max-preview-04-2026
    --no-thinking(-T)                       # disable thinking summaries
    --no-visual(-V)                         # disable visualizations
    --planning(-p)                          # enable collaborative planning
    --paid(-P)                              # use paid API key
] {
    let apikey = if $paid {
        get-api-key "google.gemini_paid"
    } else {
        get-api-key "google.gemini"
    }

    let agent = if $max {
        "deep-research-max-preview-04-2026"
    } else {
        "deep-research-preview-04-2026"
    }

    let agent_config = {
        type: "deep-research",
        thinking_summaries: (if $no_thinking { "none" } else { "auto" }),
        visualization: (if $no_visual { "off" } else { "auto" }),
        collaborative_planning: $planning
    }

    let url_request = {
        scheme: "https",
        host: "generativelanguage.googleapis.com",
        path: "/v1beta/interactions",
        params: { key: $apikey }
    } | url join

    let request = {
        agent: $agent,
        input: $prompt,
        background: true,
        store: true,
        agent_config: $agent_config
    }

    print (echo-g $"Starting deep research with agent: ($agent)...")
    
    let response = http post -t application/json -H ["Api-Revision", "2026-05-20"] $url_request $request -e
    
    if ($response | get error? | is-not-empty) {
        return-error $response.error.message
    }

    # Save planning response to JSON if planning is enabled
    if $planning {
        let plan_file = $"plan-($response.id).json"
        $response | save -f $plan_file
        print (echo-g $"Collaborative plan saved to ($plan_file)")
    }
    
    # Save ID to local config for convenience
    { interaction_id: $response.id } | save -f .gemini-research.json
    
    # Log to global history in Yandex.Disk
    let history_file = ("~/Yandex.Disk/.gemini-deep-research-history.json" | path expand)
    let history_entry = {
        id: $response.id,
        prompt: $prompt,
        agent: $agent,
        model: $agent,
        type: "deep-research",
        created_at: (format-iso-utc),
        status: "in_progress",
        planning: $planning,
        paid: $paid
    }

    # Record in unified interaction history
    record-interaction $history_entry

    mut history = if ($history_file | path exists) { open $history_file } else { [] }
    $history = ($history | append $history_entry)
    $history | save -f $history_file

    return $response
}

# Check the status of Gemini Deep Research sessions
@category ai
@search-terms gemini deep-research
export def "ai deep-research status" [
    --id: string                            # interaction ID (optional)
    --all(-a)                               # refresh status of ALL jobs (including completed)
    --paid(-P)                              # use paid API key
] {
    let history_file = ("~/Yandex.Disk/.gemini-deep-research-history.json" | path expand)
    
    if ($id | is-not-empty) {
        # Single ID check logic
        let apikey = if $paid { get-api-key "google.gemini_paid" } else { get-api-key "google.gemini" }
        let url_request = {
            scheme: "https",
            host: "generativelanguage.googleapis.com",
            path: ("/v1beta/interactions/" + $id),
            params: { key: $apikey }
        } | url join

        let response = http get -H ["Api-Revision", "2026-05-20"] $url_request -e
        if ($response | get error? | is-not-empty) { return-error $response.error.message }
        
        # Update history if ID exists there
        if ($history_file | path exists) {
            mut history = open $history_file
            if ($history | where id == $id | is-not-empty) {
                $history = ($history | each {|job| if $job.id == $id { $job | merge { status: $response.status } } else { $job } })
                $history | save -f $history_file
            }
        }
        return $response
    } else {
        # History list and refresh logic
        if not ($history_file | path exists) {
            # Fallback to local config for a single check if no history exists
            if (".gemini-research.json" | path exists) {
                let local_id = open .gemini-research.json | get interaction_id
                return (if $paid { ai deep-research status --id $local_id -P } else { ai deep-research status --id $local_id })
            }
            print (echo-y "No history or local job found.")
            return []
        }

        mut history = open $history_file
        print (echo-g "Checking for updates on incomplete jobs...")
        
        $history = ($history | enumerate | each {|row|
            let job = $row.item
            if $all or ($job.status != "completed" and $job.status != "failed") {
                try {
                    # Call self with ID to perform API check and history update logic
                    let updated = (if $paid { ai deep-research status --id $job.id -P } else { ai deep-research status --id $job.id })
                    $job | merge { status: $updated.status }
                } catch {
                    $job
                }
            } else {
                $job
            }
        })
        
        $history | save -f $history_file
        return ($history | sort-by created_at -r)
    }
}

# Retrieve results from a completed Gemini Deep Research session
@category ai
@search-terms gemini deep-research
export def "ai deep-research retrieve" [
    --id: string                            # specific interaction ID
    --output(-o): string                    # output filename (default: report-<id>.md)
    --paid(-P)                              # use paid API key
] {
    let interaction_id = if ($id | is-not-empty) {
        $id
    } else {
        let history_file = ("~/Yandex.Disk/.gemini-deep-research-history.json" | path expand)
        if not ($history_file | path exists) {
            # Fallback to local config if history doesn't exist yet
            if (".gemini-research.json" | path exists) {
                open .gemini-research.json | get interaction_id
            } else {
                return-error "No ID provided and no history/local config found!"
            }
        } else {
            let selection = (open $history_file 
                | sort-by created_at -r 
                | each {|row| { display: $"($row.created_at) - ($row.status): ($row.prompt | str substring 0..60)...", id: $row.id } }
                | input list -d display "Select a research job to retrieve:")
            
            if ($selection | is-empty) { return }
            $selection.id
        }
    }

    let response = (if $paid { ai deep-research status --id $interaction_id -P } else { ai deep-research status --id $interaction_id })
    
    if $response.status != "completed" {
        print (echo-y $"Research session ($interaction_id) is still ($response.status).")
        return $response
    }

    # Extract report text using shared helper
    let report = (extract-interaction-text $response)

    if ($report | is-empty) {
        print (echo-r "Error: Could not find report content in the interaction response.")
        print "Raw response structure:"
        print ($response | columns)
        return $response
    }

    let filename = if ($output | is-empty) { $"report-($interaction_id).md" } else { $output }

    $report | save -f $filename
    print (echo-g $"Research report saved to ($filename)")
    
    return {
        id: $interaction_id,
        status: $response.status,
        filename: $filename,
        report_preview: ($report | str substring 0..200)
    }
}

# Respond to a research plan (Approve or give feedback)
@category ai
@search-terms gemini deep-research planning
export def "ai deep-research plan-respond" [
    feedback: string                        # your approval (e.g., "Approve") or feedback
    --id: string                            # interaction ID (optional)
    --paid(-P)                              # use paid API key
] {
    let interaction_id = if ($id | is-not-empty) {
        $id
    } else {
        let history_file = ("~/Yandex.Disk/.gemini-deep-research-history.json" | path expand)
        if not ($history_file | path exists) {
            if (".gemini-research.json" | path exists) {
                open .gemini-research.json | get interaction_id
            } else {
                return-error "No ID provided and no history/local config found!"
            }
        } else {
            let history = open $history_file | where planning == true and status != "continued"
            if ($history | is-empty) {
                if (".gemini-research.json" | path exists) {
                    open .gemini-research.json | get interaction_id
                } else {
                    return-error "No jobs with planning found in history!"
                }
            } else {
                let selection = ($history 
                    | sort-by created_at -r 
                    | each {|row| { display: $"($row.created_at) - ($row.status): ($row.prompt | str substring 0..60)...", id: $row.id } }
                    | input list -d display "Select a planning job to respond to:")
                
                if ($selection | is-empty) { return }
                $selection.id
            }
        }
    }

    let apikey = if $paid {
        get-api-key "google.gemini_paid"
    } else {
        get-api-key "google.gemini"
    }

    # Retrieve job details from history to get the agent/model
    let history_file = ("~/Yandex.Disk/.gemini-deep-research-history.json" | path expand)
    let job = if ($history_file | path exists) {
        open $history_file | where id == $interaction_id | first
    } else {
        { agent: "deep-research-preview-04-2026" } # Fallback
    }

    let url_request = {
        scheme: "https",
        host: "generativelanguage.googleapis.com",
        path: "/v1beta/interactions", # Correct endpoint: base /interactions
        params: { key: $apikey }
    } | url join

    let request = {
        input: $feedback,
        agent: $job.agent,
        previous_interaction_id: $interaction_id,
        agent_config: {
            type: "deep-research",
            collaborative_planning: false
        },
        background: true,
        store: true
    }

    print (echo-g $"Sending plan response for interaction: ($interaction_id)...")
    
    let response = http post -t application/json -H ["Api-Revision", "2026-05-20"] $url_request $request -e

    if ($response | describe | str starts-with "string") {
        return-error ("API returned a non-JSON response: " + $response)
    }

    if ($response | get -o error | is-not-empty) {
        return-error $response.error.message
    }

    # Update local config with the NEW continuation ID
    { interaction_id: $response.id } | save -f .gemini-research.json
    
    # Update global history: Mark the OLD job as 'continued' and log the NEW job ID
    if ($history_file | path exists) {
        mut history = open $history_file
        
        # 1. Update the original plan job
        $history = ($history | each {|job| 
            if $job.id == $interaction_id { 
                $job | merge { status: "continued" } 
            } else { 
                $job 
            } 
        })

        # 2. Add the new execution job
        let history_entry = {
            id: $response.id,
            prompt: $job.prompt,
            agent: $job.agent,
            created_at: (format-iso-utc),
            status: "in_progress",
            planning: false
        }
        $history = ($history | append $history_entry)
        $history | save -f $history_file
    }
    
    return $response
}

# Helper to execute multiple web searches in parallel and consolidate results.
export def "ai web_search-multi" [
  queries: list<string>                   # The list of search queries to execute
  --web_results(-n): int = 5              # Number of web results per query
  --web_engine: string = "ollama"         # Search engine to use ('ollama', 'google', or 'exa')
  --verbose(-v): any = false              # Verbose flag to output progress
] {
  if ($queries | is-empty) {
    return ""
  }

  let web_content_list = $queries | par-each {|q|
    if $verbose { print (echo-g $"Searching: ($q)") }
    let raw_res = try {
      web_search $q -n $web_results -m --verbose (if $verbose { true } else { false }) -e $web_engine
    } catch {|e|
      if $verbose { print (echo-r $"Search failed for '($q)': ($e.msg)") }
      ""
    }

    if ($raw_res | is-empty) {
      ""
    } else {
      $"### Search Query: ($q)\n\n($raw_res)\n"
    }
  }

  return ($web_content_list | where {|c| not ($c | is-empty)} | str join "\n")
}
