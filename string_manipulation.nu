# Core console, error, and table helpers kept early in load order
# generate error output
export def return-error [msg] {
  error make -u {msg: $"(echo-r $msg)"}
}

# green echo
export def echo-g [text:string] {
  echo $"(ansi -e { fg: '#00ff00' attr: b })($text)(ansi reset)"
}

# red echo
export def echo-r [text:string] {
  echo $"(ansi -e { fg: '#ff0000' attr: b })($text)(ansi reset)"
}

# yellow echo
export def echo-y [text:string] {
  echo $"(ansi -e { fg: '#ffff00' attr: b })($text)(ansi reset)"
}

# custom color echo
export def echo-c [
    text:string #text to print
    color:string  #color of text
    --bold(-b)    #print in bold
] {
  if $bold {
    echo $"(ansi -e { fg: ($color) attr: b })($text)(ansi reset)"
  } else {
    echo $"(ansi -e { fg: ($color)})($text)(ansi reset)"
  }
}

# verify if a column exist within a table
export def is-column [name] { 
  $name in ($in | columns) 
}

#string prepend
export def "str prepend" [toprepend:string] { 
  $toprepend + $in
}

#string append
export def "str append" [tail: string]: [string -> string, list<string> -> list<string>] {
  let input = $in
  match ($input | describe | str replace --regex '<.*' '') {
    "string" => { $input ++ $tail },
    "list" => { $input | each {|el| $el ++ $tail} },
    _ => {return-error "only string or list allowed!"}
  }
}

#string repeat 
#
#needs nushell std library
export def "str repeat" [count: int] { 
  std repeat $count | str join ""
}

#remove accent
export def "str remove-accent" [text?:string] {
  let text = if ($text | is-empty) {$in} else {$text} 
  return ($text | sed 'y/áéíóúÁÉÍÓÚ/aeiouAEIOU/')
}

#convert hh:mm:ss to duration
export def "into duration-from-hhmmss" [hhmmss?:string] {
  if ($hhmmss | is-empty) {
    $in
  } else {
    $hhmmss   
  }
  | split row :
  | enumerate
  | each {|row| 
      ($row.item | into int) * (60 ** (2 - $row.index))
    } 
  | math sum
  | into string 
  | str append sec
  | into duration
}

#convert duration to hh:mm:ss
export def "into hhmmss" [dur?:duration] {
  let dur = if ($dur | is-empty) {$in} else {$dur}
  let seconds = $dur
    | format duration sec
    | split row " "
    | get 0
    | into int
  

  let h = $seconds / 3600 | into int | into string | fill -a r -c "0" -w 2
  let m = ($seconds / 60) mod 60 | into int | into string | fill -a r -c "0" -w 2
  let s = $seconds mod 60 | into int | into string | fill -a r -c "0" -w 2

  $h + ":" + $m + ":" + $s 
}

#format date
#
#format date in the form Mmm ss, hh:mm
#Example: "Apr 24, 15:08"
export def "date my-format" [
  date?: string #date in form 
  --extra = ""  #some text to append to the date (default empty)
] {
  let date = if ($date | is-empty) {$in} else {$date}

  date now 
  | format date "%Y"
  | str append " " 
  | str append $date
  | str append "+00:00" 
  | into datetime 
  | format date "%Y.%m.%d_%H.%M"
  | str append $extra
}

#date renaming
export def rename-date [file,--extra = ""] {
  let extension = $file | path parse | get extension
  let new_name = $file 
    | path parse
    | get stem 
    | date my-format --extra $extra
    | str append $".($extension)"
  
}

#truncate a string by a max number of words
export def "str truncate" [
  text?:string 
  --max_words(-m):int
] {
  let text = if ($text | is-empty) {$in} else {$text}

  let max_words = $max_words | into string
  $text | ^awk ("BEGIN{total=0} {total+=NF; if(total<=" + $max_words + ") print; else exit}")
  # $text | split row " " | take $max_words | str join " "
}
