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

function UploadToGoogleFiles
{

	[CmdletBinding(SupportsShouldProcess)]
	[CmdletBinding()]
	param(
		[Parameter(Mandatory=$true)][ValidateNotNullOrEmpty()][string]$fileToUpload,
		[string]$configFile = "$($PROJ_ROOT)\cfg\llmConfig.json",
		[string]$apiKeyFile,
		[string]$apiKey,
		[string]$reqHeaderFile = "$($PROJ_ROOT)\requests\filesApi\header.json",
		[string]$reqHeader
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
	
	#Parse header if needed
	if (($null -eq $reqHeader -or $reqHeader.Length -lt 1) -and $null -ne $reqHeaderFile -and (Test-Path -ErrorAction SilentlyContinue $reqHeaderFile))
	{
		#No header passed in, read it from file
		$reqHeader = Get-Content -Path $reqHeaderFile -Raw;
	}
	
	
<##############################################################################
#                                                                             #
# PARAMETER VALIDATION                                                        #
#                                                                             #
##############################################################################>

	#Validate file to upload
	if (!(Test-Path -Path $fileToUpload))
	{
		Write-Verbose "File to upload does not exist. Make sure that you are passing in the path to the file. Given: $($fileToUpload)";
		throw [filesApiException]::new("File to upload does not exist. Make sure that you are passing in the path to the file. Given: $($fileToUpload)", [errCode]::INVALID_PARAM);
	}

	#Validate API key existence
	if ($null -eq $apiKey -or $apiKey.Length -lt 1)
	{
		Write-Verbose "A Gemini API key must be supplied. One was not found in the supplied config file (cfg/llmConfig.json if none specified) and one was not passed in";
		throw [filesApiException]::new("A Gemini API key must be supplied. One was not found in the supplied config file (cfg/llmConfig.json if none specified) and one was not passed in", [errCode]::INVALID_PARAM);
	}
	
	#Validate header
	if ($null -eq $reqHeader -or $reqHeader.Length -lt 1)
	{
		Write-Verbose "A request header must be supplied. One was not found in the supplied request file ($($PROJ_ROOT)\requests\filesApi\header.json if none specified) and one was not passed in";
		throw [filesApiException]::new("A request header must be supplied. One was not found in the supplied request file ($($PROJ_ROOT)\requests\filesApi\header.json if none specified) and one was not passed in", [errCode]::INVALID_PARAM);
	}


<##############################################################################
#                                                                             #
# UPLOAD FILE                                                                 #
#                                                                             #
##############################################################################>

	Write-Verbose "Uploading $($fileToUpload)";

	$uploadUrl = "https://generativelanguage.googleapis.com/upload/v1beta/files";
	$geminiAPIKey = $apiKey;

	$shortName = [System.IO.Path]::GetFileNameWithoutExtension($fileToUpload);
	$fileName = [System.IO.Path]::GetFileName($fileToUpload);
	$fileSize = (Get-Item $fileToUpload).Length;
	$mimeType = "video/mp4";
	$boundary = [System.Guid]::NewGuid().ToString();
	
	Write-Verbose "Hash: $(Get-FileHash -Path $fileToUpload -Algorithm SHA256 | ConvertTo-Json -Depth 5)";

	#Inject vars into request payload
	$reqHeader = $ExecutionContext.InvokeCommand.ExpandString($reqHeader);

	#Try to send the upload file command
	$uploadHeader = $null;
	try
	{
		$resp = Invoke-RestMethod -Uri $uploadUrl -Method Post -Headers ($reqHeader | ConvertFrom-Json -AsHashtable) -Body @{'file' = @{'displayName' = "$($shortName)"}} -ResponseHeadersVariable 'uploadHeader';
		Write-Verbose "Upload header: $(ConvertTo-Json $resp -Depth 5)";
	}
	catch
	{
		#Error while initiating upload
		if ($_.Exception.Response.StatusCode -eq [System.Net.HttpStatusCode]::OK)
		{
			#Not actually an error
			Write-Verbose "Successfully received upload headers: $($uploadHeader)";
		}
		else
		{
			Write-Error "Failed initiate upload. Got error: $($_)";
			throw [filesApiException]::new("Failed to upload file $($fileName). Got error: $($_)", [errCode]::API_ERR);
		}
	}
	
	#Validate response header
	if ($null -eq $uploadHeader -or $uploadHeader['x-goog-upload-url'][0].Length -lt 1)
	{
		#Invalid response
		Write-Error "Failed to upload file. Got bad upload header from server";
		throw [filesApiException]::new("Failed to upload file. Got bad upload header from server", [errCode]::BAD_HEADER);
	}
	
	#Try to send the file
	$uploadFileResponse = $null;
	try
	{
		$uploadFileResponse = Invoke-RestMethod -Uri $uploadHeader['x-goog-upload-url'][0] -Method Post -Headers @{'Content-Length' = $numBytes; 'X-Goog-Upload-Offset' = 0; 'X-Goog-Upload-Command' = 'upload, finalize'} -InFile $fileToUpload -ContentType $mimeType;
		Write-Verbose "Metadata for uploaded file: $(ConvertTo-Json $uploadFileResponse -Depth 5)";
	}
	catch
	{
		Write-Error "Failed to upload file. Got error: $($_)"
		throw [filesApiException]::new("Failed to upload file. Got error: $($_)", [errCode]::API_ERR);
	}

	#Return identifiers so the file can be accessed later
	Write-Verbose "File $($fileName) uploaded successfully. Server file name: $($shortName), uri: $($uploadFileResponse.file.uri)";
	return $uploadFileResponse.file.name -replace 'files/';
}


Export-ModuleMember -Function UploadToGoogleFiles;