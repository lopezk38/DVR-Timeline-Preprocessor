<##############################################################################
#                                                                             #
# GetGoogleFilesManifest - Kenneth Lopez (lopezk38) 2025                      #
#		                                                                      #
##############################################################################>


<##############################################################################
#                                                                             #
# DEPENDENCIES                                                                #
#                                                                             #
##############################################################################>

$PROJ_ROOT = "$($PSScriptRoot)\.."
Import-Module -Name "$($PSScriptRoot)\parseCmtJson.psm1"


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
	API_403 = -4;
	API_400 = -8;
	API_ERR = -16;
	BAD_HEADER = -32;
	BAD_BODY = -64;
	UNKNOWN_ERR = -1024;
}

class filesApiException : System.Exception
{
	[string]$msg;
	[string]$errCode;
	
	filesApiException([string]$msg, [string]$errCode) : base($msg)
	{
		$this.errCode = $errCode;
	}
}

function GetGoogleFilesManifest
{

	[CmdletBinding(SupportsShouldProcess)]
	[CmdletBinding()]
	param(
		[string]$configFile = "$($PROJ_ROOT)\cfg\llmConfig.json",
		[string]$apiKey = $null
	)
	
<##############################################################################
#                                                                             #
# CONFIG APPLICATION                                                          #
#                                                                             #
##############################################################################>

	#Apply options
	#Parse config
	if ($null -ne $configFile -and (Test-Path -ErrorAction SilentlyContinue $configFile))
	{
		try
		{
			$config = $configFile | ParseCommentedJSON;
			
			if ($null -eq $apiKey -or $apiKey.Length -lt 1)
			{
				try
				{
					if ($null -eq $apiKeyFile -or $apiKeyFile.Length -lt 1)
					{
						$apiKeyFile = "$($PROJ_ROOT)\$($config.apiKeyFile)";
					}
					
					if ($null -ne $apiKeyFile -and (Test-Path -ErrorAction SilentlyContinue $apiKeyFile))
					{
						$apiKeyData = "$($apiKeyFile)" | ParseCommentedJSON;
						$apiKey = $apiKeyData.basicKey;
					}
					else
					{
						Write-Verbose "No API key file to read";
					}
				}
				catch {} #silently fail, will get set or caught later
			}
		}
		catch {} #silently fail, will get set or caught later
	}
	
	
<##############################################################################
#                                                                             #
# PARAMETER VALIDATION                                                        #
#                                                                             #
##############################################################################>

	if ($null -eq $apiKey -or $apiKey.Length -lt 1)
	{
		Write-Verbose "A Gemini API key must be supplied. One was not found in the supplied config file (cfg/llmConfig.json if none specified) and one was not passed in";
		throw [filesApiException]::new("A Gemini API key must be supplied. One was not found in the supplied config file (cfg/llmConfig.json if none specified) and one was not passed in", [errCode]::INVALID_PARAM);
	}
	
	
<##############################################################################
#                                                                             #
# REQUEST STATUS                                                              #
#                                                                             #
##############################################################################>

	$filesUri = "https://generativelanguage.googleapis.com/v1beta/files";

	try
	{
		$files = [System.Collections.Generic.List[Object]]@();
		$manifestResponse = $null;
		$tokenForNextPage = $null;
		do
		{
			#Build header
			$curUri = $filesUri;
			if ($tokenForNextPage -ne $null -and $tokenForNextPage.Length -gt 0)
			{
				#Need to add next page token to uri
				$curUri = "$($filesUri)?pageToken=$($tokenForNextPage)";
			}
			Write-Verbose "Built Uri: $($curUri)";
			
			#Make request
			$manifestResponse = Invoke-RestMethod -Uri $curUri -Headers @{ "x-goog-api-key" = $apiKey } -Method Get;
			Write-Verbose "Got response for Google files manifest: $($manifestResponse | ConvertTo-Json -Depth 5)";
			
			#Add returned files to our list
			if ($null -ne $manifestResponse.files -and $null -ne $manifestResponse.files.Count -gt 0)
			{
				$files.AddRange($manifestResponse.files);
			}
			
			#Check if response specified that there was more data and prep for next iteration if so
			if ($null -ne $manifestResponse -and $null -ne $manifestResponse.nextPageToken -and $manifestResponse.nextPageToken.Length -gt 0)
			{
				$tokenForNextPage = $manifestResponse.nextPageToken;
				Write-Verbose "Next page specified: $($tokenForNextPage)";
			}
			else
			{
				#No next page
				$tokenForNextPage = $null;
				Write-Verbose "Reached end of pages";
			}
		} while ($null -ne $tokenForNextPage -and $tokenForNextPage.Length -gt 0);
		
		return $files;
	}
	catch
	{
		Write-Error "Failed to get Google files manifest. Got error: $($_)";
		throw [filesApiException]::new("Failed to get Google files manifest. Got error: $($_)", [errCode]::API_ERR);
	}

	#Should never get here
	return $null;
}

Export-ModuleMember -Function GetGoogleFilesManifest;