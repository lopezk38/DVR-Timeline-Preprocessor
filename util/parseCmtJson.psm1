function ParseCommentedJSON
{
	param(
		[Parameter(ValueFromPipeline=$true, ValueFromPipelineByPropertyName=$true)][string]$fileName,
		[bool]$asHashtable = $true
	)

	#Make sure we got a valid path
	if ($null -eq $fileName -or !(Test-Path $fileName))
	{
		throw "Requested JSON file $($fileName) does not exist";
	}

	#Read file, then strip out comments, then strip out all whitespace. Finally, convert from json string to an object
	$rawFileContent = (Get-Content -Raw -Path $fileName);
	$fileContentNoCmts  = $rawFileContent -replace '#.*\n';
	#$jsonString = $fileContentNoCmts# -replace '\s';
	Write-Debug "Stripped JSON string: $($fileContentNoCmts)" #(Get-Content -Raw -Path $fileName) -replace '#.*\n' -replace '\s';
	#$json = (Get-Content -Raw -Path $fileName) -replace '#.*\n' -replace '\s' | ConvertFrom-Json;
	$json = $null;
	if ($AsHashtable)
	{
		$json = $fileContentNoCmts | ConvertFrom-Json -AsHashtable;
	}
	else
	{
		$json = $fileContentNoCmts | ConvertFrom-Json;
	}

	Write-Verbose "Read JSON: $($json)";
	return $json;
}

Export-ModuleMember -Function ParseCommentedJSON;