<##############################################################################
#                                                                             #
# UploadToGoogleFiles - Kenneth Lopez (lopezk38) 2025                         #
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

function CheckGoogleFileStatus
{

	[CmdletBinding(SupportsShouldProcess)]
	[CmdletBinding()]
	param(
		[Parameter(Mandatory=$true)][ValidateNotNullOrEmpty()][string]$fileId,
		[string]$configFile = "$($PROJ_ROOT)\cfg\llmConfig.json",
		[string]$apiKey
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

	#Validate file to upload
	if ($fileId.Length -lt 1)
	{
		Write-Verbose "File ID must not be empty. Given: $($fileToUpload)";
		throw [filesApiException]::new("File ID must not be empty. Given: $($fileToUpload)", [errCode]::INVALID_PARAM);
	}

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

	$fileStatusUrl = "https://generativelanguage.googleapis.com/v1beta/files/$($fileId)";

	try
	{
		$statusResponse = Invoke-RestMethod -Uri $fileStatusUrl -Headers @{ "x-goog-api-key" = "$($apiKey)" } -Method Get;
		Write-Verbose "Got response for file $($fileId): $($statusResponse | ConvertTo-Json -Depth 5)";
		
		if ($null -eq $statusResponse.state -or $statusResponse.state.Length -lt 1)
		{
			Write-Error "Got invalid status response for file $($fileId)";
			throw [filesApiException]::new("Got invalid status response for file $($fileId)", [errCode]::API_ERR);
		}
		
		return $statusResponse;
	}
	catch
	{
		Write-Error "Failed to get file status for file $($fileId). Got error: $($_)";
		throw [filesApiException]::new("Failed to get file status for file $($fileId). Got error: $($_)", [errCode]::API_ERR);
	}

	#Should never get here
	return $null;
}

Export-ModuleMember -Function CheckGoogleFileStatus;