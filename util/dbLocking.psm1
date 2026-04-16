function getDbLock
{
	#Get lock to DB
	$mutex = [System.Threading.Mutex]::OpenExisting("Global\transcodeDbMutex");
	
	if (!($mutex.WaitOne(5000)))
	{
		throw [System.TimeoutException]::New("Mutex timed out");
	}
	
	Write-Debug "Lock";
	return $mutex
}

function releaseDbLock
{
	param($mutex);
	
	if ($null -eq $mutex) { throw [System.ArgumentNullException]::New("Null mutex given") };
	
	#Unlock
	$mutex.ReleaseMutex()
	
	Write-Debug "Unlock";
}

Export-ModuleMember -Function getDbLock;
Export-ModuleMember -Function releaseDbLock;