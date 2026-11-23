$deployScript = Join-Path (Split-Path $PSScriptRoot -Parent) 'Set-ApiDeployment.ps1'
$pwsh = (Get-Process -Id $PID).Path

Describe 'Windows desktop publication' {
    BeforeEach {
        $fixture = Join-Path $TestDrive ([guid]::NewGuid().ToString())
        $tools = Join-Path $fixture 'tools'
        $desktop = Join-Path $fixture 'desktop'
        $bin = Join-Path $fixture 'fake-bin'
        New-Item -ItemType Directory -Path $tools, $desktop, $bin | Out-Null
        Copy-Item -LiteralPath $deployScript -Destination (Join-Path $tools 'Set-ApiDeployment.ps1')
        $script = Join-Path $tools 'Set-ApiDeployment.ps1'
        Set-Content -LiteralPath (Join-Path $desktop 'TimeTracker.Desktop.csproj') -Value '<Project />'
        Set-Content -LiteralPath (Join-Path $bin 'dotnet.cmd') -Encoding Ascii -Value @'
@echo off
echo %* > "%TT_DOTNET_ARGS%"
exit /b %TT_DOTNET_EXIT%
'@
        $previousPath = $env:PATH
        $previousArgsFile = $env:TT_DOTNET_ARGS
        $previousExitCode = $env:TT_DOTNET_EXIT
        $env:PATH = "$bin;$previousPath"
        $env:TT_DOTNET_ARGS = Join-Path $fixture 'dotnet-args.txt'
        $env:TT_DOTNET_EXIT = '0'
    }

    AfterEach {
        $env:PATH = $previousPath
        $env:TT_DOTNET_ARGS = $previousArgsFile
        $env:TT_DOTNET_EXIT = $previousExitCode
    }

    It 'previews without invoking dotnet or reporting a successful publication' {
        $output = (& $pwsh -NoProfile -File $script -BuildDesktop -WhatIf 2>&1) -join "`n"
        $LASTEXITCODE | Should Be 0
        $output | Should Match 'Would run: dotnet publish'
        $output | Should Not Match 'Published Windows app:'
        Test-Path -LiteralPath $env:TT_DOTNET_ARGS | Should Be $false
    }

    It 'publishes the expected self-contained Windows build' {
        $publish = Join-Path $desktop 'bin' 'Release' 'net10.0-windows' 'win-x64' 'publish'
        New-Item -ItemType Directory -Path $publish -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $publish 'TimeTracker.Desktop.exe') -Value ''
        $output = (& $pwsh -NoProfile -File $script -BuildDesktop 2>&1) -join "`n"
        $LASTEXITCODE | Should Be 0
        $output | Should Match 'Published Windows app:'
        $publishArgs = Get-Content -LiteralPath $env:TT_DOTNET_ARGS -Raw
        $publishArgs | Should Match 'publish .*TimeTracker\.Desktop\.csproj.*-c Release -r win-x64 --self-contained true'
    }

    It 'reports a failed publish without claiming success' {
        $env:TT_DOTNET_EXIT = '17'
        $output = (& $pwsh -NoProfile -File $script -BuildDesktop 2>&1) -join "`n"
        $LASTEXITCODE | Should Be 1
        $output | Should Match 'dotnet publish failed \(exit 17\)'
        $output | Should Not Match 'Published Windows app:'
    }

    It 'reports a missing executable even when dotnet exits successfully' {
        $output = (& $pwsh -NoProfile -File $script -BuildDesktop 2>&1) -join "`n"
        $LASTEXITCODE | Should Be 1
        $output | Should Match 'executable was not found'
        $output | Should Not Match 'Published Windows app:'
    }

    It 'rejects conflicting actions before invoking dotnet' {
        $output = (& $pwsh -NoProfile -File $script -BuildDesktop -ApiUrl 'https://example.test/' 2>&1) -join "`n"
        $LASTEXITCODE | Should Be 1
        $output | Should Match 'Cannot combine -BuildDesktop'
        Test-Path -LiteralPath $env:TT_DOTNET_ARGS | Should Be $false
    }
}

Describe 'Windows installer' {
    BeforeEach {
        $fixture = Join-Path $TestDrive ([guid]::NewGuid().ToString())
        $tools = Join-Path $fixture 'tools'
        $desktop = Join-Path $fixture 'desktop'
        $bin = Join-Path $fixture 'fake-bin'
        $publish = Join-Path $desktop 'bin' 'Release' 'net10.0-windows' 'win-x64' 'publish'
        New-Item -ItemType Directory -Path $tools, (Join-Path $desktop 'installer'), $bin, $publish | Out-Null
        Copy-Item -LiteralPath $deployScript -Destination (Join-Path $tools 'Set-ApiDeployment.ps1')
        $script = Join-Path $tools 'Set-ApiDeployment.ps1'
        Set-Content -LiteralPath (Join-Path $desktop 'TimeTracker.Desktop.csproj') -Value '<Project />'
        Set-Content -LiteralPath (Join-Path $desktop 'installer' 'TimeTracker.iss') -Value '; fake'
        # Any signable PE works as the published app and the generated setup.
        Copy-Item -LiteralPath $pwsh -Destination (Join-Path $publish 'TimeTracker.Desktop.exe')
        $version = (Get-Item -LiteralPath $pwsh).VersionInfo
        $setup = Join-Path $desktop 'bin' 'Installer' ('TimeTrackerSetup-{0}.{1}.{2}.exe' -f $version.FileMajorPart, $version.FileMinorPart, $version.FileBuildPart)

        Set-Content -LiteralPath (Join-Path $bin 'dotnet.cmd') -Encoding Ascii -Value @'
@echo off
echo %* > "%TT_DOTNET_ARGS%"
exit /b 0
'@
        Set-Content -LiteralPath (Join-Path $bin 'iscc.cmd') -Encoding Ascii -Value @'
@echo off
echo %* > "%TT_ISCC_ARGS%"
"%TT_PWSH%" -NoProfile -File "%~dp0fake-iscc.ps1" %*
'@
        Set-Content -LiteralPath (Join-Path $bin 'fake-iscc.ps1') -Value @'
$out = ($args | Where-Object { $_ -like '/DOutputDir=*' }) -replace '^/DOutputDir=', ''
$ver = ($args | Where-Object { $_ -like '/DAppVersion=*' }) -replace '^/DAppVersion=', ''
Copy-Item -LiteralPath $env:TT_PWSH -Destination (Join-Path $out "TimeTrackerSetup-$ver.exe")
'@

        $rsa = [System.Security.Cryptography.RSA]::Create(2048)
        $request = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new(
            'CN=TimeTracker Pester', $rsa, 'SHA256', [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $oids = [System.Security.Cryptography.OidCollection]::new()
        [void] $oids.Add([System.Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.3'))
        $request.CertificateExtensions.Add([System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]::new($oids, $false))
        $testCert = $request.CreateSelfSigned((Get-Date).AddDays(-1), (Get-Date).AddDays(7))
        $pfx = Join-Path $fixture 'signing.pfx'
        [IO.File]::WriteAllBytes($pfx, $testCert.Export('Pfx', 'secret'))
        $rsa.Dispose()

        # Empty TimestampServer keeps the tests offline.
        $config = Join-Path $fixture 'signing.json'
        Set-Content -LiteralPath $config -Value '{ "TimestampServer": "" }'

        $saved = @{
            PATH = $env:PATH; TT_DOTNET_ARGS = $env:TT_DOTNET_ARGS; TT_ISCC_ARGS = $env:TT_ISCC_ARGS
            TT_PWSH = $env:TT_PWSH; TIMETRACKER_CERT_PASSWORD = $env:TIMETRACKER_CERT_PASSWORD
        }
        $env:PATH = "$bin;$($saved.PATH)"
        $env:TT_DOTNET_ARGS = Join-Path $fixture 'dotnet-args.txt'
        $env:TT_ISCC_ARGS = Join-Path $fixture 'iscc-args.txt'
        $env:TT_PWSH = $pwsh
        $env:TIMETRACKER_CERT_PASSWORD = 'secret'
    }

    AfterEach {
        foreach ($name in $saved.Keys) {
            [Environment]::SetEnvironmentVariable($name, $saved[$name])
        }
        $testCert.Dispose()
    }

    It 'signs the app and the installer and remembers the certificate' {
        $output = (& $pwsh -NoProfile -File $script -BuildInstaller -CertificatePath $pfx -SigningConfigFile $config 2>&1) -join "`n"
        $LASTEXITCODE | Should Be 0
        $output | Should Match 'Installer created:'
        (Get-Content -LiteralPath $config -Raw | ConvertFrom-Json).CertificatePath | Should Be $pfx
        (Get-AuthenticodeSignature -LiteralPath (Join-Path $publish 'TimeTracker.Desktop.exe')).SignerCertificate.Thumbprint | Should Be $testCert.Thumbprint
        (Get-AuthenticodeSignature -LiteralPath $setup).SignerCertificate.Thumbprint | Should Be $testCert.Thumbprint
        Get-Content -LiteralPath $env:TT_ISCC_ARGS -Raw | Should Match 'TimeTracker\.iss'
    }

    It 'reuses the saved certificate when no path is given' {
        Set-Content -LiteralPath $config -Value (@{ CertificatePath = $pfx; TimestampServer = '' } | ConvertTo-Json)
        $output = (& $pwsh -NoProfile -File $script -BuildInstaller -SigningConfigFile $config 2>&1) -join "`n"
        $LASTEXITCODE | Should Be 0
        $output | Should Match ([regex]::Escape("Certificate: $pfx"))
        (Get-AuthenticodeSignature -LiteralPath $setup).SignerCertificate.Thumbprint | Should Be $testCert.Thumbprint
    }

    It 'stops before publishing when the password is wrong and keeps the config' {
        $env:TIMETRACKER_CERT_PASSWORD = 'wrong'
        $output = (& $pwsh -NoProfile -File $script -BuildInstaller -CertificatePath $pfx -SigningConfigFile $config 2>&1) -join "`n"
        $LASTEXITCODE | Should Be 1
        $output | Should Match 'Could not open the certificate'
        Test-Path -LiteralPath $env:TT_DOTNET_ARGS | Should Be $false
        (Get-Content -LiteralPath $config -Raw | ConvertFrom-Json).PSObject.Properties['CertificatePath'] | Should Be $null
    }

    It 'previews without publishing, signing or saving the certificate' {
        $output = (& $pwsh -NoProfile -File $script -BuildInstaller -CertificatePath $pfx -SigningConfigFile $config -WhatIf 2>&1) -join "`n"
        $LASTEXITCODE | Should Be 0
        $output | Should Match 'Would sign TimeTracker\.Desktop'
        $output | Should Not Match 'Installer created:'
        Test-Path -LiteralPath $env:TT_DOTNET_ARGS | Should Be $false
        Test-Path -LiteralPath $env:TT_ISCC_ARGS | Should Be $false
        (Get-Content -LiteralPath $config -Raw | ConvertFrom-Json).PSObject.Properties['CertificatePath'] | Should Be $null
    }

    It 'rejects combining it with another single-shot action' {
        $output = (& $pwsh -NoProfile -File $script -BuildInstaller -BuildDesktop -SigningConfigFile $config 2>&1) -join "`n"
        $LASTEXITCODE | Should Be 1
        $output | Should Match 'Cannot combine -BuildInstaller'
    }
}
