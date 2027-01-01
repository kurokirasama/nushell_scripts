#help join
export def "tasker-join help" [] {
	print (
		[
			"uses join app to interact with other devices:"
			"    https://github.com/joaomgcd/JoinDesktop"
			"METHODS:"
			"- tasker-join send-notification"
			"- tasker-join phone-call"
			"- tasker-join tts"
			"- tasker-join sms"
	 	]
	 	| str join "\n"
	)
}

#help tasker
export def "tasker help" [] {
	print (
		[
			"uses tasker http server functionalityto interact with other devices:"
			""
			"METHODS:"
			"- tasker send-notification"
			"- tasker phone-call"
			"- tasker phone-info"
			"- tasker tts"
			"- tasker sms"
	 	]
	 	| str join "\n"
	)
}

#send notificacion via join
export def "tasker-join send-notification" [
	text?:string
	--device(-d):string = "note12"
	--title(-t):string
	--select_device(-s)
] {
	let text = get-input $in $text
	let title = get-input ("from " + $env.HOST) $title
	
	let apikey = get-api-key "join.apikey"
	let deviceId = if not $select_device {
			(get-api-key "join.devices") | get $device
		} else {
			(get-api-key "join.devices")
			| get (
				(get-api-key "join.devices")
				| columns
				| input list -f (echo-g "select device:")
			  ) 	
		}
	
	
	{
    	scheme: "https",
    	host: "joinjoaomgcd.appspot.com",
    	path: "/_ah/api/messaging/v1/sendPush",
    	params: {
        	apikey: $apikey,
        	text: ($text | url encode),
        	title: ($title | url encode),
        	deviceId: $deviceId
    	}
  	}
  	| url join
  	| http get $in --allow-errors
  	| ignore
}

#phone call via join
export def "tasker-join phone-call" [
	phone?:string
	--device(-d):string = "note12"
	--select_device(-s)
] {
	let phone = get-input $in $phone
	let title = "phone call started from " + $env.HOST

	let apikey = get-api-key "join.apikey"
	let deviceId = if ($select_device | is-empty) {
			(get-api-key "join.devices") | get $device
		} else {
			(get-api-key "join.devices")
			| get (
				(get-api-key "join.devices")
				| columns
				| input list -f (echo-g "select device:")
			  ) 	
		}
	

	{
    	scheme: "https",
    	host: "joinjoaomgcd.appspot.com",
    	path: "/_ah/api/messaging/v1/sendPush",
    	params: {
        	apikey: $apikey,
        	callnumber: ($phone | url encode),
        	title: ($title | url encode),
        	deviceId: $deviceId
    	}
  	}
  	| url join
  	| http get $in
  	| ignore
}

#tts via join
export def "tasker-join tts" [
	text?:string
	--device(-d):string = "note12"
	--language(-l):string = "spa" #language of tts (spa, eng, etc)
	--select_device(-s) = false
] {
	let text = get-input $in $text
	let title = "tts sent from " + $env.HOST

	let apikey = get-api-key "join.apikey"
	let deviceId = if not $select_device {
			(get-api-key "join.devices") | get $device
		} else {
			(get-api-key "join.devices")
			| get (
				(get-api-key "join.devices")
				| columns
				| input list -f (echo-g "select device:")
			  ) 	
		}
	

	{
    	scheme: "https",
    	host: "joinjoaomgcd.appspot.com",
    	path: "/_ah/api/messaging/v1/sendPush",
    	params: {
        	apikey: $apikey,
        	say: ($text | url encode),
        	title: ($title | url encode),
        	language: $language,
        	deviceId: $deviceId
    	}
  	}
  	| url join
  	| http get $in
  	| ignore
}

#sms via join
export def "tasker-join sms" [
	phone:string
	text?:string
	--device(-d):string = "note12"
	--select_device(-s)
] {
	let sms = get-input $in $text

	let apikey = get-api-key "join.apikey"
	let deviceId = if ($select_device | is-empty) {
			(get-api-key "join.devices") | get $device
		} else {
			(get-api-key "join.devices")
			| get (
				(get-api-key "join.devices")
				| columns
				| input list -f (echo-g "select device:")
			  ) 	
		}
	

	{
    	scheme: "https",
    	host: "joinjoaomgcd.appspot.com",
    	path: "/_ah/api/messaging/v1/sendPush",
    	params: {
        	apikey: $apikey,
        	smsnumber: ($phone | url encode),
        	smstext: ($sms | url encode),
        	deviceId: $deviceId
    	}
  	}
  	| url join
  	| http get $in
  	| ignore
}

def get-tasker-server [device: string, select_device: bool] {
  let tasker_server = ($env.MY_ENV_VARS | get -o tasker_server | default {})
  let devices = ($tasker_server | get -o devices | default {})
  let device_key = if not $select_device {
      $device
    } else {
      $devices
      | columns
      | input list -f (echo-g "select device:")
    }

  let device_cfg = ($devices | get -o $device_key)
  if ($device_cfg == null) or (($device_cfg | describe | str starts-with "record") == false) {
    return-error $"Unknown Tasker device '($device_key)'."
  }

  let device_name = ($device_cfg | get -o name)
  let server_file = ($device_cfg | get -o file)
  if ($device_name | is-empty) or ($server_file | is-empty) {
    return-error $"Tasker device '($device_key)' is missing name or server file configuration."
  }

  let server_path = ($server_file | path expand)
  if not ($server_path | path exists) {
    return-error $"Tasker server file not found: ($server_path)"
  }

  let server_map = (try {
    open --raw $server_path | from json
  } catch {
    null
  })
  if ($server_map == null) or (($server_map | describe | str starts-with "record") == false) {
    return-error $"Tasker server file is not valid JSON: ($server_path)"
  }

  let server = ($server_map | get -o $device_name)
  if ($server == null) or (($server | describe) != "string") or ($server | str trim | is-empty) {
    return-error $"No Tasker server URL configured for device '($device_key)' (($device_name)) in ($server_path)."
  }
  $server | str trim
}

#say via tasker http server
export def "tasker tts" [
	text?:string
	--volume(-v):string #set up volume first
	--device(-d):string = "main"  #main, 
	--language(-l):string = "spa" #language of tts (spa, eng)
	--select_device(-s)
	--max-time: duration = 5sec
] {
	let text = get-input $in $text
	
	if ($volume | is-not-empty) {
		tasker media-volume $volume -d $device
	}

	try {
		let server = get-tasker-server $device $select_device

		http get $"($server)/command?say=($text | url encode)&language=($language)" --max-time $max_time --allow-errors | ignore
	} catch { }
}

#send notificacion via tasker http server
export def "tasker send-notification" [
	text?:string
	--device(-d):string = "main"
	--title(-t):string
	--select_device(-s)
	--max-time: duration = 5sec
] {
	let text = get-input $in $text
	let title = get-input ("from " + $env.HOST) $title
	
	try {
		let server = get-tasker-server $device $select_device
		
		http get $"($server)/command?notification=($text | url encode)&title=($title | url encode)" --max-time $max_time --allow-errors | ignore
	} catch { }
}

#send ssm via tasker http server
export def "tasker sms" [
	phone:string
	text?:string
	--device(-d):string = "main"
	--select_device(-s)
	--max-time: duration = 5sec
] {
	let sms = get-input $in $text
	
	try {
		let server = get-tasker-server $device $select_device

		http get $"($server)/command?sms=($text | url encode)&phone=($phone)" --max-time $max_time --allow-errors | ignore
	} catch { }
}

#phone call via tasker http server
export def "tasker phone-call" [
	phone?:string
	--device(-d):string = "main"
	--select_device(-s)
	--max-time: duration = 5sec
] {
	let phone = get-input $in $phone
	let title = "phone call started from " + $env.HOST + " to " + $phone
	
	try {
		let server = get-tasker-server $device $select_device

		http get $"($server)/command?call=($phone | url encode)&title=($title | url encode)" --max-time $max_time --allow-errors | ignore
	} catch { }
}

export alias finished = tasker tts "copy finished" -l eng

#get phone info
#
#hp: battery %
#mp: free ram %
#sp: free sd card %
#area: location area
#profile: sound profile
#network: network connection
#ip: phone ip
#port: http server port
export def "tasker phone-info" [
	phone?:string
	--device(-d):string = "main"
	--select_device(-s)
	--conky(-c) #return output for conky display
	--max-time: duration = 5sec
] {
	let phone = get-input $in $phone
	
	try {
		let server = get-tasker-server $device $select_device
		let response = http get $"($server)/command?info=info" -f --max-time $max_time

		if $response.status == 200 {
			$response.body | from json
		}
	} catch { }
}

#start autosync
export def "tasker autosync" [
	--device(-d):string = "main"
	--select_device(-s)
] {	
	let server = get-tasker-server $device $select_device
	http get $"($server)/command?autosync=autosync" -f
}

#set up media volume via tasker http server
export def "tasker media-volume" [
	volume?:string
	--device(-d):string = "main"
	--select_device(-s)
] {
	let volume = get-input $in $volume
	
	let server = get-tasker-server $device $select_device

	http get $"($server)/command?mediavolume=($volume)" | ignore
}

#get clipboard via tasker http server
export def "tasker get-clipboard" [
	--device(-d):string = "main"
	--select_device(-s)
] {
	let server = get-tasker-server $device $select_device

	http get $"($server)/command?getclipboard=getclipboard"
}

#get clipboard via tasker http server
export def "tasker set-clipboard" [
	text?:string
	--device(-d):string = "main"
	--select_device(-s)
] {
	let text = get-input $in $text

	let server = get-tasker-server $device $select_device

	http get $"($server)/command?setclipboard=($text)" | ignore
}

#get location via tasker http server
export def "tasker get-location" [
	--device(-d):string = "main"
	--select_device(-s)
] {
	let server = get-tasker-server $device $select_device

	http get $"($server)/command?getlocation=getlocation"
}
