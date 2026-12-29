#wrapper for describe
export def typeof [
    --full(-f)
    --list-of-tables(-l) #for list of records that should have been a table
] {
  let inp = $in
  mut type = $inp | describe

  if not $full {
    $type = $inp | describe | split row '<' | get 0
  }

  if $list_of_tables {
    if $type == "list" {
        # Check if the list has column names, indicating it's effectively a table
        if ($inp | first | describe) starts-with "record" {
        return "table"
        }
    }
  }
  
  return $type
}

#open text file
export def op [
  file?         # filename
  --raw(-r)     # open in raw mode if using defaul open
  --open(-o)    # use default open
  --sublime(-s) # use sublime text
  --zed(-z)     # use zed text editor
] {
  let file = get-input $in $file -n
  let extension = $file | path parse | get extension

  if $open {
    open $file
  } else if $raw {
    open --raw $file
  } else if $sublime {
    subl $file
  } else if $zed {
    zed $file
  } else {
    match $extension {
      "md"|"Rmd" => {glow $file},
      "nu" => {open --raw $file | nu-highlight | bat --paging auto},
      "R"|"c"|"m"|"py"|"sh" => {bat --paging auto $file},
      "csv"|"json"|"sqlite"|"xls"|"xlsx"|"tsv|toml" => {open $file},
      "doc"|"docx"|"pdf"|"png"|"jpg" => {openf $file},
      _ => {bat --paging auto $file}
    }
  }
}

#open file 
export def --env openf [file?] {
  let file = get-input $in $file
  
  let file = match ($file | typeof) {
      "record" => {
        $file
        | get name
        | ansi strip
      },
      "table" => {
        $file
        | get name
        | get 0
        | ansi strip
      },
      _ => {$file}
    }
  
  
  if "GDK_PIXBUF_MODULE_FILE" in $env {
      hide-env GDK_PIXBUF_MODULE_FILE 
  }
  job spawn {xdg-open $file} | ignore
}

#open last file
export def openl [] {
  lt | last | openf
}

#accumulate a list of files into the same table
#
#Example
#ls *.json | openm
#let list = ls *.json; openm $list
export def openm [
  list? #list of files
] {
  let list = get-input $in $list
  
  $list 
  | get name
  | reduce -f [] {|it, acc| 
      $acc | append (open ($it | path expand))
    }
}

#send to printer
export def print-file [file?,--n_copies(-n):int] {
  let file = get-input $in $file -n | ansi strip
    
  match ($file | typeof) {
    "string" => {
            if ($n_copies | is-empty) {
              lp $file
            } else {
              lp -n $n_copies $file
            }
      },
    "list" => {
            $file
            | each {|name| 
                print-file $name
              }
      },
    _ => {return-error $"($file | typeof) not allowed!"}
  }
}

#compress all folders into a separate file and delete them
export def "7z folders" [
  --not_delete(-n)
] {
  if $not_delete {
    bash -c "find . -maxdepth 1 -mindepth 1 -type d -print0 | parallel -0 --eta 7z a -t7z -bso0 -bsp0 -m0=lzma2 -mx=9 -ms=on -mmt=on {}.7z {}"
    return
  }

  bash -c "find . -maxdepth 1 -mindepth 1 -type d -print0 | parallel -0 --eta 7z a -t7z -sdel -bso0 -bsp0 -m0=lzma2 -mx=9 -ms=on -mmt=on {}.7z {}"
}

#compress to 7z using max compression
#
# Example:
# compress all files in current directory and delete them
# 7z max filename * -d
# compress all files in current directory and split into pieces of 3Gb (b|k|m|g)
# 7z max filename * "-v3g"
# both
# 7z max filename * "-v3g -sdel"
export def --wrapped "7z max" [
  filename: string  #existing or not existing 7z filename
  ...rest           #files to compress and extra flags for 7z
  --delete(-d)      #delete files after compression
] {
  if ($rest | is-empty) {
    return-error "no files to compress!!"
  }

  if $delete {
    7z a -t7z -sdel -snl -m0=lzma2 -mx=9 -ms=on -mmt=on $"($filename | path parse | get stem).7z" ...$rest
    return
  }
  
  7z a -t7z -snl -m0=lzma2 -mx=9 -ms=on -mmt=on $"($filename | path parse | get stem).7z" ...$rest
}

# Normalize piped table/record/list/string file inputs into trimmed ANSI-free paths.
def _files-extract-pipe-paths [raw: any]: nothing -> list<string> {
  _pb-normalize-items $raw
  | each { |it|
      if (($it | describe) | str starts-with "record") { $it | get name } else { $it }
      | into string
      | ansi strip
      | str trim
    }
  | where { |p| $p | is-not-empty }
}

#rm trough pipe
#
#Example
#ls *.txt | first 5 | rm-pipe
export def rm-pipe [] {
  let files = _files-extract-pipe-paths $in

  if ($files | is-empty) { return "no files provided!" }

  $files | progress-bar run --label "Removing" --unit "items" --item-fn { |f| $f | path basename } { |f|
    rm -rf $f | ignore
  } | ignore
}

#cp trough pipe to same dir
#
#Example
#ls *.txt | first 5 | cp-pipe ~/temp
export def cp-pipe [
  to: string  #target directory
  --force(-f) #force copy
] {
  let files = _files-extract-pipe-paths $in

  if ($files | is-empty) { return }

  let dst = $to | path expand
  $files | progress-bar run --label "Copying" --unit "items" --item-fn { |f| $f | path basename } { |f|
    if $force {
      cp -fr $f $dst
    } else {
      cp -ur $f $dst
    }
  } | ignore
}

#mv trough pipe to same dir
#
#Example
#ls *.txt | first 5 | mv-pipe ~/temp
export def mv-pipe [
  to: string  #target directory
  --force(-f) #force rewrite of file
] {
  let files = _files-extract-pipe-paths $in

  if ($files | is-empty) { return }

  let dst = $to | path expand
  $files | progress-bar run --label "Moving" --unit "items" --item-fn { |f| $f | path basename } { |f|
    if $force {
      mv -f $f $dst
    } else {
      mv -u $f $dst
    }
  } | ignore
}

#ls by date (newer last)
export def lt [
  --reverse(-r) #reverse order
] {
  if ($reverse | is-empty) or (not $reverse) {
    ls | sort-by modified  
  } else {
    ls | sort-by modified -r
  } 
}

#ls in text grid
export def lg [
  --date(-t)    #sort by date
  --reverse(-r) #reverse order
] {
  match $date {
    true => {
      match $reverse {
        true => {
          ls | sort-by -r modified | grid -ci name
        },
        false => {
          ls | sort-by modified | grid -ci name
        }
      }
    },
    false => {
      match $reverse {
        true => {
          ls | sort-by -i -r type name | grid -ci name
        },
        false => {
          ls | sort-by -i type name | grid -ci name
        }
      }
    }
  }
}

#ls sorted by name
export def l [
  pattern?: glob
  --all(-a)
  --du(-d)
  --sort_by_size(-s)
] {
  (if ($pattern | is-empty) {
    if $all and $du {
      ls -a --du
    } else if $all {
      ls -a
    } else if $du {
      ls --du
    } else {
      ls
    }
  } else {
    if $all and $du {
      ls -a --du $pattern
    } else if $all {
      ls -a $pattern
    } else if $du {
      ls --du $pattern
    } else {
      ls $pattern
    }
  })
  | if ($du and $sort_by_size) {
      sort-by -i type name | sort-by size
    } else if $sort_by_size {
      sort-by size
    } else {
      sort-by -i type name
    }
}

export def lc [] {
  l | grid -ci name
}

#ls only name
export def lo [] {
  ls 
  | sort-by -i type name 
  | reject type size modified 
}

#ls sorted by extension
export def le [] {
  ls
  | sort-by -i type name 
  | insert "ext" {|item|
      $item.name 
      | path parse 
      | get extension 
    } 
  | sort-by ext
}

#get list of files recursively
export def get-files [
    dir?
    --recursive(-f)
    --full_paths(-F)
    --sort_by_date(-t)
] {
    let dir = $dir | default "."
    let pattern = if $recursive { "**/*" } else { "*" } | into glob
    cd $dir

    ls --full-paths=$full_paths $pattern
    | where type == file 
    | if $sort_by_date {
        sort-by -i modified
    } else {
        sort-by -i name
    }
}

const _agentic_file_names = ["agents.md" "claude.md" "gemini.md"]
const _agentic_dir_names = [".agents" ".claude" ".gemini" ".antigravitycli" ".opencode" ".codex"]

# Return true when a path is an agentic file/folder or lives inside an agentic folder.
export def is-agentic-path [
  path: string # Path to classify
]: nothing -> bool {
  let parts = ($path | path split | each {|p| $p | str lowercase })
  $parts | any {|p| ($p in $_agentic_file_names) or ($p in $_agentic_dir_names) }
}

# Copy a source tree recursively while skipping agentic files and folders.
export def copy-non-agentic-tree [
  source_dir: string # Source directory
  destination: string # Destination directory
] {
  let src = ($source_dir | path expand)
  let dst = ($destination | path expand)
  if not ($src | path exists) or (($src | path type) != "dir") {
    return-error $"Source directory not found: ($src)"
  }
  if not ($dst | path exists) or (($dst | path type) != "dir") {
    return-error $"Destination directory not found: ($dst)"
  }
  let entries = (glob ($src | path join "**/*"))
  for entry in $entries {
    if (is-agentic-path $entry) { continue }
    let rel = ($entry | path relative-to $src)
    let target = ($dst | path join $rel)
    let kind = (try { $entry | path type } catch { null })
    if $kind == "dir" {
      if not ($target | path exists) { mkdir $target }
    } else if $kind == "file" {
      let parent = ($target | path dirname)
      if not ($parent | path exists) { mkdir $parent }
      cp -up $entry $target
    } else if $kind == "symlink" {
      let parent = ($target | path dirname)
      if not ($parent | path exists) { mkdir $parent }
      cp -p $entry $target
    }
  }
}

# List full paths of non-agentic regular files that resolve inside source_dir.
export def list-deletable-download-files [
  source_dir: string # Source directory
]: nothing -> list<string> {
  let root = ($source_dir | path expand)
  if not ($root | path exists) or (($root | path type) != "dir") { return [] }
  get-files -f -F $root
  | where {|row|
      let p = ($row.name | path expand)
      let inside = (try {
        ($p | path relative-to $root) | ignore
        true
      } catch { false })
      $inside and (not (is-agentic-path $p))
    }
  | get name
  | sort
}

#find file in dir recursively
export def find-file [search,--directory(-d):string] {
  if ($directory | is-empty) {
    let status = idx status
    if not $status.initialized or ($env.PWD | path expand) != ($status.base_path | path expand) {
      idx-update
    }
    
    try {
      print (echo-g "trying idx approach...")
      idx find --files $search | get relative_path | ls ...$in
    } catch {
      print (echo-r "falling back to get-files...")
      get-files -f | find -n $search
    }
  } else {
    get-files $directory -f | find -n $search
  }
}

#update file index
export def idx-update [dir? = ".", --no-watch] {
  if $no_watch {
    idx init $dir --wait --no-watch
  } else {
    idx init $dir --wait
  }
}

#get list of directories in current path
export def get-dirs [dir?, --full(-f),--all(-a)] {
  try {
    if $all {
      if ($dir | is-empty) {
        if $full {
          ls -a **/*
        } else {
          ls -a 
        } 
        | where type == dir 
        | sort-by -i name
      } else {
        ls -a $dir
        | where type == dir 
        | sort-by -i name
      }
    } else {
      if ($dir | is-empty) {
        if $full {
          ls **/*
        } else {
          ls
        } 
        | where type == dir 
        | sort-by -i name
      } else {
        ls $dir
        | where type == dir 
        | sort-by -i name
      }
    }
  } catch {
    {name: ""}
  }
}

#join multiple pdfs
export def "pdf join" [
  ...rest: #list of pdf files to concatenate
] {
  let rest = if ($rest | is-empty) {$in | get name} else {$rest}
  if ($rest | is-empty) {
    return-error "no pdf provided!"
  }
  
  pdftk ...$rest cat output output.pdf
  print (echo-g "pdf merged in output.pdf")
}

#split a pdf by page
export def "pdf split" [
  file?: #pdf file name
] {
  let file = get-input $in $file -n
  if ($file | is-empty) {
    return-error "no pdf provided!"
  }
  
  pdftk $file burst
}

#create media database for downloads and all mounted disks
export def autolister [user?] {
  let user = get-input $env.USER $user
  let host = $env.HOST

  print (echo-g "listing Downloads...")
  cd ~/Downloads
  lister ("Downloads" + "_" + $host)

  let drives = sys disks | where mount like $"/media/($user)" 

  if ($drives | length) > 0 {
    $drives
    | get mount
    | each { |drive|
        print (echo-g $"listing ($drive)...")
        cd $drive
        lister ($drive | path parse | get stem | split row " " | str join _)
      }
  }
}

#list all files and save it to json in Dropbox/Directorios
export def lister [file:string] {
  let file = ["~/Dropbox/Directorios" $"($file).json"] | path join | path expand

  let df = try {
      get-files -f -F 
    } catch {
      []
    }
  

  if ($df | length) == 0 {
    if $file like "Downloads" and ($file | path expand | path exists) { 
      rm $file
    }
    return
  }

  let last = $df | reject name | update size {into int} | polars into-df

  let df = $df
    | each {|file| 
      $file
      | get name 
      | parse $"{origin}/($env.USER)/{location}/{rest}"
      }
    | flatten
   

  let first = $df | select origin location | polars into-df

  let second = $df 
    | select rest 
    | each {|file| 
      $file 
      | get rest 
      | path parse -e ''
      } 
    | polars into-df 
    | polars drop extension 
    | polars rename [parent stem] [path file]
  

  $first 
  | polars append $second 
  | polars append $last 
  | polars into-nu 
  | update size {into filesize} 
  | save -f $file
}

#create anime dirs according to files
export def mk-anime [--wzf] {
  if $wzf {
    try {
      get-files
    } catch {
      return-error "no files found"
    }
    | get name 
    | parse "[{fansub}]{name}_Capitulo{rest}"
    | get name 
    | uniq 
    | each {|dir| 
        if not ($dir | ansi strip | path expand | path exists) {
          mkdir $dir
        }

        get-files 
        | find -i $dir 
        | mv-pipe $dir
        | ignore
      }

    return  
  }

  try {
    get-files
  } catch {
    return-error "no files found"
  }
  | get name 
  | parse "{fansub} {name} - {chapter}"
  | get name 
  | uniq 
  | each {|dir| 
      if not ($dir | path expand | path exists) {
        mkdir $dir
      }

      get-files 
      | find -i $dir 
      | mv-pipe $dir
      | ignore
    }
}

#create manga dirs according to files
export def mk-manga [] {
  try {
    get-files
  } catch {
    return-error "no files found"
  }
  | get name 
  | path parse
  | get stem
  | parse --regex '(?P<chars>.*) (?P<num>\d+)(?P<suffix>.*)$'
  | get chars 
  | uniq 
  | parse --regex '^(?P<chars>.*?)(?: (?P<num>\d+))?$' 
  | get chars 
  | uniq
  | each {|dir|
      if not ($dir | path expand | path exists) {
        mkdir $dir
      }

      get-files 
      | find -i $dir 
      | mv-pipe $dir
      | ignore
  }
}

#open google analytics csv file
export def open-analytics [file?] {
  let file = get-input $in $file -n

  open $file --raw 
  | lines 
  | find -v "#" 
  | drop nth 0 
  | str join "\n" 
  | from csv --infer
}

#delete empty google analytics csv files
export def clean-analytics [file?] {
  ls | find Analytics | where size <= 151B | rm-pipe 
}

#fix green dirs
export def fix-green-dirs [] {
  get-dirs | each {|dir| chmod o-w $dir.name}
}

#delete empty dirs recursively
export def rm-empty-dirs [] {
  ls --du **/* 
  | where type == dir 
  | where size <= 4.0Kib
  | rm-pipe
}

#replicate directory structure to a new location
export def replicate-tree [to:string] {
  get-dirs -f
  | each {|dir|
      let new_dir = [$to ($dir | get name)] | path join
      if not ($new_dir | path exists) {
        print (echo-g $"creating ($new_dir)...")
        mkdir $new_dir | ignore
      }
  }
}

#rename all files starting with certain prefix, enumerating them
export def re-enamerate [prefix] {
  let files = get-files | where name like $"^($prefix)" | sort-by modified
  let n_files = $files | length
  let n_digits = ($n_files | math log 10) + 1 | math floor | into int

  mut index = 0
  mut not_move = []
  mut new_name = ""

  for i in 0..($n_files - 1) {
    let name = $files | get $i | get name
    let info = $name | path parse
    
    $new_name = [$prefix "_" ($index | into string | fill -a r -c "0" -w $n_digits) "." ($info | get extension)] | str join

    if not ($name in $not_move) {
      while ($new_name | path expand | path exists) {
        $not_move = $not_move | append $new_name
        $index = $index + 1
        $new_name = [$prefix "_" ($index | into string | fill -a r -c "0" -w $n_digits) "." ($info | get extension)] | str join
      }

      mv $name $new_name | ignore
    }
  }
}

#concatenate all files in current directory
#
#asummes all are text files
export def join-text-files [
  extension:string #extension of files to concatenate
  output:string    #output filename (without extension)
] {
  open ("*." + $extension | into glob) | save -f ($output + "." + $extension)
}

#manually rename files in a directory
export def rename-all [] {
    let files = ls -s | where type == file | get name
    let temp_file = mktemp -t --suffix .txt
    $files | to text | save -f $temp_file

    ^$env.VISUAL $temp_file

    let new_files = open $temp_file | str trim | lines
    rm --permanent $temp_file

    if $new_files != $files and ($new_files | length) == ($files | length) {
        let file_table = $files | wrap old_name | merge ($new_files | wrap new_name) | where {$in.old_name != $in.new_name}
        $file_table | each { mv $in.old_name $in.new_name }
        $file_table
    } else {
        echo-g "No files renamed"
    }
}

#convert svg image into a pdf file
export def svg2pdf [
  svg_file    #include extension  
  pdf_output? #include extension
] {
  let pdf_output = get-input ($svg_file | path parse | get stem) $pdf_output 
  rsvg-convert -f pdf -o $pdf_output $svg_file
}

#rename file via pattern replace
export def rename-file [
  old_pattern:string #pattern to replace 
  new_pattern:string #new pattern
  files_pattern:string #pattern for listing target files or dirs
  --regex(-r) #use regular expression for patter substitution
] {
  let files = try { ls ($files_pattern | into glob) } catch { [] }
  if ($files | is-empty) { return }

  $files
  | get name
  | progress-bar run --label "Renaming" --unit "files" --item-fn { |f| $f | path basename } { |name|
      let new_name = if $regex {
        $name | str replace -r $old_pattern $new_pattern
      } else {
        $name | str replace $old_pattern $new_pattern
      }
      if $new_name != $name { mv $name $new_name }
    }
  | ignore
}

# Renames subtitles files according to tv shows names found in a directory
# Accepted syntaxes for season/episode are: 304, s3e04, s03e04, 3x04 (case insensitive)
export def subtitle-renamer [] {
    # Get all subtitle files in current directory
    let subtitle_files = [
        (glob *.srt)
        (glob *.ssa)
        (glob *.sub)
    ] | flatten | where { |f| $f | path exists }

    # Get all movie files in current directory
    let movie_files = [
        (glob *.avi)
        (glob *.mp4)
        (glob *.mkv)
    ] | flatten | where { |f| $f | path exists }

    # Process each subtitle file
    for subtitle in $subtitle_files {
        let subtitle_name = $subtitle | path basename
        
        # Try to match season and episode patterns (case insensitive)
        let season_episode = match $subtitle_name {
            # s01e02 pattern
            $s if ($s | str lowercase | find -r "s([0-9]+)e([0-9]+)" | is-not-empty) => {
                $subtitle_name 
                | str lowercase 
                | parse --regex '^(?P<title>.+?)\s+s(?P<season>[0-9]+)e(?P<episode>[0-9]+)\.\w+$'
                | update season { into int } 
                | get 0 
                | reject title
            },
            # 1x02 pattern
            $s if ($s | str lowercase | find -r "([0-9]+)x([0-9]+)" | is-not-empty) => {
                $subtitle_name 
                | str lowercase 
                | parse --regex '^(?P<title>.*?) (?P<season>\d+)x(?P<episode>\d+)\.\w+$' 
                | update season { into int } 
                | get 0 
                | reject title
            },
            # 102 pattern (1=season, 02=episode)
            $s if ($s | str lowercase | find -r "([0-9]+)([0-9][0-9])" | is-not-empty) => {
                $subtitle_name 
                | str lowercase 
                | parse --regex '^(?P<title>.+?)\s+(?P<season>\d+)(?P<episode>\d{2})\.\w+$'
                | update season { into int } 
                | get 0 
                | reject title
            },
            _ => null
        }
        
        if $season_episode != null {
            print (echo-g $"Found '($subtitle_name)'")
            let season = $season_episode.season
            let episode = $season_episode.episode
            
            # Look for matching movie file
            for movie in $movie_files {
                let movie_name = $movie | path basename
                let movie_base = $movie | path basename | path parse | get stem
                let subtitle_ext = $subtitle | path parse | get extension
                
                # Check if movie name contains the season/episode pattern (case insensitive)
                let is_match = ($movie_name | str lowercase | find -r $"($season)($episode)" | is-not-empty ) or ($movie_name | str lowercase | find -r $"s0?($season)e($episode)" | is-not-empty ) or ($movie_name | str lowercase | find -r $"($season)x($episode)" | is-not-empty )
                
                if $is_match {
                    let new_name = $"($movie_base).($subtitle_ext)"
                    
                    if $subtitle_name == $new_name {
                        print (echo-c "Already ok" "green")
                    } else if ($new_name | path exists) {
                        print (echo-c $"A file named '($new_name)' already exists, skipping" "green")
                    } else {
                        mv $subtitle $new_name
                        print (echo-c $"Renamed '($subtitle_name)' to '($new_name)'" "green")
                    }
                    break
                }
            }
        }
    }
}

# Download file with nu
export def nuwget [
    url: string
    --directory (-d): path # Base dir
    --output (-o): path    # File name
    --force (-f)           # Overwrite file
    --silent (-s)          # Don't print anything
] {
    if ($directory | is-not-empty) { cd $directory }
    let $file_name = $output | default { $url | url parse | get path | split row '/' | url decode | last }

    if not $force and ($file_name | path exists) { error make -u {msg: "File already exists"} }

    let $time = timeit { http get $url | save --progress --force=$force $file_name }

    if not $silent {
        print "Download results:"
        {
            url: $url
            file: ($file_name | path basename)
            cwd: ($file_name | path expand | path dirname)
            time: $time
            speed: $"((ls $file_name | get 0.size) / ($time | into int | $in / 10 ** 9))/s"
        }
        | print
    }
}

#extract first link from text
export def open-link [] {
  lines
  | find http
  | first
  | get 0
  | openf
}
