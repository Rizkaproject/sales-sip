# Menjalankan kucing desktop. Tidak perlu install apa pun: memakai PowerShell bawaan Windows.
$folder = Split-Path -Parent $MyInvocation.MyCommand.Path
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Path (Join-Path $folder 'kucing.cs') -ReferencedAssemblies System.Windows.Forms, System.Drawing
[KucingForm]::Mulai((Join-Path $folder 'frames'))
