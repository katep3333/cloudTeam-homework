# Lists the 4-vCPU VM sizes that are BOTH offered in the region AND covered by a family quota >= 4.
# (Quota alone is not enough: Azure reports quota even for families the region doesn't offer.)
#   powershell -ExecutionPolicy Bypass -File .\jenkins\check-vm-sizes.ps1 -Region swedencentral
param([string] $Region = "swedencentral", [int] $VCpus = 4)

$usage = az vm list-usage -l $Region -o json | ConvertFrom-Json
# NOTE: az returns limit as text ("10") -> cast to [int], or PowerShell compares strings
$families = $usage | Where-Object { [int]$_.limit -ge $VCpus -and $_.name.value -like '*Family' } |
            ForEach-Object { $_.name.value }
$spot = ($usage | Where-Object { $_.name.value -eq 'lowPriorityCores' }).limit
Write-Host "Spot (low-priority) vCPU quota in ${Region}: $spot"

$skus = az vm list-skus -l $Region --resource-type virtualMachines -o json | ConvertFrom-Json
$match = $skus | Where-Object {
  $families -contains $_.family -and
  [int](($_.capabilities | Where-Object name -eq 'vCPUs').value) -eq $VCpus -and
  $_.restrictions.Count -eq 0
}
if ($match) {
  $match | Select-Object name, family | Sort-Object name | Format-Table | Out-String | Write-Host
} else {
  Write-Host "No usable $VCpus-vCPU size in $Region." -ForegroundColor Yellow
}
