# Centralized model selection: reads the default model exported by ai_google.nu (which also mirrors it into MY_ENV_VARS.gemini_model_to_use)
const gemini_model_to_use = $last_gemini_model
const gemini_utility_model = $last_gemini_utility_model

#ai tools
export def "ai help" [] {
  let commands_description = [
    { name: "ai help", description: "Show this help message" },
    { name: "chatpdf add", description: "Upload a PDF file to the chatpdf server" },
    { name: "chatpdf del", description: "Delete a file from the chatpdf server" },
    { name: "chatpdf ask", description: "Chat with a PDF via chatpdf" },
    { name: "askpdf", description: "Fast call to chatpdf ask with options" },
    { name: "chatpdf list", description: "List documents uploaded to chatpdf" },
    { name: "claude_ai", description: "Single call to anthropic claude ai LLM api wrapper" },
    { name: "deep_l", description: "Wrapper for the deepl translation api" },
    { name: "ai elevenlabs-tts", description: "ElevenLabs text-to-speech wrapper" },
    { name: "google_ai", description: "Single call to google ai LLM api wrapper and chat mode" },
    { name: "google_aimage", description: "Single call to google ai LLM image generations api wrapper" },
    { name: "ai google_search-summary", description: "Summarize the output of google_search via ai" },
    { name: "ai google-interaction", description: "Manage Google Interactions API background tasks (list, status, retrieve, cancel, delete, watch)" },
    { name: "ai deep-research", description: "Gemini Deep Research session manager (start, status, retrieve, plan-respond)" },
    { name: "ai web_search-multi", description: "Execute multiple web searches in parallel and consolidate results" },
    { name: "o_llama", description: "Single call ollama wrapper" },
    { name: "chat_gpt", description: "Single call chatgpt wrapper" },
    { name: "dall_e", description: "Single call to openai dall-e models" },
    { name: "ai openai-tts", description: "OpenAI text-to-speech wrapper" },
    { name: "stable_diffusion", description: "Single call to stable diffusion models" },
    { name: "token2word", description: "Calculate aprox words per tokens" },
    { name: "askai", description: "Fast call to the chat_gpt and gemini wrappers" },
    { name: "bard", description: "Alias for 'askai -cGW 2' (chat with Gemini 1.5)" },
    { name: "ochat", description: "Alias for 'askai -con 2' (chat with Ollama)" },
    { name: "ai git-push", description: "Generate a git commit message via AI and push changes" },
    { name: "ai audio2text", description: "Audio to text transcription via Whisper" },
    { name: "ai video2text", description: "Video to text transcription (extracts audio first)" },
    { name: "ai media-summary", description: "Get an AI summary of a video, audio, subtitle file, or YouTube URL" },
    { name: "aimsy", description: "Alias for 'ai media-summary -Gt youtube'" },
    { name: "aimsc", description: "Alias for 'ai media-summary -Gt class'" },
    { name: "ai transcription-summary", description: "Summarize transcription text using AI" },
    { name: "ai yt-get-transcription", description: "Get transcription of a YouTube video URL" },
    { name: "ai generate-subtitles", description: "Generate subtitles for a video file via Whisper and translation APIs" },
    { name: "ai generate-subtitles-pipe", description: "Pipe version of ai generate-subtitles" },
    { name: "askaimage", description: "Fast call wrapper for DALL-E, Stable Diffusion, and Google image models" },
    { name: "tts", description: "Fast call to text-to-speech wrappers with defaults" },
    { name: "ai gcal", description: "Interact with Google Calendar using natural language via AI" },
    { name: "ai habitica", description: "Interact with Habitica using natural language via AI" },
    { name: "g", description: "Alias for 'ai gcal -G' (uses Gemini)" },
    { name: "ai trans", description: "AI translation via GPT, Gemini, or Ollama APIs" },
    { name: "get-deepl-lang-code", description: "Helper function to get DeepL language code from common language names" },
    { name: "ai trans-sub", description: "Translate subtitle files using AI or MyMemory" },
    { name: "ai debunk", description: "Debunk input using AI analysis and web search" },
    { name: "debunk-table", description: "Debug data given in table form" },
    { name: "ai analyze_paper", description: "Analyze and summarize a scientific paper using AI" },
    { name: "remove-code-blocks", description: "Remove code blocks from text" },
    { name: "ai batch-paper-analyser", description: "Batch analyze papers and generate a single, consolidated research review document via gemini" },
    { name: "ai analyze_ai_generated_text", description: "Analyze ai generated text using ai" },
    { name: "ai clean-text", description: "Clean and format raw text using AI" },
    { name: "ai analyze_religious_text", description: "Analyze religious text for claims, references, and message using AI" },
  ] | sort-by name

  # Calculate the maximum length of the command names for padding
  let max_name_length = $commands_description | get name | str length | math max

  try { rich rule "AI Automation Toolkit" --style "bold cyan" } catch { print "AI Tools Help:\n" }
  for cmd in $commands_description {
      let padded_name = $cmd.name | fill -w ($max_name_length + 2) -a left
      try {
          rich print $"  [bold cyan]($padded_name)[/] [dim]#[/] ($cmd.description)"
      } catch {
          print $"  ($padded_name)  # ($cmd.description)"
      }
  }
}

#calculate aprox words per tokens
#
#100 tokens about 60-80 words
@category ai
@search-terms token word
@example "Convert tokens to words" {token2word 1048000} --result [628800.0000 838400.0000]
export def token2word [
  tokens:int
  --min(-m):int = 60
  --max(-M):int = 80
  --rate(-r):int = 100
] {
  let token_units = $tokens / $rate
  math prod-list [$token_units $token_units] [$min $max]
}

const web_engines = ["ollama" "google" "exa"]
#fast call to the chat_gpt and gemini wrappers
#
#Only one system message flag allowed.
#
#--gpt and --gemini are mutually exclusive flags.
#
#Uses chatgpt by default
#
#if --force and --chat are used together, first prompt is taken from file
#
#For more personalization use `chat_gpt` or `google_ai`
# 
#A pre-prompt message is a pre-fabricated prompt that is appended before the user's prompt.
@category ai
@search-terms chatgpt gemini claude ollama ask
export def askai [
  prompt?:string   # string with the prompt, can be piped
  system?:string   # string with the system message. It has precedence over the s.m. flags
  --programmer(-P) # use programmer s.m with thinking_level low, else use assistant with thinking_level medium
  --nushell-programmer(-N) # use bash-nushell programmer s.m with thinking_level low, else use assistant with thinking_level medium
  --teacher(-T)    # use school teacher s.m with thinking_level medium, else use assistant with thinking_level medium
  --rubb(-R)       # use rubb s.m. with thinking_level minimal, else use assistant with thinking_level medium
  --create-school-eval(-s) #use school teacher s.m with thinking_level medium and school evaluation preprompt
  --biblical(-B)   # use biblical assistant s.m with thinking_level low
  --math-teacher(-M) # use undergraduate and postgraduate math teacher s.m. with thinking_level medium
  --google-assistant(-O) # use gOogle assistant (with web search) s.m with thinking_level low
  --engineer(-E)   # use prompt_engineer s.m. with thinking_level low and its preprompt
  --writer(-W)       # use writing_expert s.m with thinking_level medium
  --academic(-A)   # use academic writer improver s.m with thinking_level low, and its preprompt
  --fix-bug(-F)    # use programmer s.m. with thinking_level low and fix_code_bug preprompt
  --summarizer(-S) #use simple summarizer s.m with thinking_level low and its preprompt
  --linux-expert(-L) #use linux expert s.m with thinking_level low
  --curricular-designer(-U) #use curricular designer s.m. with thinking_level low
  --document(-d):string   # answer question from provided document
  --auxiliary-data(-a):string # include context file in the prompt
  --list-system(-l)       # select s.m from list (takes precedence over flags)
  --list-preprompt(-p)    # select pre-prompt from list (pre-prompt + ''' + prompt + ''')
  --delimit-with-quotes(-q) = true #add '''  before and after prompt
  --temperature(-t):float # takes precedence over the 0.7 and 0.9
  --gpt(-g)              # use gpt-5 instead of gpt-5-mini (default)
  --vision(-v)            # use gpt-4-vision/gemini-pro-vision
  --image(-i):string      # filepath of the image to prompt to vision models
  --fast(-f)   #get prompt from prompt.md file and save response to answer.md
  --gemini(-G) #use google gemini instead of chatgpt. 
  --paid       #use the billing account for gemini
  --chat(-c)   #use chat mode (text only). Only else valid flags: --gemini, --gpt
  --database(-D)   #load chat conversation from database
  --web-search(-w) #include web search results into the prompt
  --web-results(-n):int = 5 #how many web results to include
  --web-engine:string@$web_engines = "ollama" #how to get web results: ollama (default), google (Gemini native search), or exa
  --claude(-C)  #use anthropic claude sonnet-4-5
  --ollama(-o)  #use ollama models
  --ollama-model(-m):string #select ollama model to use
  --embed(-e) #make embedding instead of generate or chat
  --thinking-level:string@$thinking_levels # override thinking_level for gemini calls (no short flag; -e is taken by --embed)
  --background(-b) = false # execute query in the background (for gemini)
] {
  let prompt = if $fast {
      open --raw ($env.MY_ENV_VARS.chatgpt | path join prompt.md) 
    } else {
      get-input $in $prompt
    }

  if ($auxiliary_data | is-not-empty ) and not ($auxiliary_data | path expand | path exists) {
    return-error "auxiliary data doesn't exists"
  }
  
  let prompt = if ($auxiliary_data | is-not-empty) {
      $prompt + "\n\n" + ($auxiliary_data | path expand | open)
    } else {
      $prompt
    } 

  if ($prompt | is-empty) and not $chat {
    return-error "no prompt provided!"
  }
  
  if $gpt and $gemini {
    return-error "Please select only one ai system!"
  }
  
  if $vision and ($image | is-empty) {
    return-error "vision models need and image file!"
  }
  
  let temp = if ($temperature | is-empty) {
    if $programmer or $fix_bug or $nushell_programmer {
      0.75
    } else if $teacher or $math_teacher or $create_school_eval {
      0.95
    } else if $engineer or $curricular_designer {
      0.8
    } else if $rubb {
      0.65
    } else if $academic or $biblical {
      0.78
    } else if $linux_expert {
      0.85
    } else if $summarizer or $google_assistant {
      0.7
    } else if $gpt {
      1
    } else {
      0.9
    }
  } else {
    $temperature
  }
  
  # Derive thinking_level for gemini calls from personality mapping (--thinking-level flag overrides)
  let tl_level = if ($thinking_level | is-not-empty) {
    $thinking_level
  } else {
    match $temp {
      $t if $t >= 0.9 => "medium"
      $t if $t >= 0.7 => "low"
      _ => "minimal"
    }
  }
  

  let system = if ($system | is-empty) {
      if $list_system {
        ""
      } else if $programmer or $fix_bug {
        "programmer"
      } else if $nushell_programmer {
        "bash_nushell_programmer_with_nushell_docs"
      } else if $teacher or $create_school_eval {
        "school_teacher"
      } else if $engineer {
        "prompt_engineer"
      } else if $rubb {
        "rubb_2024"
      } else if $academic {
        "academic_writer_improver"
      } else if $biblical {
        "biblical_assistant"
      } else if $summarizer {
        "simple_summarizer"
      } else if ($document | is-not-empty) {
        "document_expert"
      } else if $linux_expert {
        "linux_expert"
      } else if $math_teacher {
        "math_teacher"
      } else if $google_assistant {
        "google_assistant"
      } else if $curricular_designer {
        "curr_designer"
      } else {
        "assistant"
      }
    } else {
      $system
    }
  

  let pre_prompt = if $academic {
      "improve_academic_writing"
    } else if $summarizer {
      "simple_summary"
    } else if ($document | is-not-empty) {
      "document_answer"
    } else if $engineer {
      "meta_prompt"
    } else if $fix_bug {
      "fix_code_bug"
    } else if $create_school_eval {
      "create_school_evaluation"
    } else {
      "empty"
    }
  

  #chat mode
  if $chat {
    if $gemini {
      google_ai $prompt -c -D $database --thinking_level $tl_level --select_system $system -p $list_preprompt -l $list_system -d false -w $web_search -n $web_results --select_preprompt $pre_prompt --document $document --web_engine $web_engine -m $gemini_model_to_use -P $paid
    } else if $ollama {
      o_llama $prompt -c -D $database -t $temp --select_system $system -p $list_preprompt -l $list_system -d false -w $web_search -n $web_results --select_preprompt $pre_prompt --document $document --web_engine $web_engine -m $ollama_model
    } else {
      # chat_gpt $prompt -c -D $database -t $temp --select_system $system -p $list_preprompt -l $list_system -d $delimit_with_quotes
      print (echo-g "in progress for chatgpt and claude")
    }
    return
  }

  # question mode
  #use google
  if $gemini {    
    let answer = if $vision {
        google_ai $prompt --thinking_level $tl_level -l $list_system -m gemini-pro-vision -p $list_preprompt -d true -i $image --select_preprompt $pre_prompt --select_system $system -P $paid --background $background
      } else {
        google_ai $prompt --thinking_level $tl_level -l $list_system -p $list_preprompt -m $gemini_model_to_use -d true -w $web_search -n $web_results --select_preprompt $pre_prompt --select_system $system --document $document --web_engine $web_engine -P $paid --background $background
      }
    

    if $fast {
      $answer | save -f ($env.MY_ENV_VARS.chatgpt | path join answer.md)
      return
    } else {
      return $answer  
    } 
  }

  #use claude
  if $claude {
    let answer = if $vision {
        claude_ai $prompt -t $temp -l $list_system -p $list_preprompt -m claude-vision -d true -i $image --select_preprompt $pre_prompt --select_system $system -w $web_search -n $web_results --web_engine $web_engine
      } else {
        claude_ai $prompt -t $temp -l $list_system -p $list_preprompt -m claude-sonnet-4-5 -d true  --select_preprompt $pre_prompt --select_system $system --document $document -w $web_search -n $web_results --web_engine $web_engine
      }
    

    if $fast {
      $answer | save -f ($env.MY_ENV_VARS.chatgpt | path join answer.md)
      return
    } else {
      return $answer  
    } 
  }

  #use ollama
  if $ollama {
    let answer = if $vision {
        o_llama $prompt -t $temp -l $list_system -p $list_preprompt -m $ollama_model -d true -i $image --select_preprompt $pre_prompt --select_system $system -w $web_search -n $web_results --web_engine $web_engine -e $embed
      } else {
        o_llama $prompt -t $temp -l $list_system -p $list_preprompt -m $ollama_model -d true  --select_preprompt $pre_prompt --select_system $system --document $document -w $web_search -n $web_results --web_engine $web_engine -e $embed
      }
    

    if $fast {
      $answer | save -f ($env.MY_ENV_VARS.chatgpt | path join answer.md)
      return
    } else {
      return $answer  
    } 
  }

  #use chatgpt
  let answer = if $vision {
      match [$list_system,$list_preprompt] {
        [true,true] => {chat_gpt $prompt -t $temp -l -m gpt-4-vision -p -d -i $image},
        [true,false] => {chat_gpt $prompt -t $temp -l -m gpt-4-vision -i $image},
        [false,true] => {chat_gpt $prompt -t $temp --select_system $system -m gpt-4-vision -p -d -i $image},
        [false,false] => {chat_gpt $prompt -t $temp --select_system $system -m gpt-4-vision -i $image},
      }
    } else {
      match [$gpt,$list_system,$list_preprompt] {
        [true,true,false] => {chat_gpt $prompt -t $temp -l -m gpt-5 --select_preprompt $pre_prompt -w $web_search -n $web_results --web_engine $web_engine},
        [true,false,false] => {chat_gpt $prompt -t $temp --select_system $system -m gpt-5 --select_preprompt $pre_prompt -w $web_search -n $web_results --web_engine $web_engine},
        [false,true,false] => {chat_gpt $prompt -t $temp -l --select_preprompt $pre_prompt -w $web_search -n $web_results --web_engine $web_engine},
        [false,false,false] => {chat_gpt $prompt -t $temp --select_system $system --select_preprompt $pre_prompt -w $web_search -n $web_results --web_engine $web_engine},
        [true,true,true] => {chat_gpt $prompt -t $temp -l -m gpt-5 -p -d -w $web_search -n $web_results},
        [true,false,true] => {chat_gpt $prompt -t $temp --select_system $system -m gpt-5 -p -d -w $web_search -n $web_results --web_engine $web_engine},
        [false,true,true] => {chat_gpt $prompt -t $temp -l -p -d -w $web_search -n $web_results --web_engine $web_engine},
        [false,false,true] => {chat_gpt $prompt -t $temp --select_system $system -p -d -w $web_search -n $web_results --web_engine $web_engine}
      }
    }
  

  if $fast {
    $answer | save -f ($env.MY_ENV_VARS.chatgpt | path join answer.md)
    return
  } else {
    return $answer  
  } 
}

#alias for bard
export alias bard = askai -cGn 2

#alias for ollama chat
export alias ochat = askai -con 2

#generate a git commit message via chatgpt and push the changes
#
#Inspired by https://github.com/zurawiki/gptcommit
@category ai
@search-terms git chatgpt gemini claude
export def "ai git-push" [
  --gpt(-g)   #use gpt-5 instead of gpt-5-mini
  --gemini(-G) #use google gemini model
  --claude(-C) #use antropic claude-sonnet-4-5
  --review(-r) #review and edit the commit message before pushing
  --paid(-P)   #use paid gemini
] {
  if $gpt and $gemini {
    return-error "select only one model!"
  }

  let max_words = if $gemini {800000} else if $claude {150000} else {300000}
  let max_words_short = if $gemini {800000} else if $claude {150000} else {300000}

  let model = if $gemini {"gemini"} else if $claude {"claude"} else {"chatgpt"}

  let changes = git status --porcelain | str trim
  if ($changes | is-empty) {
    print (echo-g "no changes to commit!")
    return
  }

  git add -A
  print (echo-g $"asking ($model) to summarize the differences in the repository...")
  let question = git diff --cached | str replace "\"" "'" -a
  let prompt = $question | str truncate -m $max_words
  let prompt_short = $question | str truncate -m $max_words_short

  let commit = try {
      match [$gpt,$gemini] {
        [true,false] => {
          try {
            chat_gpt $question -t 0.5 --select_system get_diff_summarizer --select_preprompt summarize_git_diff -d -m gpt-5
          } catch {
            try {
              chat_gpt $prompt -t 0.5 --select_system get_diff_summarizer --select_preprompt summarize_git_diff -d -m gpt-5
            } catch {
              chat_gpt $prompt_short -t 0.5 --select_system get_diff_summarizer --select_preprompt summarize_git_diff_short -d -m gpt-5
            }
          }
        },
        [false,false] => {
          try {
            chat_gpt $question -t 0.5 --select_system get_diff_summarizer --select_preprompt summarize_git_diff -d
          } catch {
            try {
              chat_gpt $prompt -t 0.5 --select_system get_diff_summarizer --select_preprompt summarize_git_diff -d
            } catch {
              chat_gpt $prompt_short -t 0.5 --select_system get_diff_summarizer --select_preprompt summarize_git_diff_short -d
            }
          }
        },
        [false,true] => {
          let q_model = (gemini-quality-model --paid=$paid)
          try {
            google_ai $question -e low --select_system get_diff_summarizer --select_preprompt summarize_git_diff -d true -m $q_model -P $paid
          } catch {
            try {
              google_ai $prompt -e low --select_system get_diff_summarizer --select_preprompt summarize_git_diff -d true -m $q_model -P $paid
            } catch {
              google_ai $prompt_short -e low --select_system get_diff_summarizer --select_preprompt summarize_git_diff_short -d true -m $q_model -P $paid
            }
          }
        }
      }
    } catch {
      null | input --reedline (echo-g $"Something happened with ($model). Enter your commit message or leave empty to stop: ")
    }
  

  if ($commit | is-empty) {
    git restore --staged .
    return-error "Execution stopped by the user!"
  }

  #errors now give a record instead of empty string
  mut final_commit = if ($commit | typeof) != "string" {
    input --reedline (echo-g $"Something happened with ($model). Enter your commit message or leave empty to stop: ")
  } else {
    $commit
  }

  if ($final_commit | is-empty) {
    git restore --staged .
    return-error "Execution stopped by the user!"
  }

  print (echo-g "Generated commit message:")
  print (echo $final_commit)
  if $review {
    let choice = input (echo-g "Approve (y), Edit (e), or Cancel (n)? [y/e/n]: ")
    
    match $choice {
      "n" => {
        git restore --staged .
        return-error "Push cancelled by user."
      },
      "e" | "edit" => { $final_commit = input --reedline (echo-g "Enter new commit message: ") },
    }
  }

  print (echo-g "pushing the changes with that commit message...\n")

  let branch = git status 
    | lines 
    | first 
    | parse "On branch {branch}" 
    | str trim 
    | get branch
    | get 0
  

  git add -A
  git status
  git commit -m $final_commit

  try {
    git push origin $branch
  } catch {
    git push --set-upstream origin $branch
  }
}

const output_formats = ["txt", "vtt", "srt", "tsv", "json", "all"]
#audio to text transcription via whisper
@category ai
@search-terms audio text transcription whisper
export def "ai audio2text" [
  filename?:any                    #audio file input
  --language(-l) = "Spanish"  #language of audio file
  --output_format(-o):string@$output_formats = "txt" #output format: txt, vtt, srt, tsv, json, all
  --translate(-t)             #translate audio to english
  --filter_noise(-f) = false  #filter noise
  --notify(-n)                #notify to android via join/tasker
] {
  let filename = get-input $in $filename -n
  if ($filename | is-empty) { return-error "no input provided!" }
  let file = $filename | path parse | get stem

  mut start = ""
  mut end = ""

  if $filter_noise {
    print (echo-g $"reproduce ($filename) and select start and end time for noise segment, leave empty if no noise..." )
    $start = (input --reedline "start? (hh:mm:ss): ")
    $end = (input --reedline "end? (hh:mm:ss): ")
  }

  if ($start | is-empty) or ($end | is-empty) {
    print (echo-g "generating temp file...")
    if ($filename | path parse | get extension) like "mp3" {
      cp $filename $"($file)-clean.mp3"
    } else {
      ffmpeg -loglevel 1 -i $"($filename)" -acodec libmp3lame -ab 128k -vn $"($file)-clean.mp3"
    }
  } else {
    media remove-noise $filename $start $end 0.2 $"($file)-clean" -d false -E mp3
  }

  print (echo-g "transcribing to text...")
  match $translate {
    false => {whisper $"($file)-clean.mp3" --language $language --output_format $output_format --verbose False --fp16 False},
    true => {whisper $"($file)-clean.mp3" --language $language --output_format $output_format --verbose False --fp16 False --task translate}
  }

  if $notify {"transcription finished!" | tasker send-notification}
}

#video to text transcription 
@category ai
@search-terms video text transcription whisper
export def "ai video2text" [
  file?:any                                          #video file name with extension
  --language(-l):string = "Spanish"                  #language of audio file
  --output_format(-o):string@$output_formats = "txt" #output format: txt, vtt, srt, tsv, json, all
  --srt(-s)                                          #output transcript in srt format with timestamps
  --filter_noise(-f) = false                         #filter audio noise
  --notify(-n)                                       #notify to android via join/tasker
] {
  let file = get-input $in $file -n

  let resolved_format = if $srt { "srt" } else { $output_format }
  let stem = $file | path parse | get stem

  media extract-audio $file

  ai audio2text $"($stem).mp3" -l $language -f $filter_noise -o $resolved_format

  # Ensure target format file is named without -clean suffix if whisper created it
  if $resolved_format == "all" {
    for fmt in ["txt", "vtt", "srt", "tsv", "json"] {
      let clean_output = $"($stem)-clean.($fmt)"
      let final_output = $"($stem).($fmt)"
      if ($clean_output | path exists) {
        mv -f $clean_output $final_output
      }
    }
  } else {
    let clean_output = $"($stem)-clean.($resolved_format)"
    let final_output = $"($stem).($resolved_format)"
    if ($clean_output | path exists) {
      mv -f $clean_output $final_output
    }
  }

  if $notify {"audio extracted!" | tasker send-notification}
}

const types = ["meeting", "youtube", "class", "instructions"]
#get a summary of a video, audio, subtitle file or youtube video url via ai
@category ai
@search-terms media summary chatgpt gemini claude ollama
export def "ai media-summary" [
  file:any            # video, audio or subtitle file (vtt, srt, txt, url) file name with extension
  --lang(-l):string = "Spanish" # language of the summary
  --gpt(-g)             # to use gpt-5 instead of gpt-5-mini
  --gemini(-G)           # use google gemini instead of gpt
  --claude(-C)           # use anthropic claude
  --ollama(-o)           # use ollama
  --ollama_model(-m):string #ollama model to use
  --notify(-n)           # notify to android via join/tasker
  --upload(-u)           # upload extracted audio to gdrive
  --type(-t): string@$types = "meeting" # meeting, youtube, class or instructions
  --complete(-c):string  #use complete preprompt with input file as the incomplete summary
  --filter_noise(-f)     # filter audio noise
  --paid(-P)             #use paid gemini
] {
  let file = get-input $in $file -n

  if ($file | is-empty) {return-error "no input provided!"}

  mut title = $file | path parse | get stem 
  let extension = $file | path parse | get extension

  let prompt = $"does the extension file format ($file) correspond to and audio, video or subtitle file; or an url?. IMPORTANT: include as subtitle type files with txt extension. Please only return your response in json format, with the unique key 'answer' and one of the key values: video, audio, subtitle, url or none. In plain text without any markdown formatting, ie, without ```"
  let media_type = google_ai $prompt -m $gemini_utility_model -e minimal -P $paid | remove-code-blocks | from json | get answer
  match $media_type {
    "video" => {ai video2text $file -l $lang -f $filter_noise},
    "audio" => {ai audio2text $file -l $lang -f $filter_noise},
    "subtitle" => {
      match $extension {
        "vtt" => {ffmpeg -i $file -f srt $"($title)-clean.txt"},
        "srt" => {mv -f $file $"($title)-clean.txt"},
        "txt" => {mv -f $file $"($title)-clean.txt"},
        _ => {return-error "input not supported!"}
      }
    },
    "url" =>  {
                let subtitle_file = ai yt-get-transcription $file --language $lang --force-mp3
                $title = $subtitle_file | path parse | get stem
                mv -f $subtitle_file $"($title)-clean.txt"
              }
    _ => {return-error $"wrong media type: ($file)"}
  }

  let system_prompt = match $type {
    "meeting" => {"meeting_summarizer"},
    "youtube" => {"ytvideo_summarizer"},
    "class" => {"class_transcriptor"},
    "instructions" => {"instructions_extractor"},
    _ => {return-error "not a valid type!"}
  }

  let pre_prompt = match $type {
    "meeting" => {"consolidate_transcription"},
    "youtube" => {"consolidate_ytvideo"},
    "class" => {"consolidate_class"},
    "instructions" => {"consolidate_instructions"}
  }

  if $upload and $media_type in ["video" "audio" "url"] {
    print (echo-g $"uploading audio file...")
    let audio_file = if ($"($title)-clean.mp3" | path exists) {
      $"($title)-clean.mp3"
    } else if ($"($title).mp3" | path exists) {
      $"($title).mp3"
    } else {
      null
    }
    if $audio_file != null {
      cp $audio_file $env.MY_ENV_VARS.gdriveTranscriptionSummaryDirectory
    }
  }

  let the_subtitle = if ($"($title).txt" | path exists) {
    $"($title).txt"
  } else if ($"($title)-clean.txt" | path exists) {
    $"($title)-clean.txt"
  } else {
    return-error $"Transcript not found for ($title)"
  }

  print (echo-g $"transcription file saved as ($the_subtitle)")

  #removing existing temp files
  ls | where name like "split|summaries" | rm-pipe

  #definitions
  let output = $"($title)_summary.md"

  # dealing with the case when the transcription files has too many words for chatgpt
  let max_words = if $gemini {800000} else if $claude {150000} else {100000}
  let n_words = wc -w $the_subtitle | awk '{print $1}' | into int

  if $n_words > $max_words {
    print (echo-g $"splitting transcription of ($title)...")

    let filenames = $"($title)_split_"

    let split_command = "awk '{total+=NF; print > " + $"\"($filenames)\"" + "sprintf(\"%03d\",int(total/" + $"($max_words)" + "))" + "\".txt\"}'" + $" \"($the_subtitle)\""
  
    bash -c $split_command

    let files = ls | find -n split | where name not-like summary

    $files | each {|split_file|
      let t_input = open ($split_file | get name)
      let t_output = $split_file | get name | path parse | get stem
      ai transcription-summary $t_input $t_output -g $gpt -t $type -G $gemini -C $claude -o $ollama -m $ollama_model -P $paid
    }

    let temp_output = $"($title)_summaries.md"
    print (echo-g $"combining the results into ($temp_output)...")
    touch $temp_output

    let files = ls | find -n split | find summary | enumerate

    $files | each {|split_file|
      echo $"\n\nResumen de la parte ($split_file.index):\n\n" | save --append $temp_output
      open $split_file.item.name | save --append $temp_output
      echo "\n" | save --append $temp_output
    }

    let prompt = open $temp_output
    let model = if $gemini {"gemini"} else if $claude {"claude"} else if $ollama {"ollama"} else {"chatgpt"}

    print (echo-g $"asking ($model) to combine the results in ($temp_output)...")

    if $gpt {
      chat_gpt $prompt -t 0.5 --select_system $system_prompt --select_preprompt $pre_prompt -d -m gpt-5
    } else if $gemini {
      google_ai $prompt -e (gemini-quality-thinking --paid=$paid) --select_system $system_prompt --select_preprompt $pre_prompt -d true -m (gemini-quality-model --paid=$paid) -P $paid
    } else if $claude {
      claude_ai $prompt -t 0.5 --select_system $system_prompt --select_preprompt $pre_prompt -d true -m claude-sonnet-4-5
    } else if $ollama {
      o_llama $prompt -t 0.5 --select_system $system_prompt --select_preprompt $pre_prompt -d true -m $ollama_model
    } else {
      chat_gpt $prompt -t 0.5 --select_system $system_prompt --select_preprompt $pre_prompt -d
    }
    | save -f $output

    if $notify {"summary finished!" | tasker send-notification}

    if $upload {cp $output $env.MY_ENV_VARS.gdriveTranscriptionSummaryDirectory}
    return
  }
  
  ai transcription-summary (open $the_subtitle) $output -g $gpt -t $type -G $gemini -C $claude -o $ollama -m $ollama_model -c $complete -P $paid

  if $upload {cp $output $env.MY_ENV_VARS.gdriveTranscriptionSummaryDirectory}
  if $notify {"summary finished!" | tasker send-notification}
}

export alias aimsy = ai media-summary -Gt youtube
export alias aimsc = ai media-summary -Gt class

#resume video transcription text via gpt
@category ai
@search-terms transcription summary chagpt gemini claude ollama
export def "ai transcription-summary" [
  prompt                #transcription text
  output                #output name without extension
  --complete(-c):string #use complete preprompt with input file as the incomplete summary
  --gpt(-g) = false     #whether to use gpt-5
  --gemini(-G) = false  #use google gemini
  --claude(-C) = false  #use anthropic claide
  --ollama(-o) = false  #use ollama
  --ollama_model(-m):string #ollama model to use
  --type(-t): string = "meeting" # meeting, youtube, class or instructions
  --notify(-n)          #notify to android via join/tasker
  --paid(-P) = false    #use paid gemini
] {
  let output_file = $"($output | path parse | get stem).md"
  let model = if $gemini {"gemini"} else if $claude {"claude"} else {"chatgpt"}
  let complete_flag = $complete | is-not-empty

  if $complete_flag and not ($complete | path expand | path exists) {
    return-error $"($complete) doesn't exists!"
  }

  let system_prompt = match $type {
    "meeting" => {"meeting_summarizer"},
    "youtube" => {"ytvideo_summarizer"},
    "class" => {"class_transcriptor"},
    "instructions" => {"instructions_extractor"},
    _ => {return-error "not a valid type!"}
  }

  let pre_prompt = if not $complete_flag {
    match $type {
      "meeting" => {"summarize_transcription"},
      "youtube" => {"summarize_ytvideo"},
      "class" => {"process_class"},
      "instructions" => {"extract_instructions"}
    }
  } else {
    match $type {
      "meeting" => {"complete_transcription"},
      "youtube" => {"complete_ytvideo"},
      "class" => {"complete_class"},
      "instructions" => {"complete_instructions"}
    }
  }

  let prompt = if not $complete_flag {
    $prompt
  } else {
    (open ($complete | path expand)) + "\n\n# INPUT TRANSCRIPTIONn\n" + $prompt
  }

  print (echo-g $"asking ($model) for a summary of the file transcription...")
  if $gpt {
    chat_gpt $prompt -t 0.5 --select_system $system_prompt --select_preprompt $pre_prompt -d -m gpt-5
  } else if $gemini {
    google_ai $prompt -e (gemini-quality-thinking --paid=$paid) --select_system $system_prompt --select_preprompt $pre_prompt -d true -m (gemini-quality-model --paid=$paid) -P $paid
  } else if $claude {
    claude_ai $prompt -t 0.5 --select_system $system_prompt --select_preprompt $pre_prompt -d true -m claude-sonnet-4-5
  } else if $ollama {
    o_llama $prompt -t 0.5 --select_system $system_prompt --select_preprompt $pre_prompt -d true -m $ollama_model
  } else {
    chat_gpt $prompt -t 0.5 --select_system $system_prompt --select_preprompt $pre_prompt -d
  }
  | if $complete_flag {save -a $output_file} else {save -f $output_file}

  if $notify {"summary finished!" | tasker send-notification}
}

#get transcription of youtube video url
#
#First it tries to download the transcription. If it doens't success, it downloads audio and trancribe it using whisper.
#
#Two characters words for languages
#es: spanish
#fr: french
@category ai
@search-terms youtube transcription 
export def "ai yt-get-transcription" [
  url?:string   #video url
  --language = "English" #language of the summary (default english)
  --force-mp3
] {
  let lang = match $language {
    "English" => {"en"},
    "Spanish" => {"es"},
    "French" => {"fr"},
    _ => {return-error "Unsupported language"}
  }
  
  if $force_mp3 {
      let filename = yt-dlp --js-runtimes node --remote-components ejs:github --print filename $url | path parse | get stem | str append ".mp3"
      
      print (echo-g "downloading audio...")
      yt-dlp --js-runtimes node --remote-components ejs:github --no-warnings -x --audio-format mp3 $url -o $filename 
      
      print (echo-g "transcribing audio...")
      whisper $filename --language $language --output_format "txt" --verbose False --fp16 False
      
      return ($filename | str replace ".mp3" ".txt")
  }
  
  #deleting previous temp file
  if ((ls | find yt_temp | length) > 0) {rm yt_temp* | ignore}
  
  #getting the subtitle
  yt-dlp --js-runtimes node --remote-components ejs:github -N 10 --write-info-json $url --output yt_temp --skip-download

  let video_info = open yt_temp.info.json
  let title = $video_info | get title
  let subtitles_info = $video_info | get subtitles?
  let languages = $subtitles_info | columns
  let the_language = $languages | find $lang
  let the_subtitle = $"($title).txt"

  if ($the_language | is-empty) {
    #first try auto-subs then whisper
    yt-dlp --js-runtimes node --remote-components ejs:github -N 10 --write-auto-subs $url --output yt_temp --skip-download

    if ((ls | find yt_temp | find vtt | length) > 0) {
      ffmpeg -i (ls yt_temp*.vtt | get 0 | get name) -f srt $the_subtitle
    } else {
      print (echo-g "downloading audio...")
      yt-dlp --js-runtimes node --remote-components ejs:github -t mp3 $url -o $"($title).mp3"

      print (echo-g "transcribing audio...")
      whisper $"($title).mp3" --output_format srt --verbose False --fp16 False
      mv -f $"($title).srt" $the_subtitle
    }
  } else {
    let sub_url = $subtitles_info 
      | get ($the_language | get 0) 
      | where ext like "vtt" 
      | get url 
      | get 0
    
    http get $sub_url | save -f $the_subtitle

    ffmpeg -i $"($title).vtt" -f srt $the_subtitle
  }
  print (echo-g $"transcription file saved as ($the_subtitle)")

  ls | find yt_temp | rm-pipe
  return $the_subtitle
}

#generate subtitles of video file via whisper and mymemmory/openai api
#
#`? trans` and `whisper --help` for more info on languages
@category ai
@search-terms subtitles whisper
export def "ai generate-subtitles" [
  file?:any                             #input video file
  --language(-l) = "en-US/English" #language of input video file, mymmemory/whisper
  --translate(-t) = false          #to translate to spanish
  --notify(-n)                     #notify to android via join/tasker
  --paid(-P) = false               #use paid gemini
] {
  let file = get-input $in $file -n
  if ($file | is-empty) { return-error "no input provided!" }
  let filename = $file | path parse | get stem

  media extract-audio $file 
  ai audio2text $"($filename).mp3" -o srt -l ($language | split row "/" | get 1)

  if $notify {"subtitle generated!" | tasker send-notification}

  if $translate {
    ai trans-sub $"($filename).srt" --from ($language | split row "/" | get 0) -P $paid
    if $notify {"subtitle translated!" | tasker send-notification}
  }
}

#generate subtitles of video file via whisper and mymemmory api for piping
#
#`? trans` and `whisper --help` for more info on languages
@category ai
@search-terms subtitles whisper
export def "ai generate-subtitles-pipe" [
  --language(-l) = "en-US/English"   #language of input video file, mymmemory/whisper
  --translate(-t)                    #to translate to spanish
  --paid(-P)                         #use paid gemini
] {
  $in
  | get name 
  | each {|file| 
      ai generate-subtitles ($file | ansi strip) -l $language -t $translate -P $paid
    }
}

const qualities = ["standard" "hd"]
#fast call to the dall-e and stable diffusion wrapper
#
#For more personalization and help check `? dall_e` or `? stable_diffusion`
@category ai
@search-terms imagen dalle dall-e stable-diffusion
export def askaimage [
  prompt?:string  #string with the prompt, can be piped
  --dalle3(-d)    #use dall-e-3 instead of dall-e-2 (default)
  --stable-diffusion(-s) #use stable diffusion models instead of openai's
  --google-models(-g):string #use google image generation models: gemini (free), imagen3, imagen4 or imagen4ultra (paid)
  --edit(-e)      #use edition mode instead of generation
  --variation(-v) #use variation mode instead of generation (dalle only)
  --upscale(-u)   #use up scaling mode instead of generation (stable diffusion only)
  --fast(-f)      #get prompt from ~/Yandex.Disk/ChatGpt/prompt.md
  --image(-i):string #image to use in edition, variation or up-scaling tasks
  --mask(-k):string  #mask to use in edition mode
  --output(-o):string #filename for output images, default used if not present
  --number(-n):int = 1 #number of images to generate (dalle only)
  --size(-S):string = "1792x1024"   #size of the output image (dalle only)
  --quality(-q):string@$qualities = "standard" #quality of the output image: standard or hd (dalle only)
  --paid(-P)      #use paid gemini
] {
  let prompt = if $fast {
    open --raw ($env.MY_ENV_VARS.chatgpt | path join prompt.md) 
  } else {
    get-input $in $prompt
  }

  #stable diffusion
  if ($google_models | is-not-empty) {
    if $edit {
      google_aimage $prompt -m $google_models -i $image -t edit -P $paid
      return
    } 

    google_aimage $prompt -m $google_models -n $number -P $paid
    return
  }
    
  #stable diffusion
  if $stable_diffusion {
    print (echo-r "work in progress!")
    return
  }

  #dalle
  match [$dalle3,$edit,$variation] {
    [true,false,false]  => {
        dall_e $prompt -o $output -m "dall-e-3" -t "generation" -n $number -s $size -q $quality -i $image -k $mask
      },
    [false,false,false]  => {
        dall_e $prompt -o $output -t "generation" -n $number -s $size -q $quality -i $image -k $mask
      },
    [true,true,false]  => {
        dall_e $prompt -o $output -m "dall-e-3" -t "edit" -n $number -s $size -q $quality -i $image -k $mask
        },
    [false,true,false]  => {
        dall_e $prompt -o $output -t "edit" -n $number -s $size -q $quality -i $image -k $mask
      },
    [true,false,true]  => {
        dall_e $prompt -o $output -m "dall-e-3" -t "variation" -n $number -s $size -q $quality -i $image -k $mask
      },
    [false,false,true]  => {
        dall_e $prompt -o $output -t "variation" -n $number -s $size -q $quality -i $image -k $mask
      },
    _ => {return-error "Combination of flags not allowed!"}
  }
}

#fast call to `ai tts`'s with most parameters as default
@category ai
@search-terms tts openai elevenlabs
export def tts [
  prompt?:string #text to convert to speech
  --hd(-h)       #use hd model (in openai api)
  --openai(-a)   #use openai api instead of elevenlabs
  --output(-o):string #output file name
] {
  if $openai {
    if $hd {
      ai openai-tts -m tts-1-hd -o $output $prompt
    } else {
      ai openai-tts -o $output $prompt
    }
  } else {
    return (print ("work in progress!"))
  }
}

#gcal via ai
#
#Use a natural language description to:
#
#- Ask for information about your calendar schedule
#- Add an event to your calendar
#
#Example:
#- tell me my events this week
#- tell me my work events next week
#- tell me my medical appointmenst in january 2024
#- tell me my available times for a meeting next week
@category ai
@search-terms google-calendar gcal chatgpt gemini ollama
export def "ai gcal" [
  ...request:string #query to gcal
  --gpt(-g)        #uses gpt-5
  --gemini(-G)      #uses gemini
  --ollama(-o)      #use ollama
  --ollama_model(-m):string #ollama model to use
  --paid(-P)        #use paid gemini
] {
  let request = get-input $in $request | str join
  let date_now = date now | format date "%Y.%m.%d"
  let prompt =  $request + ".\nPor favor considerar que la fecha de hoy es " + $date_now

  #get data to make query to gcal
  let gcal_query = if $ollama {
      o_llama $prompt -t 0.2 --select_system gcal_assistant --select_preprompt nl2gcal -d true -m $ollama_model
    } else if $gpt {
      chat_gpt $prompt -t 0.2 --select_system gcal_assistant --select_preprompt nl2gcal -d -m gpt-5
    } else if $gemini {
      google_ai $prompt -e minimal --select_system gcal_assistant --select_preprompt nl2gcal -d true -m $gemini_model_to_use -P $paid
    } else {
      chat_gpt $prompt -t 0.2 --select_system gcal_assistant --select_preprompt nl2gcal -d
    }
    | remove-code-blocks | from json
  

  let method = $gcal_query | get method 

  #get data from gcal using appropriate method and answer user question
  match $method {
    "agenda" => {
      let mode = $gcal_query | get mode
      let start = $gcal_query | get start
      let end = $gcal_query | get end

      let gcal_info = match $mode {
          "full" => {gcal agenda -f $start $end},
          _ => {gcal agenda $start $end}
        }
      

      let gcal2nl_prompt =  "'''\n" + $gcal_info + "\n'''\n===\n" + $prompt + "\n==="

      #user question response
      let gcal_response = if $ollama {
          o_llama $gcal2nl_prompt -t 0.2 --select_system gcal_translator --select_preprompt gcal2nl -d true -m $ollama_model
        } else if $gpt {
          chat_gpt $gcal2nl_prompt -t 0.2 --select_system gcal_translator --select_preprompt gcal2nl -m gpt-5
        } else if $gemini {
          google_ai $gcal2nl_prompt -e minimal --select_system gcal_translator --select_preprompt gcal2nl -d false -m $gemini_model_to_use -P $paid
        } else {
          chat_gpt $gcal2nl_prompt -t 0.2 --select_system gcal_translator --select_preprompt gcal2nl
        }
      

      return $gcal_response
    },
    "add" => {
      let calendar = $gcal_query | get calendar
      let when = $gcal_query | get start
      let where = $gcal_query | get where
      let duration = $gcal_query | get duration
      
      let prompt = "if the next text is using a naming convention, rewrite it in normal writing in the original language, i.e., separate words by a space. Only return your response without any commentary on your part, in plain text without any formatting. The text: " + ($gcal_query | get title)

      let title = if $gemini {
        google_ai $prompt -m $gemini_model_to_use
      } else if $gpt {
         chat_gpt -m gpt-5
      } else if $ollama {
        o_llama $prompt -m $ollama_model
      } else {
        chat_gpt $prompt
      } | str trim
      
      gcal add $calendar $title $when $where $duration
    },
    _ => {return-error "wrong method!"}
  }
}

#alias for ai gcal with gemini
export alias g = ai gcal -G

# Interact with Habitica using natural language via AI
@category ai
@search-terms habitica task todo daily
export def "ai habitica" [
  ...request:string #query to habitica
  --gpt(-g)        #uses gpt-5
  --gemini(-G)      #uses gemini
  --ollama(-o)      #use ollama
  --ollama_model(-m):string #ollama model to use
  --paid(-P)        #use paid gemini
] {
  let request = get-input $in $request | str join " "
  let date_now = date now | format date "%Y.%m.%d"
  let prompt =  $request + ".\nPor favor considerar que la fecha de hoy es " + $date_now

  #get data to make query to habitica
  let habitica_query = if $ollama {
      o_llama $prompt -t 0.2 --select_system habitica_assistant --select_preprompt nl2habitica -d true -m $ollama_model
    } else if $gpt {
      chat_gpt $prompt -t 0.2 --select_system habitica_assistant --select_preprompt nl2habitica -d -m gpt-5
    } else if $gemini {
      google_ai $prompt -e minimal --select_system habitica_assistant --select_preprompt nl2habitica -d true -m $gemini_model_to_use -P $paid
    } else {
      chat_gpt $prompt -t 0.2 --select_system habitica_assistant --select_preprompt nl2habitica -d
    }
    | remove-code-blocks | from json
  

  let method = $habitica_query | get method 
  let params = $habitica_query | get params

  # Commands that return data and need translation
  let data_commands = ["h stats", "h ls", "h skills", "h party"]
  
  # Commands that are interactive or just actions
  let action_commands = ["h add", "h del", "h complete-daily", "h mark-dailys-done", "h complete-todos", "h score-habits", "h skill", "h skill-max", "h login", "h buy-potion", "h buy-armoir", "h complete-checklist", "h add-checklist", "h auto-quest"]

  if ($method in $data_commands) {
    let habitica_info = match $method {
            "h stats" => { h stats -r | table -e | str join (char newline) },
            "h ls" => { h ls ($params.type? | default "dailys") | table -e | str join (char newline) },
            "h skills" => { h skills | table -e | str join (char newline) },
            "h party" => { h party | table -e | str join (char newline) },
            _ => { return-error "Unexpected data command" }
        }
    

    let habitica2nl_prompt = "'''\n" + $habitica_info + "\n'''\n===\n" + $prompt + "\n==="

    let habitica_response = if $ollama {
        o_llama $habitica2nl_prompt -t 0.2 --select_system habitica_translator --select_preprompt habitica2nl -d true -m $ollama_model
      } else if $gpt {
        chat_gpt $habitica2nl_prompt -t 0.2 --select_system habitica_translator --select_preprompt habitica2nl -m gpt-5
      } else if $gemini {
        google_ai $habitica2nl_prompt -e minimal --select_system habitica_translator --select_preprompt habitica2nl -d false -m $gemini_model_to_use -P $paid
      } else {
        chat_gpt $habitica2nl_prompt -t 0.2 --select_system habitica_translator --select_preprompt habitica2nl
      }
    

    return $habitica_response
  } else if ($method in $action_commands) {
    match $method {
        "h add" => { 
            let priority = if ($params.priority? | is-not-empty) { $params.priority | into string | into float } else { 1.0 }
            let text = $params.text? | default ""
            let notes = $params.notes? | default ""
            h add ($params.type? | default "todos") --text $text --notes $notes --priority $priority
        },
        "h del" => { h del ($params.type? | default "todos") --id $params.id? },
        "h complete-daily" => { h complete-daily $params.id },
        "h mark-dailys-done" => { h mark-dailys-done },
        "h complete-todos" => { h complete-todos },
        "h score-habits" => { h score-habits },
        "h skill" => { h skill $params.name? },
        "h skill-max" => { h skill-max $params.name? },
        "h login" => { h login },
        "h buy-potion" => { h buy-potion },
        "h buy-armoir" => { h buy-armoir },
        "h complete-checklist" => { h complete-checklist ($params.type? | default "todos") },
        "h add-checklist" => { h add-checklist ($params.type? | default "todos") },
        "h auto-quest" => { h auto-quest },
        _ => { return-error "Unexpected action command" }
    }
  } else {
    return-error "Unknown method returned by AI"
  }
}

#alias for ai habitica with gemini
export alias h = ai habitica -G

#ai translation via gpt or gemini apis
@category ai
@search-terms translation chatgpt gemini ollama
export def "ai trans" [
  ...prompt
  --destination(-t):string = "Spanish"
  --gpt(-g)    #use gpt-5 instead of gpt-5-mini
  --gemini(-G)  #use gemini instead of gpt
  --deepl(-d)   #use deepl for translation
  --ollama(-o)  #use ollama models
  --ollama_model(-m):string #ollama model to use
  --copy(-c)    #copy output to clipboard
  --fast(-f)    #use prompt.md and answer.md to read question and write answer
  --not_verbose(-n) #do not show translating message
  --paid(-P)    #use paid gemini
] {
  let prompt = if $fast {
    open --raw ($env.MY_ENV_VARS.chatgpt | path join prompt.md) 
  } else if ($prompt | is-empty) {
    $in
  } else {
    $prompt | str join " "
  }

  if not $not_verbose {print (echo-g $"translating to ($destination)...")}
  
  let translated = if $deepl {
    let deepl_dest = get-deepl-lang-code ($destination | str title-case)
    deep_l $prompt --target-lang $deepl_dest
  } else {
    let system_prompt = "You are a reliable and knowledgeable language assistant specialized in " + $destination + "translation. Your expertise and linguistic skills enable you to provide accurate and natural translations  to " + $destination + ". You strive to ensure clarity, coherence, and cultural sensitivity in your translations, delivering high-quality results. Your goal is to assist and facilitate effective communication between languages, making the translation process seamless and accessible for users. With your assistance, users can confidently rely on your expertise to convey their messages accurately in" + $destination + "."
    let prompt = "Please translate the following text to " + $destination + ", and return only the translated text as the output, without any additional comments or formatting. Keep the same capitalization in every word the same as the original text and keep the same punctuation too. Do not add periods at the end of the sentence if they are not present in the original text. Keep any markdown formatting characters intact. The text to translate is:\n" + $prompt

    if $ollama {
      o_llama $prompt -t 0.5 -s $system_prompt -m $ollama_model
    } else if $gemini {
      google_ai $prompt -e low -s $system_prompt -m $gemini_model_to_use -P $paid
    } else if $gpt {
      chat_gpt $prompt -t 0.5 -s $system_prompt -m gpt-5
    } else {
      chat_gpt $prompt -t 0.5 -s $system_prompt
    }
  }

  if $copy {$translated | copy}
  if $fast {
    $translated | save -f ($env.MY_ENV_VARS.chatgpt | path join answer.md)
    return
  }
  return $translated
}

# Helper function to get DeepL language code from common language names
export def "get-deepl-lang-code" [
    lang_name: string # The human-readable language name (e.g., "Spanish", "English (American)")
] {
    match $lang_name {
        "Arabic" => "AR",
        "Bulgarian" => "BG",
        "Czech" => "CS",
        "Danish" => "DA",
        "German" => "DE",
        "Greek" => "EL",
        "English" => "EN", # Generic English, though EN-GB/EN-US are preferred
        "English (British)" => "EN-GB",
        "English (American)" => "EN-US",
        "Spanish" => "ES",
        "Estonian" => "ET",
        "Finnish" => "FI",
        "French" => "FR",
        "Hebrew" => "HE",
        "Hungarian" => "HU",
        "Indonesian" => "ID",
        "Italian" => "IT",
        "Japanese" => "JA",
        "Korean" => "KO",
        "Lithuanian" => "LT",
        "Latvian" => "LV",
        "Norwegian Bokmål" => "NB",
        "Dutch" => "NL",
        "Polish" => "PL",
        "Portuguese" => "PT", # Generic Portuguese
        "Portuguese (Brazilian)" => "PT-BR",
        "Portuguese (Portugal)" => "PT-PT",
        "Romanian" => "RO",
        "Russian" => "RU",
        "Slovak" => "SK",
        "Slovenian" => "SL",
        "Swedish" => "SV",
        "Thai" => "TH",
        "Turkish" => "TR",
        "Ukrainian" => "UK",
        "Vietnamese" => "VI",
        "Chinese" => "ZH", # Generic Chinese
        "Chinese (simplified)" => "ZH-HANS",
        "Chinese (traditional)" => "ZH-HANT",
        _ => {
            # If no direct match, return the original string, assuming it might be a valid code already
            $lang_name
        }
    }
}

#translate subtitle to Spanish via mymemmory, openai or gemini apis
#
#`? trans` for more info on languages (only if not using ai)
@category ai
@search-terms tranlation subtitles chatgpt gemini ollama MyMemory
export def "ai trans-sub" [
  file?
  --from:string = "en-US" #from which language you are translating
  --ai(-a)        #use gpt to make the translations
  --gpt(-g)      #use gpt4
  --gemini(-G)    #use gemini
  --ollama(-o)    #use ollama
  --ollama_model(-m):string #ollama model to use
  --notify(-n)    #notify to android via join/tasker
  --paid(-P) = false #use paid gemini
] {
  let file = get-input $in $file -n

  dos2unix -q $file

  let $file_info = $file | path parse
  let file_content = cat $file | decode utf-8 | lines
  let new_file = $"($file_info | get stem)_translated.($file_info | get extension)"
  let lines = $file_content | length
  if $lines == 0 { return }

  print (echo-g $"translating ($file)...")
  let t0 = date now

  if not ($new_file | path expand | path exists) {
    touch $new_file
    progress-bar 0 $lines --label $"Translating ($file_info.stem)" --start $t0 --unit "lines" --status "active"

    $file_content
    | enumerate
    | each {|line|
        # print (echo $line.item)
        if not ($line.item like "-->") and not ($line.item like '^[0-9]+$') and ($line.item | str length) > 0 {
          let fixed_line = $line.item # | iconv -f UTF-8 -t ASCII//TRANSLIT
          let translated = if $ai and $ollama {
              $fixed_line | ai trans -onm $ollama_model
            } else if $ai and $gemini {
              $fixed_line | ai trans -Gn -P $paid
            } else if $ai and $gpt {
              $fixed_line | ai trans -gn
            } else if $ai {
              $fixed_line | ai trans -n
            } else {
              $fixed_line | trans --from $from
            }
          

          if ($translated | is-empty) or ($translated like "error:") {
            return-error $"error while translating: ($translated)"
          } 

          # print (echo ($line.item + "\ntranslated to\n" + $translated))
          $translated | ansi strip | save --append $new_file
          "\n" | save --append $new_file
        } else {
          $line.item | save --append $new_file
          "\n" | save --append $new_file
        }
        progress-bar ($line.index + 1) $lines --label $"Translating ($file_info.stem)" --start $t0 --unit "lines"
        # print -n (echo-g $"\r($line.index / $lines * 100 | math round -p 3)%")
      }

    return 
  } 

  let start = cat $new_file | decode utf-8 | lines | length
  if $start >= $lines {
    progress-bar $lines $lines --label $"Resuming ($file_info.stem)" --start $t0 --unit "lines" --status "ok"
    return
  }
  progress-bar $start $lines --label $"Resuming ($file_info.stem)" --start $t0 --unit "lines" --status "active"

  $file_content
  | last ($lines - $start)
  | enumerate
  | each {|line|
      if not ($line.item like "-->") and not ($line.item like '^[0-9]+$') and ($line.item | str length) > 0 {
        let fixed_line = $line.item | iconv -f UTF-8 -t ASCII//TRANSLIT
        let translated = if $ai and $ollama {
            $fixed_line | ai trans -onm $ollama_model
          } else if $ai and $gemini {
            $fixed_line | ai trans -Gn -P $paid
          } else if $ai and $gpt {
            $fixed_line | ai trans -gn
          } else if $ai {
            $fixed_line | ai trans -n
          } else {
            $fixed_line | trans --from $from
          }
        

        if $translated like "error:" {
          return-error $"error while translating: ($translated)"
        } 

        # print (echo ($line.item + "\ntranslated to\n" + $translated))

        $translated | ansi strip | save --append $new_file
        "\n" | save --append $new_file
      } else {
        $line.item | save --append $new_file
        "\n" | save --append $new_file
      }
      # print -n (echo-g $"\r(($line.index + $start) / $lines * 100 | math round -p 3)%")
      progress-bar ($line.index + $start + 1) $lines --label $"Resuming ($file_info.stem)" --start $t0 --unit "lines"
    }

  if $notify {"translation finished!" | tasker send-notification}
}

# debunk input using ai
@category ai
@search-terms ai-tool debunk gemini ollama
export def "ai debunk" [
  data?        #file record with name field or plain text
  --ollama(-o) #use ollama model instead of gemini
  --ollama_model(-m):string #ollama model to use
  --web_results(-w) #use web search results as input for the refutations
  --clean(-c)    #clean text
  --paid(-P)     #use paid gemini
] {
  let data = get-input $in $data
  let data = if ($data | typeof) == "table" {
      open ($data | get name.0)
    } else if ($data | typeof) == "record" {
      open ($data | get name)
    } else {
      $data
    }
  

  if $clean {print (echo-g "cleaning text...")}
  let data = if $clean {ai clean-text $data -P $paid} else {$data}
  
  # logical fallacies
  print (echo-g "finding logical fallacies...")
  let log_fallacies = if $ollama {
    o_llama $data -t 0.2 --select_system logical_falacies_finder --select_preprompt find_fallacies -d true -m $ollama_model
    } else {
      google_ai $data -e minimal --select_system logical_falacies_finder --select_preprompt find_fallacies -d true -m $gemini_utility_model -P $paid
    } | remove-code-blocks | from json 

  print (echo-g "debunking found logical fallacies...")
  let log_fallacies = debunk-table $log_fallacies -w $web_results -o $ollama -m $ollama_model -P $paid

  # false claims
  print (echo-g "finding false claims...")
  let false_claims = if $ollama {
    o_llama $data -t 0.2 --select_system false_claims_extracter --select_preprompt extract_false_claims -d true -m $ollama_model
  } else {
    google_ai $data -e minimal --select_system false_claims_extracter --select_preprompt extract_false_claims -d true -m $gemini_utility_model -P $paid
  } | remove-code-blocks | from json

  print (echo-g "debunking found false claims...")
  let false_claims = debunk-table $false_claims -w $web_results -o $ollama -m $ollama_model -P $paid

  #consolidation
  print (echo-g "consolidating arguments...")
  let all_arguments = {text: $data, fallacies: $log_fallacies, false_claims: $false_claims} | to json
  let consolidation = if $ollama {
    o_llama $all_arguments --select_system debunker --select_preprompt consolidate_refutation -d true -m $ollama_model
  } else {
    google_ai $all_arguments -e (gemini-quality-thinking --paid=$paid --deep) --select_system debunker --select_preprompt consolidate_refutation -d true -m (gemini-quality-model --paid=$paid) -P $paid
  }

  return $consolidation
}

#debug data given in table form
export def debunk-table [
  data
  --system_message(-s): string = "debunker"
  --web-results(-w) = true  #use web search results to write the refutation
  --ollama(-o) = false      #use ollama model
  --ollama_model(-m):string #ollama model to use
  --paid(-P) = false                #use paid gemini
] {
  let data = if ($data | describe | split row '<' | get 0) == table {
      $data
    } else {
      $data | transpose | transpose -r
    }
  
  
  if ($data | is-empty) {
    return []
  }
  
  let n_data = ($data | length) - 1
  mut data_refutal = []

  for $i in 0..($n_data) {
    let refutal = if $ollama {
      o_llama ($data | get $i | to json) --select_system $system_message --select_preprompt debunk_argument -d true -w $web_results -m $ollama_model --web_engine ollama
    } else {
      google_ai ($data | get $i | to json) -e (gemini-quality-thinking --paid=$paid) --select_system $system_message --select_preprompt debunk_argument -d true -w $web_results -m (gemini-quality-model --paid=$paid) --web_engine ollama -P $paid
    }
    $data_refutal = $data_refutal ++ [$refutal]
  }

  return ($data | merge ($data_refutal | wrap refutation))
}

#analyze and summarize paper using ai
@category ai
@search-terms ai-tool paper analyze chatgpt gemini ollama
export def "ai analyze_paper" [
  paper?       #filename of the input paper
  --gpt(-g)   #use gpt-5 instead of gemini
  --ollama(-o) #use ollama instead of gemini
  --ollama_model(-m):string #ollama model to use
  --output:string           #output filename without extension
  --clean(-c)   #clean text
  --verbose(-v) #show gemini attempts
  --notify(-n)  #send notification when finished
  --paid(-P) = false #use paid gemini
] {
  let paper = get-input $in $paper

  let file = if ($paper | typeof) == "table" {
      $paper | get name.0 
    } else if ($paper | typeof) == "record" {
      $paper | get name
    } else {
      $paper
    }
    | ansi strip
  

  let name = $file | path parse | get stem 
  let exte = $file | path parse | get extension

  print (echo-g $"starting analysis of ($file)...")

  if $exte == "pdf" {
    print (echo-c "converting pdf to text..." "green")
    pdftotext $file 
  } else if $exte != "txt" {
    mv -f $file ($name + ".txt")
  }

  let raw_data = open ($name + ".txt")

  let output = if ($output | is-empty) {$name + ".md"} else {$output + ".md"}

  if $clean {print (echo-c "cleaning text..." "green")}
  let data = if not $clean {$raw_data} else {ai clean-text $raw_data -g $gpt -o $ollama -m $ollama_model -P $paid}
  $data | save -f ($name + ".txt")

  print (echo-c "analyzing paper..." "green")
 
  let analysis = if $gpt {
      chat_gpt $data --select_system paper_analyzer --select_preprompt analyze_paper -d -m gpt-5
    } else if $ollama {
      o_llama $data --select_system paper_analyzer --select_preprompt analyze_paper -d true -m $ollama_model -v $verbose
    } else {
      google_ai $data -e (gemini-quality-thinking --paid=$paid --deep) --select_system paper_analyzer --select_preprompt analyze_paper -d true -m (gemini-quality-model --paid=$paid) -v $verbose -P $paid
    }

  print (echo-c "summarizing paper..." "green")

  let summary =  if $gpt {
      chat_gpt $data --select_system paper_summarizer --select_preprompt summarize_paper -d -m gpt-5
    } else if $ollama {
      o_llama $data --select_system paper_summarizer --select_preprompt summarize_paper -d true -m $ollama_model -v $verbose
    } else {
      google_ai $data -e (gemini-quality-thinking --paid=$paid) --select_system paper_summarizer --select_preprompt summarize_paper -d true -m (gemini-quality-model --paid=$paid) -v $verbose -P $paid
  }

  let paper_wisdom = $analysis + "\n\n" + $summary

  print (echo-c "consolidating paper information..." "green")
  
  let consolidated_summary = if $gpt {
      chat_gpt $paper_wisdom --select_system paper_wisdom_consolidator --select_preprompt consolidate_paper_wisdom -d -m gpt-5
  } else if $ollama {
    o_llama $paper_wisdom --select_system paper_wisdom_consolidator --select_preprompt consolidate_paper_wisdom -d true -m $ollama_model -v $verbose 
  } else {
    google_ai $paper_wisdom -e (gemini-quality-thinking --paid=$paid --deep) --select_system paper_wisdom_consolidator --select_preprompt consolidate_paper_wisdom -d true -m (gemini-quality-model --paid=$paid) -v $verbose -P $paid
  }

  $paper_wisdom + "\n\n# CONSOLIDATED SUMMARY\n\n" + $consolidated_summary | save -f $output

  if $notify {"analysis finished!" | tasker send-notification}
  print (echo-g $"analysis saved in: ($output)")
}

#remove code blocks from text
@category tool
@search-terms remove
export def remove-code-blocks []: [string -> string] {
    $in
    | str replace --all --regex --multiline '(?m)^```[a-zA-Z]*\n' ''  # Remove opening ```
    | str replace --all --regex --multiline '(?m)^```\s*$' ''         # Remove closing ```
    | str replace --all --regex --multiline '(?m)^    (.*)$' '$1'     # Remove 4-space indentation
    | str trim                                                        # Clean up whitespace
}

# Batch analyze papers and generate a single, consolidated research review document via gemini
@category ai
@search-terms ai-tool gemini analyze summarize
export def "ai batch-paper-analyser" [
    main_topic:string    #Main topic of the research review
    --skip-summaries(-s) #skip summary generation if already exists
    --only-summaries(-o) #only generate summaries, skip full analysis
    --paid(-P)           #use paid gemini
] {
  # 1. Iterate through files and analyze them
  if not $skip_summaries {
    ls | where type == file | each { |file|
      ai analyze_paper $file.name -P $paid
      sleep 1sec 
    }
  }
  
  if $only_summaries {
    return
  }

  # 2. Consolidate summaries and store full content
  let summaries = ls *.md | sort-by name | enumerate | each { |item|
    let file = $item.item
    let id = $item.index
    print (echo-g $"extracting summary, year, and full content from ($file.name)...")
    let content = open $file.name
    let summary = $content | lines | skip until {|l| $l | str contains "CONSOLIDATED SUMMARY"} | skip 1 | to text
    
    let year_prompt = "From the following text, extract the publication year. Respond with the four-digit year, and nothing else. If you can't find a year, respond with 'no-year'. Text:\n" + $content
    
    let reference_year = google_ai $year_prompt -m $gemini_utility_model -e minimal -P $paid
    sleep 1sec
    
    { id: $id, year: $reference_year, summary: $summary, full_content: $content }
  } | sort-by year

  # 3. AI-driven topic classification for the expert review
  print (echo-g "asking gemini to classify summaries into sub-topics for expert review...")
  let summaries_for_classification = $summaries | select id summary full_content
  let summaries_json = $summaries_for_classification | to json
  
  let classification_system_prompt = "You are a meticulous research analyst specializing in thematic analysis and data categorization. Your primary skill is identifying underlying themes in complex information and organizing it logically."
  let classification_user_prompt = $"Your task is to classify a list of research papers into a set of 1-5 relevant sub-topics, considering that the main topic is ($main_topic). First, read all the summaries and full content to understand the full scope of the research. Then, for each paper, assign a topic. You will be given a JSON array of objects, where each object has an 'id', a 'summary', and 'full_content'. Your output must be a single, valid JSON array of objects, where each object contains only the original id in the key 'id' and the assigned topic in the key 'topic'. It's totally fine to return a single topic for all the papers. Do not add any commentary. The input JSON is:\n($summaries_json)"
  
  let classified_topics = google_ai $classification_user_prompt --system $classification_system_prompt -e (gemini-quality-thinking --paid=$paid) -m (gemini-quality-model --paid=$paid) -P $paid |  remove-code-blocks | from json
  
  let summaries_j = $summaries | into string id
  let topics_j = $classified_topics | into string id
  let classified_summaries = $summaries_j | join $topics_j id
  
  # 4. Generate the expert bibliography review in a variable
  print (echo-g "generating expert review content...")
  let grouped_summaries = $classified_summaries | group-by topic
  mut expert_output = "# Bibliographical review\n\n"
  
  for topic in ($grouped_summaries | columns) {
    let sorted_rows = $grouped_summaries | get $topic | sort-by year
    
    $expert_output = $expert_output + $"## ($topic)\n\n"
    
    let summaries_text = $sorted_rows | get summary | str join "\n\n"
    
    $expert_output = ($expert_output + $summaries_text + "\n\n")
  }
  
  # 5. Generate the public-facing review in a variable
  print (echo-g "generating public-facing narrative content...")
  let all_full_content = $classified_summaries | get full_content | str join "\n\n---\n\n"
  
  let public_review_system_prompt = "You are a gifted science communicator and journalist, writing for a prestigious publication known for making complex topics accessible and engaging, like 'Quanta Magazine' or 'The Atlantic'. Your strength is weaving a compelling narrative from technical data."
  let public_review_user_prompt = $"Your task is to synthesize the information from the following collection of research paper analyses into a single, engaging article for a non-expert audience. Your article should have a clear, cohesive, and coherent narrative. Identify the main, overarching topic and explain the key findings and their collective significance in an accessible way. Avoid jargon. Keep in mind that the main topic of the research is ($main_topic). Your output should be only the article text. The collected analyses are delimited by triple hyphens:\n\n---\n($all_full_content)\n---"
  
  let public_review_body = google_ai $public_review_user_prompt --system $public_review_system_prompt -e (gemini-quality-thinking --paid=$paid) -m (gemini-quality-model --paid=$paid) -P $paid
  let public_review_with_title = "# A Narrative Synthesis\n\n" + $public_review_body
  
  # 6. Generate the final conclusion in a variable
  print (echo-g "generating conclusion content...")
  let conclusion_system_prompt = "You are a senior research analyst and strategist. Your role is to distill complex information from multiple sources into a high-level, authoritative conclusion. You focus on the 'so what?' – the strategic implications and the definitive takeaway."
  let conclusion_user_prompt = $"Your task is to write a final, conclusive summary based on the two provided documents delimited by XML tags. Synthesize the information from both to craft a robust conclusion, considering that the main topic of the research is ($main_topic). Your conclusion must: 1. Address the overall objective or research question that unifies the papers. 2. Extract and clearly explain the most critical insights and key findings. 3. Discuss the significance and potential implications of these findings. 4. Provide a final, authoritative statement that encapsulates the core takeaway from the entire body of research. Your output should be only the conclusion text.\n\n<expert_review>\n($expert_output)\n</expert_review>\n\n<public_review>\n($public_review_with_title)\n</public_review>"
  
  let conclusion_body = google_ai $conclusion_user_prompt --system $conclusion_system_prompt -e (gemini-quality-thinking --paid=$paid --deep) -m (gemini-quality-model --paid=$paid) -P $paid
  let conclusion_with_title = "# Conclusion\n\n" + $conclusion_body
  
  # 7. Generate the introduction in a variable
  print (echo-g "generating introduction content...")
  let introduction_system_prompt = "You are the lead author of a multi-faceted research document. Your role is to provide a clear and compelling introduction that frames the entire work for the reader. You must set the stage, explain the document's structure, and present the core thesis with clarity and authority."
  let introduction_user_prompt = $"Based on the three provided documents delimited by XML tags, write a compelling introduction, considering that the main topic of the research is ($main_topic) Your introduction should: 1. Start with a strong hook to grab the reader's attention. 2. Clearly state the central topic and why it is important. 3. Briefly describe the scope of the research covered. 4. Outline the structure of the document you are introducing, mentioning the different sections like the technical review, the narrative synthesis, and the conclusion. 5. End with a clear thesis statement that presents the main argument or takeaway of the entire review. Your output should be only the introduction text.\n\n<public_review>\n($public_review_with_title)\n</public_review>\n\n<expert_review>\n($expert_output)\n</expert_review>\n\n<conclusion>\n($conclusion_with_title)\n</conclusion>"
  
  let introduction_body = google_ai $introduction_user_prompt --system $introduction_system_prompt -e (gemini-quality-thinking --paid=$paid) -m (gemini-quality-model --paid=$paid) -P $paid
  let introduction_with_title = "# Introduction\n\n" + $introduction_body

  # 8. Generate the final title in a variable
  print (echo-g "generating the final title...")
  let title_system_prompt = "You are an expert academic editor specializing in creating concise and impactful titles."
  let title_user_prompt = $"Based on the following four documents, generate a single, descriptive title for the entire collection, considering that the main topic of the research is ($main_topic). The title must be no more than 5 words. Return only the title and nothing else.\n\n<introduction>\n($introduction_with_title)\n</introduction>\n\n<public_review>\n($public_review_with_title)\n</public_review>\n\n<expert_review>\n($expert_output)\n</expert_review>\n\n<conclusion>\n($conclusion_with_title)\n</conclusion>"
  
  let title = google_ai $title_user_prompt --system $title_system_prompt -e (gemini-quality-thinking --paid=$paid) -m (gemini-quality-model --paid=$paid) -P $paid

  # 9. Compile and save the final document
  print (echo-g "compiling the final document...")
  let final_filename = ($title | str replace " " "_" | str lowercase) + ".md"
  let final_content = $"($title)\n\n($introduction_with_title)\n\n($public_review_with_title)\n\n($expert_output)\n\n($conclusion_with_title)"
  
  $final_content | save -f $final_filename

  print (echo-g $"final document saved as: ($final_filename)")
}

#analyze ai generated text using ai
@category ai
@search-terms ai-tool chatgpt gemini ollama analyze summarize
export def "ai analyze_ai_generated_text" [
  text?        #input text
  --style(-s):string #style of the text, like professional, casual, academic, etc.
  --gpt(-g)   #use gpt-5 instead of gemini
  --ollama(-o) #use ollama instead of gemini
  --ollama_model(-m):string #ollama model to use
  --correct-text(-c)  #fix the input text 
  --fast(-f)    #use prompt file and save response to answer file
  --notify(-n)  #send notification when finished
  --paid(-P)    #use paid gemini
] {
  let text = get-input $in $text
  let text = if $fast {open --raw ($env.MY_ENV_VARS.chatgpt | path join prompt.md)} else {$text}

  print (echo-g $"starting analysis of the input text...")

  let analysis = if $gpt {
      chat_gpt $text --select_system ai_generated_text_detector --select_preprompt analize_ai_generated_text -d -m gpt-5 -t 0.1
    } else if $ollama {
      o_llama $text --select_system ai_generated_text_detector --select_preprompt analize_ai_generated_text -d true -m $ollama_model -t 0.1
    } else {
      google_ai $text --select_system ai_generated_text_detector --select_preprompt analize_ai_generated_text -d true -m $gemini_utility_model -e minimal -P $paid
    }

  if not $correct_text {
    if $fast {
      $analysis | save -f ($env.MY_ENV_VARS.chatgpt | path join answer.md)
      return
    }
    return $analysis
  }

  print (echo-g $"starting correction of the analyzed input text...")
  
  mut fixed_text = ""
  mut complete = false
  
  while not $complete {
    let prompt = if ($fixed_text | is-empty) {
      if ($style | is-not-empty) {
        "# REPORT\n\n" + $analysis + "\n\n# INPUT \n\n" + $text + "\n\n# STYLE \n\nUse the following style: " + $style + "\n\n# CORRECTED TEXT \n\n"
      } else {
        "# REPORT\n\n" + $analysis + "\n\n# INPUT \n\n" + $text + "\n\n# CORRECTED TEXT \n\n"
      }
    } else {
      let pre_prompt = open --raw ($env.MY_ENV_VARS.llms_configs | path join prompt complete_corrected_text.md)
      $pre_prompt + "\n\n# REPORT\n\n" + $analysis + "\n\n# INPUT_TEXT \n\n" + $text + "\n\n# PARTIAL_CORRECTED_TEXT \n\n" + $fixed_text + "\n\n# CORRECTED TEXT \n\n"
    }

    let pre_prompt_name = if ($fixed_text | is-empty) {"correct_ai_generated_text"} else {"complete_corrected_text"}

    let new_text = if $gpt {
        chat_gpt $prompt --select_system ai_generated_text_corrector --select_preprompt $pre_prompt_name -m gpt-5 -t 0.9
      } else if $ollama {
        o_llama $prompt --select_system ai_generated_text_corrector --select_preprompt $pre_prompt_name -d false -m $ollama_model -t 0.9
      } else {
        google_ai $prompt --select_system ai_generated_text_corrector --select_preprompt $pre_prompt_name -d false -m (gemini-quality-model --paid=$paid) -e (if $paid { "high" } else { "medium" }) -P $paid
      }
    
    let new_text = $new_text | str replace --regex '(?i)^\s*#\s*CORRECTED\s+TEXT\s*' ''
    $fixed_text = $fixed_text + $new_text

    #check if complete
    let validation_prompt = "\n\n# INPUT_TEXT \n\n" + $text + "\n\n# CORRECTED_TEXT \n\n" + $fixed_text
    
    let is_complete = if $gpt {
        chat_gpt $validation_prompt --select_system json_fixer --select_preprompt is_corrected_text_complete -m gpt-5 -t 0.1
      } else if $ollama {
        o_llama $validation_prompt --select_system json_fixer --select_preprompt is_corrected_text_complete -d false -m $ollama_model -t 0.1
      } else {
        google_ai $validation_prompt --select_system json_fixer --select_preprompt is_corrected_text_complete -d false -m $gemini_utility_model -e minimal -P $paid
      } | remove-code-blocks | from json | get complete

    $complete = $is_complete
  }

  let response = "# REPORT\n\n" + $analysis + "\n\n# CORRECTED TEXT \n\n" + $fixed_text

  if $fast {
    $response | save -f ($env.MY_ENV_VARS.chatgpt | path join answer.md)
    return
  }

  $response
}

#clean text using ai
@category ai
@search-terms chathpt gemini ollama
export def "ai clean-text" [
  text?                #raw text to clean
  --gpt(-g) = false   #use gpt5 instead of gemini
  --ollama(-o) = false #use ollama instead of gemini
  --ollama_model(-m):string #ollama model to use
  --paid(-P) = false         #use paid gemini
] {
  let raw_data = get-input $in $text

  if $gpt {
    chat_gpt $raw_data --select_system text_cleaner --select_preprompt clean_text -d -m gpt-5
  } else if $ollama {
    o_llama $raw_data --select_system text_cleaner --select_preprompt clean_text -d true -m $ollama_model
  } else {
    google_ai $raw_data --select_system text_cleaner --select_preprompt clean_text -d true -m (gemini-quality-model --paid=$paid) -e low -P $paid
  }
}

# analyze religious text using ai
@category ai
@search-terms chatgpt gemini ollama
export def "ai analyze_religious_text" [
  data?        #file record with name field or plain text
  --gpt(-g)   #use gpt-5 to consolidate the debunk instead of gemini
  --ollama(-o) #usa ollama model
  --ollama_model(-m):string #ollama model to use
  --web-results(-w) #use web search results as input for the refutations
  --clean(-C)    #do not clean text
  --copy(-c)        #copy response to clipboard
  --verbose(-v)     #show gemini attempts
  --fast(-f)
  --notify(-n)      #send notification when finished
  --paid(-P)        #use paid gemini
] {
  let data = if ($data | is-empty) and not $fast {
    $in
  } else if $fast {
    open --raw ($env.MY_ENV_VARS.chatgpt | path join prompt.md)
  } else {
    $data
  }

  let data = if ($data | typeof) == "table" {
      open ($data | get name.0)
    } else if ($data | typeof) == "record" {
      open ($data | get name)
    } else {
      $data
    }
  

  if $clean {print (echo-g "cleaning text...")}
  let data = if not $clean {$data} else {ai clean-text $data -g $gpt -o $ollama -m $ollama_model -P $paid}

  # false claims
  print (echo-g "finding false claims...")
  let false_claims = if $gpt {
    chat_gpt $data -t 0.2 --select_system biblical_assistant --select_preprompt extract_false_bible_claims -d -m gpt-5
  } else if $ollama {
    o_llama $data -t 0.2 --select_system biblical_assistant --select_preprompt extract_false_bible_claims -d true -v $verbose -m $ollama_model
  } else {
    google_ai $data -e minimal --select_system biblical_assistant --select_preprompt extract_false_bible_claims -d true -v $verbose -m $gemini_utility_model -P $paid
  } | remove-code-blocks | from json 

  print (echo-g "debunking found false claims...")
  let false_claims = if ($false_claims | is-not-empty) {debunk-table $false_claims -w $web_results -s biblical_assistant -o $ollama -m $ollama_model -P $paid} else {$false_claims}

  # extract biblical references
  print (echo-g "finding biblical references within the text...")
  let biblical_references = if $gpt {
    chat_gpt $data -t 0.2 --select_system biblical_assistant --select_preprompt extract_biblical_references -d -m gpt-5
  } else if $ollama {
    o_llama $data -t 0.2 --select_system biblical_assistant --select_preprompt extract_biblical_references -d true -v $verbose -m $ollama_model
  } else {
    google_ai $data -e minimal --select_system biblical_assistant --select_preprompt extract_biblical_references -d true -v $verbose -m $gemini_utility_model -P $paid
  } | remove-code-blocks | from json 

  # search for new biblical references
  print (echo-g "finding new biblical references...")
  let new_biblical_references = if $gpt {
    chat_gpt $data -t 0.2 --select_system biblical_assistant --select_preprompt find_biblical_references -d -m gpt-5
  } else if $ollama {
    o_llama $data -t 0.2 --select_system biblical_assistant --select_preprompt find_biblical_references -d true -v $verbose -m $ollama_model
  } else {
    google_ai $data -e minimal --select_system biblical_assistant --select_preprompt find_biblical_references -d true -v $verbose -m $gemini_utility_model -P $paid
  } | remove-code-blocks | from json 

  # extract main message
  print (echo-g "finding main message...")
  let main_message = if $gpt {
    chat_gpt $data -t 0.2 --select_system biblical_assistant --select_preprompt extract_main_idea -d -m gpt-5
  } else if $ollama {
    o_llama $data -t 0.2 --select_system biblical_assistant --select_preprompt extract_main_idea -d true -v $verbose -m $ollama_model
  } else {
    google_ai $data -e minimal --select_system biblical_assistant --select_preprompt extract_main_idea -d true -v $verbose -m $gemini_utility_model -P $paid
  } 

  # consolidation and compatibility test
  print (echo-g "consolidating and analyzing all extracted information...")
  let all_info = {
    full_text: $data,
    main_message: $main_message,
    internal_biblical_references: $biblical_references,
    new_biblical_references: $new_biblical_references,
    false_claims: $false_claims, 
    } | to json

  let consolidation = if $gpt {
    chat_gpt $data -t 0.2 --select_system biblical_assistant --select_preprompt consolidate_religious_text_analysus -d -m gpt-5
  } else if $ollama {
    o_llama $all_info --select_system biblical_assistant --select_preprompt consolidate_religious_text_analysus -d true -m $ollama_model -v $verbose
  } else {
    google_ai $all_info -e (gemini-quality-thinking --paid=$paid --deep) --select_system biblical_assistant --select_preprompt consolidate_religious_text_analysus -d true -m (gemini-quality-model --paid=$paid) -v $verbose -P $paid
  }

  if $notify {"analysis finished!" | tasker send-notification}
  if $copy {$consolidation | copy}
  if $fast {
    $consolidation | save -f ($env.MY_ENV_VARS.chatgpt | path join answer.md)
  } else {
    return $consolidation  
  } 
}

#show system prompts and pre-prompts definitions
export def show-prompts [
	--system(-s):string #selected system prompt
	--pre-prompt(-p):string #selected pre-prompt
	--list-system-prompt(-l) #show list of available system prompts
	--list-pre-prompt(-L) #show list of available pre-prompts
	--select-system-from-list(-S) #select system prompt from list
	--select-pre-prompt-from-list(-P) #select pre-prompt from list
] {
	let system_prompts_files = ls ($env.MY_ENV_VARS.llms_configs | path join system) | sort-by name | get name 
	let system_prompts = $system_prompts_files | path parse | get stem
	
	let pre_prompts_files = ls ($env.MY_ENV_VARS.llms_configs | path join prompt) | sort-by name | get name 
	let pre_prompts = $pre_prompts_files | path parse | get stem
	
	# LIST
	if $list_system_prompt {
		return $system_prompts
	}
	
	if $list_pre_prompt {
		return $pre_prompts
	}
	
	mut selection = ""
	# SYSTEM	
	if $select_system_from_list {
		$selection = $system_prompts | input list -f (echo-g "Select system message: ")
	}

	let system = if ($selection | is-not-empty) {
		$selection
	} else {
		$system
	}
	
	if ($system | is-not-empty) {
		if $system not-in $system_prompts {
			return-error $"System prompt '($system)' not found."
		}
		
		return (open --raw ($system_prompts_files | find -n ("/" + $system + ".md") | get 0))
	}
	
	# PREPROMPT
	if $select_pre_prompt_from_list {
		$selection = $pre_prompts | input list -f (echo-g "Select pre-prompt message: ")
	}
	
	let pre_prompt = if ($selection | is-not-empty) {
		$selection
	} else {
		$pre_prompt
	}
	
	if ($pre_prompt | is-not-empty) {
		if $pre_prompt not-in $pre_prompts {
			return-error $"Pre-prompt '($pre_prompt)' not found."
		}
		
		return (open --raw ($pre_prompts_files | find -n ("/" + $pre_prompt + ".md") | get 0))
	}
}

#gemini-cli stats
export def "gmn stats" [] {
	npx gemini-wrapped
}

# Summarize the output of google_search via AI across providers
@category ai
@search-terms google-search summary gemini chatgpt ollama
export def "ai google_search-summary" [
  question: string          # The question made to google
  web_content = ""          # Output of google_search, md or table
  --md(-m)                  # Return concatenated md instead of table
  --model(-M): string = "gemini" # Select model: gpt4, gemini, ollama
  --paid(-P)                # Use paid gemini
] {
  let resolved_content = if ($web_content | is-empty) { $in } else { $web_content }
  let provider_summarizer = { |complete_prompt: string|
    match $model {
      $s if ($s | str starts-with "llama") or ($s | str starts-with "qwq") => {
        o_llama $complete_prompt --select_system html2text_summarizer -m $model
      },
      $s if ($s | str starts-with "gpt") => {
        chat_gpt $complete_prompt --select_system html2text_summarizer -m gpt-4.1
      },
      "gemini" => {
        google_ai $complete_prompt --select_system html2text_summarizer -m $gemini_model_to_use -P $paid
      }
    }
  }
  _google-search-summary-core $question $resolved_content --md=$md --model $model --paid=$paid --summarizer $provider_summarizer
}
