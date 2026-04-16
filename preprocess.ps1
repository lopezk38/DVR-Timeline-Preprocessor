<#########################################################################################################################################################################
#                                                                                                                                                                        #
# preprocess.ps1 - Clip preprocessor - Kenneth Lopez (lopezk38) 2025.                                                                                                    #
# 	                                                                                                                                                                     #
#                                                                                                                                                                        #
#########################################################################################################################################################################>

#Check if running in Powershell 7 or greater. If not, call this script in pwsh and exit
if ($PSVersionTable.PSVersion.Major -lt '7') {pwsh $MyInvocation.MyCommand.Name; return};


<##############################################################################
#                                                                             #
# DEPENDENCIES                                                                #
#                                                                             #
##############################################################################>

$PROJ_ROOT = $PSScriptRoot;
Import-Module -Name "$($PROJ_ROOT)\util\parseCmtJson.psm1";
Import-Module -Name "$($PROJ_ROOT)\util\beep.psm1";
Import-Module -Name "$($PROJ_ROOT)\util\parseClipDate.psm1";
Import-Module -Name "$($PROJ_ROOT)\util\doGeminiCall.psm1";
Import-Module -Name "$($PROJ_ROOT)\util\uploadGoogleFilesAPI.psm1";
Import-Module -Name "$($PROJ_ROOT)\util\checkGoogleFileStatus.psm1";
Import-Module -Name "$($PROJ_ROOT)\util\getGoogleFilesManifest.psm1";
Import-Module -Name "$($PROJ_ROOT)\util\dbLocking.psm1";

#Test for ffmpeg
if (!(Get-Command -Name "ffmpeg" -ErrorAction SilentlyContinue)) { throw 'You must have ffmpeg installed and on your $PATH variable to run this cmdlet'; }

#Test for ffprobe
if (!(Get-Command -Name "ffprobe" -ErrorAction SilentlyContinue)) { throw 'You must have ffprobe installed and on your $PATH variable to run this cmdlet'; }


<##############################################################################
#                                                                             #
# HELPER FUNCS                                                                #
#                                                                             #
##############################################################################>

function genCfrMirPath
{
	param([Parameter(ValueFromPipeline=$true, ValueFromPipelineByPropertyName=$true)][string]$clipName)
	
	$baseNameNoExt = [io.path]::GetFileNameWithoutExtension($clipName);
	
	$genPath = "$($cfrMirrorDestDir)\$($baseNameNoExt)$($cfrMirrorTargetFileExt)";
	Write-Verbose "Generated CFR mirror path: $($genPath)";
	return $genPath;
}

function genLlmMirPath
{
	param([Parameter(ValueFromPipeline=$true, ValueFromPipelineByPropertyName=$true)][string]$clipName)
	
	$baseNameNoExt = [io.path]::GetFileNameWithoutExtension($clipName);
	
	$genPath = "$($llmMirrorDestDir)\$($baseNameNoExt)$($llmClipTargetFileExt)";
	Write-Verbose "Generated LLM mirror path: $($genPath)";
	return $genPath;
}


<##############################################################################
#                                                                             #
# PARAMETERS                                                                  #
#                                                                             #
##############################################################################>

function Preprocess {
[CmdletBinding(SupportsShouldProcess)]
[CmdletBinding()]
param(
	[string]$configFile = "$($PROJ_ROOT)\cfg\llmConfig.json",
	[string]$clipsTimezoneDir = "Z:\clips\accepted-clips",
	[string]$cacheDir = "F:\transcode",
	[string]$cfrMirrorDestDir = "I:\Scratch Folder",
	[string]$cfrMirrorTargetFileExt = ".mov",
	[string[]]$cfrMirrorFfmpegParamsPreIn = @('-nostdin', '-hwaccel', 'dxva2'), #Command is built with these params first, then the input file, then the next set of params, then the output file
	[string[]]$cfrMirrorFfmpegParams = @('-c:v', 'dnxhd', '-vf', 'scale=2560:1440,fps=60000/1001,format=yuv422p,mpdecimate', '-profile:v', 'dnxhr_sq', '-c:a', 'pcm_s16le', '-loglevel', 'debug'),
	[int]$cfrFfmpegThreads = 6,
	[string]$llmMirrorDestDir = "D:\llmClipMirrors",
	[string[]]$llmMirrorFfmpegParamsPreIn = @('-nostdin'), #Command is built with these params first, then the input file, then the next set of params, then the output file
	[string[]]$llmMirrorFfmpegParams = @('-c:v', 'libx265', '-preset', 'medium', '-crf', '25', '-s', '854x480', '-c:a', 'copy'),
	[string]$llmMirrorTargetFileExt = ".mp4",
	[int]$llmFfmpegThreads = 6,
	[string]$llmPrompt,
	[string]$llmBodyPath = "$($PROJ_ROOT)\requests\llmCall\videoUriBody.json",
	[string]$dbFile = "$($PROJ_ROOT)\db.json",
	[string]$logDir = "$($PROJ_ROOT)\log",
	[bool]$noLlmCalls = $false
)


<##############################################################################
#                                                                             #
# SETTINGS                                                                    #
#                                                                             #
##############################################################################>

$TIME_ZONES = @{
	"Arizona" = @{ "GMT_OFFSET" = -7; "DST" = $false; };
	"Atlantic" = @{ "GMT_OFFSET" = -4; "DST" = $true; };
	"Central" = @{ "GMT_OFFSET" = -5; "DST" = $true; };
	"Mountain" = @{ "GMT_OFFSET" = -6; "DST" = $true; };
	"Pacific" = @{ "GMT_OFFSET" = -7; "DST" = $true; };
}

$VIDEO_EXTENSIONS = (
	".mp4"
)

$dbgOn = $PSBoundParameters.ContainsKey('Debug');
$whtIfOn = $PSBoundParameters.ContainsKey('WhatIf');
$vbOn = $PSBoundParameters.ContainsKey('Verbose');


<##############################################################################
#                                                                             #
# CONFIGURE APPLICATION                                                       #
#                                                                             #
##############################################################################>

	#Apply options
	#Parse config
	if ($null -ne $configFile -and (Test-Path -ErrorAction SilentlyContinue $configFile))
	{
		$config = $configFile | ParseCommentedJSON;

		if ($null -eq $llmPrompt -or $llmPrompt.Length -lt 1)
		{
			try { $llmPrompt = $config.prompt; }
			catch {} #silently fail, will get set or caught later
		}
	}
	
	#Validate options
	if ($noLlmCalls -eq $false -and ($null -eq $llmPrompt -or $llmPrompt.Length -lt 1))
	{
		throw "Please specify a prompt in the config file ($($configFile) by default) or by passing it in using the -llmPrompt switch";
	}
	
	if ($noLlmCalls -eq $false -and !(Test-Path -Path $llmBodyPath))
	{
		throw "The given LLM request body path does not point to a valid file. Was given: $($llmBodyPath)";
	}
	
	#Setup mutex
	try { $oldMutex = [System.Threading.Mutex]::OpenExisting("Global\transcodeDbMutex"); $oldMutex.Close(); } catch {} #Force disposal of old mutex in case the last instance of this script crashed
	$mutex = New-Object -TypeName system.threading.mutex($false, "Global\transcodeDbMutex");


<##############################################################################
#                                                                             #
# BEGIN PROCEDURE                                                             #
#                                                                             #
##############################################################################>

<##############################################################################
#                                                                             #
# LOAD/BUILD CLIPDB                                                           #
#                                                                             #
##############################################################################>

#Prep for later
$cfrMirrorTranscodeClips = [System.Collections.Generic.List[string]]@();
$llmMirrorTranscodeClips = [System.Collections.Generic.List[string]]@();
$cacheCopyClips = [System.Collections.Generic.List[string]]@();
$missingLlmUpload = [System.Collections.Generic.List[string]]@();

#Load or create DB file
$clipDB = $null;
try
{
	$clipDB = $dbFile | ParseCommentedJSON;
}
catch
{
	#Couldn't find or read DB file
	Write-Debug "Got exception while loading DB: ";
	if ($PSBoundParameters.ContainsKey('Debug')) { $_; }; #Print exception
	
	Write-Host "Clip DB file could not be read. Overwrite with new DB or abort? Type Yes or Y to overwrite, No or N to abort:";
	$response = Read-Host;
	
	if ($response.Length -gt 0 -and $response -like "Y*")
	{
		Write-Host "Overwriting clip DB file...";
		$clipDB = New-Object System.Collections.Specialized.OrderedDictionary;
	}
	else
	{
		Write-Host "Aborting. Please inspect and repair the clip DB file. It is located at $($dbFile).";
		return;
	}
}

#Prep DB root if needed
if ($null -eq $clipDB.clips)
{
	$clipDB["clips"] = New-Object System.Collections.Specialized.OrderedDictionary;
}

if ($null -eq $clipDB.order)
{
	$clipDB["order"] = [System.Collections.Generic.List[string]]::new();
}

#Check if order list is misaligned from clips table
if ($clipDB.clips.Count -ne $clipDB.order.Count)
{
	#Need to regenerate order list
	$clipDB.order = [System.Collections.Generic.List[string]]@();
	$clipDB.clips | ForEach-Object { $clipDB.order.Add($_.Key); }
	#Will get sorted later
}

#Iterate through all known timezone folders. Build database of source clips
Get-ChildItem -Directory -Path $clipsTimezoneDir | ForEach-Object {
	$timeZone = $_.BaseName;
	$timeZoneData = $TIME_ZONES[$timeZone];
	if ($null -eq $_.BaseName)
	{
		#Folder name not in timezone registry
		Write-Verbose "WARNING: Folder $($_.BaseName) is not in the time zone registry. Ignoring...";
		continue;
	}
	
	#Iterate through all clip contributors folders in this timezone folder
	Get-ChildItem -Directory -Path "$($clipsTimezoneDir)\$($_.BaseName)" | ForEach-Object {
		$contributorName = $_.BaseName;
		
		#Iterate through all clips they sent
		Get-ChildItem -Path "$($clipsTimezoneDir)\$($timeZone)\$($contributorName)" | Where-Object { $_.Extension -in $VIDEO_EXTENSIONS } | ForEach-Object {
			#Create an entry for this clip if one does not exist
			$clip = $_.FullName;
			Write-Verbose "Processing clip $($clip)...";
			
			#Parse date clip was taken
			$clipDate = $null;
			try
			{
				$clipDate = $_ | ParseClipDate -timeZoneOffset $timeZoneData.GMT_OFFSET -dst $timeZoneData.DST;
			}
			catch
			{
				Write-Verbose "Could not parse date. Leaving null in DB";
				if ($PSBoundParameters.ContainsKey('Debug'))
				{
					Write-Error $_;
				}
			}
			
			if ($null -eq $clipDB.clips[$clip])
			{
				#No entry in DB. Make one
				#Check if mirrors already exist for this clip
				$cfrMirPath = $clip | genCfrMirPath;
				$llmMirPath = $clip | genLlmMirPath;
				
				#Also check if cached copy already exists for this clip
				$cachePath = $null;
				if ($null -ne $cacheDir) { $cachePath = "$($cacheDir)\$([io.path]::GetFileName($clip))"; }
				
				if ((Test-Path -ErrorAction SilentlyContinue $cfrMirPath))
				{
					Write-Verbose "A CFR mirror was found. Excluding this clip from the mirror generation list";
				}
				else
				{
					#Doesn't exist. Add to list for generation later
					$cfrMirrorTranscodeClips.Add($clip);
					$cfrMirPath = $null;
				}
				
				if ((Test-Path -ErrorAction SilentlyContinue $llmMirPath))
				{
					Write-Verbose "A LLM mirror was found. Excluding this clip from the mirror generation list";
				}
				else
				{
					#Doesn't exist. Add to list for generation later
					$llmMirrorTranscodeClips.Add($clip);
					$llmMirPath = $null;
				}
				
				if ((Test-Path -ErrorAction SilentlyContinue $cachePath))
				{
					Write-Verbose "A cached copy was found. Excluding this clip from the cache copy list";
				}
				else
				{
					#Doesn't exist. Add to list for generation later
					$cacheCopyClips.Add($clip);
					$cachePath = $null;
				}
				
				#Add to DB
				$clipDB.clips[$clip] = [Ordered]@{
					"date" = $clipDate
					"contributor" = $contributorName
					"cfrMirror" = $cfrMirPath
					"frameCount" = $null
					"cacheCopy" = $cachePath
					"llmMirror" = $llmMirPath
					"deadFrames" = 0
				}
				
				#Add to order list
				$clipDB.order.Add($clip);
			}
			else
			{
				Write-Verbose "Clip is already in the DB. Checking if mirrors need to be made...";
				#Check CFR mirror
				if ($null -eq $clipDB.clips[$clip].cfrMirror -or $clipDB.clips[$clip].cfrMirror.Length -lt 1)
				{
					Write-Verbose "No CFR mirror exists. Adding to transcode list...";
					$cfrMirrorTranscodeClips.Add($clip);
				}
				elseif (!(Test-Path -ErrorAction SilentlyContinue $clipDB.clips[$clip].cfrMirror))
				{
					Write-Verbose "CFR mirror file is missing. Adding to transcode list for regeneration...";
					$cfrMirrorTranscodeClips.Add($clip);
				}
				
				#Check LLM mirror
				if ($null -eq $clipDB.clips[$clip].llmMirror -or $clipDB.clips[$clip].llmMirror.Length -lt 1)
				{
					Write-Verbose "No LLM mirror exists. Adding to transcode list...";
					$llmMirrorTranscodeClips.Add($clip);
				}
				elseif (!(Test-Path -ErrorAction SilentlyContinue $clipDB.clips[$clip].llmMirror))
				{
					Write-Verbose "LLM mirror file is missing. Adding to transcode list for regeneration...";
					$llmMirrorTranscodeClips.Add($clip);
				}
				elseif ($null -eq $clipDB.clips[$clip].llmMirrorGoogleId -or $clipDB.clips[$clip].llmMirrorGoogleId.Length -lt 1)
				{
					#Clip is missing Gemini upload data. Mark it for upload
					Write-Verbose "LLM upload data is missing. Adding to upload list...";
					$missingLlmUpload.Add($clip);
				}
				
				#Check cached copy
				if ($null -eq $clipDB.clips[$clip].cacheCopy -or $clipDB.clips[$clip].cacheCopy.Length -lt 1)
				{
					Write-Verbose "No cached copy exists. Adding to transcode list...";
					$cacheCopyClips.Add($clip);
				}
				elseif (!(Test-Path -ErrorAction SilentlyContinue $clipDB.clips[$clip].cacheCopy))
				{
					Write-Verbose "Cached copy is missing. Adding to transcode list for regeneration...";
					$cacheCopyClips.Add($clip);
				}
			}
		}
	}
}

#Sort clip order by date
$clipDB.order = $clipDB.order | Sort-Object {
	if ($null -ne $clipDB.clips[$_])
	{
		$date = $clipDB.clips[$_].date;
		if ($null -ne $date)
		{
			return $date;
		}
	}

	#If we got here, we couldn't find a date
	return [DateTime]::MaxValue;
}

#Debug print the DB
Write-Debug "Loaded DB:`n$($clipDB | ConvertTo-Json -Depth 50)";

#Write DB to disk
$clipDB | ConvertTo-Json -Depth 100 | Out-File -Path $dbFile;


<##############################################################################
#                                                                             #
# CACHE CLIPS ONTO LOCAL DISK                                                 #
#                                                                             #
##############################################################################>

#Check if caching dir is set
if ($null -ne $cacheDir)
{
	Write-Host "Copying clips to cache folder ($($cacheDir))..."
	
	#It is. Shim the transcode arrays with cached copies of the clips instead of the originals
	$cacheCopyClips | ForEach-Object {
		$clipBName = [io.path]::GetFileName($_);
		if (!(Test-Path -Path "$($cacheDir)\$($clipBName)"))
		{			
			#Copy
			if ($Verbose) { Write-Host "Copying $($_) to $($cacheDir)..."; }
			try
			{
				Copy-Item $_ -Destination $cacheDir;
				#Update db
				($clipDB).clips[$_].cacheCopy = "$($cacheDir)\$($clipBName)";
			}
			catch
			{
				Write-Warning "Failed to copy $($_) to the cache folder ($($cacheDir))";
			}
		}
		else
		{
			#Update db
			($clipDB).clips[$_].cacheCopy = "$($cacheDir)\$($clipBName)";
		}
	}
	
}

#Debug print the DB
Write-Debug "Updated DB:`n$($clipDB | ConvertTo-Json -Depth 50)";

#Write DB to disk
$clipDB | ConvertTo-Json -Depth 100 | Out-File -Path $dbFile;


<##############################################################################
#                                                                             #
# UPLOAD EXISTING TO GEMINI IF MISSING                                        #
#                                                                             #
##############################################################################>

if ($noLlmCalls -eq $false)
{
	#Get list of files which are already up on Google Files
	Write-Host "Retrieving Google Files manifest...";
	$gFilesManifest = GetGoogleFilesManifest;
	$uploadedAlready = @{};

	Write-Host "Building list of files which are already up on Google Files...";
	$gFilesManifest | ForEach-Object {
		#Add it to hashtable
		$gFile = $_;
		try
		{
			#Get hash
			$hash = $null;
			$hash = [System.Convert]::FromBase64String($gFile.sha256Hash);
			if ($null -eq $hash -or $hash.Length -lt 1) { throw "Got invalid hash: $($hash)"; }
			
			#Get file ID
			$fileId = $null;
			$fileId = $gFile.name -replace 'files/';
			if ($null -eq $fileId -or $fileId.Length -lt 1) { throw "Got invalid file ID: $($fileId)"; }
			
			#Get file expiration time
			$expTime = $null;
			$expTime = (Get-Date($gFile.expirationTime)).ToUniversalTime();
			if ($null -eq $expTime) { throw "Got invalid expiry time"; }
			
			#Ignore file if it is within 2 hours of expiring to avoid expiry during processing
			$curTime = (Get-Date).ToUniversalTime();		
			if (($expTime - $curTime) -ge (New-TimeSpan -Hours 2))
			{
				#Plenty of time left
				$uploadedAlready.$hash = $fileId;
				Write-Verbose "Added file $($fileId) to the already uploaded list";
			}
			else
			{
				#Expiring soon, dont add it
				Write-Verbose "File $($fileId) is expiring soon, will reupload";
			}
		}
		catch
		{
			Write-Warning "Got invalid data from Google Files manifest for obj: $($gFile). Got error: $($_)";
		}
	}

	Write-Host "Uploading existing LLM mirrors to Google Files...";
	$missingLlmUpload | ForEach-Object {
		#Check if this file has already been uploaded
		$hash = (Get-FileHash -Path $clipDB.clips[$_].llmMirror -Algorithm SHA256).Hash;
		$fileId = $uploadedAlready.$hash;
		if ($null -ne $fileId -and $fileId.Length -gt 0)
		{
			#Already up
			Write-Verbose "Video file $($clipDB.clips[$_].llmMirror) was already uploaded with ID: $($fileID). Skipping upload...";
		}
		else
		{
			#Not up already, upload the file
			$fileId = $null;
			try
			{
				$fileId = UploadToGoogleFiles -fileToUpload $clipDB.clips[$_].llmMirror;
			}
			catch
			{
				Write-Verbose "Failed to upload video file $($clipDB.clips[$_].llmMirror) with error $($_)";
				continue;
			}
		}
		
		#Update the DB
		if ($null -ne ($clipDB).clips[$_])
		{		
			#Update Google URI
			if ($null -ne $fileId -and $fileId.Length -gt 0)
			{
				($clipDB).clips[$_].llmMirrorGoogleId = $fileId;
			}
			
			#Log
			if ($Debug) { Write-Verbose "Updated clip $($_) DB entry for LLM mirror path"; }
		}
		else
		{
			Write-Error "Failed for retrieve clip entry for clip $($_) in DB while attempting to update LLM mirror entry";
		}
	}

	$clipDB | ConvertTo-Json -Depth 100 | Out-File -Path $dbFile; #Write back to file
}

<##############################################################################
#                                                                             #
# TRANSCODE CLIPS AND CALL LLM                                                #
#                                                                             #
##############################################################################>

Write-Host "Beginning Transcodes...";

#Dispatch transcoding jobs

#Make logging dir
if (!(Test-Path -Path "$($logDir)\transcodes\"))
{
	#Not there, make it
	New-Item -Path "$($logDir)\transcodes\" -ItemType Directory;
}

#Get the LLM job running to handle requests
$llmMirrorsUploaded = New-Object System.Threading.CancellationTokenSource; #Used to signal when all LLM clips have been uploaded
$llmCallJob = $null;
if ($noLlmCalls -eq $false)
{
	Write-Host "Dispatched LLM call job...";
	$llmCallJob = Start-ThreadJob -ScriptBlock {
		param($mirrorSignal, $dbMutex, $projRoot, $prompt);
		
		#Seperate memory space, need to reload modules
		Import-Module -Name "$($projRoot)\util\parseCmtJson.psm1";
		Import-Module -Name "$($projRoot)\util\dbLocking.psm1";
		Import-Module -Name "$($projRoot)\util\doGeminiCall.psm1";
		Import-Module -Name "$($projRoot)\util\CheckGoogleFileStatus.psm1";
		
		#Scan DB for clips without LLM response. Build list of clips.
		$dbMutex = getDbLock;
		$clipDB = $using:dbFile | ParseCommentedJSON; #Reload in case another thread modified it
		
		$needsLlm = New-Object System.Collections.Generic.List[string];
		$clipDB.clips.Keys | ForEach-Object {
			$sugCached = $null;
			$sugCached = ($clipDB.clips[$_])["llmSuggestions"];
			if ($null -eq $sugCached -or $sugCached.Length -lt 1)
			{
				#This clip needs an LLM call
				Write-Verbose "Adding to the LLM call list: $($_)";
				"Adding to the LLM call list: $($_)" | Out-File -Append -Path dbg.log;
				$needsLlm.Add($_);
			}
		}
		
		releaseDbLock $dbMutex;
		
		#Loop through worklist until its empty
		while ($needsLlm.Count -gt 0)
		{
			Write-Host "$($needsLlm.Count) left";
			"$($needsLlm.Count) left" | Out-File -Append -Path dbg.log;
			#Iterate through list backwards to prevent null ref exception
			for ([int]$idx = $needsLlm.Count - 1; $idx -ge 0; $idx--)
			{
				#Try to submit the llm mirror clip to the llm. If it doesn't exist yet, we'll just have to wait and try again
				$fileId = ($clipDB.clips[($needsLlm[$idx])])["llmMirrorGoogleId"];
				Write-Host "fileId: $($fileId) for file $($needsLlm[$idx])";
				"fileId: $($fileId) for file $($needsLlm[$idx])" | Out-File -Append -Path dbg.log;
				if ($null -ne $fileId -and $fileId.Length -gt 0)
				{
					#Make sure the URI is ready
					$mirState = CheckGoogleFileStatus -fileId $fileId;
					$mirStatus = $null;
					if ($null -ne $mirState) { $mirStatus = $mirState.state; }
					Write-Host "mirStatus: $($mirStatus) for file $($needsLlm[$idx])";
					"mirStatus: $($mirStatus) for file $($needsLlm[$idx])" | Out-File -Append -Path dbg.log;
					if ($null -ne $mirStatus -and $mirStatus -eq "ACTIVE")
					{
						Write-Host "LLM mirror for file $($needsLlm[$idx]) ready";
						"LLM mirror for file $($needsLlm[$idx]) ready" | Out-File -Append -Path dbg.log;
						#This mirror is ready
						#Load body to send to LLM
						$body = $using:llmBodyPath | ParseCommentedJSON;
						$dataRef = $body.contents.parts[0].file_data;
						$promptRef = $body.contents.parts[1].text;
						#Validate
						if ($null -eq $dataRef) { "Request body from file $($PROJ_ROOT)\requests\llmCall\videoBody.json is malformed. Missing video data field" | Out-File -Append -Path dbg.log; throw "Request body from file $($PROJ_ROOT)\requests\llmCall\videoBody.json is malformed. Missing video data field"; return; }
						if ($null -eq $promptRef) { "Request body from file $($PROJ_ROOT)\requests\llmCall\videoBody.json is malformed. Missing prompt field" | Out-File -Append -Path dbg.log; throw "Request body from file $($PROJ_ROOT)\requests\llmCall\videoBody.json is malformed. Missing prompt field"; return; }
						
						#Inject prompt and video data
						$body.contents.parts[0].file_data.file_uri = $ExecutionContext.InvokeCommand.ExpandString($body.contents.parts[0].file_data.file_uri);
						$body.contents.parts[1].text = $ExecutionContext.InvokeCommand.ExpandString($body.contents.parts[1].text);
						#Send to LLM
						$llmResponse = $null;
						try
						{
							#($body | ConvertTo-Json -Depth 10) | Out-File -Path "test.txt"
							"Calling LLM for clip $($needsLlm[$idx])" | Out-File -Append -Path dbg.log;
							$llmResponse = DoGeminiCall -Verbose -reqBody ($body | ConvertTo-Json -Depth 10);
							#$llmResponse = @{"dbg1" = "$($needsLlm[$idx])"; "dbg2" = 2};
						}
						catch
						{
							Write-Error "Got error calling Gemini: $($_)";
							"Got error calling Gemini for file $($needsLlm[$idx]): $($_)" | Out-File -Append -Path dbg.log;
						}
						
						"LLM response for file $($needsLlm[$idx]): $($llmResponse)" | Out-File -Append -Path dbg.log;
						
						#Remove illegal chars from the transcription
						if ($null -ne $llmResponse -and $null -ne $llmResponse.transcription)
						{
							$llmResponse.transcription = $llmResponse.transcription -replace '"';
						}
						
						#Begin write to DB
						"Getting lock for $($needsLlm[$idx])" | Out-File -Append -Path dbg.log;
						$dbMutex = getDbLock;
						"Got lock for $($needsLlm[$idx])" | Out-File -Append -Path dbg.log;
						
						#Read before write to avoid overwritting new data
						$clipDB = $using:dbFile | ParseCommentedJSON;
						
						#This sucks, but it's the only way I could get Powershell to strip out hidden references to the entire LLM response. Somehow they were working their way back in when they shouldn't even be in scope anymore
						$isolatedResponse = $null;
						try
						{
							"$($llmResponse)" | Out-File -Path "temp.json";
							$isolatedResponse = (Get-Content -Path "temp.json" | ConvertFrom-Json);
							
							Write-Verbose "Isolated LLM response: $($isolatedResponse)";
							"Isolated LLM response: $($isolatedResponse)" | Out-File -Append -Path dbg.log;
						}
						catch
						{
							Write-Verbose "Failed to isolated LLM response with error: $($_)";
							"Failed to isolated LLM response with error: $($_)" | Out-File -Append -Path dbg.log;
						}
						
						#Write to DB
						($clipDB.clips[($needsLlm[$idx])])["llmSuggestions"] = $isolatedResponse; 
						Write-Verbose "Wrote llmSuggestions to DB: $($isolatedResponse)`n^For clip: $($needsLlm[$idx])";
						"Wrote llmSuggestions to DB: $($isolatedResponse)`n^For clip: $($needsLlm[$idx])" | Out-File -Append -Path dbg.log;
						
						#Write to disk
						"Updated DB" | Out-File -Append -Path dbg.log;
						$clipDB | ConvertTo-Json -Depth 100 | Out-File -Path $using:dbFile;
						
						"Releasing lock for $($needsLlm[$idx])" | Out-File -Append -Path dbg.log;
						releaseDbLock $dbMutex;
						"Released lock for $($needsLlm[$idx])" | Out-File -Append -Path dbg.log;
						
						#Mark off the list
						$needsLlm.RemoveAt($idx);
					}
					elseif ($mirStatus -eq "PROCESSING")
					{
						#File is not ready yet, just come back later
						Write-Verbose "LLM mirror file $($needsLlm[$idx]) is still processing, will come back later";
						"LLM mirror file $($needsLlm[$idx]) is still processing, will come back later" | Out-File -Append -Path dbg.log;
					}
					else
					{
						#File is invalid
						Write-Warning "LLM mirror file $($needsLlm[$idx]) was not uploaded properly. Got status of $($mirStatus | ConvertTo-Json -Depth 5). Skipping...";
						"LLM mirror file $($needsLlm[$idx]) was not uploaded properly. Got status of $($mirStatus | ConvertTo-Json -Depth 5). Skipping..." | Out-File -Append -Path dbg.log;
						$needsLlm.RemoveAt($idx);
					}
				}
				else
				{
					if (!($mirrorSignal.IsCancellationRequested))
					{
						Write-Verbose "LLM mirror for file $($needsLlm[$idx]) is not uploaded yet. Forcing a resync, will come back later";
						"LLM mirror for file $($needsLlm[$idx]) is not uploaded yet. Forcing a resync, will come back later" | Out-File -Append -Path dbg.log;
						"Getting lock for $($needsLlm[$idx]): $($llmResponse)" | Out-File -Append -Path dbg.log;
						$dbMutex = getDbLock; #Locking is necessary to ensure that we read after another thread finishes writing instead of potentially getting stale data
						"Got lock for $($needsLlm[$idx])" | Out-File -Append -Path dbg.log;
						
						$clipDB = $using:dbFile | ParseCommentedJSON; #Reload in case another thread modified it
						
						"Releasing lock for $($needsLlm[$idx])" | Out-File -Append -Path dbg.log;
						releaseDbLock $dbMutex;
						"Released lock for $($needsLlm[$idx])" | Out-File -Append -Path dbg.log;
					}
					else
					{
						#All clips are uploaded yet this one is still missing
						#Force DB update to be sure
						"Getting lock for $($needsLlm[$idx]): $($llmResponse)" | Out-File -Append -Path dbg.log;
						$dbMutex = getDbLock; #Locking is necessary to ensure that we read after another thread finishes writing instead of potentially getting stale data
						"Got lock for $($needsLlm[$idx])" | Out-File -Append -Path dbg.log;
						
						$clipDB = $using:dbFile | ParseCommentedJSON; #Reload in case another thread modified it
						
						"Releasing lock for $($needsLlm[$idx])" | Out-File -Append -Path dbg.log;
						releaseDbLock $dbMutex;
						"Released lock for $($needsLlm[$idx])" | Out-File -Append -Path dbg.log;
						
						#Update cached values
						$fileId = ($clipDB.clips[($needsLlm[$idx])])["llmMirrorGoogleId"];
						
						#Recheck
						if ($null -eq $fileId -or $fileId.Length -lt 1)
						{
							#Still missing. Just ignore this entry
							Write-Warning "LLM call thread got invalid Google Files mirror ID for file $($needsLlm[$idx]). Skipping...";
							"LLM call thread got invalid Google Files mirror ID for file $($needsLlm[$idx]). Skipping..." | Out-File -Append -Path dbg.log;
							$needsLlm.RemoveAt($idx);
						}
						#else the db was just out of date, should be OK now
					}
				}
			}
			
			Start-Sleep -Milliseconds 250; #Wait for more transcodes to finish
			
			#Update cached DB
			$dbMutex = getDbLock; #Locking is necessary to ensure that we read after another thread finishes writing instead of potentially getting stale data
			$clipDB = $using:dbFile | ParseCommentedJSON; #Reload in case another thread modified it
			releaseDbLock $dbMutex;
		}
	} -ArgumentList $llmMirrorsUploaded.Token, $mutex, $PROJ_ROOT, $llmPrompt;
}

if ($noLlmCalls -eq $false)
{
	#Timer for statistics
	Write-Host "Transcoding LLM mirrors...";
	$timer = New-Object -TypeName System.Diagnostics.Stopwatch;
	$timer.Start();

	$llmMirrorTranscodeClips | ForEach-Object -Parallel {
		$Debug = $using:dbgOn;
		$WhatIf = $using:whtIfOn;
		$inFile = $_;
		$inFileBaseNameNoExt = [io.path]::GetFileNameWithoutExtension($_);
		$outFile = "$($using:llmMirrorDestDir)\$($inFileBaseNameNoExt)$($using:llmMirrorTargetFileExt)";
		$logPath = "$($using:logDir)\transcodes\llm_$($inFileBaseNameNoExt).log";
		
		#Seperate memory space, need to reload modules
		Import-Module -Name "$($using:PROJ_ROOT)\util\parseCmtJson.psm1";
		Import-Module -Name "$($using:PROJ_ROOT)\util\dbLocking.psm1";
		Import-Module -Name "$($using:PROJ_ROOT)\util\uploadGoogleFilesAPI.psm1";
		
		#Refresh db
		$mutex = getDbLock; #Locking is necessary to ensure that we read after another thread finishes writing instead of potentially getting stale data
		$clipDB = $using:dbFile | ParseCommentedJSON; #Reload in case another thread modified it
		releaseDbLock $mutex;
		
		#Redirect to cache if possible
		$cachePath = ($clipDB).clips[$_].cacheCopy;
		if ($null -ne $cachePath)
		{
			if (Test-Path -Path $cachePath)
			{
				#Got cached file
				$inFile = $cachePath;
			}
			else
			{
				if ($Debug) { Write-Error "$($inFileBaseNameNoExt) DB entry had invalid cache entry"; }
			}
		}

		#$ffmpegOpts = "-i '$($_)' $($using:llmMirrorFfmpegParams) '$($using:llmMirrorDestDir)\$($inFileBaseNameNoExt)$($using:llmMirrorTargetFileExt)'";
		$ffmpegOpts = $using:llmMirrorFfmpegParamsPreIn + @('-i', "$($inFile)") + $using:llmMirrorFfmpegParams + @($outFile);
		
		if ($Debug)
		{
			"Command: ffmpeg $($ffmpegOpts)" | Out-File -Path $logPath;
			
			if (!($WhatIf))
			{
				& "ffmpeg" @ffmpegOpts *>> $logPath;
			}
		}
		else
		{
			if (!($WhatIf))
			{
				& "ffmpeg" @ffmpegOpts *> $null;
			}
		}
		
		#ffmpeg finished, upload to Google Files using the API
		#Check if we actually need to reupload
		$hash = (Get-FileHash -Path $outFile -Algorithm SHA256).Hash;
		$fileId = ($using:uploadedAlready).$hash;
		if ($null -ne $fileId -and $fileId.Length -gt 0)
		{
			#It's not new
			Write-Verbose "Video file $($outFile) was already uploaded with ID: $($fileID). Skipping upload...";
		}
		else
		{
			Write-Verbose "Uploading $($outFile)";
			#We do need to upload this, it's new
			try
			{
				$fileId = UploadToGoogleFiles -fileToUpload $outFile;
			}
			catch
			{
				Write-Verbose "Failed to upload video file $($outFile) with error $($_)";
				break;
			}
		}
		
		#Update the DB
		if ($null -ne ($clipDB).clips[$_])
		{
			$mutex = getDbLock;
			
			$clipDB = $using:dbFile | ParseCommentedJSON; #Reload in case another thread modified it
			
			#Update cached location
			($clipDB.clips[$_])['llmMirror'] = $outFile;
			
			#Update Google URI
			if ($null -ne $fileId -and $fileId.Length -gt 0)
			{
				($clipDB.clips[$_])['llmMirrorGoogleId'] = $fileId;
			}
			
			$clipDB | ConvertTo-Json -Depth 100 | Out-File -Path $using:dbFile; #Write back to file
			
			releaseDbLock($mutex);

			#Log
			if ($Debug) { Write-Verbose "Updated clip $($inFileBaseNameNoExt) DB entry for LLM mirror path"; }
		}
		else
		{
			Write-Error "Failed for retrieve clip entry for clip $($inFileBaseNameNoExt) in DB while attempting to update LLM mirror entry";
		}
		
	} -ThrottleLimit $llmFfmpegThreads;

	Start-Sleep -Milliseconds 250; #Slight delay to allow locks to clean up
	$llmMirrorsUploaded.Cancel(); #Signal that all LLM clips have been uploaded. Counterintuitive, but cancel sends the signal
	Write-Host "LLM mirror transcodes finished in $($timer.ElapsedMilliseconds / 1000) seconds";
	$timer.Stop();
}

#Timer for statistics
Write-Host "Transcoding CFR mirrors...";
$timer = New-Object -TypeName System.Diagnostics.Stopwatch;
$timer.Start();

$cfrMirrorTranscodeClips | ForEach-Object -Parallel {
	$Debug = $using:dbgOn;
	$WhatIf = $using:whtIfOn;
	$inFile = $_;
	$inFileBaseNameNoExt = [io.path]::GetFileNameWithoutExtension($_);
	$outFile = "$($using:cfrMirrorDestDir)\$($inFileBaseNameNoExt)$($using:cfrMirrorTargetFileExt)";
	$logPath = "$($using:logDir)\transcodes\cfr_$($inFileBaseNameNoExt).log";
	
	#Seperate memory space, need to reload modules
	Import-Module -Name "$($using:PROJ_ROOT)\util\parseCmtJson.psm1";
	Import-Module -Name "$($using:PROJ_ROOT)\util\dbLocking.psm1";
	
	#Refresh db
	$mutex = getDbLock; #Locking is necessary to ensure that we read after another thread finishes writing instead of potentially getting stale data
	$clipDB = $using:dbFile | ParseCommentedJSON; #Reload in case another thread modified it
	releaseDbLock $mutex;
	
	#Redirect to cache if possible
	$cachePath = ($clipDB).clips[$_].cacheCopy;
	if ($null -ne $cachePath)
	{
		if (Test-Path -Path $cachePath)
		{
			#Got cached file
			$inFile = $cachePath;
		}
		else
		{
			if ($Debug) { Write-Error "$($inFileBaseNameNoExt) DB entry had invalid cache entry"; }
		}
	}

	#$ffmpegOpts = "-i '$($_)' $($using:cfrMirrorFfmpegParams) '$($using:cfrMirrorDestDir)\$($inFileBaseNameNoExt)$($using:cfrMirrorTargetFileExt)'";
	$ffmpegOpts = $using:cfrMirrorFfmpegParamsPreIn + @('-i', "$($inFile)") + $using:cfrMirrorFfmpegParams + @($outFile);
	$deadFrameMatches = $null;
	$deadFrameRegex = "^\[Parsed_mpdecimate_.*drop_count:(.*) keep_count:-1$|^\[Parsed_mpdecimate_.*lo:.*drop_count:(.*) keep_count:0$";
	if ($Debug)
	{
		"Command: ffmpeg $($ffmpegOpts)" | Out-File -Path $logPath;
		if (!($WhatIf))
		{
			$deadFrameMatches = (& "ffmpeg" @ffmpegOpts) *>&1 | Tee-Object -FilePath $logPath | Select-String -Pattern $deadFrameRegex;
		}
	}
	else
	{
		if (!($WhatIf))
		{
			$deadFrameMatches = & "ffmpeg" @ffmpegOpts *>&1 | Select-String -Pattern $deadFrameRegex;
		}
	}
	
	#ffmpeg finished, get frame count
	$frameCount = ffprobe -v error -select_streams v:0 -count_packets -show_entries stream=nb_read_packets -of default=noprint_wrappers=1:nokey=1 $outFile;
	
	$deadFrameCount = 0;
	if ($null -ne $deadFrameMatches)
	{
		$maxDead = 0;
		$blackFrames = 0;
		$deadFrameMatches | ForEach-Object {
			$frame = [int]$_.Matches.Groups[1].Value
			if ($frame -gt $maxDead) { $maxDead = $frame; }
			#if ($null -ne $_.Matches.Groups[1]) { $blackFrames = [Math]::Abs([int]$_.Matches.Groups[2].Value); }
		}
		
		$deadFrameCount = $maxDead + $blackFrames;
		echo $blackFrames > "$($using:logDir)\transcodes\cfr_$($inFileBaseNameNoExt)_frame.log"
	}
	
	#Update DB
	if ($null -ne ($clipDB).clips[$_])
	{
		$mutex = getDbLock;
		
		$clipDB = $using:dbFile | ParseCommentedJSON; #Reload in case another thread modified it
		
		#Update
		($clipDB).clips[$_].cfrMirror = "$($outFile)";
		($clipDB).clips[$_].frameCount = $frameCount;
		($clipDB).clips[$_].deadFrames = $deadFrameCount;
		
		$clipDB | ConvertTo-Json -Depth 100 | Out-File -Path $using:dbFile; #Write back to file
		
		releaseDbLock($mutex);
		
		#Log
		if ($Debug) { Write-Verbose "Updated clip $($inFileBaseNameNoExt) DB entry for CFR mirror path"; }
	}
	else
	{
		Write-Error "Failed for retrieve clip entry for clip $($inFileBaseNameNoExt) in DB while attempting to update CFR mirror entry";
	}
	
} -ThrottleLimit $cfrFfmpegThreads;

Write-Host "CFR mirror transcodes finished in $($timer.ElapsedMilliseconds / 1000) seconds";
$timer.Stop();

#Wait for LLM job to finish
if ($noLlmCalls -eq $false)
{
	Write-Host "Waiting for LLM to finish processing mirrors...";
	#Wait-Job $llmCallJob > $null;
	#Receive-Job -Job $llmCallJob;
	
	while ($llmCallJob.State -ne "Completed")
	{
		#Receive-Job -Job $llmCallJob *>> "dbg10.txt";
		Receive-Job -Job $llmCallJob
		Start-Sleep -Seconds 0.25;
	}
	
	Write-Host "LLM finished processing mirrors";
}

$mutex.Close()

BeepSuccess;
echo "";
echo "Press Enter to Exit...";
Read-Host;


}

Preprocess -Verbose -Debug -noLlmCalls $true;








































