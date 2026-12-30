param(
    [Parameter(Mandatory = $true)][string]$Ps5Ip,
    [string]$ElfPath = "$PSScriptRoot\..\ps5-payload\dist\ps5-trophy-viewer.elf",
    [int]$Port = 9021
)

$ErrorActionPreference = "Stop"
if (-not (Test-Path $ElfPath)) {
    throw "ELF not found at $ElfPath"
}

$bytes = [System.IO.File]::ReadAllBytes((Resolve-Path $ElfPath))
$client = New-Object System.Net.Sockets.TcpClient
$client.Connect($Ps5Ip, $Port)
try {
    $stream = $client.GetStream()
    $stream.Write($bytes, 0, $bytes.Length)
    $stream.Flush()
    Write-Host "Sent $($bytes.Length) bytes to ${Ps5Ip}:${Port}"
} finally {
    $client.Close()
}
