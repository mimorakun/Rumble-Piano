$ErrorActionPreference = 'Stop'
$framework = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
$metadata = Join-Path $env:WINDIR 'System32\WinMetadata'
$sources = @('RumblePiano.cs','Midi.cs','MidiTests.cs','AudioSignal.cs','AudioTests.cs','PulseTiming.cs','MidiPlayback.cs','MidiMotorRouting.cs') | ForEach-Object { Join-Path $PSScriptRoot $_ }
$references = @('System.Windows.Forms.dll','System.Drawing.dll')
$references += @('Windows.Gaming.winmd','Windows.Foundation.winmd','Windows.Media.winmd','Windows.Storage.winmd') | ForEach-Object { Join-Path $metadata $_ }
$references += @('System.Runtime.WindowsRuntime.dll','System.Runtime.dll','System.Threading.Tasks.dll') | ForEach-Object { Join-Path $framework $_ }
$arguments = @('/nologo','/target:winexe',('/out:' + (Join-Path $PSScriptRoot 'RumblePiano4.3.exe')))
$arguments += $references | ForEach-Object { '/reference:' + $_ }
& (Join-Path $framework 'csc.exe') @arguments @sources
if ($LASTEXITCODE -ne 0) { throw 'Build failed.' }
