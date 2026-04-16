Import-module doGeminiCall.psm1

$bodyJson = Get-Content -Path "dbgBody.json"
$body = $bodyJson | ConvertFrom-Json

DoGeminiCall -reqBody $body