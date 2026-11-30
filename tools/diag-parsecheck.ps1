$b = [System.IO.File]::ReadAllBytes($target)
if ($b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF) { 'BOM: yes' } else { 'BOM: NO (problem)' }
$parser = [System.Management.Automation.Language.Parser]::Create()
$pst = $parser.ParseFile($target)
if ($pst.HasErrors) {
    foreach ($e in $pst.Errors) {
        Write-Host ("PARSE ERROR line $($e.Location.Position.Line): " + $e.ErrorRecord.Exception.Message) -ForegroundColor Red
    }
    exit 1
} else { 'parse OK' }
