<#########################################################################################################################################################################
#                                                                                                                                                                        #
# dbToTimeline.ps1 - Clip DB Converter - Kenneth Lopez (lopezk38) 2025.                                                                                                  #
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
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

#Test for ffprobe
if (!(Get-Command -Name "ffprobe" -ErrorAction SilentlyContinue)) { throw 'You must have ffprobe installed and on your $PATH variable to run this cmdlet'; }


<##############################################################################
#                                                                             #
# PARAMETERS                                                                  #
#                                                                             #
##############################################################################>

function ConvertTo-Timeline {
[CmdletBinding(SupportsShouldProcess)]
[CmdletBinding()]
param(
	[string]$mapFile = "$($PROJ_ROOT)\cfg\nameMap.json",
	[string]$dbFile = "$($PROJ_ROOT)\db.json",
	[string]$outFileBName = "$($PROJ_ROOT)\timeline",
	[string]$outFileExt = ".fcpxml",
	$clipDB,
	$nameMap,
	[int]$clipFPSNumerator = 60000,
	[int]$clipFPSDenominator = 1001,
	[int]$vRes = 1440,
	[int]$hRes = 2560,
	[int]$maxTimelineDuration = 2100 #Seconds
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
	if ($null -ne $mapFile -and (Test-Path -ErrorAction SilentlyContinue $mapFile))
	{
		$nameMap = $mapFile | ParseCommentedJSON;

		if ($null -eq $nameMap)
		{
			throw "The given name map was invalid";
		}
	}
	
	if ($null -ne $dbFile -and (Test-Path -ErrorAction SilentlyContinue $dbFile))
	{
		$clipDB = $dbFile | ParseCommentedJSON;

		if ($null -eq $clipDB)
		{
			throw "The given clip DB was invalid";
		}
		
		if ($null -eq $clipDB.order -or $clipDB.order.Length -lt 1)
		{
			throw "No clips in DB";
		}
		
		if ($null -eq $clipDB.clips -or $clipDB.clips.Length -lt 1)
		{
			throw "DB is malformed";
		}
	}
	

<##############################################################################
#                                                                             #
# HELPER FUNCTIONS                                                            #
#                                                                             #
##############################################################################>	

function writeHeader
{
	param(
		[int]$timelineNum
	)
	
	$header = @"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE fcpxml>
<fcpxml version="1.8">
"@
	$header | Out-File -Path "$($outFileBName)$($timelineNum)$($outFileExt)";
}

function writeResources
{
	param(
		[int]$timelineNum
	)
	
	$resourceHeader = @"
    <resources>
        <format frameDuration="$($clipFPSDenominator)/$($clipFPSNumerator)s" name="FFVideoFormatRateUndefined" height="$($vRes)" id="r0" width="$($hRes)"/>
        <effect uid=".../Titles.localized/Bumper:Opener.localized/Basic Title.localized/Basic Title.moti" name="Basic Title" id="r1"/>
"@

	$resourceFooter = @"
    </resources>
"@
	
	$resourceHeader | Out-File -Append -Path "$($outFileBName)$($timelineNum)$($outFileExt)";
	
	#Print each file
	$refCount = 2;
	$totalFrameCount = 0;
	$clipDB.order | ForEach-Object {		
		$clipEntry = $clipDB.clips[$_];
		if ($null -eq $clipEntry) { Write-Warning "Clip is order list but has no entry: $($_)"; continue; }
		$cfrMirror = $clipEntry.cfrMirror;
		if (-not (Test-Path -ErrorAction SilentlyContinue $cfrMirror))
		{
			Write-Warning "Mirror directory does not point to valid file. Skipping file: $($mirrorDir)";
			continue;
		}
		
		$frameCount = $clipEntry.frameCount;
		if ($null -eq $frameCount) { $frameCount = getFrameCount($cfrMirror); }
		
		$totalFrameCount += $frameCount;
		
		$fMirPath = 'file://localhost/' + $cfrMirror.Replace('\', '/');
		$resourceTemplate = @"
        <asset hasAudio="1" audioSources="1" hasVideo="1" name="$($cfrMirror)" duration="$($clipFPSDenominator * $frameCount)/$($clipFPSNumerator)s" audioChannels="2" start="0/1s" src="$($fMirPath)" format="r0" id="r$($refCount)"/>	
"@
		$resourceTemplate | Out-File -Append -Path "$($outFileBName)$($timelineNum)$($outFileExt)";
		$refCount++;
	}
	
	$resourceFooter | Out-File -Append -Path "$($outFileBName)$($timelineNum)$($outFileExt)";
	
	return $totalFrameCount;
}

function genClipEntry
{
	param(
		[string]$name,
		[string]$mirrorPath,
		[string]$contrib,
		$llmSuggestions,
		[int]$timelineNum,
		[int]$sourceRefNum,
		[int]$offsetFrame,
		[int]$frameCnt,
		[int]$deadFrames
	)
	
	if ($null -eq $name -or $name.Length -lt 1)
	{
		$name = "ClipSourceRef$($sourceRefNum)";
	}
	
	if ($null -eq $contrib -or $contrib.Length -lt 1)
	{
		$contrib = "Unknown";
	}
	
	if ($null -eq $llmSuggestions)
	{
		$llmSuggestions = [System.Collections.Generic.List[string]]::new();
	}
	
	if ($null -eq $frameCnt)
	{
		$frameCnt = getFrameCount $mirrorPath;
	}
	
	if ($null -eq $deadFrames -or $deadFrames -lt 0)
	{
		$deadFrames = 0;
	}


	#TODO compensate for cuts, fast forwards
	
	$clipDuration = "$($clipFPSDenominator * ($frameCnt - $deadFrames))/$($clipFPSNumerator)s";
	$titleDuration = "$($clipFPSDenominator * ($frameCnt))/$($clipFPSNumerator)s";
	$clipOffset = "$($clipFPSDenominator * $offsetFrame)/$($clipFPSNumerator)s";
	$deadFrameTime = "$($clipFPSDenominator * $deadFrames)/$($clipFPSNumerator)s";
	
	$startOffset = $deadFrameTime; # TODO + other trims
	
	
	$clipXPos = 0;
	$clipYPos = 0;
	$clipXScale = 1;
	$clipYScale = 1;
	
	#Auto scaling for 4:3
	if ($contrib -eq 'Zeara' -and $name.Contains('Counter-Strike 2'))
	{
		$clipXScale = 1.33;
	}
	
	$font = "Verdana";
	$preScaleFontSize = 140;
	
	$text = "$($contrib)'s POV";
	$textBoxXPos = -71.0;
	$textBoxYPos = 47.5;
	$textBoxXScale = 0.4;
	$textBoxYScale = 0.4;
	$renderedFontWidth = [System.Windows.Forms.TextRenderer]::MeasureText($text, (New-Object System.Drawing.Font($font, $preScaleFontSize, [System.Drawing.FontStyle]::Regular))).Width * $textBoxXScale;
	$textBoxXOffset = (($renderedFontWidth - 550.0) / 2) * $textBoxXScale * 0.175; #0.175 magic number to adjust scaling
	$textBoxXPos += $textBoxXOffset;
	
	$entry = @"
                        <asset-clip name="$($name)" duration="$($clipDuration)" enabled="1" start="$($startOffset)" format="r1" offset="$($clipOffset)" tcFormat="NDF" ref="r$($sourceRefNum)">
                            <adjust-transform position="$($clipXPos) $($clipYPos)" scale="$($clipXScale) $($clipYScale)" anchor="0 0"/>
                            <title lane="1" name="Rich" duration="$($titleDuration)" enabled="1" start="0/1s" offset="0/1s" ref="r1">
                                <text roll-up-height="0">
                                    <text-style ref="ts$($sourceRefNum)">$($text)</text-style>
                                </text>
                                <text-style-def id="ts$($sourceRefNum)">
                                    <text-style alignment="left" lineSpacing="0" strokeColor="0 0 0 1" italic="0" font="$($font)" fontColor="1 1 1 1" bold="0" strokeWidth="1" fontSize="$($preScaleFontSize)"/>
                                </text-style-def>
                                <adjust-transform position="$($textBoxXPos) $($textBoxYPos)" scale="$($textBoxXScale) $($textBoxYScale)" anchor="0 0"/>
                            </title>
                        </asset-clip>
"@

	return @($entry, ($frameCnt - $deadFrames), ($offsetFrame + $frameCnt - $deadFrames));
}

function writeFooter
{
	param(
		[string]$timelineNum
	)
	
	$footer = @"
                    </spine>
                </sequence>
            </project>
        </event>
    </library>
</fcpxml>
"@
	$footer | Out-File -Append -Path "$($outFileBName)$($timelineNum)$($outFileExt)";
}

function getFrameCount
{
	param(
		[string]$videoPath
	)
	
	if (-not (Test-Path -ErrorAction SilentlyContinue $videoPath))
	{
		Write-Warning "Mirror directory does not point to valid file. Skipping file: $($videoPath)";
		return 0;
	}
	
	$frameCount = ffprobe -v error -select_streams v:0 -count_packets -show_entries stream=nb_read_packets -of default=noprint_wrappers=1:nokey=1 $videoPath;
	
	return [int]$frameCount;
}


<##############################################################################
#                                                                             #
# BEGIN PROCEDURE                                                             #
#                                                                             #
##############################################################################>

Write-Host "Beginning...";

$timelineNum = 1;
$srcRef = 2;
$remainingClips = $clipDB.order;

while ($remainingClips.Length -gt 0)
{
	writeHeader $timelineNum;
	$frameCount = writeResources $timelineNum;

	$leftover = [System.Collections.Generic.List[string]]::new();
	$clipBlock = "";
	$timelineFrameLen = 0;
	$timelineDuration = 0;
	$nextOffset = 0;
	for ($idx = 0; $idx -lt $remainingClips.Count; $idx++) {
		if ($timelineDuration -lt $maxTimelineDuration)
		{
			$clipEntry = $clipDB.clips[$remainingClips[$idx]];
			if ($null -eq $clipEntry) { Write-Warning "Clip is in order list but has no entry: $($remainingClips[$idx])"; return; }
			$cfrMirror = $clipEntry.cfrMirror;
			$rawContrib = $clipEntry.contributor;
			$contrib = $nameMap[$rawContrib];
			if ($null -eq $contrib) { $contrib = $rawContrib; }
			$frameCount = $clipEntry.frameCount;
			if ($null -eq $frameCount) { $frameCount = getFrameCount($cfrMirror); }
			$deadFrames = $clipEntry.deadFrames;
			if ($null -eq $deadFrames -or $deadFrames -lt 0) { $deadFrames = 0; }
			
			write-host "dbg: $idx $cfrMirror $contrib $llmSuggestions $timelineNum $srcRef $nextOffset $frameCount $deadFrames"
			$clipInfo = genClipEntry $remainingClips[$idx] $cfrMirror $contrib $llmSuggestions $timelineNum $srcRef $nextOffset $frameCount $deadFrames;
			write-host "ret $($clipInfo[1]) $($clipInfo[2])"
			$clipBlock += $clipInfo[0] + "`n";
			$timelineFrameLen += $clipInfo[1];
			write-host "tl: $timelineFrameLen"
			$nextOffset = $clipInfo[2];
			$timelineDuration = ($timelineFrameLen * $clipFPSDenominator) / $clipFPSNumerator;
			$srcRef++;
		}
		else
		{
			$leftover.Add($remainingClips[$idx]);
		}
	}
	$remainingClips = $leftover;
	
	$timelineHeader = @"
    <library>
        <event name="Timeline $timelineNum">
            <project name="Timeline $timelineNum">
                <sequence duration="$($timelineDuration)s" tcStart="18018/5s" format="r0" tcFormat="NDF">
                    <spine>
"@

	$timelineHeader | Out-File -Append -Path "$($outFileBName)$($timelineNum)$($outFileExt)";
	$clipBlock | Out-File -Append -Path "$($outFileBName)$($timelineNum)$($outFileExt)";
	writeFooter $timelineNum;
	
	$timelineNum++;
}

}

ConvertTo-Timeline -Verbose -Debug;