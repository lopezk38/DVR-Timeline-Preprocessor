<##############################################################################
#                                                                             #
# ParseClipDate - Kenneth Lopez (lopezk38) 2025                               #
# 	- Takes a NVidia, AMD, or Xbox DVR clip and parses it's datestamp         #
#                                                                             #
#   - See error codes for possible exceptions.                                #
#		                                                                      #
##############################################################################>


<##############################################################################
#                                                                             #
# DATE FORMAT TYPES                                                           #
#                                                                             #
##############################################################################>

enum dateType
{
	UNRECOGNIZED = -1;
	NVIDIA = 0;
	AMD = 1;
	XBOX = 2;
}


<##############################################################################
#                                                                             #
# ERROR HANDLING AND EXCEPTIONS                                               #
#                                                                             #
##############################################################################>

enum errCode
{
	NO_COARSE_DATE_ERR = -1;
	NO_FINE_DATE_ERR = -2;
	UNKNOWN_ERR = -1024;
}

class dateParseException : System.Exception
{
	[string]$msg;
	[string]$errCode;
	
	dateParseException($msg, $errCode) : base($msg)
	{
		$this.errCode = $errCode;
	}
}


<##############################################################################
#                                                                             #
# HELPER FUNCTION                                           			      #
#                                                                             #
##############################################################################>

function fixOverflow
{
	param(
		[ref]$year,
		[ref]$month,
		[ref]$day,
		[ref]$hour
	)
	
	$monthDaysLUT = @(
		31, #Wrap around to handle edge case. This is just December again
		31, #Jan
		$(if (($year.Value % 4 -eq 0 -and $year.Value % 100 -ne 0) -or $year.Value % 400 -eq 0) { 28; } else { 29; }), #Feb. Incl leap year calc
		31, #March
		30, #April
		31, #May
		30, #June
		31, #July
		31, #August
		30, #September
		31, #October
		30, #November
		31, #December
		31 #Wrap around to handle edge case. This is just January again
	)
	
	#Correct hour overflow/underflow
	if ($hour.Value -gt 23) { $hour.Value = $hour.Value - 24; $day.Value = $day.Value + 1; }
	elseif ($hour.Value -lt 0) { $hour.Value = $hour.Value + 24; $day.Value = $day.Value - 1; }
	
	#Correct day overflow/underflow
	if ($day.Value -gt $monthDaysLUT[$month.Value]) { $day.Value = 1; $month.Value = $month.Value + 1; }
	elseif ($day.Value -lt 1) { $day.Value = $monthDaysLUT[$month.Value - 1]; $month.Value = $month.Value - 1; }
	
	#Correct month overflow/underflow
	if ($month.Value -gt 12) { $month.Value = 1; $year.Value = $year.Value + 1; }
	elseif ($month.Value -lt 1) { $month.Value = 12; $year.Value = $year.Value - 1; }
}


<##############################################################################
#                                                                             #
# FUNCTION IMPLEMENTATION                                                     #
#                                                                             #
##############################################################################>

function ParseClipDate
{
	[CmdletBinding(SupportsShouldProcess)]
	[CmdletBinding()]
	param(
		[Parameter(ValueFromPipeline=$true, ValueFromPipelineByPropertyName=$true)][System.IO.FileInfo]$file,
		[int]$timeZoneOffset = -7, #Default to assume inputted date is in PST
		[bool]$dst = $true, #Default to assume inputted date is from a time zone with daylight savings
		[int]$normalizeToGMT = -7, #Normalize the date to be in this timezone
		[bool]$normalizeDst = $true #If the timezone we're normalizing to uses daylight savings time
	)
	
	Write-Verbose "ParseClipDate got filename: $($file)";
	
	#Check if we're looking at a file that was already processed in a previous instance of this program and skip it
	if ($file.BaseName -match '\d\d\d\d\.\d\d\.\d\d\.\d\d\.\d\d\.\d\d\.\d\d')
	{
		#Date is already in the right format. Return it without changes
		Write-Verbose ("$($file.BaseName) is already in the correct format.");		
		Write-Debug "Parsed clip date: $($Matches[0])";
		return $Matches[0];
	}
	else
	{
		#We're going to have to parse it, put in the work
		$foundCoarseFormat = [dateType]::UNRECOGNIZED;
		
		#Check for NVidia/AMD date format
		if ($file.BaseName -match '\d\d\d\d\.\d\d\.\d\d')
		{
			$year = $Matches[0].substring(0,4);
			$month = $Matches[0].substring(5,2);
			$day = $Matches[0].substring(8,2);
			$foundCoarseFormat = [dateType]::NVIDIA; #NVidia and AMD have the same coarse format. We'll narrow it down later
		}

		#Check for Xbox Game Bar DVR date format
		elseif ($file.BaseName -match '\d\d\d\d\-\d\d\-\d\d\ \d\d\-\d\d\-\d\d')
		{
			$year = $Matches[0].substring(0,4);
			$month = $Matches[0].substring(5,2);
			$day = $Matches[0].substring(8,2);
			$foundCoarseFormat = [dateType]::XBOX; #2 for found Xbox Game Bar DVR
		}

		if ($foundCoarseFormat -ne [dateType]::UNRECOGNIZED)
		{
			#We were able to find the coarse date, continue and find the fine date
			
			$foundFineFormat = [dateType]::UNRECOGNIZED;
			$hour = "";
			$minute = "";
			$second = "";

			if (($foundCoarseFormat -eq [dateType]::NVIDIA) -and ($file.BaseName -match '((?<=-)|(?<=- ))(\d\d\.\d\d)')) #Filter out certain false matches for NV/AMD
			{
				if ($file.BaseName -match '(\d\d\.\d\d\.\d\d\.\d\d)(?!\.\d)') #Check for NVidia date format. Number after seconds is unimportant
				{
					$hour = $Matches[0].substring(0,2);
					$minute = $Matches[0].substring(3,2);
					$second = $Matches[0].substring(6,2);
					$foundFineFormat = [dateType]::NVIDIA;
				}
				elseif ($file.BaseName -match '(?<=-)(\d\d\.\d\d)(?!\.\d)') #Check for AMD date format. Has less data than NVidia, set extra data to 00
				{ 
					$hour = $Matches[0].substring(0,2);
					$minute = $Matches[0].substring(3,2);
					$second = "00";
					$foundFineFormat = [dateType]::AMD;
				}
			}

			if ($foundCoarseFormat -eq [dateType]::XBOX) {
				if ($file.BaseName -match '(?<= )(\d\d\-\d\d\-\d\d)(?!\.\d)') #Check for Xbox Game Bar DVR File Name Format
				{
					$hour = $Matches[0].substring(0,2);
					$minute = $Matches[0].substring(3,2);
					$second = $Matches[0].substring(6,2);
					$foundFineFormat = [dateType]::XBOX;
				}
			}

			if ($foundFineFormat -ge 0) #All invalid options are negative, so basically this is asking if we found a valid date
			{	
				#Normalize the time to the given time zone
				$hour = [int]$hour + ($normalizeToGMT - $timeZoneOffset); #Find difference in timezones, apply this difference
				
				#Typecast overflow params to int (hour is done already)
				$day = [int]$day;
				$month = [int]$month;
				$year = [int]$year;
				
				#Correct overflow/underflow
				fixOverflow -year ([ref]$year) -month ([ref]$month) -day ([ref]$day) -hour ([ref]$hour);
				
				#Convert between DST if needed
				if ($dst -ne $normalizeDst)
				{
					#Yeah one timezone is DST and the other isn't
					#Figure out if we need to even worry about DST at this time of the year
					$timeZone = (Get-TimeZone -Id "Pacific Standard Time") #Use an arbitrary DST affected timezone
					$dateTime = Get-Date -Year $year -Month $month -Day $day
					if ($timeZone.IsDaylightSavingTime($dateTime)) 
					{
						#DST is active, need to worry about it
						if ($dst -eq $true)
						{
							#Destination time zone does not have DST
							$hour = $hour - 1;
						}
						else
						{
							#Destination time zone does have DST
							$hour = $hour + 1;
						}
						
						#Have to normalize hour over/underflow again
						fixOverflow -year ([ref]$year) -month ([ref]$month) -day ([ref]$day) -hour ([ref]$hour);
					}
				}

				#Timezone conversion is complete
				$finalDate = Get-Date -Date "$($year)-$($month)-$($day.ToString('D2')) $($hour.ToString('D2'))`:$minute`:$second";
				
				Write-Verbose "Parsed date: $($finalDate)";
				return $finalDate;

			}
			else
			{
				Write-Verbose "Could not find fine date for: $($_.BaseName)";
				throw [parseDateException]::new("Could not find fine date for: $($_.BaseName)", [errCode]::NO_FINE_DATE_ERR);
			}
		}
		else
		{
			Write-Verbose "Could not find coarse date for: $($_.BaseName)";
			throw [parseDateException]::new("Could not find coarse date for: $($_.BaseName)", [errCode]::NO_COARSE_DATE_ERR);
		}
	}
	
	#Should never get here
	throw [parseDateException]::new("Reached unreachable code", [errCode]::UNKNOWN_ERR);
	return;
	
}

Export-ModuleMember -Function ParseClipDate;