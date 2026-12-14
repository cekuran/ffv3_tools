#requires -Version 7
<#
.SYNOPSIS
    Manages Google Apps Script deployments for the backend project.

.DESCRIPTION
    Eleven actions are available and chosen interactively from a keyboard
    picker (Up/Down to move, Enter to select, Esc to cancel). After every
    action except Exit, the script pauses and shows the menu again so you
    can chain multiple actions in a single run:

      1. Update API_URL in frontend/index.html: shows a sub-picker with two
         targets and rewrites `const API_URL = '<URL>';` inside
         frontend/index.html, preserving the rest of the file:

             a. Local proxy: writes `http://127.0.0.1:8787` (the dev URL
                of the Cloudflare Worker in proxy/, started with
                `npm run dev`).
             b. Cloudflare Worker: reuses the URL stored in the
                [cloudflare] section of release_info.txt when present,
                otherwise prompts for it and saves it for next time.

         After picking, the script writes the chosen URL to the
         [cloudflare] section of release_info.txt so the next run does
         not prompt again.

         The same sub-picker lists named URLs saved in the [api-urls]
         section of release_info.txt (marking the current one) and lets
         you add or remove entries, so the frontend can be switched
         between several backends.

      2. Deploy a new Apps Script version: runs `clasp push` followed by
         `clasp deploy -d <description>`, then shows the resulting
         deployment (id and description) and writes it to release_info.txt.

      3. Undeploy Apps Script deployments: offers three modes, all behind
         a typed confirmation:

             a. Old: removes every versioned deployment that is not in
                use (default clean-up after a deploy).
             b. Pick: multi-select picker (Space to toggle, A for all).
             c. All: removes every versioned deployment, including the
                ones in use (breaks production until the next deploy).

         "In use" means referenced by the Cloudflare Worker TARGET in
         proxy/wrangler.toml, the TARGET in proxy_oppo/, the
         [google-app-script] section of release_info.txt, or API_URL in
         index.html. The @HEAD deployment
         is read-only and always skipped. Each id is removed with its own
         `clasp undeploy <id>` call (retried on quota/network errors), the
         list is re-read to verify, and a per-deployment summary is
         printed. release_info.txt is only touched when the deployment it
         records is removed.

      4. Deploy the Cloudflare Worker (proxy/): runs `npm install` (when
         needed) and `npx wrangler deploy` inside proxy/. Parses the
         Worker URL from the wrangler output and saves it to the
         [cloudflare] section of release_info.txt. Optionally updates
         API_URL in index.html to the new Worker URL after confirmation.

      5. Deploy the frontend over Netlify: runs `netlify deploy --dir
         <frontend> --no-build --prod` from the repo root, then writes
         the Production URL and Unique deploy URL to release_info.txt.

      6. Seed release_info.txt from current deployments: queries each
         service for its latest deploy and writes the corresponding
         section (one query per section: clasp, wrangler, netlify). Any
         section that cannot be queried is left as-is.

      7. Start a local HTTP server in the frontend folder: picks a free
         port (8000-8099) and launches `python -m http.server` (or
         `npx http-server` as a fallback) in a new window so index.html
         can be previewed in a browser.

      8. Start the local Cloudflare Worker dev server (proxy/): installs
         deps if needed, reads the current TARGET from wrangler.toml,
         then launches `npx wrangler dev` in a new terminal window.
         After starting, optionally rewrites API_URL in index.html to
         http://127.0.0.1:8787 so the frontend talks to the local proxy.

      9. Update proxy/ and proxy_oppo/ with an Apps Script deployment
         URL: rewrites TARGET in proxy/wrangler.toml and DEFAULT_TARGET in
         proxy/src/index.js and proxy_oppo/src/index.js, and TARGET in
         proxy_oppo/.proxy-oppo.env. Does not deploy.
         Also offered right after action 2 (or forced with -UpdateProxies).

     10. Build and publish the Windows desktop application: runs
         `dotnet publish` for win-x64 with the .NET runtime included.
         This creates a publish folder, not an installer.

     11. Build, sign and package the Windows installer: publishes the
         desktop app, signs TimeTracker.Desktop.exe/.dll with a PFX
         certificate, compiles desktop/installer/TimeTracker.iss with
         Inno Setup 6 and signs the resulting
         desktop/bin/Installer/TimeTrackerSetup-<version>.exe.
         The PFX path is saved in desktop/signing.local.json; when none is
         saved (or the saved file no longer exists) a file dialog asks for
         it. From the menu you can also switch to another certificate.
         The PFX password is asked every time (or read from the
         TIMETRACKER_CERT_PASSWORD environment variable) and never saved.

     12. Exit the script.

    When -Description, -UndeployId, -UndeployOld, -UndeployAll, -DeploymentId,
    -ApiUrl, -BuildDesktop or -BuildInstaller is supplied, the matching action
    runs without the picker (undeploy actions also skip the confirmation).

.PARAMETER BackendPath
    Path to the clasp project folder (must contain .clasp.json).
    Defaults to "../backend" relative to this script.

.PARAMETER FrontendFile
    Path to the HTML file holding the API_URL constant.
    Defaults to "../frontend/index.html" relative to this script.

.PARAMETER ReleaseInfoFile
    Path to the general release-info file. Defaults to "release_info.txt"
    in the containing folder of this script (i.e. the parent of the tools/
    folder). Holds three sections that are updated independently:

        [google-app-script]  DeploymentId / Version / Description / Url
        [cloudflare]         WorkerUrl
        [netlify]            ProductionUrl / UniqueUrl
        [api-urls]           <Name> : <URL> (named API_URL targets)

    Each action writes only its own section; the others are preserved.

.PARAMETER ProxyPath
    Path to the proxy folder (must contain package.json and wrangler.toml).
    Defaults to "../proxy" relative to this script.

.PARAMETER ProxyOppoPath
    Path to the Node-hosted proxy folder (must contain src/index.js).
    Defaults to "../proxy_oppo" relative to this script.

.PARAMETER UpdateProxies
    With -Description: after the deploy, update proxy/ and proxy_oppo/ to
    the new deployment URL without prompting.

.PARAMETER DeploymentId
    Apps Script deployment id to use as the new API_URL in single-shot
    mode. When supplied, the script skips the menu and rewrites
    frontend/index.html to "https://script.google.com/macros/s/<ID>/exec".
    Cannot be combined with -ApiUrl.

.PARAMETER ApiUrl
    Direct API_URL to write into frontend/index.html in single-shot mode.
    When supplied, the script skips the menu and rewrites the file. Useful
    for scripted deploys (CI, etc.). Cannot be combined with -DeploymentId.

.PARAMETER Description
    Description for the new Apps Script deployment created by the deploy
    action. When provided the script skips the main menu and runs the
    deploy action directly.

.PARAMETER UndeployId
    One or more deployment IDs to undeploy. Skips the main menu and the
    typed confirmation. Deployments in use are skipped unless -Force.
    Exits with code 1 if any of them could not be removed.

.PARAMETER UndeployOld
    Undeploys every versioned deployment that is not in use (Worker
    TARGET, release_info.txt, API_URL). Skips the menu and confirmation.

.PARAMETER UndeployAll
    Undeploys every versioned deployment, including the ones in use.
    Skips the menu and confirmation. Only one of -UndeployId,
    -UndeployOld and -UndeployAll can be used.

.PARAMETER Force
    With -UndeployId, also removes deployments that are in use.

.PARAMETER BuildDesktop
    Publish the Windows desktop app for win-x64 without the menu. Cannot be
    combined with another single-shot action. Requires the .NET 10 SDK.

.PARAMETER BuildInstaller
    Publish, sign and package the Windows installer without the menu.
    Cannot be combined with another single-shot action. Requires the
    .NET 10 SDK and Inno Setup 6 (winget install JRSoftware.InnoSetup).

.PARAMETER CertificatePath
    Path to the PFX/P12 code-signing certificate used by -BuildInstaller
    (or the installer menu action). It is saved to -SigningConfigFile and
    reused on later runs, so it only needs to be passed once.

.PARAMETER SigningConfigFile
    Local JSON file storing the certificate path ("CertificatePath") and
    the RFC 3161 timestamp server ("TimestampServer"; set it to "" to sign
    without a timestamp). Defaults to "../desktop/signing.local.json",
    which is git-ignored.

.PARAMETER WhatIf
    If set, performs a dry-run. For the update action it lists
    deployments, lets you pick, and prints the resulting URL but never
    modifies any file. For the deploy action it prints the clasp
    commands that would run without running them. For the undeploy action
    it lists deployments, lets you pick, and prints the clasp undeploy
    command that would run without running it. For the Netlify action
    it prints the netlify command that would run without running it. For
    -BuildDesktop it prints the dotnet publish command without running it.
    For -BuildInstaller it prints the publish, signing and Inno Setup steps
    without running them, asking for the password or saving the config.

.EXAMPLE
    pwsh ./tools/Set-ApiDeployment.ps1
.EXAMPLE
    pwsh ./tools/Set-ApiDeployment.ps1 -WhatIf
.EXAMPLE
    pwsh ./tools/Set-ApiDeployment.ps1 -Description 'Add CSV export'
.EXAMPLE
    pwsh ./tools/Set-ApiDeployment.ps1 -UndeployId 'AKfycbx...','AKfycby...'
.EXAMPLE
    pwsh ./tools/Set-ApiDeployment.ps1 -UndeployOld
.EXAMPLE
    pwsh ./tools/Set-ApiDeployment.ps1 -UndeployAll
.EXAMPLE
    pwsh ./tools/Set-ApiDeployment.ps1 -DeploymentId 'AKfycbx...'
.EXAMPLE
    pwsh ./tools/Set-ApiDeployment.ps1 -ApiUrl 'https://tasktime-cors-proxy.algo.workers.dev'
.EXAMPLE
    pwsh ./tools/Set-ApiDeployment.ps1 -BuildDesktop
.EXAMPLE
    pwsh ./tools/Set-ApiDeployment.ps1 -BuildInstaller -CertificatePath "$HOME\TimeTrackerLocal.pfx"
.EXAMPLE
    pwsh ./tools/Set-ApiDeployment.ps1 -BuildInstaller
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string] $BackendPath = (Join-Path $PSScriptRoot '..' 'backend'),
    [string] $FrontendFile = (Join-Path $PSScriptRoot '..' 'frontend' 'index.html'),
    [string] $ReleaseInfoFile = (Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'release_info.txt'),
    [string] $ProxyPath = (Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'proxy'),
    [string] $ProxyOppoPath = (Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'proxy_oppo'),
    [ValidateNotNullOrEmpty()]
    [string] $Description,
    [switch] $UpdateProxies,
    [ValidateNotNullOrEmpty()]
    [string[]] $UndeployId,
    [ValidateNotNullOrEmpty()]
    [string] $DeploymentId,
    [ValidateNotNullOrEmpty()]
    [string] $ApiUrl,
    [switch] $UndeployAll,
    [switch] $UndeployOld,
    [switch] $Force,
    [switch] $BuildDesktop,
    [switch] $BuildInstaller,
    [ValidateNotNullOrEmpty()]
    [string] $CertificatePath,
    [string] $SigningConfigFile = (Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'desktop' 'signing.local.json')
)

$ErrorActionPreference = 'Stop'

function Get-Deployments {
    [CmdletBinding()]
    param([string] $Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Backend path not found: $Path"
    }
    if (-not (Get-Command clasp -ErrorAction SilentlyContinue)) {
        throw "clasp CLI is not installed or not on PATH. Install with: npm i -g @google/clasp"
    }

    try {
        $jsonItems = @(Get-DeploymentsJson -Path $Path)
        if ($jsonItems.Count -gt 0) {
            return @(
                $jsonItems | ForEach-Object {
                    [pscustomobject]@{
                        Id          = [string] $_.DeploymentId
                        Version     = if ($null -eq $_.VersionNumber) { '' } else { [string] $_.VersionNumber }
                        Description = if ($null -eq $_.Description) { '' } else { [string] $_.Description }
                        Url         = "https://script.google.com/macros/s/$([string] $_.DeploymentId)/exec"
                    }
                }
            )
        }
    }
    catch {
        Write-Verbose ("JSON listing failed: {0}" -f $_.Exception.Message)
    }

    Push-Location -LiteralPath $Path
    try {
        $raw = & clasp deployments 2>&1
        $exit = $LASTEXITCODE
    }
    finally {
        Pop-Location
    }
    if ($exit -ne 0) {
        throw "clasp deployments failed (exit $exit):`n$raw"
    }

    $lines = @($raw | Where-Object { $_ -is [string] })
    $items = New-Object System.Collections.Generic.List[object]
    foreach ($line in $lines) {
        $cleanLine = [regex]::Replace([string]$line, '\x1B\[[0-9;]*[A-Za-z]', '')
        # Header line: "Found N deployments." -> skip
        if ($cleanLine -match '^Found\s+\d+\s+deployment') { continue }
        if ([string]::IsNullOrWhiteSpace($cleanLine)) { continue }
        # Body lines look like: "- <DEPLOYMENT_ID> @<VERSION>[ - <DESCRIPTION>]"
        # Description is optional; @HEAD lines have no description. ID is the first token after "- ".
        if ($cleanLine -notmatch '^-\s+(?<id>\S+)\s+@(?<ver>\S+)(?:\s+-\s*(?<desc>.*))?\s*$') {
            Write-Warning "Skipping unrecognized line: $cleanLine"
            continue
        }
        $items.Add([pscustomobject]@{
            Id          = $matches['id']
            Version     = $matches['ver']
            Description = if ($matches['desc']) { $matches['desc'].Trim() } else { '' }
            Url         = "https://script.google.com/macros/s/$($matches['id'])/exec"
        })
    }
    return @($items)
}

function Get-SortedDeployments {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Path)

    $items = @(Get-DeploymentsJson -Path $Path | ForEach-Object {
        [pscustomobject]@{
            Id          = [string] $_.DeploymentId
            Version     = if ($null -eq $_.VersionNumber) { '' } else { [string] $_.VersionNumber }
            Description = if ($null -eq $_.Description) { '' } else { [string] $_.Description }
            Url         = "https://script.google.com/macros/s/$([string] $_.DeploymentId)/exec"
        }
    })
    if ($items.Count -eq 0) {
        $items = Get-Deployments -Path $Path
    }
    if (-not $items -or $items.Count -eq 0) {
        return @()
    }

    # Sort newest first. Use a compatibility path that avoids per-key
    # hashtable sort metadata, which can throw "Argument types do not match"
    # in some host/runtime combinations.
    return @(
        $items |
        ForEach-Object {
            $verText = [string] $_.Version
            $verNum = if ($verText -match '^\d+$') { [int] $verText } else { -1 }
            [pscustomobject]@{
                SortVersion = $verNum
                SortId      = [string] $_.Id
                Item        = $_
            }
        } |
        Sort-Object -Property SortVersion, SortId -Descending |
        ForEach-Object { $_.Item }
    )
}

function Get-DeploymentsJson {
    [CmdletBinding()]
    param([string] $Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Backend path not found: $Path"
    }
    if (-not (Get-Command clasp -ErrorAction SilentlyContinue)) {
        throw "clasp CLI is not installed or not on PATH. Install with: npm i -g @google/clasp"
    }

    Push-Location -LiteralPath $Path
    try {
        $raw = & clasp list-deployments --json 2>&1
        $exit = $LASTEXITCODE
    }
    finally {
        Pop-Location
    }
    if ($exit -ne 0) {
        throw "clasp list-deployments failed (exit $exit):`n$raw"
    }

    # clasp may emit the JSON as a single string or across multiple lines
    # (when stderr is merged via 2>&1). Stitch it back together.
    $jsonText = ($raw | Where-Object { $_ -is [string] }) -join "`n"
    if ([string]::IsNullOrWhiteSpace($jsonText)) {
        return @()
    }

    $parsed = $jsonText | ConvertFrom-Json -ErrorAction Stop
    if ($null -eq $parsed) {
        return @()
    }

    # JSON shape may be a flat array OR an object with a "deployments" array;
    # clasp has shipped both across releases.
    if ($parsed -is [pscustomobject] -and $parsed.PSObject.Properties['deployments']) {
        $list = @($parsed.deployments)
    } else {
        $list = @($parsed)
    }
    if ($list.Count -eq 0) {
        return @()
    }

    $items = foreach ($entry in $list) {
        if ($null -eq $entry) { continue }

        # Property names have varied across clasp releases. Probe each
        # candidate and take the first one that actually exists.
        $id = $entry.deploymentId
        if ($null -eq $id) { $id = $entry.id }
        if ($null -eq $id) { $id = $entry.deployment_id }
        if ([string]::IsNullOrWhiteSpace($id)) { continue }

        $desc = $entry.description
        if ($null -eq $desc) { $desc = $entry.desc }
        if ($null -eq $desc) { $desc = '' }

        $ver = $entry.versionNumber
        if ($null -eq $ver) { $ver = $entry.version_number }
        if ($null -eq $ver) { $ver = $entry.version }

        [pscustomobject]@{
            DeploymentId  = [string] $id
            Description   = [string] $desc
            VersionNumber = $ver   # $null for @HEAD entries
            Url           = "https://script.google.com/macros/s/$id/exec"
        }
    }
    return @($items)
}

function Get-LatestDeployment {
    [CmdletBinding()]
    param([string] $Path)

    # Always normalize to a single shape so the caller can rely on
    # DeploymentId / VersionNumber / Description regardless of which
    # clasp command produced the data.
    $normalized = New-Object System.Collections.Generic.List[object]

    # Preferred path: `clasp list-deployments --json` (clasp 3.x).
    # If it works we get structured {deploymentId, versionNumber, description}.
    try {
        $jsonItems = @(Get-DeploymentsJson -Path $Path)
        foreach ($item in $jsonItems) {
            $ver = $item.VersionNumber
            $normalized.Add([pscustomobject]@{
                DeploymentId  = [string] $item.DeploymentId
                VersionNumber = if ($null -eq $ver) { $null } else { [int]$ver }
                Description   = if ($null -eq $item.Description) { '' } else { [string]$item.Description }
            })
        }
    }
    catch {
        Write-Verbose ("JSON listing failed: {0}" -f $_.Exception.Message)
    }

    # Fallback: text-mode `clasp deployments` (works on clasp 2.x and any
    # environment where --json is not supported or returns nothing useful).
    if ($normalized.Count -eq 0) {
        try {
            $textItems = @(Get-Deployments -Path $Path)
            foreach ($item in $textItems) {
                $verStr = [string] $item.Version
                $ver = if ($verStr -match '^\d+$') { [int]$verStr } else { $null }
                $normalized.Add([pscustomobject]@{
                    DeploymentId  = [string] $item.Id
                    VersionNumber = $ver
                    Description   = if ($null -eq $item.Description) { '' } else { [string]$item.Description }
                })
            }
        }
        catch {
            Write-Verbose ("Text listing failed: {0}" -f $_.Exception.Message)
        }
    }

    if ($normalized.Count -eq 0) {
        return $null
    }

    # @HEAD has VersionNumber == $null. Prefer the highest real version,
    # but if only @HEAD exists show it so the user sees something useful.
    $numbered = @($normalized | Where-Object { $null -ne $_.VersionNumber })
    if ($numbered.Count -gt 0) {
        return @($numbered | Sort-Object -Property VersionNumber -Descending)[0]
    }
    return $normalized[0]
}

function Show-Picker {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $Items,
        [string] $Title = 'Select a deployment'
    )

    if ($Items.Count -eq 0) {
        Write-Host "No deployments found." -ForegroundColor Red
        return $null
    }

    $sel = 0

    function Render {
        param($Items, [int] $Sel, [string] $Title)
        # Full-screen redraw is more robust across VS Code terminals than
        # cursor repositioning with SetCursorPosition.
        Clear-Host
        Write-Host ("{0}" -f $Title) -ForegroundColor Cyan
        Write-Host ("Use Up/Down to move, Enter to select, Esc to cancel, Home/End to jump.")
        Write-Host ''
        for ($i = 0; $i -lt $Items.Count; $i++) {
            $prefix = if ($i -eq $Sel) { '> ' } else { '  ' }
            $id = $Items[$i].Id
            $ver = $Items[$i].Version
            $desc = $Items[$i].Description
            $row = "$prefix$ver  $id  $desc"
            if ($i -eq $Sel) {
                Write-Host $row -ForegroundColor Black -BackgroundColor Cyan
            } else {
                Write-Host $row
            }
        }
        # Reset colors so the next plain Write-Host doesn't inherit highlight background.
        [Console]::ResetColor()
    }

    Render -Items $Items -Sel $sel -Title $Title
    try {
        while ($true) {
            $key = [Console]::ReadKey($true)
            switch ($key.Key) {
                'UpArrow'    { $sel = ($sel - 1 + $Items.Count) % $Items.Count }
                'DownArrow'  { $sel = ($sel + 1) % $Items.Count }
                'Home'       { $sel = 0 }
                'End'        { $sel = $Items.Count - 1 }
                'Enter'      { return $Items[$sel] }
                'Escape'     { return $null }
                default      { continue }
            }
            Render -Items $Items -Sel $sel -Title $Title
        }
    }
    finally {
        # Wipe the whole screen so no picker artifacts survive into the shell.
        [Console]::ResetColor()
        Clear-Host
    }
}

function Show-MainMenu {
    # Top-level action picker. Returns the chosen action key
    # Returns the selected action key, or $null if the user cancels.
    $options = @(
        [pscustomobject]@{ Key = 'Update';    Label = 'Update API_URL in index.html' }
        [pscustomobject]@{ Key = 'Deploy';    Label = 'Deploy a new Apps Script version' }
        [pscustomobject]@{ Key = 'Undeploy';  Label = 'Undeploy Apps Script deployments' }
        [pscustomobject]@{ Key = 'Proxy';     Label = 'Deploy the Cloudflare Worker (proxy/)' }
        [pscustomobject]@{ Key = 'Netlify';   Label = 'Deploy the frontend over Netlify' }
        [pscustomobject]@{ Key = 'Seed';      Label = 'Seed release_info.txt from current deployments' }
        [pscustomobject]@{ Key = 'Localhost'; Label = 'Start a local HTTP server in the frontend folder' }
        [pscustomobject]@{ Key = 'ProxyDev';  Label = 'Start local Cloudflare Worker dev server (wrangler dev)' }
        [pscustomobject]@{ Key = 'SyncProxies'; Label = 'Update proxy/ and proxy_oppo/ with an Apps Script deployment URL' }
        [pscustomobject]@{ Key = 'Desktop';   Label = 'Build and publish the Windows desktop app (win-x64)' }
        [pscustomobject]@{ Key = 'Installer'; Label = 'Build, sign and package the Windows installer' }
        [pscustomobject]@{ Key = 'Exit';      Label = 'Exit the script' }
    )
    $choice = Show-ListPicker -Options $options -Title 'Choose an action:'
    if ($choice) { $choice.Key } else { $null }
}

function Show-ListPicker {
    # Arrow-key picker over a labeled list. Used by Show-MainMenu and any
    # action case that needs a sub-menu. Returns the chosen option object
    # or $null if the user cancels.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $Options,
        [string] $Title = 'Select an option'
    )

    $sel = 0

    function Render {
        param($Options, [int] $Sel, [string] $Title)
        Clear-Host
        Write-Host ("{0}" -f $Title) -ForegroundColor Cyan
        Write-Host 'Use Up/Down to move, Enter to select, Esc to cancel.'
        Write-Host ''
        for ($i = 0; $i -lt $Options.Count; $i++) {
            $prefix = if ($i -eq $Sel) { '> ' } else { '  ' }
            $row = "$prefix$($Options[$i].Label)"
            if ($i -eq $Sel) {
                Write-Host $row -ForegroundColor Black -BackgroundColor Cyan
            } else {
                Write-Host $row
            }
        }
        [Console]::ResetColor()
    }

    Render -Options $Options -Sel $sel -Title $Title
    try {
        while ($true) {
            $key = [Console]::ReadKey($true)
            switch ($key.Key) {
                'UpArrow'   { $sel = ($sel - 1 + $Options.Count) % $Options.Count }
                'DownArrow' { $sel = ($sel + 1) % $Options.Count }
                'Enter'     { return $Options[$sel] }
                'Escape'    { return $null }
                default     { continue }
            }
            Render -Options $Options -Sel $sel -Title $Title
        }
    }
    finally {
        [Console]::ResetColor()
        Clear-Host
    }
}

function Start-LocalProxy {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)] [string] $ProxyPath,
        [Parameter(Mandatory)] [string] $FrontendFile
    )

    if (-not (Test-Path -LiteralPath $ProxyPath)) {
        throw "Proxy folder not found: $ProxyPath"
    }
    if (-not (Get-Command npx -ErrorAction SilentlyContinue)) {
        throw "npx not found. Install Node.js."
    }

    # First-run bootstrap: install deps if node_modules is missing.
    $nodeModules = Join-Path $ProxyPath 'node_modules'
    if (-not (Test-Path -LiteralPath $nodeModules)) {
        Write-Host 'Installing proxy dependencies...' -ForegroundColor Cyan
        if ($PSCmdlet.ShouldProcess("$ProxyPath (npm install)", 'Install proxy deps')) {
            Push-Location -LiteralPath $ProxyPath
            try {
                $installOut = & npm install 2>&1
                $installExit = $LASTEXITCODE
            }
            finally {
                Pop-Location
            }
            if ($installExit -ne 0) {
                throw "npm install failed (exit $installExit):`n$installOut"
            }
        }
    }

    $tomlPath = Join-Path $ProxyPath 'wrangler.toml'
    $currentTarget = Get-WranglerTarget -File $tomlPath
    $localUrl = 'http://127.0.0.1:8787'

    Write-Host ''
    Write-Host ("Proxy folder     : {0}" -f $ProxyPath) -ForegroundColor Cyan
    Write-Host ("Local URL        : {0}" -f $localUrl) -ForegroundColor Cyan
    if ($currentTarget) {
        Write-Host ("TARGET (upstream): {0}" -f $currentTarget) -ForegroundColor Cyan
    } else {
        Write-Warning 'No TARGET found in wrangler.toml. The proxy will start but requests will fail without a valid upstream.'
    }
    Write-Host ''

    if ($WhatIfPreference) {
        Write-Host "[WhatIf] Would run: npx wrangler dev in a new window ($ProxyPath)." -ForegroundColor DarkGray
        return
    }

    # Launch wrangler dev in a new console window so the user can see its logs
    # and stop it with Ctrl+C without blocking this script.
    # npx is a .cmd script on Windows so Start-Process can't launch it directly
    # as a windowed process. We wrap it in a new pwsh window instead.
    $escapedPath = $ProxyPath -replace "'", "''"
    Start-Process -FilePath 'pwsh' -ArgumentList @(
        '-NoExit', '-Command',
        "Set-Location -LiteralPath '$escapedPath'; npx wrangler dev"
    )

    Start-Sleep -Milliseconds 1500
    Write-Host ("Wrangler dev started in a new window. Listening at {0}" -f $localUrl) -ForegroundColor Green
    Write-Host ''

    # Offer to point API_URL in the frontend at the local proxy.
    $currentApiUrl = $null
    if (Test-Path -LiteralPath $FrontendFile) {
        $content = Get-Content -LiteralPath $FrontendFile -Raw -Encoding UTF8
        if ($content -match "(const\s+API_URL\s*=\s*')([^']*)(';\.?)") {
            $currentApiUrl = $matches[2]
        }
    }

    if ($currentApiUrl -ne $localUrl) {
        if ($currentApiUrl) {
            Write-Host ("Current API_URL: {0}" -f $currentApiUrl) -ForegroundColor DarkGray
        }
        $yn = Read-Host "Update API_URL in index.html to $localUrl? (y/n)"
        if ($yn -eq 'y') {
            Set-ApiUrlInFile -File $FrontendFile -Url $localUrl
            Write-Host ("Updated API_URL to {0}" -f $localUrl) -ForegroundColor Green
        }
    } else {
        Write-Host ("API_URL already points to {0}" -f $localUrl) -ForegroundColor Green
    }
}

function Set-ApiUrlInFile {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)] [string] $File,
        [Parameter(Mandatory)] [string] $Url
    )

    if (-not (Test-Path -LiteralPath $File)) {
        throw "Frontend file not found: $File"
    }
    $content = Get-Content -LiteralPath $File -Raw -Encoding UTF8
    $pattern = "(const\s+API_URL\s*=\s*')(.*?)(';)"
    if ($content -notmatch $pattern) {
        throw "Could not locate 'const API_URL = '...';' in $File"
    }
    $newLine = "$($matches[1])$Url$($matches[3])"
    $newContent = [regex]::Replace($content, $pattern, [System.Text.RegularExpressions.MatchEvaluator]{
        param($m) "$($m.Groups[1].Value)$Url$($m.Groups[3].Value)"
    }, 1)

    if ($PSCmdlet.ShouldProcess($File, "Update API_URL to $Url")) {
        # Write back as UTF-8 without BOM to preserve the file's existing encoding.
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText((Resolve-Path -LiteralPath $File).Path, $newContent, $utf8NoBom)
    }
}

function Set-WranglerTarget {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)] [string] $File,
        [Parameter(Mandatory)] [string] $Target
    )

    if (-not (Test-Path -LiteralPath $File)) {
        throw "wrangler.toml not found: $File"
    }
    $content = Get-Content -LiteralPath $File -Raw -Encoding UTF8
    $pattern = '(?m)^(\s*TARGET\s*=\s*")[^"]*("\s*)$'
    if ($content -notmatch $pattern) {
        throw "Could not find 'TARGET = ""...""' in $File"
    }

    $newContent = [regex]::Replace($content, $pattern, [System.Text.RegularExpressions.MatchEvaluator]{
        param($m) "$($m.Groups[1].Value)$Target$($m.Groups[2].Value)"
    }, 1)

    if ($PSCmdlet.ShouldProcess($File, "Update TARGET to $Target")) {
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText((Resolve-Path -LiteralPath $File).Path, $newContent, $utf8NoBom)
    }
}

function Set-ProxyDefaultTarget {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)] [string] $File,
        [Parameter(Mandatory)] [string] $Target
    )

    if (-not (Test-Path -LiteralPath $File)) {
        throw "Proxy source not found: $File"
    }
    $content = Get-Content -LiteralPath $File -Raw -Encoding UTF8
    $pattern = "(const\s+DEFAULT_TARGET\s*=\s*['""])[^'""]*(['""];)"
    if ($content -notmatch $pattern) {
        throw "Could not find 'const DEFAULT_TARGET = ...;' in $File"
    }
    $newContent = [regex]::Replace($content, $pattern, [System.Text.RegularExpressions.MatchEvaluator]{
        param($m) "$($m.Groups[1].Value)$Target$($m.Groups[2].Value)"
    }, 1)

    if ($PSCmdlet.ShouldProcess($File, "Update DEFAULT_TARGET to $Target")) {
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText((Resolve-Path -LiteralPath $File).Path, $newContent, $utf8NoBom)
    }
}

function Set-EnvFileTarget {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)] [string] $File,
        [Parameter(Mandatory)] [string] $Target
    )

    if (-not (Test-Path -LiteralPath $File)) {
        throw "Env file not found: $File"
    }
    $content = Get-Content -LiteralPath $File -Raw -Encoding UTF8
    if ($null -eq $content) { $content = '' }
    $pattern = '(?m)^(\s*TARGET\s*=\s*).*?(\r?)$'
    if ($content -match $pattern) {
        $newContent = [regex]::Replace($content, $pattern, [System.Text.RegularExpressions.MatchEvaluator]{
            param($m) "$($m.Groups[1].Value)$Target$($m.Groups[2].Value)"
        }, 1)
    } else {
        $sep = if ($content -and -not $content.EndsWith("`n")) { "`n" } else { '' }
        $newContent = "$content${sep}TARGET=$Target`n"
    }

    if ($PSCmdlet.ShouldProcess($File, "Update TARGET to $Target")) {
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText((Resolve-Path -LiteralPath $File).Path, $newContent, $utf8NoBom)
    }
}

function Update-ProxyTargets {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)] [string] $Url,
        [Parameter(Mandatory)] [string] $ProxyPath,
        [Parameter(Mandatory)] [string] $ProxyOppoPath
    )

    $targets = @(
        @{ Kind = 'toml'; File = (Join-Path $ProxyPath 'wrangler.toml') }
        @{ Kind = 'js';   File = (Join-Path $ProxyPath 'src' 'index.js') }
        @{ Kind = 'js';   File = (Join-Path $ProxyOppoPath 'src' 'index.js') }
        @{ Kind = 'env';  File = (Join-Path $ProxyOppoPath '.proxy-oppo.env') }
    )
    foreach ($t in $targets) {
        try {
            if ($t.Kind -eq 'toml') {
                Set-WranglerTarget -File $t.File -Target $Url
            } elseif ($t.Kind -eq 'env') {
                Set-EnvFileTarget -File $t.File -Target $Url
            } else {
                Set-ProxyDefaultTarget -File $t.File -Target $Url
            }
            Write-Host ("Updated {0}" -f $t.File) -ForegroundColor Green
        }
        catch {
            Write-Warning ("Could not update {0}: {1}" -f $t.File, $_.Exception.Message)
        }
    }
    Write-Host 'Proxies not redeployed. Use the Cloudflare option and restart proxy_oppo to apply.' -ForegroundColor DarkGray
}

function Get-WranglerTarget {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $File)

    if (-not (Test-Path -LiteralPath $File)) { return $null }
    $content = Get-Content -LiteralPath $File -Raw -Encoding UTF8
    $pattern = '(?m)^\s*TARGET\s*=\s*"(?<v>[^"]*)"\s*$'
    if ($content -match $pattern) { return $matches['v'] }
    return $null
}

function Start-LocalhostServer {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $FrontendPath)

    if (-not (Test-Path -LiteralPath $FrontendPath)) {
        throw "Frontend folder not found: $FrontendPath"
    }

    # Find a free port, starting at 8000 and walking up to 8099.
    $port = $null
    for ($p = 8000; $p -lt 8100; $p++) {
        $listener = $null
        try {
            $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $p)
            $listener.Start()
            $port = $p
            break
        }
        catch {
            continue
        }
        finally {
            if ($listener) {
                try { $listener.Stop() } catch { }
            }
        }
    }
    if (-not $port) {
        throw "Could not find an available port in the range 8000-8099."
    }

    # Prefer Python 3's built-in http.server; fall back to npx http-server.
    $serverCmd = $null
    $serverArgs = @()
    if (Get-Command python -ErrorAction SilentlyContinue) {
        $serverCmd = 'python'
        $serverArgs = @('-m', 'http.server', $port)
    }
    elseif (Get-Command python3 -ErrorAction SilentlyContinue) {
        $serverCmd = 'python3'
        $serverArgs = @('-m', 'http.server', $port)
    }
    elseif (Get-Command npx -ErrorAction SilentlyContinue) {
        $serverCmd = 'npx'
        $serverArgs = @('http-server', '.', '-p', "$port", '-c-1')
    }

    if (-not $serverCmd) {
        throw "No HTTP server tool found. Install Python 3 (or Node.js for npx http-server)."
    }

    Write-Host ''
    Write-Host ("Frontend folder : {0}" -f $FrontendPath)
    Write-Host ("URL            : http://localhost:{0}/" -f $port)
    Write-Host ("Command        : {0} {1}" -f $serverCmd, ($serverArgs -join ' '))
    Write-Host ''

    if ($WhatIfPreference) {
        Write-Host "[WhatIf] Would launch the server in a new window. Stop it with Ctrl+C in that window." -ForegroundColor DarkGray
        return
    }

    # Launch in a new console window so the user can see server logs and
    # stop the server with Ctrl+C without blocking this script.
    Start-Process -FilePath $serverCmd -ArgumentList $serverArgs -WorkingDirectory $FrontendPath

    # Give the server a moment to bind, then open the default browser.
    Start-Sleep -Milliseconds 750
    try {
        Start-Process -FilePath ("http://localhost:{0}/" -f $port) -ErrorAction SilentlyContinue
    }
    catch {
        # Browser open is best-effort; ignore failures (e.g. headless env).
    }
}

function Read-ReleaseInfoSection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $File,
        [Parameter(Mandatory)] [string] $Section
    )

    if (-not (Test-Path -LiteralPath $File)) { return $null }
    $resolvedFile = if ([System.IO.Path]::IsPathRooted($File)) { $File } else { Join-Path (Split-Path -Path $PSScriptRoot -Parent) $File }

    $lines = @(Get-Content -LiteralPath $resolvedFile -ErrorAction SilentlyContinue)
    $headerPattern = '^\[' + [regex]::Escape($Section) + '\]\s*$'
    $inSection = $false
    $result = @{}
    foreach ($line in $lines) {
        if ($line -match $headerPattern) {
            $inSection = $true
            continue
        }
        if ($inSection) {
            if ($line -match '^\[.+\]\s*$') { break }
            if ($line -match '^(?<k>\S+)\s*:\s*(?<v>.*)$') {
                $result[$matches['k']] = $matches['v'].Trim()
            }
        }
    }
    if ($result.Count -eq 0) { return $null }
    return $result
}

function Update-ReleaseInfoSection {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)] [string] $File,
        [Parameter(Mandatory)] [string] $Section,
        [Parameter(Mandatory)] [hashtable] $Entries
    )

    if (-not $PSCmdlet.ShouldProcess($File, "Update [$Section] section")) {
        return
    }

    $resolvedFile = if ([System.IO.Path]::IsPathRooted($File)) { $File } else { Join-Path (Split-Path -Path $PSScriptRoot -Parent) $File }

    $lines = @()
    if (Test-Path -LiteralPath $resolvedFile) {
        $lines = @(Get-Content -LiteralPath $resolvedFile -ErrorAction SilentlyContinue)
    }

    # Legacy (pre-section) format: if the file has no [...] header anywhere, treat as empty so the new section starts fresh.
    $hasAnySection = $false
    foreach ($line in $lines) {
        if ($line -match '^\[.+\]\s*$') { $hasAnySection = $true; break }
    }
    if (-not $hasAnySection) { $lines = @() }

    # Trim trailing blank lines so we don't accumulate them across writes.
    while ($lines.Count -gt 0 -and [string]::IsNullOrWhiteSpace($lines[-1])) {
        $lines = $lines[0..($lines.Count - 2)]
    }

    # Find the named section's bounds (startIdx = -1 means "not present").
    $headerPattern = '^\[' + [regex]::Escape($Section) + '\]\s*$'
    $startIdx = -1
    $endIdx = $lines.Count
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match $headerPattern) {
            $startIdx = $i
            for ($j = $i + 1; $j -lt $lines.Count; $j++) {
                if ($lines[$j] -match '^\[.+\]\s*$') { $endIdx = $j; break }
            }
            break
        }
    }

    $newBlock = @("[{0}]" -f $Section)
    foreach ($key in ($Entries.Keys | Sort-Object)) {
        $newBlock += ("{0} : {1}" -f $key, $Entries[$key])
    }

    # Lines that come before the new section: either everything up to the existing
    # section, or everything in the file when we're appending a new section.
    $beforeEnd = if ($startIdx -ge 0) { $startIdx } else { $lines.Count }
    $newLines = @()
    if ($beforeEnd -gt 0) {
        $newLines += $lines[0..($beforeEnd - 1)]
    }
    while ($newLines.Count -gt 0 -and [string]::IsNullOrWhiteSpace($newLines[-1])) {
        $newLines = $newLines[0..($newLines.Count - 2)]
    }
    if ($newLines.Count -gt 0) {
        $newLines += ''
    }

    $newLines += $newBlock

    # Lines that come after the new section, if any (we're replacing in place).
    if ($endIdx -lt $lines.Count) {
        $after = @($lines[$endIdx..($lines.Count - 1)])
        while ($after.Count -gt 0 -and [string]::IsNullOrWhiteSpace($after[0])) {
            $after = $after[1..($after.Count - 1)]
        }
        if ($after.Count -gt 0) {
            $newLines += ''
            $newLines += $after
        }
    }

    $content = ($newLines -join "`n").TrimEnd() + "`n"
    if (-not $hasAnySection) {
        $content = "# Released URLs`n`n" + $content
    }

    $dir = Split-Path -Path $resolvedFile -Parent
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -LiteralPath $dir -Force | Out-Null
    }

    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($resolvedFile, $content, $utf8NoBom)
}

function Remove-ReleaseInfoSection {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)] [string] $File,
        [Parameter(Mandatory)] [string] $Section
    )

    if (-not $PSCmdlet.ShouldProcess($File, "Remove [$Section] section")) { return }

    $resolvedFile = if ([System.IO.Path]::IsPathRooted($File)) { $File } else { Join-Path (Split-Path -Path $PSScriptRoot -Parent) $File }
    if (-not (Test-Path -LiteralPath $resolvedFile)) { return }

    $lines = @(Get-Content -LiteralPath $resolvedFile -ErrorAction SilentlyContinue)
    $headerPattern = '^\[' + [regex]::Escape($Section) + '\]\s*$'
    $startIdx = -1
    $endIdx = $lines.Count
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match $headerPattern) {
            $startIdx = $i
            for ($j = $i + 1; $j -lt $lines.Count; $j++) {
                if ($lines[$j] -match '^\[.+\]\s*$') { $endIdx = $j; break }
            }
            break
        }
    }
    if ($startIdx -lt 0) { return }

    $newLines = @()
    if ($startIdx -gt 0) {
        $newLines += $lines[0..($startIdx - 1)]
        while ($newLines.Count -gt 0 -and [string]::IsNullOrWhiteSpace($newLines[-1])) {
            $newLines = $newLines[0..($newLines.Count - 2)]
        }
    }
    if ($endIdx -lt $lines.Count) {
        $after = @($lines[$endIdx..($lines.Count - 1)])
        while ($after.Count -gt 0 -and [string]::IsNullOrWhiteSpace($after[0])) {
            $after = $after[1..($after.Count - 1)]
        }
        if ($after.Count -gt 0) {
            if ($newLines.Count -gt 0) { $newLines += '' }
            $newLines += $after
        }
    }

    $content = if ($newLines.Count -eq 0) { '' } else { ($newLines -join "`n").TrimEnd() + "`n" }

    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($resolvedFile, $content, $utf8NoBom)
}

function Get-DeploymentById {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $Id
    )

    $items = @(Get-SortedDeployments -Path $Path)
    $match = @($items | Where-Object { [string]$_.Id -eq $Id } | Select-Object -First 1)
    if ($match.Count -eq 0) {
        throw "Deployment not found in $Path : $Id"
    }
    return $match[0]
}

function Get-CloudflareWorkerUrl {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $ProxyPath)

    if (-not (Test-Path -LiteralPath $ProxyPath)) {
        throw "Proxy folder not found: $ProxyPath"
    }
    $tomlPath = Join-Path $ProxyPath 'wrangler.toml'
    if (-not (Test-Path -LiteralPath $tomlPath)) {
        throw "wrangler.toml not found: $tomlPath"
    }
    $tomlContent = Get-Content -LiteralPath $tomlPath -Raw
    if ($tomlContent -notmatch '(?m)^\s*name\s*=\s*"(?<n>[^"]+)"\s*$') {
        throw "Could not find 'name = ""...""' in $tomlPath"
    }
    $workerName = $matches['n']

    Push-Location -LiteralPath $ProxyPath
    try {
        $raw = & npx wrangler whoami 2>&1
        $exit = $LASTEXITCODE
    }
    finally {
        Pop-Location
    }
    if ($exit -ne 0) {
        throw "wrangler whoami failed (exit $exit)"
    }

    # Strip ANSI escape codes before searching. `wrangler whoami` formats vary
    # across versions: plain text, box-drawing chars around fields, colored
    # output. Match the first xxx@yyy.tld pattern anywhere in the output —
    # `whoami` only ever emits one email so this is safe.
    $stripped = ($raw | Where-Object { $_ -is [string] }) -join "`n"
    $stripped = [regex]::Replace($stripped, '\x1B\[[0-9;]*[A-Za-z]', '')
    $emailMatch = [regex]::Match($stripped, '[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}')
    if (-not $emailMatch.Success) {
        Write-Verbose ("'wrangler whoami' output was:`n{0}" -f $stripped)
        throw "Could not find an email address in 'wrangler whoami' output. Run 'npx wrangler whoami' manually to see what it returns."
    }
    $emailBase = ($emailMatch.Value -split '@')[0]

    return "https://$workerName.$emailBase.workers.dev"
}

function Invoke-SeedReleaseInfo {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)] [string] $BackendPath,
        [Parameter(Mandatory)] [string] $ProxyPath,
        [Parameter(Mandatory)] [string] $File
    )

    $wroteAnything = $false

    # Apps Script: query clasp and take the newest version.
    try {
        $latest = Get-LatestDeployment -Path $BackendPath
        if ($latest) {
            Update-ReleaseInfoSection -File $File -Section 'google-app-script' -Entries @{
                DeploymentId = [string]$latest.DeploymentId
                Version      = if ($null -eq $latest.VersionNumber) { '@HEAD' } else { [string]$latest.VersionNumber }
                Description  = [string]$latest.Description
                Url          = "https://script.google.com/macros/s/$($latest.DeploymentId)/exec"
            }
            Write-Host ("Seeded [google-app-script] with {0} @{1}" -f $latest.DeploymentId, $latest.VersionNumber) -ForegroundColor Green
            $wroteAnything = $true
        }
        else {
            Write-Warning 'No Apps Script deployments found.'
        }
    }
    catch {
        Write-Warning ("Could not query Apps Script deployments: {0}" -f $_.Exception.Message)
    }

    # Cloudflare: build URL as https://<email-base-from-whoami>.<name-from-wrangler-toml>.workers.dev.
    if (Test-Path -LiteralPath $ProxyPath) {
        try {
            $workerUrl = Get-CloudflareWorkerUrl -ProxyPath $ProxyPath
            Update-ReleaseInfoSection -File $File -Section 'cloudflare' -Entries @{ WorkerUrl = $workerUrl }
            Write-Host ("Seeded [cloudflare] with {0}" -f $workerUrl) -ForegroundColor Green
            $wroteAnything = $true
        }
        catch {
            Write-Warning ("Could not build Cloudflare Worker URL: {0}" -f $_.Exception.Message)
        }
    }
    else {
        Write-Warning ("Proxy folder not found, skipping [cloudflare]: {0}" -f $ProxyPath)
    }

    # Netlify: query netlify status and pull the production URL.
    if (Get-Command netlify -ErrorAction SilentlyContinue) {
        try {
            $raw = & netlify status 2>&1
            $productionUrl = $null
            foreach ($line in @($raw | Where-Object { $_ -is [string] })) {
                if ($line -match '(https://[a-zA-Z0-9-]+\.netlify\.app/?)') {
                    $productionUrl = $matches[1].TrimEnd('/')
                    break
                }
            }
            if ($productionUrl) {
                Update-ReleaseInfoSection -File $File -Section 'netlify' -Entries @{
                    ProductionUrl = $productionUrl
                    UniqueUrl     = ''
                }
                Write-Host ("Seeded [netlify] with {0}" -f $productionUrl) -ForegroundColor Green
                $wroteAnything = $true
            }
            else {
                Write-Warning "No '*.netlify.app' URL found in 'netlify status' output."
            }
        }
        catch {
            Write-Warning ("Could not query Netlify: {0}" -f $_.Exception.Message)
        }
    }
    else {
        Write-Warning 'netlify CLI not installed, skipping [netlify].'
    }

    if (-not $wroteAnything) {
        Write-Warning 'Nothing was seeded. See warnings above.'
    }
}

function Test-AppsScriptDeployment {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Url)

    # Apps Script web apps accept GET. A 2xx/3xx means the deployment is live;
    # any exception or non-success status means it's gone or unreachable. 10s
    # timeout so a zombie URL doesn't stall the deploy.
    try {
        $response = Invoke-WebRequest -Uri $Url -Method Get -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
        return [bool]($response.StatusCode -ge 200 -and $response.StatusCode -lt 400)
    }
    catch {
        return $false
    }
}

function Invoke-WranglerDeploy {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)] [string] $ProxyPath,
        [string] $Target
    )

    if (-not (Test-Path -LiteralPath $ProxyPath)) {
        throw "Proxy folder not found: $ProxyPath"
    }
    if (-not (Get-Command npx -ErrorAction SilentlyContinue)) {
        throw "npx not found. Install Node.js (npm install -g npx not needed; comes with Node)."
    }

    # First-run bootstrap: install deps if node_modules is missing.
    $nodeModules = Join-Path $ProxyPath 'node_modules'
    if (-not (Test-Path -LiteralPath $nodeModules)) {
        Write-Host "Installing proxy dependencies..." -ForegroundColor Cyan
        if ($PSCmdlet.ShouldProcess("$ProxyPath (npm install)", 'Install proxy deps')) {
            Push-Location -LiteralPath $ProxyPath
            try {
                $installOut = & npm install 2>&1
                $installExit = $LASTEXITCODE
            }
            finally {
                Pop-Location
            }
            if ($installExit -ne 0) {
                throw "npm install failed (exit $installExit):`n$installOut"
            }
        }
    }

    # Build the wrangler deploy command. Pass --var TARGET:<url> when the
    # caller picked a specific Apps Script deployment so this deploy uses it
    # even if the wrangler.toml edit upstream was bypassed for any reason.
    $wranglerArgs = @('deploy')
    if ($Target) {
        $wranglerArgs += @('--var', "TARGET:$Target")
    }
    $cmdDisplay = $wranglerArgs -join ' '

    if (-not $PSCmdlet.ShouldProcess("$ProxyPath (npx wrangler $cmdDisplay)", 'Deploy Worker')) {
        Write-Host "[WhatIf] Would run: npx wrangler $cmdDisplay in $ProxyPath" -ForegroundColor DarkGray
        return $null
    }

    Push-Location -LiteralPath $ProxyPath
    try {
        $raw = & npx wrangler @wranglerArgs 2>&1
        $exit = $LASTEXITCODE
    }
    finally {
        Pop-Location
    }
    if ($exit -ne 0) {
        throw "wrangler deploy failed (exit $exit):`n$raw"
    }

    foreach ($line in @($raw | Where-Object { $_ -is [string] })) {
        Write-Host $line
    }

    # wrangler prints a line like "Published tasktime-cors-proxy (x.yy.z)"
    # and "<url>.workers.dev" earlier/later. Match the workers.dev URL.
    $workerUrl = $null
    foreach ($line in @($raw | Where-Object { $_ -is [string] })) {
        if ($line -match '(https://[a-zA-Z0-9-]+\.[a-zA-Z0-9-]+\.workers\.dev/?)') {
            $workerUrl = $matches[1].TrimEnd('/')
            break
        }
    }
    if (-not $workerUrl) {
        Write-Warning "wrangler deploy succeeded but no '*.workers.dev' URL was found in its output."
    }

    return [pscustomobject]@{
        WorkerUrl = $workerUrl
        Raw       = ($raw -join "`n")
    }
}

function Invoke-PushDeployment {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $Description
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Backend path not found: $Path"
    }
    if (-not (Get-Command clasp -ErrorAction SilentlyContinue)) {
        throw "clasp CLI is not installed or not on PATH. Install with: npm i -g @google/clasp"
    }

    # Step 1: push local backend files to Apps Script.
    if (-not $PSCmdlet.ShouldProcess("$Path (clasp push)", 'Push backend files')) {
        Write-Host "[WhatIf] Would run: clasp push in $Path" -ForegroundColor DarkGray
    } else {
        Push-Location -LiteralPath $Path
        try {
            $pushOut = & clasp push 2>&1
            $pushExit = $LASTEXITCODE
        }
        finally {
            Pop-Location
        }
        if ($pushExit -ne 0) {
            throw "clasp push failed (exit $pushExit):`n$pushOut"
        }
        foreach ($line in @($pushOut | Where-Object { $_ -is [string] })) {
            Write-Host $line
        }
        Write-Host "Pushed backend files from $Path" -ForegroundColor Green
    }

    # Step 2: create a new deployment with the given description.
    if (-not $PSCmdlet.ShouldProcess("$Path (clasp deploy -d '$Description')", 'Deploy new version')) {
        Write-Host "[WhatIf] Would run: clasp deploy -d '$Description' in $Path" -ForegroundColor DarkGray
        return $null
    }

    Push-Location -LiteralPath $Path
    try {
        $deployOut = & clasp deploy -d $Description 2>&1
        $deployExit = $LASTEXITCODE
    }
    finally {
        Pop-Location
    }
    if ($deployExit -ne 0) {
        throw "clasp deploy failed (exit $deployExit):`n$deployOut"
    }

    # Parse only deployment rows and keep the newest one. Output formats vary:
    #   - "- <id> @<ver> - <desc>"
    #   - "Deployed <id> @<ver>"
    $parsedDeps = New-Object System.Collections.Generic.List[object]
    foreach ($line in @($deployOut | Where-Object { $_ -is [string] })) {
        $cleanLine = [regex]::Replace([string]$line, '\x1B\[[0-9;]*[A-Za-z]', '')
        if (
            ($cleanLine -match '^-\s+(?<id>\S+)\s+@(?<ver>\S+)(?:\s+-\s*(?<desc>.*))?\s*$') -or
            ($cleanLine -match '^Deployed\s+(?<id>\S+)\s+@(?<ver>\S+)\s*$')
        ) {
            $verText = $matches['ver']
            $verNum = if ($verText -match '^\d+$') { [int]$verText } else { $null }
            $descText = if ($matches['desc']) { $matches['desc'].Trim() } else { '' }
            if ([string]::IsNullOrWhiteSpace($descText)) {
                $descText = $Description
            }
            $parsedDeps.Add([pscustomobject]@{
                Id          = $matches['id']
                Version     = $verText
                VersionNum  = $verNum
                Description = $descText
                Url         = "https://script.google.com/macros/s/$($matches['id'])/exec"
            })
        }
    }

    $newDep = $null
    if ($parsedDeps.Count -gt 0) {
        $withVersion = @($parsedDeps | Where-Object { $null -ne $_.VersionNum })
        if ($withVersion.Count -gt 0) {
            $newDep = @($withVersion | Sort-Object -Property VersionNum -Descending)[0]
        } else {
            # Fallback when only non-numeric versions exist (for example @HEAD).
            $newDep = @($parsedDeps)[-1]
        }

        # Some clasp output variants can miss the id token while still
        # reporting the version. Backfill from the actual latest deployment.
        if ([string]::IsNullOrWhiteSpace([string]$newDep.Id)) {
            $latest = Get-LatestDeployment -Path $Path
            if ($latest -and -not [string]::IsNullOrWhiteSpace([string]$latest.DeploymentId)) {
                $newDep.Id = [string] $latest.DeploymentId
                if ($null -eq $newDep.VersionNum -and $null -ne $latest.VersionNumber) {
                    $newDep.Version = [string] $latest.VersionNumber
                    $newDep.VersionNum = [int] $latest.VersionNumber
                }
                $newDep.Url = "https://script.google.com/macros/s/$($newDep.Id)/exec"
            }
        }

        Write-Host ("Created deployment: {0} @{1}" -f $newDep.Id, $newDep.Version) -ForegroundColor Green
    }

    if (-not $newDep) {
        # Last-resort fallback: ask clasp for the latest deployment after a
        # successful deploy, then map it to the shape expected by callers.
        $latest = Get-LatestDeployment -Path $Path
        if ($latest) {
            $newDep = [pscustomobject]@{
                Id          = [string] $latest.DeploymentId
                Version     = if ($null -eq $latest.VersionNumber) { '@HEAD' } else { [string] $latest.VersionNumber }
                VersionNum  = if ($null -eq $latest.VersionNumber) { $null } else { [int] $latest.VersionNumber }
                Description = if ([string]::IsNullOrWhiteSpace([string] $latest.Description)) { $Description } else { [string] $latest.Description }
                Url         = "https://script.google.com/macros/s/$($latest.DeploymentId)/exec"
            }
            Write-Host ("Created deployment: {0} @{1}" -f $newDep.Id, $newDep.Version) -ForegroundColor Green
        } else {
            Write-Warning "clasp deploy succeeded but no deployment line was found in its output."
        }
    }
    return $newDep
}

function Get-ProtectedDeploymentIds {
    # Deployment ids that are live somewhere (Cloudflare Worker TARGET,
    # proxy_oppo TARGET, release_info.txt, index.html API_URL). Returns a hashtable
    # id -> reason so callers can skip them and explain why.
    [CmdletBinding()]
    param(
        [string] $ProxyPath,
        [string] $ProxyOppoPath,
        [string] $ReleaseInfoFile,
        [string] $FrontendFile
    )

    $protected = @{}
    $addId = {
        param([string] $Id, [string] $Reason)
        if ([string]::IsNullOrWhiteSpace($Id)) { return }
        if ($protected.ContainsKey($Id)) { $protected[$Id] = "$($protected[$Id]), $Reason" }
        else { $protected[$Id] = $Reason }
    }
    $addFromUrl = {
        param([string] $Text, [string] $Reason)
        if ([string]::IsNullOrWhiteSpace($Text)) { return }
        foreach ($m in [regex]::Matches($Text, 'macros/s/(?<id>[A-Za-z0-9_-]+)/exec')) {
            & $addId $m.Groups['id'].Value $Reason
        }
    }

    try {
        if ($ProxyPath) {
            & $addFromUrl (Get-WranglerTarget -File (Join-Path $ProxyPath 'wrangler.toml')) 'Cloudflare Worker TARGET'
        }
    } catch { Write-Verbose ("Could not read wrangler TARGET: {0}" -f $_.Exception.Message) }

    foreach ($oppoFile in @(
        @{ File = $(if ($ProxyOppoPath) { Join-Path $ProxyOppoPath '.proxy-oppo.env' }); Reason = 'proxy_oppo TARGET' }
        @{ File = $(if ($ProxyOppoPath) { Join-Path $ProxyOppoPath 'src' 'index.js' }); Reason = 'proxy_oppo DEFAULT_TARGET' }
    )) {
        try {
            if ($oppoFile.File -and (Test-Path -LiteralPath $oppoFile.File)) {
                & $addFromUrl (Get-Content -LiteralPath $oppoFile.File -Raw -Encoding UTF8) $oppoFile.Reason
            }
        } catch { Write-Verbose ("Could not read {0}: {1}" -f $oppoFile.File, $_.Exception.Message) }
    }

    try {
        if ($ReleaseInfoFile) {
            $gas = Read-ReleaseInfoSection -File $ReleaseInfoFile -Section 'google-app-script'
            if ($gas) { & $addId $gas['DeploymentId'] 'release_info.txt' }
        }
    } catch { Write-Verbose ("Could not read release_info.txt: {0}" -f $_.Exception.Message) }

    try {
        if ($FrontendFile -and (Test-Path -LiteralPath $FrontendFile)) {
            $html = Get-Content -LiteralPath $FrontendFile -Raw -Encoding UTF8
            if ($html -match "const\s+API_URL\s*=\s*'(?<u>[^']*)'") {
                & $addFromUrl $matches['u'] 'index.html API_URL'
            }
        }
    } catch { Write-Verbose ("Could not read API_URL: {0}" -f $_.Exception.Message) }

    return $protected
}

function Invoke-ClaspUndeployOne {
    # Runs `clasp undeploy <id>` once. Returns @{ Ok; Message; Transient }.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $Id
    )

    Push-Location -LiteralPath $Path
    try {
        $raw = & clasp undeploy $Id 2>&1
        $exit = $LASTEXITCODE
    }
    catch {
        $raw = @($_.Exception.Message)
        $exit = 1
    }
    finally {
        Pop-Location
    }

    $text = (@($raw) |
        ForEach-Object { [regex]::Replace([string]$_, '\x1B\[[0-9;]*[A-Za-z]', '').Trim() } |
        Where-Object { $_ -and $_ -notmatch '^Deleting deployment' }) -join ' '

    return [pscustomobject]@{
        Ok        = ($exit -eq 0)
        Message   = $text
        # Quota / rate limit / network hiccups are worth retrying; anything
        # else (permissions, read-only, invalid id) will fail again.
        Transient = ($exit -ne 0 -and $text -match '(?i)quota|rate|429|500|502|503|504|backend error|internal|timeout|timed out|ECONNRESET|ETIMEDOUT|EAI_AGAIN|socket')
    }
}

function Invoke-Undeploy {
    # Undeploys one or more Apps Script deployments, one clasp call per id,
    # with retries on transient errors, then re-lists to verify each one is
    # really gone. Returns one result object per requested id with Status:
    # Deleted, Failed, Skipped or WhatIf.
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [string[]] $DeploymentId,
        [switch] $All,
        # id -> reason. These are skipped unless -IncludeProtected.
        [hashtable] $Protected = @{},
        [switch] $IncludeProtected,
        [int] $MaxAttempts = 3
    )

    # `pwsh -File` hands a list over as one string ("'a','b'"), so split it.
    $ids = @($DeploymentId | ForEach-Object { [string]$_ -split "[,;\s'`"]+" } | Where-Object { $_ } | Select-Object -Unique)
    if ($All -and $ids.Count -gt 0) {
        throw "Specify either -DeploymentId or -All, not both."
    }
    if (-not $All -and $ids.Count -eq 0) {
        throw "Specify either -DeploymentId or -All."
    }
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Backend path not found: $Path"
    }
    if (-not (Get-Command clasp -ErrorAction SilentlyContinue)) {
        throw "clasp CLI is not installed or not on PATH. Install with: npm i -g @google/clasp"
    }

    $current = @(Get-DeploymentsJson -Path $Path)
    $byId = @{}
    foreach ($d in $current) { $byId[[string]$d.DeploymentId] = $d }
    if ($All) { $ids = @($current | ForEach-Object { [string]$_.DeploymentId }) }

    $results = New-Object System.Collections.Generic.List[object]
    $newResult = {
        param($Id, $Dep, [string] $Status, [string] $Message)
        [pscustomobject]@{
            Id          = $Id
            Version     = if ($Dep -and $null -ne $Dep.VersionNumber) { [string]$Dep.VersionNumber } elseif ($Dep) { 'HEAD' } else { '?' }
            Description = if ($Dep) { [string]$Dep.Description } else { '' }
            Status      = $Status
            Message     = $Message
        }
    }

    $targets = New-Object System.Collections.Generic.List[object]
    foreach ($id in $ids) {
        $dep = $byId[$id]
        if (-not $dep) {
            $results.Add((& $newResult $id $null 'Skipped' 'Not found in clasp list-deployments (already removed?)'))
            continue
        }
        if ($null -eq $dep.VersionNumber) {
            $results.Add((& $newResult $id $dep 'Skipped' '@HEAD deployment is read-only and cannot be removed'))
            continue
        }
        if ($Protected.ContainsKey($id) -and -not $IncludeProtected) {
            $results.Add((& $newResult $id $dep 'Skipped' ("In use by: {0}" -f $Protected[$id])))
            continue
        }
        $targets.Add($dep)
    }

    $total = $targets.Count
    $i = 0
    foreach ($dep in $targets) {
        $i++
        $id = [string]$dep.DeploymentId
        $label = "@{0} {1} {2}" -f $dep.VersionNumber, $dep.Description, $id
        if (-not $PSCmdlet.ShouldProcess($label, 'clasp undeploy')) {
            $results.Add((& $newResult $id $dep 'WhatIf' ''))
            continue
        }

        Write-Host ("[{0}/{1}] Undeploying @{2} {3} ..." -f $i, $total, $dep.VersionNumber, $dep.Description) -NoNewline
        $res = $null
        for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
            $res = Invoke-ClaspUndeployOne -Path $Path -Id $id
            if ($res.Ok -or -not $res.Transient -or $attempt -eq $MaxAttempts) { break }
            $delay = [math]::Pow(2, $attempt)
            Write-Host (" retry in {0}s" -f $delay) -ForegroundColor DarkYellow -NoNewline
            Start-Sleep -Seconds $delay
        }
        if ($res.Ok) {
            Write-Host ' ok' -ForegroundColor Green
            $results.Add((& $newResult $id $dep 'Deleted' $res.Message))
        } else {
            Write-Host ' FAILED' -ForegroundColor Red
            $results.Add((& $newResult $id $dep 'Failed' $res.Message))
        }
        # Small pause between calls keeps us clear of the Apps Script API
        # per-user rate limit when removing many deployments.
        if ($i -lt $total) { Start-Sleep -Milliseconds 400 }
    }

    # clasp may exit 0 while the deployment is still listed; re-list and
    # downgrade those to Failed so the summary never lies.
    $deleted = @($results | Where-Object Status -eq 'Deleted')
    if ($deleted.Count -gt 0) {
        Start-Sleep -Seconds 2
        try {
            $remainingIds = @(Get-DeploymentsJson -Path $Path | ForEach-Object { [string]$_.DeploymentId })
            foreach ($r in $deleted) {
                if ($remainingIds -contains $r.Id) {
                    $r.Status = 'Failed'
                    $r.Message = 'clasp reported success but the deployment is still listed. Archive it by hand in Apps Script (Deploy > Manage deployments).'
                }
            }
        }
        catch {
            Write-Warning ("Could not verify undeploy: {0}" -f $_.Exception.Message)
        }
    }

    return $results.ToArray()
}

function Write-UndeploySummary {
    [CmdletBinding()]
    param([object[]] $Results)

    $Results = @($Results)
    if ($Results.Count -eq 0) {
        Write-Host 'Nothing to undeploy.' -ForegroundColor Yellow
        return
    }
    Write-Host ''
    Write-Host 'Undeploy summary:' -ForegroundColor Cyan
    foreach ($r in $Results) {
        $color = switch ($r.Status) {
            'Deleted' { 'Green' }
            'Failed'  { 'Red' }
            'WhatIf'  { 'DarkGray' }
            default   { 'Yellow' }
        }
        $line = "  {0,-8} @{1,-5} {2,-12} {3}" -f $r.Status, $r.Version, $r.Description, $r.Id
        Write-Host $line -ForegroundColor $color
        if ($r.Status -in @('Failed', 'Skipped') -and $r.Message) {
            Write-Host ("           {0}" -f $r.Message) -ForegroundColor DarkGray
        }
    }
    $counts = $Results | Group-Object Status | ForEach-Object { "{0} {1}" -f $_.Count, $_.Name.ToLower() }
    Write-Host ("  Total: {0}" -f ($counts -join ', ')) -ForegroundColor Cyan
}

function Complete-Undeploy {
    # Prints the summary and drops the [google-app-script] section of
    # release_info.txt only when the deployment it records was removed.
    # Returns $true when every attempted deployment was removed.
    [CmdletBinding()]
    param(
        [object[]] $Results,
        [Parameter(Mandatory)] [string] $ReleaseInfoFile
    )

    $Results = @($Results)
    Write-UndeploySummary -Results $Results

    $gas = Read-ReleaseInfoSection -File $ReleaseInfoFile -Section 'google-app-script'
    if ($gas -and $gas['DeploymentId']) {
        $hit = @($Results | Where-Object { $_.Status -eq 'Deleted' -and $_.Id -eq $gas['DeploymentId'] })
        if ($hit.Count -gt 0) {
            Remove-ReleaseInfoSection -File $ReleaseInfoFile -Section 'google-app-script'
            Write-Host 'Removed [google-app-script] from release_info.txt (its deployment was undeployed).' -ForegroundColor Yellow
        }
    }

    $failed = @($Results | Where-Object Status -eq 'Failed')
    return ($failed.Count -eq 0)
}

function Show-MultiPicker {
    # Arrow-key multi-select over deployments. Items with a non-empty
    # Locked property are shown but cannot be selected. Returns the
    # selected items (possibly empty) or $null when the user cancels.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $Items,
        [string] $Title = 'Select deployments'
    )

    $Items = @($Items)
    if ($Items.Count -eq 0) {
        Write-Host 'No deployments found.' -ForegroundColor Red
        return $null
    }

    $checked = New-Object 'bool[]' $Items.Count
    $sel = 0
    $top = 0

    function Render {
        param($Items, $Checked, [int] $Sel, [int] $Top, [int] $Rows, [string] $Title)
        Clear-Host
        Write-Host $Title -ForegroundColor Cyan
        Write-Host 'Up/Down move, Space toggle, A select all/none, Enter confirm, Esc cancel.'
        $n = @($Checked | Where-Object { $_ }).Count
        Write-Host ("{0} selected" -f $n) -ForegroundColor DarkGray
        $last = [math]::Min($Items.Count, $Top + $Rows) - 1
        for ($i = $Top; $i -le $last; $i++) {
            $it = $Items[$i]
            $box = if ($it.Locked) { '[-]' } elseif ($Checked[$i]) { '[x]' } else { '[ ]' }
            $prefix = if ($i -eq $Sel) { '> ' } else { '  ' }
            $ver = if ($it.Version) { $it.Version } else { 'HEAD' }
            $row = "{0}{1} @{2,-5} {3,-12} {4}" -f $prefix, $box, $ver, $it.Description, $it.Id
            if ($it.Locked) { $row += "  ($($it.Locked))" }
            if ($i -eq $Sel) {
                Write-Host $row -ForegroundColor Black -BackgroundColor Cyan
            } elseif ($it.Locked) {
                Write-Host $row -ForegroundColor DarkGray
            } elseif ($Checked[$i]) {
                Write-Host $row -ForegroundColor Yellow
            } else {
                Write-Host $row
            }
        }
        if ($Items.Count -gt $Rows) {
            Write-Host ("  ({0}-{1} of {2})" -f ($Top + 1), ($last + 1), $Items.Count) -ForegroundColor DarkGray
        }
        [Console]::ResetColor()
    }

    $rows = [math]::Max(5, [Console]::WindowHeight - 6)
    Render -Items $Items -Checked $checked -Sel $sel -Top $top -Rows $rows -Title $Title
    try {
        while ($true) {
            $key = [Console]::ReadKey($true)
            switch ($key.Key) {
                'UpArrow'   { $sel = ($sel - 1 + $Items.Count) % $Items.Count }
                'DownArrow' { $sel = ($sel + 1) % $Items.Count }
                'Home'      { $sel = 0 }
                'End'       { $sel = $Items.Count - 1 }
                'Spacebar'  { if (-not $Items[$sel].Locked) { $checked[$sel] = -not $checked[$sel] } }
                'A' {
                    $selectable = @(0..($Items.Count - 1) | Where-Object { -not $Items[$_].Locked })
                    $allOn = @($selectable | Where-Object { $checked[$_] }).Count -eq $selectable.Count
                    foreach ($j in $selectable) { $checked[$j] = -not $allOn }
                }
                'Enter' {
                    return ,@(0..($Items.Count - 1) | Where-Object { $checked[$_] } | ForEach-Object { $Items[$_] })
                }
                'Escape' { return $null }
                default { continue }
            }
            if ($sel -lt $top) { $top = $sel }
            if ($sel -ge $top + $rows) { $top = $sel - $rows + 1 }
            Render -Items $Items -Checked $checked -Sel $sel -Top $top -Rows $rows -Title $Title
        }
    }
    finally {
        [Console]::ResetColor()
        Clear-Host
    }
}

function Invoke-DesktopPublish {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    $desktopPath = Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'desktop'
    $project = Join-Path $desktopPath 'TimeTracker.Desktop.csproj'
    if (-not (Test-Path -LiteralPath $project -PathType Leaf)) {
        throw "Desktop project not found: $project"
    }
    $dotnet = Get-Command dotnet -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $dotnet) {
        throw 'dotnet SDK is not installed or not on PATH. Install the .NET 10 SDK.'
    }

    $project = (Resolve-Path -LiteralPath $project).Path
    $cmd = @('publish', $project, '-c', 'Release', '-r', 'win-x64', '--self-contained', 'true')
    if (-not $PSCmdlet.ShouldProcess($project, 'Publish Windows desktop app for win-x64')) {
        if ($WhatIfPreference) {
            Write-Host ("[WhatIf] Would run: dotnet {0}" -f ($cmd -join ' ')) -ForegroundColor DarkGray
        }
        return
    }

    & $dotnet.Source @cmd
    if ($LASTEXITCODE -ne 0) {
        throw "dotnet publish failed (exit $LASTEXITCODE)."
    }
    $publishPath = Join-Path $desktopPath 'bin' 'Release' 'net10.0-windows' 'win-x64' 'publish'
    $executable = Join-Path $publishPath 'TimeTracker.Desktop.exe'
    if (-not (Test-Path -LiteralPath $executable -PathType Leaf)) {
        throw "dotnet publish succeeded but the executable was not found: $executable"
    }
    Write-Host ''
    Write-Host ("Published Windows app: {0}" -f $executable) -ForegroundColor Green
    Write-Host ("Copy the entire folder to distribute it: {0}" -f $publishPath)
    Write-Host 'The target PC requires the WebView2 Runtime.'
}

function Read-SigningConfig {
    param([Parameter(Mandatory)] [string] $File)

    if (-not (Test-Path -LiteralPath $File -PathType Leaf)) { return $null }
    try {
        return Get-Content -LiteralPath $File -Raw | ConvertFrom-Json
    }
    catch {
        Write-Warning ("Ignoring unreadable signing config {0}: {1}" -f $File, $_.Exception.Message)
        return $null
    }
}

function Save-SigningConfig {
    param(
        [Parameter(Mandatory)] [string] $File,
        [Parameter(Mandatory)] [string] $CertificatePath,
        [AllowEmptyString()] [string] $TimestampServer
    )

    $parent = Split-Path -Path $File -Parent
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    [ordered]@{
        CertificatePath = $CertificatePath
        TimestampServer = $TimestampServer
    } | ConvertTo-Json | Set-Content -LiteralPath $File -Encoding utf8
}

function Select-CertificateFile {
    # Shows a Windows file dialog for the PFX. WinForms dialogs need an STA
    # thread and pwsh runs MTA, hence the dedicated runspace. Falls back to a
    # typed path when no dialog can be shown. Returns $null on cancel.
    param([string] $InitialPath)

    try {
        $runspace = [runspacefactory]::CreateRunspace()
        $runspace.ApartmentState = 'STA'
        $runspace.Open()
        $ps = [powershell]::Create()
        try {
            $ps.Runspace = $runspace
            [void] $ps.AddScript({
                param($initial)
                Add-Type -AssemblyName System.Windows.Forms
                $owner = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true; ShowInTaskbar = $false }
                $dialog = New-Object System.Windows.Forms.OpenFileDialog -Property @{
                    Title           = 'Select the code-signing certificate (PFX)'
                    Filter          = 'PFX certificate (*.pfx;*.p12)|*.pfx;*.p12|All files (*.*)|*.*'
                    CheckFileExists = $true
                }
                if ($initial) {
                    $folder = Split-Path -Path $initial -Parent
                    if ($folder -and (Test-Path -LiteralPath $folder)) { $dialog.InitialDirectory = $folder }
                }
                try {
                    if ($dialog.ShowDialog($owner) -eq [System.Windows.Forms.DialogResult]::OK) { $dialog.FileName }
                }
                finally {
                    $dialog.Dispose()
                    $owner.Dispose()
                }
            }).AddArgument($InitialPath)
            $selected = $ps.Invoke() | Select-Object -First 1
            if ($ps.HadErrors) { throw $ps.Streams.Error[0].Exception }
        }
        finally {
            $ps.Dispose()
            $runspace.Dispose()
        }
    }
    catch {
        Write-Verbose ("File dialog unavailable: {0}" -f $_.Exception.Message)
        $selected = (Read-Host 'Path to the PFX certificate (empty to cancel)').Trim().Trim('"')
    }
    if ([string]::IsNullOrWhiteSpace($selected)) { return $null }
    return $selected
}

function Resolve-SigningSettings {
    # Picks the certificate: -CertificatePath, then the saved config, then a
    # file dialog. With -AllowChange (menu mode) the saved certificate can be
    # swapped. Save=$true means the path should be written back to the config.
    param(
        [Parameter(Mandatory)] [string] $ConfigFile,
        [string] $CertificatePath,
        [switch] $AllowChange,
        [switch] $NoPrompt
    )

    $config = Read-SigningConfig -File $ConfigFile
    $timestamp = 'http://timestamp.digicert.com'
    if ($config -and $config.PSObject.Properties['TimestampServer']) {
        $timestamp = [string] $config.TimestampServer
    }
    $saved = if ($config -and $config.PSObject.Properties['CertificatePath']) { [string] $config.CertificatePath } else { $null }

    $path = $CertificatePath
    $save = [bool] $path
    if (-not $path -and $saved) {
        if (-not (Test-Path -LiteralPath $saved -PathType Leaf)) {
            Write-Warning ("The saved certificate no longer exists: {0}" -f $saved)
        }
        elseif ($AllowChange -and -not $NoPrompt) {
            $choice = Show-ListPicker -Title 'Code-signing certificate:' -Options @(
                [pscustomobject]@{ Key = 'Saved';  Label = "Use saved certificate: $saved" }
                [pscustomobject]@{ Key = 'Change'; Label = 'Select another certificate...' }
            )
            if (-not $choice) { throw 'Cancelled: no certificate selected.' }
            if ($choice.Key -eq 'Saved') { $path = $saved }
        }
        else {
            $path = $saved
        }
    }
    if (-not $path) {
        if ($NoPrompt) {
            return [pscustomobject]@{ CertificatePath = $null; TimestampServer = $timestamp; Save = $false }
        }
        Write-Host 'Select the PFX certificate used to sign the app...' -ForegroundColor Cyan
        $path = Select-CertificateFile -InitialPath $saved
        if (-not $path) { throw 'Cancelled: no certificate selected.' }
        $save = $true
    }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Certificate file not found: $path"
    }
    $path = (Resolve-Path -LiteralPath $path).Path
    if ($save -and $path -eq $saved) { $save = $false }

    [pscustomobject]@{ CertificatePath = $path; TimestampServer = $timestamp; Save = $save }
}

function Get-SigningCertificate {
    # Opens the PFX (password from TIMETRACKER_CERT_PASSWORD or prompted) and
    # checks it can sign code. The caller must Dispose() the certificate.
    param([Parameter(Mandatory)] [string] $Path)

    $password = if ($env:TIMETRACKER_CERT_PASSWORD) {
        ConvertTo-SecureString -String $env:TIMETRACKER_CERT_PASSWORD -AsPlainText -Force
    } else {
        Read-Host ("Password for {0}" -f (Split-Path -Path $Path -Leaf)) -AsSecureString
    }
    try {
        $cert = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new(
            $Path, $password, [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::UserKeySet)
    }
    catch {
        $inner = if ($_.Exception.InnerException) { $_.Exception.InnerException.Message } else { $_.Exception.Message }
        throw ("Could not open the certificate {0} (wrong password or not a PFX): {1}" -f $Path, $inner)
    }

    $problem = $null
    $eku = $cert.Extensions | Where-Object { $_ -is [System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension] }
    if (-not $cert.HasPrivateKey) {
        $problem = 'it does not contain the private key (export it as PFX with the private key)'
    }
    elseif ($eku -and -not ($eku.EnhancedKeyUsages | Where-Object Value -eq '1.3.6.1.5.5.7.3.3')) {
        $problem = 'it is not a code-signing certificate'
    }
    elseif ($cert.NotAfter -lt (Get-Date)) {
        $problem = "it expired on $($cert.NotAfter)"
    }
    if ($problem) {
        $cert.Dispose()
        throw ("Cannot sign with {0}: {1}." -f $Path, $problem)
    }
    return $cert
}

function Invoke-FileSigning {
    param(
        [Parameter(Mandatory)] [string[]] $Files,
        [Parameter(Mandatory)] $Certificate,
        [AllowEmptyString()] [string] $TimestampServer
    )

    foreach ($file in $Files) {
        $params = @{ LiteralPath = $file; Certificate = $Certificate; HashAlgorithm = 'SHA256' }
        if ($TimestampServer) { $params.TimestampServer = $TimestampServer }
        try {
            $result = Set-AuthenticodeSignature @params
        }
        catch {
            throw ("Signing failed for {0}: {1}" -f $file, $_.Exception.Message)
        }
        # Untrusted (self-signed) roots still produce a signature but report
        # UnknownError, so verify the signer instead of the status.
        $actual = Get-AuthenticodeSignature -LiteralPath $file
        if (-not $actual.SignerCertificate -or $actual.SignerCertificate.Thumbprint -ne $Certificate.Thumbprint) {
            throw ("Signing failed for {0}: {1}" -f $file, $result.StatusMessage)
        }
        if ($TimestampServer -and -not $actual.TimeStamperCertificate) {
            throw ("{0} was signed without a timestamp. Check the connection to {1}." -f $file, $TimestampServer)
        }
        if ($actual.Status -eq 'Valid') {
            Write-Host ("Signed: {0}" -f $file) -ForegroundColor Green
        } else {
            Write-Host ("Signed (not trusted on this PC: {0}): {1}" -f $actual.StatusMessage, $file) -ForegroundColor Yellow
        }
    }
}

function Find-InnoCompiler {
    $cmd = Get-Command iscc -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe')
        (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe')
        (Join-Path $env:ProgramFiles 'Inno Setup 6\ISCC.exe')
    )
    $candidates | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } | Select-Object -First 1
}

function Invoke-DesktopInstaller {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)] [string] $ConfigFile,
        [string] $CertificatePath,
        [switch] $AllowChange
    )

    $desktopPath = Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'desktop'
    $innoScript = Join-Path $desktopPath 'installer' 'TimeTracker.iss'
    $publishPath = Join-Path $desktopPath 'bin' 'Release' 'net10.0-windows' 'win-x64' 'publish'
    $outputPath = Join-Path $desktopPath 'bin' 'Installer'
    if (-not (Test-Path -LiteralPath $innoScript -PathType Leaf)) {
        throw "Inno Setup script not found: $innoScript"
    }
    $iscc = Find-InnoCompiler
    if (-not $iscc) {
        throw 'Inno Setup 6 (ISCC.exe) was not found. Install it with: winget install JRSoftware.InnoSetup'
    }

    $whatIf = [bool] $WhatIfPreference
    $signing = Resolve-SigningSettings -ConfigFile $ConfigFile -CertificatePath $CertificatePath -AllowChange:$AllowChange -NoPrompt:$whatIf

    if ($whatIf) {
        Invoke-DesktopPublish
        $certText = if ($signing.CertificatePath) { $signing.CertificatePath } else { '(asked with a file dialog)' }
        Write-Host ("[WhatIf] Would sign TimeTracker.Desktop.exe/.dll with {0}" -f $certText) -ForegroundColor DarkGray
        Write-Host ("[WhatIf] Would run: {0} {1}" -f $iscc, $innoScript) -ForegroundColor DarkGray
        Write-Host ("[WhatIf] Would sign the installer in {0}" -f $outputPath) -ForegroundColor DarkGray
        if ($signing.Save) {
            Write-Host ("[WhatIf] Would save the certificate path to {0}" -f $ConfigFile) -ForegroundColor DarkGray
        }
        return
    }

    Write-Host ("Certificate: {0}" -f $signing.CertificatePath) -ForegroundColor Cyan
    $cert = Get-SigningCertificate -Path $signing.CertificatePath
    try {
        if ($signing.Save) {
            Save-SigningConfig -File $ConfigFile -CertificatePath $signing.CertificatePath -TimestampServer $signing.TimestampServer
            Write-Host ("Saved certificate path to {0}" -f $ConfigFile) -ForegroundColor DarkGray
        }

        Invoke-DesktopPublish
        $appFiles = @('TimeTracker.Desktop.exe', 'TimeTracker.Desktop.dll') |
            ForEach-Object { Join-Path $publishPath $_ } |
            Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }
        Invoke-FileSigning -Files $appFiles -Certificate $cert -TimestampServer $signing.TimestampServer

        $info = (Get-Item -LiteralPath (Join-Path $publishPath 'TimeTracker.Desktop.exe')).VersionInfo
        $version = '{0}.{1}.{2}' -f $info.FileMajorPart, $info.FileMinorPart, $info.FileBuildPart
        if ($version -eq '0.0.0') { $version = '1.0.0' }

        New-Item -ItemType Directory -Path $outputPath -Force | Out-Null
        $setup = Join-Path $outputPath "TimeTrackerSetup-$version.exe"
        Remove-Item -LiteralPath $setup -Force -ErrorAction SilentlyContinue
        & $iscc '/Q' "/DAppVersion=$version" "/DSourceDir=$publishPath" "/DOutputDir=$outputPath" $innoScript
        if ($LASTEXITCODE -ne 0) {
            throw "Inno Setup failed (exit $LASTEXITCODE)."
        }
        if (-not (Test-Path -LiteralPath $setup -PathType Leaf)) {
            throw "Inno Setup succeeded but the installer was not found: $setup"
        }
        Invoke-FileSigning -Files $setup -Certificate $cert -TimestampServer $signing.TimestampServer
    }
    finally {
        $cert.Dispose()
    }

    Write-Host ''
    Write-Host ("Installer created: {0}" -f $setup) -ForegroundColor Green
    Write-Host 'Install the public certificate (.cer) as trusted on each PC so the signature is recognized.'
}

function Invoke-NetlifyDeploy {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Frontend folder not found: $Path"
    }
    if (-not (Get-Command netlify -ErrorAction SilentlyContinue)) {
        throw "netlify CLI is not installed or not on PATH. Install with: npm i -g netlify-cli"
    }

    # Run from the repo root so Netlify picks up netlify.toml / .netlify/state.json
    # if they exist. The --dir argument gets the absolute frontend path so it
    # resolves correctly regardless of the caller's working directory.
    $absFrontend = (Resolve-Path -LiteralPath $Path).Path
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    $cmd = @('deploy', '--dir', $absFrontend, '--no-build', '--prod')

    if (-not $PSCmdlet.ShouldProcess("$repoRoot (netlify $($cmd -join ' '))", 'Netlify deploy')) {
        Write-Host ("[WhatIf] Would run: netlify {0} in {1}" -f ($cmd -join ' '), $repoRoot) -ForegroundColor DarkGray
        return $null
    }

    Push-Location -LiteralPath $repoRoot
    try {
        $raw = & netlify @cmd 2>&1
        $exit = $LASTEXITCODE
    }
    finally {
        Pop-Location
    }
    if ($exit -ne 0) {
        throw "netlify deploy failed (exit $exit):`n$raw"
    }

    # Echo netlify's output so the user sees what happened.
    foreach ($line in @($raw | Where-Object { $_ -is [string] })) {
        Write-Host $line
    }

    # Parse the two URL lines netlify prints on success. Either may be missing
    # in older versions or custom output formats, so neither is fatal.
    $productionUrl = $null
    $uniqueUrl = $null
    foreach ($line in @($raw | Where-Object { $_ -is [string] })) {
        if ($null -eq $productionUrl -and $line -match '^Production URL:\s+(?<url>\S+)') {
            $productionUrl = $matches['url']
        }
        elseif ($null -eq $uniqueUrl -and $line -match '^Unique deploy URL:\s+(?<url>\S+)') {
            $uniqueUrl = $matches['url']
        }
    }

    if (-not $productionUrl -and -not $uniqueUrl) {
        Write-Warning "netlify deploy succeeded but no 'Production URL:' / 'Unique deploy URL:' line was found in its output."
    }

    return [pscustomobject]@{
        ProductionUrl = $productionUrl
        UniqueUrl     = $uniqueUrl
        Raw           = ($raw -join "`n")
    }
}

try {
    # Validate mutual exclusivity first.
    if (@(@($UndeployAll.IsPresent, $UndeployOld.IsPresent, [bool]$UndeployId) | Where-Object { $_ }).Count -gt 1) {
        throw "Use only one of -UndeployId, -UndeployOld or -UndeployAll."
    }
    if ($DeploymentId -and $ApiUrl) {
        throw "Cannot specify both -DeploymentId and -ApiUrl."
    }
    if ($BuildDesktop -and ($UndeployId -or $UndeployAll -or $UndeployOld -or $Description -or $DeploymentId -or $ApiUrl)) {
        throw 'Cannot combine -BuildDesktop with another single-shot action.'
    }
    if ($BuildInstaller -and ($BuildDesktop -or $UndeployId -or $UndeployAll -or $UndeployOld -or $Description -or $DeploymentId -or $ApiUrl)) {
        throw 'Cannot combine -BuildInstaller with another single-shot action.'
    }

    # CLI params: single-shot mode (run once, exit). Without them the menu
    # loops until the user picks Exit or presses Esc.
    $singleShot = $UndeployId -or $UndeployAll -or $UndeployOld -or $Description -or $DeploymentId -or $ApiUrl -or $BuildDesktop -or $BuildInstaller
    $mode = $null
    if ($BuildInstaller) {
        $mode = 'Installer'
    } elseif ($BuildDesktop) {
        $mode = 'Desktop'
    } elseif ($UndeployId -or $UndeployAll -or $UndeployOld) {
        $mode = 'Undeploy'
    } elseif ($Description) {
        $mode = 'Deploy'
    } elseif ($DeploymentId -or $ApiUrl) {
        $mode = 'Update'
    }

    while ($true) {
        if (-not $mode) {
            $mode = Show-MainMenu
            if (-not $mode) {
                Write-Host "Cancelled. No changes made." -ForegroundColor Yellow
                exit 2
            }
            if ($mode -eq 'Exit') {
                Write-Host 'Bye.' -ForegroundColor Cyan
                exit 0
            }
        }

        switch ($mode) {
            'Desktop' {
                Invoke-DesktopPublish
            }
            'Installer' {
                Invoke-DesktopInstaller -ConfigFile $SigningConfigFile -CertificatePath $CertificatePath -AllowChange:(-not $singleShot)
            }
            'Update' {
                $url = $null

                if ($DeploymentId) {
                    # Single-shot: pick the given Apps Script deployment and use its URL.
                    $choice = Get-DeploymentById -Path $BackendPath -Id $DeploymentId
                    $url = $choice.Url
                    Write-Host ("Using deployment {0} @{1}" -f $choice.Id, $choice.Version) -ForegroundColor Green
                    Write-Host ("  Desc : {0}" -f $choice.Description)
                    Write-Host ("  URL  : {0}" -f $url)
                    Update-ReleaseInfoSection -File $ReleaseInfoFile -Section 'google-app-script' -Entries @{
                        DeploymentId = $choice.Id
                        Version      = $choice.Version
                        Description  = $choice.Description
                        Url          = $choice.Url
                    }
                }
                elseif ($ApiUrl) {
                    # Single-shot: write the given URL directly.
                    $url = $ApiUrl
                }
                else {
                    # Interactive picker. Named URLs live in the [api-urls] section of release_info.txt.
                    $saved = Read-ReleaseInfoSection -File $ReleaseInfoFile -Section 'api-urls'
                    if (-not $saved) { $saved = @{} }
                    $currentApiUrl = $null
                    if ((Test-Path -LiteralPath $FrontendFile) -and ((Get-Content -LiteralPath $FrontendFile -Raw -Encoding UTF8) -match "const\s+API_URL\s*=\s*'([^']*)';")) {
                        $currentApiUrl = $matches[1]
                    }

                    $options = @()
                    foreach ($name in ($saved.Keys | Sort-Object)) {
                        $mark = if ($saved[$name] -eq $currentApiUrl) { '  (current)' } else { '' }
                        $options += [pscustomobject]@{ Key = 'Saved'; Name = $name; Url = $saved[$name]; Label = "$name -> $($saved[$name])$mark" }
                    }
                    $options += [pscustomobject]@{ Key = 'Local';      Label = 'Local proxy (http://127.0.0.1:8787)' }
                    $options += [pscustomobject]@{ Key = 'Cloudflare'; Label = 'Cloudflare Worker URL (saved for next time)' }
                    $options += [pscustomobject]@{ Key = 'Add';        Label = 'Add a named URL...' }
                    if ($saved.Count -gt 0) {
                        $options += [pscustomobject]@{ Key = 'Remove'; Label = 'Remove a named URL...' }
                    }

                    $title = if ($currentApiUrl) { "Where should API_URL point to? (current: $currentApiUrl)" } else { 'Where should API_URL point to?' }
                    $subChoice = Show-ListPicker -Options $options -Title $title

                    if (-not $subChoice) {
                        Write-Host 'Cancelled. No changes made.' -ForegroundColor Yellow
                    }
                    elseif ($subChoice.Key -eq 'Saved') {
                        $url = $subChoice.Url
                    }
                    elseif ($subChoice.Key -eq 'Add') {
                        $name = (Read-Host 'Name (no spaces, e.g. oppo, worker, local)').Trim()
                        $newUrl = (Read-Host 'URL (http:// or https://)').Trim()
                        if ($name -notmatch '^\S+$') {
                            Write-Host 'Invalid name. It cannot be empty or contain spaces.' -ForegroundColor Yellow
                        }
                        elseif ($newUrl -notmatch '^https?://\S+$') {
                            Write-Host 'Invalid URL. It must start with http:// or https://.' -ForegroundColor Yellow
                        }
                        else {
                            $saved[$name] = $newUrl
                            Update-ReleaseInfoSection -File $ReleaseInfoFile -Section 'api-urls' -Entries $saved
                            Write-Host ("Saved '{0}' -> {1}" -f $name, $newUrl) -ForegroundColor Green
                            if ((Read-Host 'Point API_URL to it now? (y/n)') -eq 'y') {
                                $url = $newUrl
                            }
                        }
                    }
                    elseif ($subChoice.Key -eq 'Remove') {
                        $removeOptions = @($saved.Keys | Sort-Object | ForEach-Object {
                            [pscustomobject]@{ Name = $_; Label = "$_ -> $($saved[$_])" }
                        })
                        $toRemove = Show-ListPicker -Options $removeOptions -Title 'Which named URL should be removed?'
                        if ($toRemove) {
                            $saved.Remove($toRemove.Name)
                            if ($saved.Count -eq 0) {
                                Remove-ReleaseInfoSection -File $ReleaseInfoFile -Section 'api-urls'
                            } else {
                                Update-ReleaseInfoSection -File $ReleaseInfoFile -Section 'api-urls' -Entries $saved
                            }
                            Write-Host ("Removed '{0}'" -f $toRemove.Name) -ForegroundColor Green
                        } else {
                            Write-Host 'Cancelled. No changes made.' -ForegroundColor Yellow
                        }
                    }
                    elseif ($subChoice.Key -eq 'Local') {
                        $url = 'http://127.0.0.1:8787'
                    }
                    elseif ($subChoice.Key -eq 'Cloudflare') {
                        $section = Read-ReleaseInfoSection -File $ReleaseInfoFile -Section 'cloudflare'
                        $url = if ($section) { $section['WorkerUrl'] } else { $null }
                        if ($url) {
                            Write-Host ("Using saved Worker URL: {0}" -f $url) -ForegroundColor Cyan
                        } else {
                            $url = Read-Host 'Paste the Cloudflare Worker URL (e.g. https://tasktime-cors-proxy.<user>.workers.dev)'
                            if ([string]::IsNullOrWhiteSpace($url)) {
                                Write-Host 'Cancelled. No URL provided.' -ForegroundColor Yellow
                                $url = $null
                            }
                        }
                        if ($url) {
                            Update-ReleaseInfoSection -File $ReleaseInfoFile -Section 'cloudflare' -Entries @{ WorkerUrl = $url }
                            Write-Host ("Saved Worker URL to {0}" -f $ReleaseInfoFile) -ForegroundColor Green
                        }
                    }
                }

                if ($url) {
                    Set-ApiUrlInFile -File $FrontendFile -Url $url
                    Write-Host ("Updated API_URL to {0} in {1}" -f $url, $FrontendFile) -ForegroundColor Green
                }
            }
            'Proxy' {
                # Pick the Apps Script deployment this Worker should target. The
                # picked URL is written to wrangler.toml's [vars].TARGET and also
                # passed as a runtime override to this deploy so the new target is
                # live even if the file edit is bypassed for any reason. The first
                # picker row is a no-op sentinel so the user can redeploy without
                # touching wrangler.toml.
                $items = @(Get-SortedDeployments -Path $BackendPath)
                if ($items.Count -eq 0) {
                    Write-Host "No Apps Script deployments available for $BackendPath." -ForegroundColor Yellow
                    break
                }

                $tomlPath = Join-Path $ProxyPath 'wrangler.toml'
                $currentTarget = Get-WranglerTarget -File $tomlPath
                $keepSentinel = [pscustomobject]@{
                    Id          = '<keep>'
                    Version     = ''
                    Description = if ($currentTarget) { "Keep current TARGET ($currentTarget)" } else { 'Keep current TARGET' }
                    Url         = $currentTarget
                }
                $pickerItems = @($keepSentinel) + @($items)

                $choice = Show-Picker -Items $pickerItems -Title "Pick the Apps Script deployment the Worker should target ($BackendPath)"
                if (-not $choice) {
                    Write-Host "Cancelled. No changes made." -ForegroundColor Yellow
                    break
                }

                $keepCurrent = [string]$choice.Id -eq '<keep>'
                $targetUrl = [string]$choice.Url

                Write-Host ''
                if ($keepCurrent) {
                    Write-Host 'Selected : Keep current TARGET' -ForegroundColor Green
                    Write-Host ("Target   : {0}" -f $targetUrl) -ForegroundColor Green
                }
                else {
                    Write-Host ("Selected : {0}" -f $choice.Id) -ForegroundColor Green
                    Write-Host ("Version  : {0}" -f $choice.Version) -ForegroundColor Green
                    Write-Host ("Desc     : {0}" -f $choice.Description) -ForegroundColor Green
                    Write-Host ("Target   : {0}" -f $targetUrl) -ForegroundColor Green
                }
                Write-Host ''

                # Validate the target actually responds so we don't point the Worker
                # at a deployment that has since been undeployed.
                Write-Host ("Validating target {0}..." -f $targetUrl) -ForegroundColor Cyan
                if (-not (Test-AppsScriptDeployment -Url $targetUrl)) {
                    Write-Warning ("Apps Script target {0} did not respond. The deployment may have been undeployed or removed." -f $targetUrl)
                    $yn = Read-Host 'Continue anyway? (y/n)'
                    if ($yn -ne 'y') {
                        Write-Host 'Cancelled.' -ForegroundColor Yellow
                        break
                    }
                }
                else {
                    Write-Host 'Target responded OK.' -ForegroundColor Green
                }
                Write-Host ''

                if (-not $keepCurrent) {
                    Set-WranglerTarget -File $tomlPath -Target $targetUrl
                    Write-Host ("Updated TARGET in {0}" -f $tomlPath) -ForegroundColor Green
                }

                $result = Invoke-WranglerDeploy -ProxyPath $ProxyPath -Target $targetUrl
                if ($result -and $result.WorkerUrl) {
                    Update-ReleaseInfoSection -File $ReleaseInfoFile -Section 'cloudflare' -Entries @{ WorkerUrl = $result.WorkerUrl }
                    Write-Host ("Saved Worker URL to [cloudflare] section of {0}" -f $ReleaseInfoFile) -ForegroundColor Green

                    $yn = Read-Host 'Update API_URL in index.html to this Worker URL? (y/n)'
                    if ($yn -eq 'y') {
                        Set-ApiUrlInFile -File $FrontendFile -Url $result.WorkerUrl
                        Write-Host ("Updated API_URL to {0}" -f $result.WorkerUrl) -ForegroundColor Green
                    }
                }
            }
            'Deploy' {
                # Show the latest deployment before asking for a new description,
                # so the user knows what is currently out there. @HEAD is
                # skipped and the highest versionNumber wins, via clasp's JSON
                # output (more reliable than the text format).
                try {
                    $latest = Get-LatestDeployment -Path $BackendPath
                    Write-Host ''
                    if ($latest) {
                        Write-Host 'Current latest deployment:' -ForegroundColor Cyan
                        Write-Host ("  Id          : {0}" -f $latest.DeploymentId)
                        Write-Host ("  Version     : {0}" -f $latest.VersionNumber)
                        Write-Host ("  Description : {0}" -f $latest.Description)
                    } else {
                        Write-Host 'No existing deployments yet (this will be the first).' -ForegroundColor Yellow
                    }
                    Write-Host ''
                }
                catch {
                    # Don't block the deploy just because listing failed; the
                    # push/deploy calls below will surface a clearer error if
                    # something is actually wrong with the backend setup.
                    Write-Warning ("Could not list current deployments: {0}" -f $_.Exception.Message)
                }

                # CLI mode (-Description passed): value already bound and validated.
                # Menu mode: always prompt, otherwise the previous description
                # gets reused silently. $PSBoundParameters distinguishes both
                # without reassigning to $Description (which would trip
                # [ValidateNotNullOrEmpty()] on the parameter — see
                # https://github.com/PowerShell/PowerShell/issues/14230).
                if (-not $PSBoundParameters.ContainsKey('Description')) {
                    $Description = Read-Host 'Enter a description for the new deployment'
                    if ([string]::IsNullOrWhiteSpace($Description)) {
                        throw 'Description cannot be empty.'
                    }
                }

                $newDep = Invoke-PushDeployment -Path $BackendPath -Description $Description
                if ($newDep) {
                    Write-Host ''
                    Write-Host ("New deployment : {0}" -f $newDep.Id) -ForegroundColor Green
                    Write-Host ("Version        : {0}" -f $newDep.Version) -ForegroundColor Green
                    Write-Host ("Description    : {0}" -f $newDep.Description) -ForegroundColor Green
                    Write-Host ("URL            : {0}" -f $newDep.Url) -ForegroundColor Green
                    Write-Host ''

                    Update-ReleaseInfoSection -File $ReleaseInfoFile -Section 'google-app-script' -Entries @{
                        DeploymentId = $newDep.Id
                        Version      = $newDep.Version
                        Description  = $newDep.Description
                        Url          = $newDep.Url
                    }
                    Write-Host "Updated [google-app-script] section in $ReleaseInfoFile" -ForegroundColor Green

                    $doProxies = $UpdateProxies
                    if (-not $doProxies -and -not $singleShot) {
                        $doProxies = (Read-Host 'Update proxy/ and proxy_oppo/ to this deployment URL? (y/n)') -eq 'y'
                    }
                    if ($doProxies) {
                        Update-ProxyTargets -Url $newDep.Url -ProxyPath $ProxyPath -ProxyOppoPath $ProxyOppoPath
                    }

                    # Refresh the deployments list so the user sees the new version published in Apps Script.
                    Write-Host ''
                    Write-Host 'Current deployments (refreshed):' -ForegroundColor Cyan
                    try {
                        $freshItems = @(Get-SortedDeployments -Path $BackendPath)
                        if ($freshItems.Count -eq 0) {
                            Write-Host "  (none)" -ForegroundColor DarkGray
                        } else {
                            foreach ($item in $freshItems) {
                                $marker = if ([string]$item.Id -eq [string]$newDep.Id) { '  <- new' } else { '' }
                                Write-Host ("  {0,-10} {1}  {2}{3}" -f $item.Version, $item.Id, $item.Description, $marker)
                            }
                        }
                    }
                    catch {
                        Write-Warning ("Could not refresh deployments list: {0}" -f $_.Exception.Message)
                    }
                }
            }
            'Undeploy' {
                $protected = Get-ProtectedDeploymentIds -ProxyPath $ProxyPath -ProxyOppoPath $ProxyOppoPath -ReleaseInfoFile $ReleaseInfoFile -FrontendFile $FrontendFile
                $results = $null

                if ($UndeployAll) {
                    Write-Host ("Undeploying ALL versioned deployments from {0}..." -f $BackendPath) -ForegroundColor Cyan
                    $results = Invoke-Undeploy -Path $BackendPath -All -Protected $protected -IncludeProtected
                }
                elseif ($UndeployOld) {
                    Write-Host ("Undeploying every deployment not in use from {0}..." -f $BackendPath) -ForegroundColor Cyan
                    $results = Invoke-Undeploy -Path $BackendPath -All -Protected $protected
                }
                elseif ($UndeployId) {
                    Write-Host ("Undeploying selected deployment(s) from {0}..." -f $BackendPath) -ForegroundColor Cyan
                    $results = Invoke-Undeploy -Path $BackendPath -DeploymentId $UndeployId -Protected $protected -IncludeProtected:$Force
                }
                else {
                    $items = @(Get-SortedDeployments -Path $BackendPath)
                    $versioned = @($items | Where-Object { $_.Version -match '^\d+$' })
                    $old = @($versioned | Where-Object { -not $protected.ContainsKey([string]$_.Id) })

                    $subChoice = Show-ListPicker -Options @(
                        [pscustomobject]@{ Key = 'Old';  Label = ("Undeploy all old deployments, keep the ones in use ({0} to remove)" -f $old.Count) }
                        [pscustomobject]@{ Key = 'Pick'; Label = 'Pick deployments to undeploy (Space to select several)' }
                        [pscustomobject]@{ Key = 'All';  Label = ("Undeploy ALL versioned deployments, including the ones in use ({0})" -f $versioned.Count) }
                    ) -Title 'Undeploy Apps Script deployments'

                    $toRemove = @()
                    $includeProtected = $false
                    if (-not $subChoice) {
                        Write-Host 'Cancelled. No changes made.' -ForegroundColor Yellow
                    }
                    elseif ($subChoice.Key -eq 'Pick') {
                        $pickItems = @($items | ForEach-Object {
                            $lock = if ($_.Version -notmatch '^\d+$') { '@HEAD, read-only' }
                                    elseif ($protected.ContainsKey([string]$_.Id)) { 'in use: ' + $protected[[string]$_.Id] }
                                    else { '' }
                            [pscustomobject]@{ Id = $_.Id; Version = $_.Version; Description = $_.Description; Url = $_.Url; Locked = $lock }
                        })
                        $picked = Show-MultiPicker -Items $pickItems -Title "Select deployments to undeploy ($BackendPath)"
                        if ($null -eq $picked) {
                            Write-Host 'Cancelled. No changes made.' -ForegroundColor Yellow
                        } elseif (@($picked).Count -eq 0) {
                            Write-Host 'Nothing selected. No changes made.' -ForegroundColor Yellow
                        } else {
                            $toRemove = @($picked)
                        }
                    }
                    elseif ($subChoice.Key -eq 'Old') {
                        $toRemove = $old
                        if ($toRemove.Count -eq 0) {
                            Write-Host 'No old deployments to remove: every versioned deployment is in use.' -ForegroundColor Yellow
                        }
                    }
                    else {
                        $toRemove = $versioned
                        $includeProtected = $true
                        if ($toRemove.Count -eq 0) {
                            Write-Host 'No versioned deployments to remove.' -ForegroundColor Yellow
                        }
                    }

                    if ($toRemove.Count -gt 0) {
                        Write-Host ''
                        Write-Host ("About to undeploy {0} deployment(s):" -f $toRemove.Count) -ForegroundColor Yellow
                        foreach ($d in $toRemove) {
                            $tag = if ($protected.ContainsKey([string]$d.Id)) { '  <-- IN USE: ' + $protected[[string]$d.Id] } else { '' }
                            Write-Host ("  @{0,-5} {1,-12} {2}{3}" -f $d.Version, $d.Description, $d.Id, $tag) -ForegroundColor Yellow
                        }
                        $kept = @($versioned | Where-Object { $protected.ContainsKey([string]$_.Id) -and -not $includeProtected })
                        if ($kept.Count -gt 0) {
                            Write-Host 'Kept (in use):' -ForegroundColor Green
                            foreach ($d in $kept) {
                                Write-Host ("  @{0,-5} {1,-12} {2}  ({3})" -f $d.Version, $d.Description, $d.Id, $protected[[string]$d.Id]) -ForegroundColor Green
                            }
                        }
                        if ($includeProtected -and @($toRemove | Where-Object { $protected.ContainsKey([string]$_.Id) }).Count -gt 0) {
                            Write-Host ''
                            Write-Host 'WARNING: deployments marked IN USE back the live app (Worker TARGET / API_URL).' -ForegroundColor Red
                            Write-Host '         Removing them breaks production until you deploy a new version.' -ForegroundColor Red
                        }
                        Write-Host ''
                        $confirm = Read-Host "Type 'yes' to confirm undeploy"
                        if ($confirm -ne 'yes') {
                            Write-Host 'Cancelled. No changes made.' -ForegroundColor Yellow
                        } else {
                            $results = Invoke-Undeploy -Path $BackendPath -DeploymentId @($toRemove | ForEach-Object { [string]$_.Id }) -Protected $protected -IncludeProtected:$includeProtected
                        }
                    }
                }

                if ($null -ne $results) {
                    $allOk = Complete-Undeploy -Results $results -ReleaseInfoFile $ReleaseInfoFile
                    if (-not $allOk) {
                        $msg = 'Some deployments could not be undeployed (see summary above).'
                        if ($singleShot) { throw $msg }
                        Write-Warning $msg
                    }
                }
            }
            'Localhost' {
                $frontendFolder = Split-Path -Path $FrontendFile -Parent
                Start-LocalhostServer -FrontendPath $frontendFolder
            }
            'ProxyDev' {
                Start-LocalProxy -ProxyPath $ProxyPath -FrontendFile $FrontendFile
            }
            'SyncProxies' {
                $items = @(Get-SortedDeployments -Path $BackendPath)
                if ($items.Count -eq 0) {
                    Write-Host "No Apps Script deployments available for $BackendPath." -ForegroundColor Yellow
                    break
                }
                $choice = Show-Picker -Items $items -Title 'Pick the Apps Script deployment for proxy/ and proxy_oppo/'
                if (-not $choice) {
                    Write-Host 'Cancelled. No changes made.' -ForegroundColor Yellow
                    break
                }
                Write-Host ("Target : {0}" -f $choice.Url) -ForegroundColor Cyan
                Update-ProxyTargets -Url $choice.Url -ProxyPath $ProxyPath -ProxyOppoPath $ProxyOppoPath
            }
            'Seed' {
                Invoke-SeedReleaseInfo -BackendPath $BackendPath -ProxyPath $ProxyPath -File $ReleaseInfoFile
                Write-Host "Done. See $ReleaseInfoFile" -ForegroundColor Green
            }
            'Netlify' {
                $frontendFolder = Split-Path -Path $FrontendFile -Parent
                $result = Invoke-NetlifyDeploy -Path $frontendFolder
                if ($result) {
                    Write-Host ''
                    if ($result.ProductionUrl) {
                        Write-Host ("Production URL : {0}" -f $result.ProductionUrl) -ForegroundColor Green
                    }
                    if ($result.UniqueUrl) {
                        Write-Host ("Unique URL     : {0}" -f $result.UniqueUrl) -ForegroundColor Green
                    }
                    Write-Host ''

                    Update-ReleaseInfoSection -File $ReleaseInfoFile -Section 'netlify' -Entries @{
                        ProductionUrl = $result.ProductionUrl
                        UniqueUrl     = $result.UniqueUrl
                    }
                    Write-Host "Updated [netlify] section in $ReleaseInfoFile" -ForegroundColor Green
                }
            }
        }

        if ($singleShot) {
            break
        }

        Write-Host ''
        Write-Host 'Press any key to return to the menu (Esc to exit)...' -ForegroundColor DarkGray
        $null = [Console]::ReadKey($true)
        $mode = $null
    }
}
catch {
    $err = $_
    Write-Host ("Error: " + $err.Exception.Message) -ForegroundColor Red
    if ($err.InvocationInfo) {
        Write-Host ("At line {0}: {1}" -f $err.InvocationInfo.ScriptLineNumber, $err.InvocationInfo.Line.Trim()) -ForegroundColor DarkGray
    }
    if ($err.ScriptStackTrace) {
        Write-Host ("Stack: {0}" -f $err.ScriptStackTrace) -ForegroundColor DarkGray
    }
    exit 1
}
