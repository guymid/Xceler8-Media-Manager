# Entry point for Xceler8 Media Manager's Windows helper. Compiles helper.cs and faces.cs in memory and runs one job.
# Usage: helper.ps1 <job-file>   (the job file is UTF-8; its first line is the job name)
param([Parameter(Mandatory = $true)][string]$JobFile)
$ErrorActionPreference = 'Stop'
try {
    $source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'helper.cs')) + [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'faces.cs'))
    Add-Type -TypeDefinition $source -Language CSharp -ReferencedAssemblies System.Drawing
    [Xceler8MediaManager.Helper]::Run($JobFile)
} catch {
    [Console]::Out.WriteLine("FATAL`t" + ($_.Exception.Message -replace '\s+', ' '))
    exit 1
}
