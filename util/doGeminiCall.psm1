<##############################################################################
#                                                                             #
# DoGeminiCall - Kenneth Lopez (lopezk38) 2025                                #
# 	- Takes a REST request body, sends it to Gemini                           #     
#		- Default header file is located at requests/llmCall/header.json      #
#       - Automatically determines MIME type                                  #
#                                                                             #
#   - See error codes for possible exceptions.                                #
#		-Also be prepared to catch exceptions which are forwarded from        #
#			Invoke-RestMethod                                                 #
#		                                                                      #
##############################################################################>


<##############################################################################
#                                                                             #
# DEPENDENCIES                                                                #
#                                                                             #
##############################################################################>

$PROJ_ROOT = "$($PSScriptRoot)\..";
Import-Module -Name "$($PSScriptRoot)\parseCmtJson.psm1";


<##############################################################################
#                                                                             #
# ERROR HANDLING AND EXCEPTIONS                                               #
#                                                                             #
##############################################################################>

#Error Handling
enum errCode
{
	DEPENDENCY_ERR = -1;
	INVALID_PARAM = -2;
	LLM_403 = -4;
	LLM_400 = -8;
	LLM_BAD_RESPONSE = -16;
	BAD_HEADER = -32;
	BAD_BODY = -64;
	INVALID_MIME = -128;
	UNKNOWN_ERR = -1024;
}

class gemCallException : System.Exception
{
	[string]$msg;
	[string]$errCode;
	
	gemCallException([string]$msg, [string]$errCode) : base($msg)
	{
		$this.errCode = $errCode;
	}
}

#Valid MIME types
$validMimes = (
	"application/json",
	"application/text"
)


<##############################################################################
#                                                                             #
# FUNCTION DEFINITION                                                         #
#                                                                             #
##############################################################################>

function DoGeminiCall
{

	[CmdletBinding(SupportsShouldProcess)]
	[CmdletBinding()]
	param(
		[Parameter(Mandatory=$true)][ValidateNotNullOrEmpty()][object]$reqBody,
		[string]$configFile = "$($PROJ_ROOT)\cfg\llmConfig.json",
		[string]$reqHeaderFile = "$($PROJ_ROOT)\requests\llmCall\header.json",
		$reqHeader = $null,
		[string]$uri = $null,
		[string]$advUri = $null,
		[string]$apiKey = $null,
		[string]$advApiKey = $null,
		[int]$jsonParseRetries = -1,
		[int]$advModelAfterAttempts = -1,
		[int]$rateDelay = -1,
		[int]$rateLimitTimeout = -1,
		[bool]$doAdvModelAfterAttempts = $true
	)
	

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
		
		try
		{
			$apiKeyFile = "$($PROJ_ROOT)\$($config.apiKeyFile)";
			if ($null -ne $apiKeyFile -and (Test-Path -ErrorAction SilentlyContinue $apiKeyFile))
			{
				$keys = $apiKeyFile | ParseCommentedJSON;
				$apiKey = $keys.basicKey;
				$advApiKey = $keys.advKey;
			}
		}
		catch {} #silently fail, will get set or caught later
		
		try
		{
			$reqHeaderFile = "$($PROJ_ROOT)\$($config.reqHeaderFile)";
			if ($null -ne $reqHeaderFile -and (Test-Path -ErrorAction SilentlyContinue $reqHeaderFile))
			{
				$reqHeader = ($reqHeaderFile | ParseCommentedJSON);
			}
		}
		catch {} #silently fail, will get set or caught later
		
		if ($null -eq $uri -or $uri.Length -lt 1)
		{
			try { $uri = $config.llmUri; }
			catch {} #silently fail, will get set or caught later
		}
		
		if ($null -eq $advUri -or $advUri.Length -lt 1)
		{
			try { $advUri = $config.advLlmUri; }
			catch {} #silently fail, will get set or caught later
		}
		
		if ($null -eq $jsonParseRetries -or $jsonParseRetries -lt 0)
		{
			try { $jsonParseRetries = $config.jsonParseRetries; }
			catch {} #silently fail, will get set or caught later
		}
		
		if ($null -eq $advModelAfterAttempts -or $advModelAfterAttempts -lt 0)
		{
			try { $advModelAfterAttempts = $config.advModelAfterAttempts; }
			catch {} #silently fail, will get set or caught later
		}
		
		if ($null -eq $rateDelay -or $rateDelay -lt 0)
		{
			try { $rateDelay = $config.llmRateDelay; }
			catch {} #silently fail, will get set or caught later
		}
		
		if ($null -eq $rateLimitTimeout -or $rateLimitTimeout -lt 0)
		{
			try { $rateLimitTimeout = $config.rateLimitTimeout; }
			catch {} #silently fail, will get set or caught later
		}
	}


<##############################################################################
#                                                                             #
# PARAMETER VALIDATION                                                        #
#                                                                             #
##############################################################################>

	#Validate header
	if ($null -eq $reqHeader)
	{
		Write-Verbose "Request header may not be null";
		throw [gemCallException]::new("Request header may not be null", [errCode]::BAD_HEADER);
	}

	if ($null -eq $reqHeader.'x-goog-api-key' -or $null -eq $reqHeader.'Content-Type')
	{
		Write-Verbose "Request header fields may not be null";
		throw [gemCallException]::new("Request header fields may not be null", [errCode]::BAD_HEADER);
	}

	#Validate body
	if ($reqBody -is [string])
	{
		#Expecting a JSON string. Validate it
		try
		{
			$reqBody | ConvertFrom-Json;
		}
		catch
		{
			Write-Verbose "Request body must be a valid JSON string or HashTable";
			throw [gemCallException]::new("Request body must be a valid JSON string or HashTable", [errCode]::BAD_BODY);
		}
	}
	else
	{
		#Expecting a HashTable. Make sure it is
		try
		{
			#Convert to JSON string
			($reqBody | ConvertTo-Json -Depth 100) > $null;
		}
		catch
		{
			Write-Verbose "Request body HashTable was unable to be converted into a JSON string";
			throw [gemCallException]::new("Request body HashTable was unable to be converted into a JSON string", [errCode]::BAD_BODY);
		}
	}


	#Validate options
	if ($null -eq $uri -or $uri.Length -lt 1)
	{
		Write-Verbose "A Gemini endpoint URI must be supplied. One was not found in the supplied config file (cfg/llmConfig.json if none specified) and one was not passed in. If only advUri is set and you intend to only use that model, move that value to the uri field and leave advUri empty";
		throw [gemCallException]::new("A Gemini endpoint URI must be supplied. One was not found in the supplied config file (cfg/llmConfig.json if none specified) and one was not passed in. If only advUri is set and you intend to only use that model, move that value to the uri field and leave advUri empty", [errCode]::INVALID_PARAM);
	}

	if ($null -eq $apiKey -or $apiKey.Length -lt 1)
	{
		Write-Verbose "A Gemini API key must be supplied. One was not found in the supplied config file (cfg/llmConfig.json if none specified) and one was not passed in";
		throw [gemCallException]::new("A Gemini API key must be supplied. One was not found in the supplied config file (cfg/llmConfig.json if none specified) and one was not passed in", [errCode]::INVALID_PARAM);
	}
	
	$mimeType = $null;
	try
	{
		$mimeType = ($reqBody | ConvertFrom-Json -AsHashtable).generationConfig.responseMimeType;
	}
	catch
	{
		Write-Verbose "Request body must contain a mime type. Got error $($_)";
		throw [gemCallException]::new("Request body must contain a mime type. Got error $($_)", [errCode]::BAD_BODY);
	}

	if (!($validMimes -contains $mimeType))
	{
		Write-Verbose "Request body contains invalid MIME type";
		throw [gemCallException]::new("Request body contains invalid MIME type", [errCode]::INVALID_MIME);
	}

	if ($null -eq $jsonParseRetries -or $jsonParseRetries -lt 1)
	{
		if ($mimeType -eq "application/json")
		{
			Write-Verbose "An invalid or null value for jsonParseRetries was given. It must be an integer greater than zero. Pass in a valid value, supply a config value with a valid value or enter a valid value into the default config (cfg/llmConfig.json)";
			throw [gemCallException]::new("An invalid or null value for jsonParseRetries was given. It must be an integer greater than zero. Pass in a valid value, supply a config value with a valid value or enter a valid value into the default config (cfg/llmConfig.json)", [errCode]::INVALID_PARAM);
		}
	}

	if ($doAdvModelAfterAttempts -eq $true -eq $true -and ($null -eq $advModelAfterAttempts -or $advModelAfterAttempts -lt 0))
	{
		Write-Verbose "An invalid or null value for advModelAfterAttempts was given. It must be a positive integer. Pass in a valid value, supply a config value with a valid value or enter a valid value into the default config (cfg/llmConfig.json)";
		throw [gemCallException]::new("An invalid or null value for advModelAfterAttempts was given. It must be a positive integer. Pass in a valid value, supply a config value with a valid value or enter a valid value into the default config (cfg/llmConfig.json)", [errCode]::INVALID_PARAM);
	}

	if ($null -eq $rateDelay -or $rateDelay -lt 0)
	{
		Write-Verbose "An invalid or null value for rateDelay was given. It must be a positive integer. Pass in a valid value, supply a config value with a valid value or enter a valid value into the default config (cfg/llmConfig.json)";
		throw [gemCallException]::new("An invalid or null value for rateDelay was given. It must be a positive integer. Pass in a valid value, supply a config value with a valid value or enter a valid value into the default config (cfg/llmConfig.json)", [errCode]::INVALID_PARAM);
	}

	if ($null -eq $rateLimitTimeout -or $rateLimitTimeout -lt 0)
	{
		Write-Verbose "An invalid or null value for rateLimitTimeout was given. It must be a positive integer. Pass in a valid value, supply a config value with a valid value or enter a valid value into the default config (cfg/llmConfig.json)";
		throw [gemCallException]::new("An invalid or null value for rateLimitTimeout was given. It must be a positive integer. Pass in a valid value, supply a config value with a valid value or enter a valid value into the default config (cfg/llmConfig.json)", [errCode]::INVALID_PARAM);
	}

	if ($doAdvModelAfterAttempts -eq $true)
	{
		if ($null -eq $advUri) { $doAdvModelAfterAttempts = $false; }
		elseif ($advUri.Length -lt 1)
		{
			Write-Warning "doAdvModelAfterAttempts is on but an empty advURI was given. Disabling advanced model. Pass one in or put one in the supplied config file (cfg/llmConfig.json if none specified)";
			$doAdvModelAfterAttempts = $false;
		}
	}

	#Debug log header and body
	if ($PSBoundParameters.ContainsKey('Debug'))
	{
		Write-Debug "Debug mode is on. Writing request header and body to files dbgHead.txt and dbgBody.txt";
		Get-Date -Format "hh:mm:ss tt" | Out-File -FilePath "$($PROJ_ROOT)\log\dbgHeader.txt" -Append;
		Get-Date -Format "hh:mm:ss tt" | Out-File -FilePath "$($PROJ_ROOT)\log\dbgBody.txt" -Append;
		
		$reqHead + "\n" | Out-File -FilePath "$($PROJ_ROOT)\log\dbgHeader.txt" -Append;
		$reqBody + "\n" | Out-File -FilePath "$($PROJ_ROOT)\log\dbgBody.txt" -Append;
	}


<##############################################################################
#                                                                             #
# SEND REQUEST TO LLM                                                         #
#                                                                             #
##############################################################################>

	#Send web request
	for ($attempt = 0; $attempt -lt $jsonParseRetries; $attempt++)
	{
		$reqResponse = $null;
		try
		{
			#Select which model to call
			$curURI = $uri;
			$curHeader = $null;
			$geminiAPIKey = $apiKey;
			if ($doAdvModelAfterAttempts -eq $true -and $attempt -gt $advModelAfterAttempts) { $curURI = $advUri; $geminiAPIKey = $advApiKey; } #Switch to better (expensive) model for difficult clips
			
			#Inject variables into the header
			$curHeader = $ExecutionContext.InvokeCommand.ExpandString(($reqHeader | ConvertTo-Json));

			#Call the LLM
			if ($PSCmdlet.ShouldProcess("<request>", "Send to Gemini"))
			{
				$trimLen = $reqBody.Length -gt 50 ? 50 : $reqBody.Length - 1;
				Write-Verbose "Calling Gemini with request body $($reqBody.Substring(0, $trimLen))...";
				Write-Verbose "Selected URI is: $($curURI)";
				$reqResponse = Invoke-RestMethod -Uri $curURI -Method Post -Headers ($curHeader | ConvertFrom-Json -AsHashtable) -Body $reqBody -ErrorAction Stop;
				Write-Verbose "Got LLM response: $($reqResponse | ConvertTo-Json -Depth 20)";
			}
			else
			{
				Write-Host "Call to Gemini with request body " $reqBody "... skipped due to -WhatIf or rejected confirmation";
			}
		}
		catch
		{
			#Look for error codes
			try
			{
				#Check if we're out of requests
				if ($_.Exception.Response.StatusCode -eq 429) #Error 429 is the rate limiter
				{
					#Yeah, we hit the limiter. Wait a while for it to cool off.
					Write-Warning "Hit LLM request limit. Waiting for $($rateLimitTimeout) seconds before continuing...";
					Start-Sleep -Seconds $rateLimitTimeout;
				}
				elseif ($_.Exception.Response.StatusCode -eq 403) #Error 403 is an authentication error. Bad API key?
				{
					#Not authenticated
					Write-Verbose "Got 403 forbidden response from the LLM. Was an API key given?";
					throw [gemCallException]::new("Got 403 forbidden response from the LLM. Was an API key given?", [errCode]::LLM_403);
				}
				elseif ($_.Exception.Response.StatusCode -eq 400) #Error 400 is a bad request. This shouldn't happen unless the API key is bad
				{
					#Bad request
					Write-Verbose "Got 400 Bad Request response from the LLM. Does the API key have a typo?";
					throw [gemCallException]::new("Got 400 Bad Request response from the LLM. Does the API key have a typo?", [errCode]::LLM_400);
				}
				else
				{
					#An actual error occurred
					Write-Verbose "Error calling Gemini API: $($_.Exception.Message)";
					throw $_; #Rethrow
				}
			}
			catch
			{
				Write-Verbose "Error calling Gemini API: $($_.Exception.Message)";
				throw $_; #Rethrow
			}
		}

		#Make sure the LLM stopped because it succeeded
		if ($reqResponse.candidates[0].finishReason -eq 'STOP')
		{
			#LLM completed the request successfully

			if ($mimeType -eq "application/text")
			{
				$responseText = "$($reqResponse.candidates[0].content.parts[0].text)";
				Write-Verbose "Got text reponse from LLM: $($responseText)";
				return $responseText;
			}
			
			#Response must be a JSON at this point. Check if it's valid
			#Write-Host "tst: $($reqResponse.candidates[0].content.parts[0].text)";
			if ($reqResponse.candidates[0].content.parts[0].text | Test-Json)
			{
				return $reqResponse.candidates[0].content.parts[0].text; #Break out of loop on parse success.
			}
			else
			{
				if ($attempt -lt $jsonParseRetries)
				{
					#Still have more tries
					$hAtt = $attempt + 1;
					Write-Warning "LLM sent malformed response. Retrying (Attempt $hAtt of $($jsonParseRetries))...";
					
					if ($doAdvModelAfterAttempts -eq $true -and $attempt -ge $advModelAfterAttempts)
					{
						Write-Verbose "Using advanced model for next attempt...";
					} 
				}
			}
		}
		else
		{
			#LLM aborted early
			Write-Verbose "LLM aborted the request with stop code: $($reqResponse.candidates[0].finishReason)";
		}
		
		#Don't hit rate limiter
		Write-Verbose "Delaying $($rateDelay) seconds to avoid hitting the rate limiter...";
		Start-Sleep -Seconds $rateDelay;
	}

	#Failed to get a valid response in the allotted amount of attempts
	Write-Verbose "LLM failed to produce a valid response after $jsonParseRetries attempts. Giving up on this clip. Error: $($_.Exception.Message)";
	throw [gemCallException]::new("LLM failed to produce a valid response after $jsonParseRetries attempts. Giving up on this clip.", [errCode]::LLM_BAD_RESPONSE);

}

Export-ModuleMember -Function DoGeminiCall;