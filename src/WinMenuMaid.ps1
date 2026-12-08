param([string]$ElevatedRequest)

Set-StrictMode -Version 2
$script:WinMenuMaidScriptPath = $PSCommandPath
$script:AppVersion = '0.1.1'
$script:ProjectUrl = 'https://github.com/yafp/WinMenuMaid'
$script:LicenseUrl = 'https://github.com/yafp/WinMenuMaid/blob/main/LICENSE'

# Identifies the application in the event data when using the shared source.
function Format-AppEventMessage {
    param([string]$Message)
    return "Application: WinMenuMaid`r`nVersion: $script:AppVersion`r`n$Message"
}

# Writes an application event without requiring registration of a new source.
function Write-AppEvent {
    param([string]$Message, [System.Diagnostics.EventLogEntryType]$Type)
    try {
        [System.Diagnostics.EventLog]::WriteEntry('Application', (Format-AppEventMessage $Message), $Type, 1000)
    } catch {
        $warning = "WinMenuMaid could not write to the Application event log:`n$($_.Exception.Message)"
        if ('System.Windows.Forms.MessageBox' -as [type]) {
            [void][System.Windows.Forms.MessageBox]::Show($warning, 'WinMenuMaid')
        } else {
            Write-Warning $warning
        }
    }
}

# Reports an application error to the event log.
function Write-AppError {
    param([string]$Message)
    Write-AppEvent $Message ([System.Diagnostics.EventLogEntryType]::Error)
}

# Opens the 64-bit registry hive for the requested root.
function Get-RegistryRoot {
    param([Microsoft.Win32.RegistryHive]$Hive)
    [Microsoft.Win32.RegistryKey]::OpenBaseKey($Hive, [Microsoft.Win32.RegistryView]::Registry64)
}

# Extracts a local executable path from a registered command.
function Get-ExecutablePath {
    param([string]$Command)
    if ([string]::IsNullOrWhiteSpace($Command)) { return $null }
    $command = [Environment]::ExpandEnvironmentVariables($Command.Trim())
    if ($command -match '^"([^"]+)"') {
        $path = $Matches[1]
    } elseif ($command -match '^(\S+)') {
        $path = $Matches[1]
    } else {
        return $null
    }
    if ($path -notmatch '^[a-zA-Z]:\\') { return $null }
    return $path
}

# Reads the company name from a file's version metadata.
function Get-Publisher {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path) -or $Path -notmatch '^[a-zA-Z]:\\') { return $null }
    if (-not [System.IO.File]::Exists($Path)) { return $null }
    $company = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($Path).CompanyName
    if ([string]::IsNullOrWhiteSpace($company)) { return $null }
    return $company.Trim()
}

# Resolves a shell handler CLSID to its registered module path.
function Get-HandlerFile {
    param([string]$Clsid)
    foreach ($hive in @([Microsoft.Win32.RegistryHive]::CurrentUser, [Microsoft.Win32.RegistryHive]::LocalMachine)) {
        $root = Get-RegistryRoot $hive
        try {
            $key = $root.OpenSubKey("Software\Classes\CLSID\$Clsid\InprocServer32")
            if ($null -ne $key) {
                try {
                    $value = $key.GetValue('', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                    if ($value -is [string] -and -not [string]::IsNullOrWhiteSpace($value)) {
                        return [Environment]::ExpandEnvironmentVariables($value.Trim().Trim('"'))
                    }
                } finally { $key.Dispose() }
            }
        } finally { $root.Dispose() }
    }
    return $null
}

# Returns validation problems found on a menu entry.
function Get-BrokenReasons {
    param($Entry)
    $reasons = New-Object 'System.Collections.Generic.List[string]'
    if ($Entry.Type -eq 'Verb') {
        if ($null -eq $Entry.Command -or [string]::IsNullOrWhiteSpace($Entry.Command)) {
            $reasons.Add('Empty command')
        } else {
            $file = Get-ExecutablePath $Entry.Command
            if ([string]::IsNullOrWhiteSpace($file)) {
                $reasons.Add('Invalid command')
            } elseif (-not [System.IO.File]::Exists($file)) {
                $reasons.Add('Missing executable')
                $reasons.Add('Application no longer installed')
            }
        }
    } elseif ($Entry.Type -eq 'Handler') {
        if ($null -eq $Entry.RegisteredValue -or
            $Entry.RegisteredValue -notmatch '^(-?)(\{[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\})$') {
            $reasons.Add('Invalid CLSID registration')
        } else {
            $clsid = $Matches[2]
            $file = $Entry.File
            if ([string]::IsNullOrWhiteSpace($file)) {
                $file = Get-HandlerFile $clsid
            }
            if ([string]::IsNullOrWhiteSpace($file)) {
                $reasons.Add('Invalid CLSID registration')
            } elseif (-not [System.IO.File]::Exists($file)) {
                $reasons.Add('Missing DLL')
            }
        }
    }
    return @($reasons)
}

# Maps a registry location to its concise scope label.
function Get-ShellScopeBadge {
    param([string]$Location)
    switch -Regex ($Location) {
        '^Directory\\Background$' { return 'BACKGROUND' }
        '^Desktop$' { return 'DESKTOP' }
        '^Drive$' { return 'DRIVES' }
        '^Directory$|^Folder$|^Folders$' { return 'FOLDER(S)' }
        '^\*$|^AllFilesystemObjects$|^AllFiles$' { return 'ALL FILES' }
        '(^|\\)(File|Files)$' { return 'FILES' }
        default { return 'DIRECTORIES' }
    }
}

# Enumerates effective entries and reports permission-denied records or registry branches.
function Get-MenuEntries {
    $entries = New-Object 'System.Collections.Generic.List[object]'
    $warnings = New-Object 'System.Collections.Generic.List[object]'
    $skipped = 0
    $publisherCache = @{}
    $handlerCache = @{}
    $userRoot = Get-RegistryRoot ([Microsoft.Win32.RegistryHive]::CurrentUser)
    try {
        foreach ($hive in @([Microsoft.Win32.RegistryHive]::CurrentUser, [Microsoft.Win32.RegistryHive]::LocalMachine)) {
            $root = $null
            try {
                $root = Get-RegistryRoot $hive
                $classes = $root.OpenSubKey('Software\Classes')
                if ($null -eq $classes) { continue }
                try {
                    foreach ($class in $classes.GetSubKeyNames()) {
                        if ($class -in @('CLSID', 'Interface', 'AppID', 'TypeLib', 'WOW6432Node')) { continue }
                        $locations = @($class)
                        if ($class -eq 'Directory') { $locations += 'Directory\Background' }
                        foreach ($location in $locations) {
                            foreach ($kind in @('Verb', 'Handler')) {
                                $parentPath = if ($kind -eq 'Verb') {
                                    "Software\Classes\$location\shell"
                                } else {
                                    "Software\Classes\$location\shellex\ContextMenuHandlers"
                                }
                                $parent = $null
                                try {
                                    $parent = $root.OpenSubKey($parentPath)
                                    if ($null -eq $parent) { continue }
                                    foreach ($name in $parent.GetSubKeyNames()) {
                                        $path = "$parentPath\$name"
                                        $key = $null
                                        try {
                                            if ($hive -eq [Microsoft.Win32.RegistryHive]::LocalMachine) {
                                                $override = $userRoot.OpenSubKey($path)
                                                if ($null -ne $override) { $override.Dispose(); continue }
                                            }
                                            $key = $root.OpenSubKey($path)
                                            if ($null -eq $key) { continue }
                                            $enabled = $true
                                            $command = $null
                                            $value = $null
                                            if ($kind -eq 'Verb') {
                                                if ($key.GetValueNames() -contains 'ProgrammaticAccessOnly') { continue }
                                                $commandKey = $key.OpenSubKey('command')
                                                if ($null -ne $commandKey) {
                                                    try { $command = $commandKey.GetValue('') } finally { $commandKey.Dispose() }
                                                }
                                                if ($command -isnot [string]) { $command = $null }
                                                $file = Get-ExecutablePath $command
                                                $enabled = $key.GetValueNames() -notcontains 'LegacyDisable'
                                            } else {
                                                $value = $key.GetValue('', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                                                if ($value -isnot [string]) { $value = $null }
                                                if ($value -match '^(-?)(\{[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\})$') {
                                                    $enabled = $Matches[1] -eq ''
                                                    $clsid = $Matches[2]
                                                    if (-not $handlerCache.ContainsKey($clsid)) {
                                                        $handlerCache[$clsid] = Get-HandlerFile $clsid
                                                    }
                                                    $file = $handlerCache[$clsid]
                                                } else {
                                                    $enabled = $true
                                                    $file = $null
                                                }
                                            }
                                            $fileKey = [string]$file
                                            if (-not $publisherCache.ContainsKey($fileKey)) {
                                                $publisherCache[$fileKey] = Get-Publisher $file
                                            }
                                            $publisher = $publisherCache[$fileKey]
                                            $unidentified = $null -eq $publisher
                                            $entry = [pscustomobject]@{
                                                Name = $name; Location = $location; Publisher = $publisher
                                                Type = $kind; Hive = $hive; Path = $path; Enabled = $enabled
                                                File = $file; Command = $command; RegisteredValue = $value
                                                IsUnidentified = $unidentified
                                            }
                                            $entry | Add-Member -NotePropertyName BrokenReasons -NotePropertyValue @(Get-BrokenReasons $entry)
                                            $entries.Add($entry)
                                            if ($unidentified) { $skipped++ }
                                        } catch [System.UnauthorizedAccessException], [System.Security.SecurityException] {
                                            $warnings.Add([pscustomobject]@{ Hive = $hive; Path = $path; Message = $_.Exception.Message })
                                        } finally { if ($null -ne $key) { $key.Dispose() } }
                                    }
                                } catch [System.UnauthorizedAccessException], [System.Security.SecurityException] {
                                    $warnings.Add([pscustomobject]@{ Hive = $hive; Path = $parentPath; Message = $_.Exception.Message })
                                } finally { if ($null -ne $parent) { $parent.Dispose() } }
                            }
                        }
                    }
                } finally { $classes.Dispose() }
            } catch [System.UnauthorizedAccessException], [System.Security.SecurityException] {
                $warnings.Add([pscustomobject]@{ Hive = $hive; Path = 'Software\Classes'; Message = $_.Exception.Message })
            } finally { if ($null -ne $root) { $root.Dispose() } }
        }
    } finally { $userRoot.Dispose() }
    return [pscustomobject]@{ Entries = $entries; Unidentified = $skipped; Warnings = @($warnings.ToArray()) }
}

# Fixes the Enabled column to its header text plus one character.
function Set-EnabledColumnWidth {
    param($Column, $HeaderFont)
    $flags = [System.Windows.Forms.TextFormatFlags]::NoPadding -bor [System.Windows.Forms.TextFormatFlags]::NoPrefix
    $width = [System.Windows.Forms.TextRenderer]::MeasureText(
        "$($Column.HeaderText)M", $HeaderFont, [System.Drawing.Size]::Empty, $flags).Width
    $Column.AutoSizeMode = 'None'
    $Column.Width = $width
    $Column.MinimumWidth = $width
    $Column.Resizable = 'False'
}

# Keeps compact columns out of continuous autosizing while rows are changing.
function Set-CompactColumnWidth {
    param($Column)
    $Column.MinimumWidth = 5
    $Column.AutoSizeMode = 'None'
}

# Measures compact columns once after a completed population or filter pass.
function Update-CompactColumnWidths {
    param($Grid)
    foreach ($column in $Grid.Columns) {
        if ($column.Visible -and $column.HeaderText -in @('Scope', 'Access', 'Location')) {
            $Grid.AutoResizeColumn($column.Index, [System.Windows.Forms.DataGridViewAutoSizeColumnMode]::AllCells)
        }
    }
}

# Enables or disables a menu entry after validating its registry state and logs the change.
function Set-MenuEntryEnabled {
    param($Entry, [bool]$Enabled)
    $root = Get-RegistryRoot $Entry.Hive
    try {
        $key = $root.OpenSubKey($Entry.Path, $true)
        if ($null -eq $key) { throw "Registry key no longer exists or cannot be opened: $($Entry.Path)" }
        try {
            if ($Entry.Type -eq 'Verb') {
                $current = $key.GetValueNames() -notcontains 'LegacyDisable'
                if ($current -ne $Entry.Enabled) { throw 'The entry changed since it was loaded. Refresh and try again.' }
                $commandKey = $key.OpenSubKey('command')
                if ($null -eq $commandKey) { throw 'The entry changed since it was loaded. Refresh and try again.' }
                try { $command = $commandKey.GetValue('') } finally { $commandKey.Dispose() }
                if ($command -cne $Entry.Command) { throw 'The entry changed since it was loaded. Refresh and try again.' }
                if ($Enabled) {
                    $key.DeleteValue('LegacyDisable')
                } else {
                    $key.SetValue('LegacyDisable', '', [Microsoft.Win32.RegistryValueKind]::String)
                }
            } elseif ($Entry.Type -eq 'Handler') {
                $value = $key.GetValue('', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                if ($value -isnot [string] -or $value -cne $Entry.RegisteredValue -or
                    $value -notmatch '^(-?)(\{[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\})$') {
                    throw 'The handler value is no longer a recognizable CLSID. Refresh and try again.'
                }
                $current = $Matches[1] -eq ''
                $clsid = $Matches[2]
                if ($current -ne $Entry.Enabled) { throw 'The entry changed since it was loaded. Refresh and try again.' }
                $newValue = if ($Enabled) { $clsid } else { "-$clsid" }
                $key.SetValue('', $newValue, $key.GetValueKind(''))
                $Entry.RegisteredValue = $newValue
            } else {
                throw "Unsupported entry type: $($Entry.Type)"
            }
        } finally { $key.Dispose() }
    } finally { $root.Dispose() }
    $action = if ($Enabled) { 'Enabled' } else { 'Disabled' }
    Write-AppEvent "$action $($Entry.Hive)\$($Entry.Path) ($($Entry.Type))." ([System.Diagnostics.EventLogEntryType]::Information)
}

# Decodes and validates a request passed to an elevated process.
function ConvertFrom-ElevatedRequest {
    param([string]$Request)
    $json = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Request))
    $data = ConvertFrom-Json -InputObject $json -ErrorAction Stop
    $batchProperty = $data.PSObject.Properties['Batch']
    if ($null -ne $batchProperty -and $null -ne $batchProperty.Value) {
        $results = New-Object 'System.Collections.Generic.List[object]'
        foreach ($item in @($data.Batch)) {
            $encoded = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes(($item | ConvertTo-Json -Compress)))
            $results.Add((ConvertFrom-ElevatedRequest $encoded))
        }
        $array = New-Object 'object[]' $results.Count
        $results.CopyTo($array, 0)
        return $array
    }
    if ($data.Path -isnot [string] -or $data.Type -isnot [string] -or
        $data.PreviousEnabled -isnot [bool] -or $data.Enabled -isnot [bool] -or
        $data.PreviousEnabled -eq $data.Enabled) {
        throw 'Invalid elevation request.'
    }
    $base = '^Software\\Classes\\(?:[^\\]+|Directory\\Background)\\'
    if ($data.Type -eq 'Verb') {
        if ($data.Path -notmatch ($base + 'shell\\[^\\]+\z') -or
            $data.Command -isnot [string] -or [string]::IsNullOrWhiteSpace($data.Command)) {
            throw 'Invalid registry verb request.'
        }
    } elseif ($data.Type -eq 'Handler') {
        if ($data.Path -notmatch ($base + 'shellex\\ContextMenuHandlers\\[^\\]+\z') -or
            $data.RegisteredValue -isnot [string] -or
            $data.RegisteredValue -notmatch '^(-?)(\{[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\})$' -or
            (($Matches[1] -eq '') -ne $data.PreviousEnabled)) {
            throw 'Invalid registry handler request.'
        }
    } else {
        throw 'Unsupported elevation request type.'
    }
    return [pscustomobject]@{
        Entry = [pscustomobject]@{
            Hive = [Microsoft.Win32.RegistryHive]::LocalMachine
            Path = $data.Path; Type = $data.Type; Enabled = $data.PreviousEnabled
            Command = $data.Command; RegisteredValue = $data.RegisteredValue
        }
        Enabled = $data.Enabled
    }
}

# Applies one machine-wide menu-entry change through an elevated process.
function Set-MenuEntryElevated {
    param($Entry, [bool]$Enabled)
    if ($Entry.Hive -ne [Microsoft.Win32.RegistryHive]::LocalMachine) {
        throw 'Only machine-wide entries can be changed through elevation.'
    }
    $request = @{
        Path = $Entry.Path; Type = $Entry.Type; PreviousEnabled = $Entry.Enabled
        Enabled = $Enabled; Command = $Entry.Command; RegisteredValue = $Entry.RegisteredValue
    } | ConvertTo-Json -Compress
    $encoded = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($request))
    $arguments = @('-NoProfile', '-NonInteractive', '-STA', '-File',
        ('"{0}"' -f $script:WinMenuMaidScriptPath), '-ElevatedRequest', $encoded)
    try {
        $process = Start-Process -FilePath (Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe') `
            -ArgumentList $arguments -Verb RunAs -WindowStyle Hidden -Wait -PassThru -ErrorAction Stop
    } catch {
        $exception = $_.Exception
        while ($null -ne $exception) {
            if ($exception -is [System.ComponentModel.Win32Exception] -and $exception.NativeErrorCode -eq 1223) {
                return $false
            }
            $exception = $exception.InnerException
        }
        throw
    }
    try {
        if ($process.ExitCode -ne 0) { throw "The elevated update failed (exit code $($process.ExitCode))." }
    } finally { $process.Dispose() }
    if ($Entry.Type -eq 'Handler') {
        $registeredValue = [string]$Entry.RegisteredValue
        $clsid = if ([string]::IsNullOrWhiteSpace($registeredValue)) { '' } else { $registeredValue.TrimStart('-') }
        if (-not [string]::IsNullOrWhiteSpace($clsid)) {
            $Entry.RegisteredValue = if ($Enabled) { $clsid } else { "-$clsid" }
        }
    }
    return $true
}

# Applies multiple machine-wide menu-entry changes through one elevated process.
function Set-MenuEntriesElevated {
    param($Entries, [bool]$Enabled)
    $eligible = @($Entries | Where-Object {
        $_.Hive -eq [Microsoft.Win32.RegistryHive]::LocalMachine -and $_.Enabled -ne $Enabled
    })
    if ($eligible.Count -eq 0) { return $true }
    $requests = foreach ($entry in $eligible) {
        @{
            Path = $entry.Path; Type = $entry.Type; PreviousEnabled = $entry.Enabled
            Enabled = $Enabled; Command = $entry.Command; RegisteredValue = $entry.RegisteredValue
        }
    }
    $payload = @{ Batch = @($requests) } | ConvertTo-Json -Compress -Depth 5
    $encoded = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($payload))
    $arguments = @('-NoProfile', '-NonInteractive', '-STA', '-File',
        ('"{0}"' -f $script:WinMenuMaidScriptPath), '-ElevatedRequest', $encoded)
    try {
        $process = Start-Process -FilePath (Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe') `
            -ArgumentList $arguments -Verb RunAs -WindowStyle Hidden -Wait -PassThru -ErrorAction Stop
    } catch {
        $exception = $_.Exception
        while ($null -ne $exception) {
            if ($exception -is [System.ComponentModel.Win32Exception] -and $exception.NativeErrorCode -eq 1223) {
                return $false
            }
            $exception = $exception.InnerException
        }
        throw
    }
    try {
        if ($process.ExitCode -ne 0) { throw "The elevated update failed (exit code $($process.ExitCode))." }
    } finally { $process.Dispose() }
    foreach ($entry in $eligible) {
        if ($entry.Type -eq 'Handler') {
            $registeredValue = [string]$entry.RegisteredValue
            $clsid = if ([string]::IsNullOrWhiteSpace($registeredValue)) { '' } else { $registeredValue.TrimStart('-') }
            if (-not [string]::IsNullOrWhiteSpace($clsid)) {
                $entry.RegisteredValue = if ($Enabled) { $clsid } else { "-$clsid" }
            }
        }
        $entry.Enabled = $Enabled
    }
    return $true
}

# Converts a cell value to the text used by menu filters.
function Get-MenuCellFilterValue {
    param($Cell)
    if ($Cell.Value -is [bool]) {
        if ($Cell.Value) { return 'Enabled' }
        return 'Disabled'
    }
    return [string]$Cell.Value
}

# Returns distinct filter values for a grid column, including deferred entries.
function Get-ColumnFilterValues {
    param($Grid, [int]$ColumnIndex, [object[]]$AdditionalEntries = @())
    $values = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($row in $Grid.Rows) {
        [void]$values.Add((Get-MenuCellFilterValue $row.Cells[$ColumnIndex]))
    }
    foreach ($entry in $AdditionalEntries) {
        $rowValues = Get-MenuRowValues $entry $entry.Access
        $value = $rowValues[$ColumnIndex]
        if ($value -is [bool]) { $value = if ($value) { 'Enabled' } else { 'Disabled' } }
        [void]$values.Add([string]$value)
    }
    return @($values | Sort-Object)
}

# Builds the displayed cell values for a menu entry.
function Get-MenuRowValues {
    param($Entry, [string]$Access)
    if ($Entry.Hive -eq [Microsoft.Win32.RegistryHive]::CurrentUser) {
        $scope = 'Current user'
        $hive = 'HKEY_CURRENT_USER'
    } else {
        $scope = 'Machine'
        $hive = 'HKEY_LOCAL_MACHINE'
    }
    $accessText = switch ($Access) {
        'Direct' { 'Editable' }
        'Elevated' { 'Requires UAC' }
        'ReadOnly' { 'Read-only: registry write denied' }
        default { throw "Invalid entry access: $Access" }
    }
    $registeredValue = [string]$Entry.RegisteredValue
    $clsid = if ($Entry.Type -eq 'Handler' -and -not [string]::IsNullOrWhiteSpace($registeredValue)) {
        $registeredValue.TrimStart('-')
    } else {
        ''
    }
    $locationBadge = Get-ShellScopeBadge $Entry.Location
    $publisher = if ([string]::IsNullOrWhiteSpace($Entry.Publisher)) {
        'Unidentified'
    } else {
        "$($Entry.Publisher) (unverified)"
    }
    return ,@(
        $Entry.Enabled, $Entry.Name, $locationBadge, $publisher, $Entry.Type, $scope,
        $Entry.File, "$hive\$($Entry.Path)", $Entry.Command, $clsid, $accessText
    )
}

# Returns cached global-search text for a row, building it when needed or requested.
function Get-MenuRowSearchText {
    param($Row, [switch]$Refresh)
    if (-not $Refresh -and $null -ne $Row.Tag -and $null -ne $Row.Tag.PSObject.Properties['SearchText']) {
        return [string]$Row.Tag.SearchText
    }
    $values = foreach ($cell in $Row.Cells) {
        $text = [string]$cell.Value
        if ($cell.Value -is [bool]) {
            $text += if ($cell.Value) { ' enabled' } else { ' disabled' }
        }
        $text
    }
    $searchText = $values -join "`n"
    if ($null -ne $Row.Tag) {
        $Row.Tag | Add-Member -NotePropertyName SearchText -NotePropertyValue $searchText -Force
    }
    return $searchText
}

# Matches characters in order within one cell, with * and ? as wildcards.
function Test-GlobalSearch {
    param([string]$Text, [string]$Search)
    if (-not $Search.Contains('*') -and -not $Search.Contains('?') -and -not $Search.Contains("`n") -and
        $Text.IndexOf($Search, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    $characters = $Search.ToCharArray()
    foreach ($field in $Text.Split([char]"`n")) {
        $position = 0
        $matched = $true
        foreach ($character in $characters) {
            if ($character -eq '*') { continue }
            if ($character -eq '?') {
                if ($position -ge $field.Length) { $matched = $false; break }
                $position++
            } else {
                $position = $field.IndexOf([string]$character, $position, [StringComparison]::OrdinalIgnoreCase)
                if ($position -lt 0) { $matched = $false; break }
                $position++
            }
        }
        if ($matched) { return $true }
    }
    return $false
}

# Creates one fully styled menu entry row without adding it to the grid.
function New-MenuEntryGridRow {
    param($Grid, $Entry)
    $row = New-Object System.Windows.Forms.DataGridViewRow
    $row.CreateCells($Grid, (Get-MenuRowValues $Entry $Entry.Access))
    $row.Tag = $Entry
    $row.Cells[1].ToolTipText = $Entry.File
    $row.Cells[3].ToolTipText = 'Company name from file metadata; publisher identity is not verified.'
    Set-MenuRowAccess $row $Entry.Access $Entry.AccessReason
    Set-MenuRowBroken $row
    $null = Get-MenuRowSearchText $row -Refresh
    return $row
}

# Adds a contiguous range of styled menu rows to the grid in one operation.
function Add-MenuEntryRows {
    param($Grid, [object[]]$Entries, [int]$StartIndex, [int]$Count)
    if ($Count -le 0) { return }
    $rows = New-Object 'System.Collections.Generic.List[System.Windows.Forms.DataGridViewRow]'
    $endIndex = $StartIndex + $Count
    for ($index = $StartIndex; $index -lt $endIndex; $index++) {
        $rows.Add((New-MenuEntryGridRow $Grid $Entries[$index]))
    }
    $Grid.Rows.AddRange($rows.ToArray())
}

# Adds small row batches until the UI time budget expires, returning the next index.
function Add-MenuEntryRowsSlice {
    param($Grid, [object[]]$Entries, [int]$StartIndex, [int]$BudgetMilliseconds = 15)
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $next = $StartIndex
    while ($next -lt $Entries.Count) {
        $count = [Math]::Min(5, $Entries.Count - $next)
        Add-MenuEntryRows $Grid $Entries $next $count
        $next += $count
        if ($watch.Elapsed.TotalMilliseconds -ge $BudgetMilliseconds) { break }
    }
    return $next
}

# Selects deferred records that are requested but do not already have a grid row.
function Get-PendingMenuEntries {
    param($Grid, [object[]]$Entries, [bool]$ShowMicrosoft, [bool]$ShowUnidentified)
    $present = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($row in $Grid.Rows) { [void]$present.Add("$($row.Tag.Hive)\$($row.Tag.Path)") }
    foreach ($entry in $Entries) {
        if (-not $ShowUnidentified -and $entry.IsUnidentified) { continue }
        if (-not $ShowMicrosoft -and $entry.Publisher -eq 'Microsoft Corporation') { continue }
        if (-not $present.Contains("$($entry.Hive)\$($entry.Path)")) { $entry }
    }
}

# Adds one fully styled menu entry row.
function Add-MenuEntryRow {
    param($Grid, $Entry)
    $Grid.Rows.AddRange([System.Windows.Forms.DataGridViewRow[]]@((New-MenuEntryGridRow $Grid $Entry)))
}

# Returns the registry path only when exactly one selected row has one.
function Get-SelectedRegistryPath {
    param($Grid)
    if ($Grid.SelectedRows.Count -ne 1) { return $null }
    $path = [string]$Grid.SelectedRows[0].Cells[7].Value
    if ([string]::IsNullOrWhiteSpace($path)) { return $null }
    return $path
}

# Returns the file path only when exactly one selected row has one.
function Get-SelectedMenuFilePath {
    param($Grid)
    if ($Grid.SelectedRows.Count -ne 1 -or $null -eq $Grid.SelectedRows[0].Tag) { return $null }
    $path = [string]$Grid.SelectedRows[0].Tag.File
    if ([string]::IsNullOrWhiteSpace($path)) { return $null }
    return $path
}

# Opens the containing directory of a registered file in a new Explorer window.
function Open-MenuFileDirectory {
    param([string]$Path)
    if ($Path -notmatch '^(?:[a-zA-Z]:\\|\\\\[^\\]+\\[^\\]+\\)' -or $Path.Contains('"')) {
        throw 'The selected file path is not an absolute Windows file path.'
    }
    $directory = [System.IO.Path]::GetDirectoryName($Path)
    if ([string]::IsNullOrWhiteSpace([System.IO.Path]::GetFileName($Path)) -or
        [string]::IsNullOrWhiteSpace($directory) -or -not [System.IO.Directory]::Exists($directory)) {
        throw "The selected file's containing directory does not exist: $directory"
    }
    Start-Process -FilePath (Join-Path $env:WINDIR 'explorer.exe') -ArgumentList ('/n,"{0}"' -f $directory) -ErrorAction Stop | Out-Null
}

# Asks whether broken-record search should include all publishers and clear other filters.
function Show-BrokenRecordsPrompt {
    param($Owner)
    [System.Windows.Forms.MessageBox]::Show(
        $Owner, "Include all detected records, including Microsoft and unidentified publishers, and clear other filters before searching?`n`nChoose No to keep the current filters.",
        'Search broken records', [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Question)
}

# Confirms the requested bulk state change and lists the eligible entries.
function Show-MenuBulkConfirmation {
    param($Owner, [bool]$Enabled, $Rows)
    $verb = if ($Enabled) { 'Enable' } else { 'Disable' }
    $list = ($Rows | ForEach-Object { "- $($_.Tag.Name) [$($_.Tag.Location)]" }) -join "`n"
    [System.Windows.Forms.MessageBox]::Show(
        $Owner, "$verb the following $($Rows.Count) selected item(s)?`n`n$list",
        "$verb selected entries", [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Warning)
}

# Opens a selected local registry key in a new Registry Editor instance.
function Open-RegistryEditor {
    param([string]$Path)
    if ($Path -notmatch '^(HKEY_CURRENT_USER|HKEY_LOCAL_MACHINE)\\.+') {
        throw 'The selected registry path is invalid.'
    }
    $root = Get-RegistryRoot ([Microsoft.Win32.RegistryHive]::CurrentUser)
    try {
        $settings = $root.CreateSubKey('Software\Microsoft\Windows\CurrentVersion\Applets\Regedit')
        try {
            $settings.SetValue('LastKey', "Computer\$Path", [Microsoft.Win32.RegistryValueKind]::String)
        } finally { $settings.Dispose() }
    } finally { $root.Dispose() }
    Start-Process -FilePath (Join-Path $env:WINDIR 'regedit.exe') -ArgumentList '/m' -ErrorAction Stop | Out-Null
}

# Adds a native placeholder that remains separate from the text box value.
function Set-ColumnSearchPlaceholder {
    param($TextBox, [string]$Text)
    if (-not ('WinMenuMaid.NativeEdit' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace WinMenuMaid {
    public static class NativeEdit {
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern IntPtr SendMessage(IntPtr handle, int message, IntPtr wParam, string text);
    }
}
'@
    }
    $TextBox.AccessibleName = $Text
    $TextBox.Add_HandleCreated({
        param($sender, $eventArgs)
        $result = [WinMenuMaid.NativeEdit]::SendMessage($sender.Handle, 0x1501, [IntPtr]::Zero, $sender.AccessibleName)
        if ($result -eq [IntPtr]::Zero) { throw "Could not set the $($sender.AccessibleName) search placeholder." }
    })
    if ($TextBox.IsHandleCreated) {
        $result = [WinMenuMaid.NativeEdit]::SendMessage($TextBox.Handle, 0x1501, [IntPtr]::Zero, $Text)
        if ($result -eq [IntPtr]::Zero) { throw "Could not set the $Text search placeholder." }
    }
}

# Updates one footer block, emphasizing numeric values and optionally right-aligning it.
function Set-FooterText {
    param($Control, [string]$Text, $BoldFont, [switch]$RightAlign)
    $Control.Text = $Text
    foreach ($match in [regex]::Matches($Text, '\d+')) {
        $Control.Select($match.Index, $match.Length)
        $Control.SelectionFont = $BoldFont
    }
    $Control.Select(0, 0)
    $Control.SelectionAlignment = if ($RightAlign) {
        [System.Windows.Forms.HorizontalAlignment]::Right
    } else {
        [System.Windows.Forms.HorizontalAlignment]::Left
    }
}

# Filters rows in time-budgeted passes, using subsequence and wildcard global search.
function Update-MenuFilter {
    param($Grid, [string]$Search, [hashtable]$ColumnFilters = @{}, [bool]$ShowUnidentified = $true, [bool]$BrokenOnly = $false, [hashtable]$ColumnSearches = @{}, [bool]$ShowMicrosoft = $true, [int]$DetectedCount = -1, [hashtable]$Progress = @{ Next = 0; Shown = 0 }, [int]$BudgetMilliseconds = 0)
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    if ($Progress.Next -eq 0 -and $null -ne $Grid.CurrentCell) { $Grid.CurrentCell = $null }
    while ($Progress.Next -lt $Grid.Rows.Count) {
        $row = $Grid.Rows[$Progress.Next]
        $matches = $ShowUnidentified -or -not $row.Tag.IsUnidentified
        if ($matches -and -not $ShowMicrosoft) {
            $matches = -not [string]::Equals([string]$row.Tag.Publisher, 'Microsoft Corporation', [StringComparison]::OrdinalIgnoreCase)
        }
        if ($matches -and $BrokenOnly) { $matches = @($row.Tag.BrokenReasons).Count -gt 0 }
        if ($matches -and $Search.Length -gt 0) {
            $matches = Test-GlobalSearch (Get-MenuRowSearchText $row) $Search
        }
        if ($matches) {
            foreach ($index in $ColumnFilters.Keys) {
                $value = Get-MenuCellFilterValue $row.Cells[$index]
                if (-not [string]::Equals($value, $ColumnFilters[$index], [StringComparison]::OrdinalIgnoreCase)) {
                    $matches = $false
                    break
                }
            }
        }
        if ($matches) {
            foreach ($index in $ColumnSearches.Keys) {
                $value = Get-MenuCellFilterValue $row.Cells[$index]
                if ($value.IndexOf($ColumnSearches[$index], [StringComparison]::OrdinalIgnoreCase) -lt 0) {
                    $matches = $false
                    break
                }
            }
        }
        if ($row.Visible -ne $matches) { $row.Visible = $matches }
        if ($matches) { $Progress.Shown++ }
        $Progress.Next++
        if ($BudgetMilliseconds -gt 0 -and $watch.Elapsed.TotalMilliseconds -ge $BudgetMilliseconds) { break }
    }
    $total = if ($DetectedCount -ge 0) { $DetectedCount } else { $Grid.Rows.Count }
    return [pscustomobject]@{
        Detected = $total; Shown = $Progress.Shown; Filtered = $total - $Progress.Shown
        Completed = $Progress.Next -ge $Grid.Rows.Count
    }
}

# Toggles the clicked column's sort direction and updates its header glyph.
function Sort-MenuGrid {
    param($Grid, $Column, [hashtable]$SortState)
    $descending = $SortState.Column -eq $Column -and -not $SortState.Descending
    $direction = if ($descending) { [System.ComponentModel.ListSortDirection]::Descending } else { [System.ComponentModel.ListSortDirection]::Ascending }
    $Grid.Sort($Column, $direction)
    if ($null -ne $SortState.Column -and $SortState.Column -ne $Column) {
        $SortState.Column.HeaderCell.SortGlyphDirection = [System.Windows.Forms.SortOrder]::None
    }
    $Column.HeaderCell.SortGlyphDirection = if ($descending) { [System.Windows.Forms.SortOrder]::Descending } else { [System.Windows.Forms.SortOrder]::Ascending }
    $SortState.Column = $Column
    $SortState.Descending = $descending
}

# Orders existing column-visibility items to match their grid display positions.
function Update-ColumnMenuOrder {
    param($Menu)
    $items = @($Menu.DropDownItems | Sort-Object { $_.Tag.DisplayIndex })
    $Menu.DropDownItems.Clear()
    foreach ($item in $items) { [void]$Menu.DropDownItems.Add($item) }
}

# Highlights exact filters in the active theme and describes them, including hidden columns.
function Update-ColumnFilterIndicators {
    param($Grid, [hashtable]$ColumnFilters, [string]$Theme = 'Default')
    $descriptions = @()
    foreach ($column in ($Grid.Columns | Sort-Object DisplayIndex)) {
        $active = $ColumnFilters.ContainsKey($column.Index)
        $color = if ($Theme -eq 'Dracula') {
            if ($active) { [System.Drawing.Color]::FromArgb(98, 114, 164) } else { [System.Drawing.Color]::FromArgb(68, 71, 90) }
        } elseif ($active) { [System.Drawing.Color]::LightSkyBlue } else { [System.Drawing.SystemColors]::Control }
        $column.HeaderCell.Style.BackColor = $color
        $column.HeaderCell.Style.SelectionBackColor = $color
        $hint = if ($column.Index -eq 0) {
            'Click to sort; click the lower-right arrow to filter.'
        } else {
            'Click to sort; click the arrow to filter.'
        }
        if ($active) {
            $value = [string]$ColumnFilters[$column.Index]
            if ($value -eq '') { $value = '(Blank)' }
            $descriptions += "$($column.HeaderText): $value"
            $hint += " Active filter: $value"
        }
        $column.HeaderCell.ToolTipText = $hint
    }
    return $descriptions
}

# Keeps header search fields aligned with visible, possibly scrolled grid columns.
function Update-ColumnSearchLayout {
    param($Grid, $SearchBoxes)
    foreach ($column in $Grid.Columns) {
        if (-not $SearchBoxes.ContainsKey($column.Index)) { continue }
        $box = $SearchBoxes[$column.Index]
        if (-not $column.Visible) {
            $box.Visible = $false
            continue
        }
        $rect = $Grid.GetCellDisplayRectangle($column.Index, -1, $true)
        if ($rect.Width -gt 4) {
            $box.SetBounds($rect.X + 1, $rect.Bottom - $box.PreferredHeight - 2, $rect.Width - 2, $box.PreferredHeight)
            $box.Visible = $true
        } else {
            $box.Visible = $false
        }
    }
}

# Clears searches and filters, restores both publisher groups, and suppresses intermediate updates.
function Clear-MenuFilters {
    param($Search, $SearchBoxes, [hashtable]$ColumnFilters, [hashtable]$ColumnSearches, [hashtable]$State)
    $State.Clearing = $true
    try {
        $Search.Clear()
        foreach ($box in $SearchBoxes.Values) { $box.Clear() }
        $ColumnFilters.Clear()
        $ColumnSearches.Clear()
        $State.BrokenOnly = $false
        $State.ShowUnidentified = $true
        $State.ShowMicrosoft = $true
    } finally { $State.Clearing = $false }
}

# Creates the shared four-tile application logo bitmap; the caller owns it.
function New-AppLogo {
    $bitmap = New-Object System.Drawing.Bitmap(64, 64)
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $font = New-Object System.Drawing.Font('Segoe UI', 16, [System.Drawing.FontStyle]::Bold)
    $format = New-Object System.Drawing.StringFormat
    $format.Alignment = [System.Drawing.StringAlignment]::Center
    $format.LineAlignment = [System.Drawing.StringAlignment]::Center
    $textBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::MidnightBlue)
    $cellSize = 32
    $cells = @(
        @{ Text = 'W'; X = 0; Y = 0; Color = [System.Drawing.Color]::FromArgb(224, 237, 250) }
        @{ Text = 'M'; X = 32; Y = 0; Color = [System.Drawing.Color]::FromArgb(225, 241, 231) }
        @{ Text = 'M'; X = 0; Y = 32; Color = [System.Drawing.Color]::FromArgb(250, 235, 215) }
        @{ Text = '+'; X = 32; Y = 32; Color = [System.Drawing.Color]::FromArgb(238, 232, 248) }
    )
    try {
        foreach ($cell in $cells) {
            $background = New-Object System.Drawing.SolidBrush($cell.Color)
            try {
                $graphics.FillRectangle($background, $cell.X, $cell.Y, $cellSize, $cellSize)
                $bounds = New-Object System.Drawing.RectangleF($cell.X, $cell.Y, $cellSize, $cellSize)
                $graphics.DrawString($cell.Text, $font, $textBrush, $bounds, $format)
            } finally { $background.Dispose() }
        }
    } finally {
        $textBrush.Dispose()
        $format.Dispose()
        $font.Dispose()
        $graphics.Dispose()
    }
    return $bitmap
}

# Creates an owned window icon from the shared logo without leaking its native handle.
function New-AppIcon {
    param($Bitmap)
    if (-not ('WinMenuMaid.NativeIcon' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace WinMenuMaid {
    public static class NativeIcon {
        [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr icon);
    }
}
'@
    }
    $handle = $Bitmap.GetHicon()
    try {
        $icon = [System.Drawing.Icon]::FromHandle($handle)
        try { return $icon.Clone() } finally { $icon.Dispose() }
    } finally { [void][WinMenuMaid.NativeIcon]::DestroyIcon($handle) }
}

# Displays the application version, links, and shared four-tile logo.
function Show-AboutDialog {
    param($Owner)
    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = 'About WinMenuMaid'
    $dialog.ClientSize = New-Object System.Drawing.Size(320, 180)
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.StartPosition = 'CenterParent'
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false
    $dialog.ShowInTaskbar = $false
    $bitmap = New-AppLogo
    $logo = New-Object System.Windows.Forms.PictureBox
    $logo.Image = $bitmap
    $logo.Size = New-Object System.Drawing.Size(64, 64)
    $logo.Location = New-Object System.Drawing.Point(18, 18)
    $title = New-Object System.Windows.Forms.Label
    $title.Text = "WinMenuMaid`nVersion $script:AppVersion"
    $title.AutoSize = $true
    $title.Location = New-Object System.Drawing.Point(100, 25)
    $link = New-Object System.Windows.Forms.LinkLabel
    $link.Text = 'GitHub project page'
    $link.AutoSize = $true
    $link.Location = New-Object System.Drawing.Point(100, 75)
    $link.Add_LinkClicked({
        try { Start-Process -FilePath $script:ProjectUrl -ErrorAction Stop | Out-Null }
        catch {
            Write-AppError "Could not open the project page: $($_.Exception.Message)"
            [System.Windows.Forms.MessageBox]::Show("Could not open the project page:`n$($_.Exception.Message)", 'WinMenuMaid') | Out-Null
        }
    })
    $licenseLink = New-Object System.Windows.Forms.LinkLabel
    $licenseLink.Text = 'License'
    $licenseLink.AutoSize = $true
    $licenseLink.Location = New-Object System.Drawing.Point(100, 98)
    $licenseLink.Add_LinkClicked({
        try { Start-Process -FilePath $script:LicenseUrl -ErrorAction Stop | Out-Null }
        catch {
            Write-AppError "Could not open the license page: $($_.Exception.Message)"
            [System.Windows.Forms.MessageBox]::Show("Could not open the license page:`n$($_.Exception.Message)", 'WinMenuMaid') | Out-Null
        }
    })
    $close = New-Object System.Windows.Forms.Button
    $close.Text = 'Close'
    $close.DialogResult = 'OK'
    $close.Location = New-Object System.Drawing.Point(225, 140)
    $dialog.AcceptButton = $close
    $dialog.CancelButton = $close
    $dialog.Controls.AddRange(@($logo, $title, $link, $licenseLink, $close))
    try { [void]$dialog.ShowDialog($Owner) }
    finally { $dialog.Dispose(); $bitmap.Dispose() }
}

# Creates a VirusTotal file lookup URL from a local file's SHA-256 hash.
function Get-VirusTotalLookupUrl {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { throw 'The selected entry has no file path.' }
    if (-not [System.IO.File]::Exists($Path)) { throw "The file does not exist: $Path" }
    $hash = Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop
    return "https://www.virustotal.com/gui/file/$($hash.Hash)"
}

# Checks whether the current process can write to a menu entry's registry key.
function Test-MenuEntryWritable {
    param($Entry, [bool]$IsAdmin)
    if ($Entry.Hive -eq [Microsoft.Win32.RegistryHive]::LocalMachine -and -not $IsAdmin) { return $false }
    $root = Get-RegistryRoot $Entry.Hive
    try {
        try {
            $key = $root.OpenSubKey($Entry.Path, $true)
            if ($null -eq $key) { throw "Registry key no longer exists: $($Entry.Path)" }
            $key.Dispose()
            return $true
        } catch [System.UnauthorizedAccessException] {
            return $false
        } catch [System.Security.SecurityException] {
            return $false
        }
    } finally { $root.Dispose() }
}

# Loads and validates saved column visibility preferences.
function Get-ColumnPreferences {
    param([string]$Path)
    try {
        $content = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
    } catch [System.Management.Automation.ItemNotFoundException] {
        return @{}
    }
    $settings = ConvertFrom-Json -InputObject $content -ErrorAction Stop
    if ($null -eq $settings -or $settings -isnot [pscustomobject]) { throw 'Invalid column settings format.' }
    $result = @{}
    foreach ($property in $settings.PSObject.Properties) {
        if ($property.Value -isnot [bool]) { throw "Invalid visibility setting for $($property.Name)." }
        $result[$property.Name] = $property.Value
    }
    return $result
}

# Saves column visibility preferences as JSON.
function Save-ColumnPreferences {
    param([string]$Path, [hashtable]$Preferences)
    $directory = Split-Path -Parent $Path
    if (-not [System.IO.Directory]::Exists($directory)) {
        [void][System.IO.Directory]::CreateDirectory($directory)
    }
    $json = ConvertTo-Json -InputObject $Preferences
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

# Loads and validates window size, column order, and the last expanded details height.
function Get-LayoutPreferences {
    param([string]$Path)
    try {
        $content = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
    } catch [System.Management.Automation.ItemNotFoundException] {
        return @{}
    }
    $settings = ConvertFrom-Json -InputObject $content -ErrorAction Stop
    if ($null -eq $settings -or $settings -isnot [pscustomobject]) { throw 'Invalid layout settings format.' }
    foreach ($name in @('Width', 'Height', 'DetailsHeight')) {
        $property = $settings.PSObject.Properties[$name]
        if ($null -eq $property -or $property.Value -isnot [int] -and $property.Value -isnot [long] -or
            $property.Value -lt 30 -or $property.Value -gt 100000) {
            throw "Invalid layout setting: $name."
        }
    }
    $order = $settings.PSObject.Properties['ColumnOrder']
    if ($null -eq $order -or $order.Value -isnot [array] -or $order.Value.Count -eq 0) {
        throw 'Invalid layout column order.'
    }
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($heading in $order.Value) {
        if ($heading -isnot [string] -or [string]::IsNullOrWhiteSpace($heading) -or -not $seen.Add($heading)) {
            throw 'Invalid layout column order.'
        }
    }
    return @{
        Width = [int]$settings.Width; Height = [int]$settings.Height
        DetailsHeight = [int]$settings.DetailsHeight; ColumnOrder = @($order.Value)
    }
}

# Saves window size, column order, and details height without changing visibility preferences.
function Save-LayoutPreferences {
    param([string]$Path, [hashtable]$Preferences)
    $directory = Split-Path -Parent $Path
    if (-not [System.IO.Directory]::Exists($directory)) {
        [void][System.IO.Directory]::CreateDirectory($directory)
    }
    $json = ConvertTo-Json -InputObject $Preferences -Depth 4
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

# Loads validated theme and font settings, using defaults for a missing file.
function Get-AppPreferences {
    param([string]$Path)
    try {
        $content = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
    } catch [System.Management.Automation.ItemNotFoundException] {
        return @{ Theme = 'Default'; Font = 'Default' }
    }
    $settings = ConvertFrom-Json -InputObject $content -ErrorAction Stop
    if ($null -eq $settings -or $settings -isnot [pscustomobject] -or
        $null -eq $settings.PSObject.Properties['Theme'] -or
        $null -eq $settings.PSObject.Properties['Font'] -or
        $settings.Theme -isnot [string] -or $settings.Font -isnot [string] -or
        $settings.Theme -cnotin @('Default', 'Dracula') -or
        $settings.Font -cnotin @('Default', 'Segoe UI', 'Consolas')) {
        throw 'Invalid application settings.'
    }
    return @{ Theme = $settings.Theme; Font = $settings.Font }
}

# Saves theme and font separately from existing window and column preferences.
function Save-AppPreferences {
    param([string]$Path, [hashtable]$Preferences)
    $directory = Split-Path -Parent $Path
    if (-not [System.IO.Directory]::Exists($directory)) {
        [void][System.IO.Directory]::CreateDirectory($directory)
    }
    $json = ConvertTo-Json -InputObject $Preferences
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

# Creates the selected font, defaulting to Consolas, and rejects silent substitution.
function New-AppFont {
    param([string]$Name, $DefaultFont)
    $family = if ($Name -eq 'Default') { 'Consolas' } else { $Name }
    $font = New-Object System.Drawing.Font($family, $DefaultFont.Size, $DefaultFont.Style, $DefaultFont.Unit)
    if (-not [string]::Equals($font.FontFamily.Name, $family, [StringComparison]::OrdinalIgnoreCase)) {
        $font.Dispose()
        throw "The selected font is not available: $family."
    }
    return $font
}

# Lets the user choose a theme and font, returning settings only when confirmed.
function Show-AppSettings {
    param($Owner, [hashtable]$Preferences)
    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Name = 'SettingsDialog'
    $dialog.Text = 'Settings'
    $dialog.Font = $Owner.Font
    $dialog.StartPosition = 'CenterParent'
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.MinimizeBox = $false
    $dialog.MaximizeBox = $false
    $dialog.ClientSize = New-Object System.Drawing.Size(340, 140)
    $themeLabel = New-Object System.Windows.Forms.Label
    $themeLabel.Text = 'Theme:'
    $themeLabel.Location = New-Object System.Drawing.Point(12, 18)
    $themeLabel.AutoSize = $true
    $theme = New-Object System.Windows.Forms.ComboBox
    $theme.Name = 'Theme'
    $theme.DropDownStyle = 'DropDownList'
    $theme.Location = New-Object System.Drawing.Point(100, 14)
    $theme.Width = 220
    [void]$theme.Items.AddRange([object[]]@('Default', 'Dracula'))
    $theme.SelectedItem = $Preferences.Theme
    $fontLabel = New-Object System.Windows.Forms.Label
    $fontLabel.Text = 'Font:'
    $fontLabel.Location = New-Object System.Drawing.Point(12, 53)
    $fontLabel.AutoSize = $true
    $font = New-Object System.Windows.Forms.ComboBox
    $font.Name = 'Font'
    $font.DropDownStyle = 'DropDownList'
    $font.Location = New-Object System.Drawing.Point(100, 49)
    $font.Width = 220
    [void]$font.Items.AddRange([object[]]@('Default', 'Segoe UI', 'Consolas'))
    $font.SelectedItem = $Preferences.Font
    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = 'OK'
    $ok.Location = New-Object System.Drawing.Point(164, 95)
    $ok.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'Cancel'
    $cancel.Location = New-Object System.Drawing.Point(245, 95)
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dialog.AcceptButton = $ok
    $dialog.CancelButton = $cancel
    [void]$dialog.Controls.AddRange([System.Windows.Forms.Control[]]@($themeLabel, $theme, $fontLabel, $font, $ok, $cancel))
    try {
        if ($Preferences.Theme -eq 'Dracula') {
            $dialogColors = @{}
            Set-ThemeControls $dialog 'Dracula' $dialogColors
        }
        if ($dialog.ShowDialog($Owner) -eq [System.Windows.Forms.DialogResult]::OK) {
            return @{ Theme = [string]$theme.SelectedItem; Font = [string]$font.SelectedItem }
        }
    } finally { $dialog.Dispose() }
}

# Applies or restores control colors without changing layout or fonts.
function Set-ThemeControls {
    param($Control, [string]$Theme, [hashtable]$OriginalColors)
    if ($Control -is [System.Windows.Forms.ToolStrip]) { return }
    if (-not $OriginalColors.ContainsKey($Control)) {
        $original = @{ Back = $Control.BackColor; Fore = $Control.ForeColor }
        if ($Control -is [System.Windows.Forms.Button]) { $original.UseVisualStyle = $Control.UseVisualStyleBackColor }
        $OriginalColors[$Control] = $original
    }
    if ($Theme -eq 'Dracula') {
        $Control.BackColor = if ($Control -is [System.Windows.Forms.TextBoxBase] -or $Control -is [System.Windows.Forms.ComboBox]) {
            [System.Drawing.Color]::FromArgb(68, 71, 90)
        } else { [System.Drawing.Color]::FromArgb(40, 42, 54) }
        $Control.ForeColor = [System.Drawing.Color]::FromArgb(248, 248, 242)
        if ($Control -is [System.Windows.Forms.Button]) { $Control.UseVisualStyleBackColor = $false }
    } else {
        $Control.BackColor = $OriginalColors[$Control].Back
        $Control.ForeColor = $OriginalColors[$Control].Fore
        if ($Control -is [System.Windows.Forms.Button]) { $Control.UseVisualStyleBackColor = $OriginalColors[$Control].UseVisualStyle }
    }
    foreach ($child in $Control.Controls) { Set-ThemeControls $child $Theme $OriginalColors }
}

# Applies or restores menu and dropdown colors and renderer.
function Set-ThemeMenu {
    param($Strip, [string]$Theme, [hashtable]$OriginalColors, $Renderer)
    if (-not $OriginalColors.ContainsKey($Strip)) {
        $OriginalColors[$Strip] = @{ Back = $Strip.BackColor; Fore = $Strip.ForeColor; Renderer = $Strip.Renderer }
    }
    if ($Theme -eq 'Dracula') {
        $Strip.BackColor = [System.Drawing.Color]::FromArgb(40, 42, 54)
        $Strip.ForeColor = [System.Drawing.Color]::FromArgb(248, 248, 242)
        $Strip.Renderer = $Renderer
    } else {
        $Strip.BackColor = $OriginalColors[$Strip].Back
        $Strip.ForeColor = $OriginalColors[$Strip].Fore
        $Strip.Renderer = $OriginalColors[$Strip].Renderer
    }
    foreach ($item in $Strip.Items) {
        if (-not $OriginalColors.ContainsKey($item)) {
            $OriginalColors[$item] = @{ Back = $item.BackColor; Fore = $item.ForeColor }
        }
        if ($Theme -eq 'Dracula') {
            $item.BackColor = [System.Drawing.Color]::FromArgb(40, 42, 54)
            $item.ForeColor = [System.Drawing.Color]::FromArgb(248, 248, 242)
        } else {
            $item.BackColor = $OriginalColors[$item].Back
            $item.ForeColor = $OriginalColors[$item].Fore
        }
        if ($item -is [System.Windows.Forms.ToolStripMenuItem] -and $item.HasDropDownItems) {
            Set-ThemeMenu $item.DropDown $Theme $OriginalColors $Renderer
        }
    }
}

# Applies the chosen theme to the window, grid, and menus while preserving default colors.
function Set-WindowTheme {
    param($Form, $Grid, $Menu, $FilterMenu, [string]$Theme, [hashtable]$ThemeState, [hashtable]$ColumnFilters)
    if ($ThemeState.Controls.Count -eq 0) { Set-ThemeControls $Form 'Default' $ThemeState.Controls }
    if (-not $ThemeState.Menus.ContainsKey($Menu)) {
        Set-ThemeMenu $Menu 'Default' $ThemeState.Menus $ThemeState.Renderer
        Set-ThemeMenu $FilterMenu 'Default' $ThemeState.Menus $ThemeState.Renderer
    }
    Set-ThemeControls $Form $Theme $ThemeState.Controls
    Set-ThemeMenu $Menu $Theme $ThemeState.Menus $ThemeState.Renderer
    Set-ThemeMenu $FilterMenu $Theme $ThemeState.Menus $ThemeState.Renderer
    if ($Theme -eq 'Dracula') {
        $Grid.BackgroundColor = [System.Drawing.Color]::FromArgb(40, 42, 54)
        $Grid.GridColor = [System.Drawing.Color]::FromArgb(68, 71, 90)
        $Grid.DefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(40, 42, 54)
        $Grid.DefaultCellStyle.ForeColor = [System.Drawing.Color]::FromArgb(248, 248, 242)
        $Grid.DefaultCellStyle.SelectionBackColor = [System.Drawing.Color]::FromArgb(68, 71, 90)
        $Grid.DefaultCellStyle.SelectionForeColor = [System.Drawing.Color]::FromArgb(248, 248, 242)
        $Grid.ColumnHeadersDefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(68, 71, 90)
        $Grid.ColumnHeadersDefaultCellStyle.ForeColor = [System.Drawing.Color]::FromArgb(248, 248, 242)
        $Grid.ColumnHeadersDefaultCellStyle.SelectionBackColor = [System.Drawing.Color]::FromArgb(68, 71, 90)
        $Grid.ColumnHeadersDefaultCellStyle.SelectionForeColor = [System.Drawing.Color]::FromArgb(248, 248, 242)
    } else {
        $Grid.BackgroundColor = $ThemeState.GridBackground
        $Grid.GridColor = $ThemeState.GridLines
        foreach ($property in @('BackColor', 'ForeColor', 'SelectionBackColor', 'SelectionForeColor')) {
            $Grid.DefaultCellStyle.$property = $ThemeState.GridStyle.$property
            $Grid.ColumnHeadersDefaultCellStyle.$property = $ThemeState.HeaderStyle.$property
        }
    }
    $null = @(Update-ColumnFilterIndicators $Grid $ColumnFilters $Theme)
    $Grid.Invalidate()
}

# Starts a scan and keeps individual permission failures as explicit partial-result warnings.
function Start-MenuScan {
    param([string]$ScriptPath, [bool]$IsAdmin)
    $powerShell = [System.Management.Automation.PowerShell]::Create()
    try {
        [void]$powerShell.AddScript({
            param($Path, $Admin)
            $ErrorActionPreference = 'Stop'
            . $Path
            $result = Get-MenuEntries
            foreach ($entry in $result.Entries) {
                try {
                    $access = if ($entry.Hive -eq [Microsoft.Win32.RegistryHive]::LocalMachine -and -not $Admin) {
                        'Elevated'
                    } elseif (Test-MenuEntryWritable $entry $Admin) {
                        'Direct'
                    } else {
                        'ReadOnly'
                    }
                    $reason = switch ($access) {
                        'Elevated' { 'Administrator approval is required; other registry restrictions may still apply.' }
                        'ReadOnly' { 'Windows denied write access to this registry key for the current process.' }
                        default { '' }
                    }
                } catch [System.UnauthorizedAccessException], [System.Security.SecurityException] {
                    $access = 'ReadOnly'
                    $reason = $_.Exception.Message
                    $result.Warnings += [pscustomobject]@{ Hive = $entry.Hive; Path = $entry.Path; Message = $reason }
                }
                $entry | Add-Member -NotePropertyName Access -NotePropertyValue $access
                $entry | Add-Member -NotePropertyName AccessReason -NotePropertyValue $reason
            }
            return $result
        }).AddArgument($ScriptPath).AddArgument($IsAdmin)
        $handle = $powerShell.BeginInvoke()
        return [pscustomobject]@{ PowerShell = $powerShell; Handle = $handle }
    } catch {
        $powerShell.Dispose()
        throw
    }
}

# Releases a scan runspace; callers detach it before cleanup so it cannot be reused.
function Dispose-MenuScan {
    param([pscustomobject]$Scan)
    if ($null -eq $Scan -or $null -eq $Scan.PowerShell) { return }
    $Scan.PowerShell.Dispose()
}

# Styles access states while preserving separate broken-entry styling.
function Set-MenuRowAccess {
    # Broken executable and CLSID rows retain separate red error styling.
    param($Row, [string]$Access, [string]$Reason = '')
    if ($Access -eq 'Direct') { return }
    if ($Access -eq 'Elevated') {
        $Row.Cells[0].ToolTipText = if ($Reason) { $Reason } else { 'Changing this entry requires administrator approval.' }
        $Row.Cells[10].ToolTipText = $Row.Cells[0].ToolTipText
        $Row.Cells[10].Style.ForeColor = [System.Drawing.Color]::Black
        $Row.Cells[10].Style.SelectionForeColor = [System.Drawing.Color]::Black
        return
    }
    if ($Access -ne 'ReadOnly') { throw "Invalid entry access: $Access" }
    $Row.Cells[0].ReadOnly = $true
    $Row.Cells[0].Style.BackColor = [System.Drawing.SystemColors]::Control
    $Row.Cells[0].Style.SelectionBackColor = [System.Drawing.SystemColors]::Control
    $Row.Cells[0].Style.ForeColor = [System.Drawing.SystemColors]::GrayText
    $Row.Cells[0].Style.SelectionForeColor = [System.Drawing.SystemColors]::GrayText
    $Row.Cells[0].ToolTipText = if ($Reason) { $Reason } else { 'Windows denied write access to this registry key.' }
    $Row.Cells[10].ToolTipText = $Row.Cells[0].ToolTipText
    $Row.Cells[10].Style.ForeColor = [System.Drawing.Color]::SteelBlue
    $Row.Cells[10].Style.SelectionForeColor = [System.Drawing.Color]::SteelBlue
}

# Draws the elevated-access status as a rounded light-blue badge.
function Paint-AccessPill {
    param($Graphics, [System.Drawing.Rectangle]$Bounds, $Font, [string]$Text)
    if ($Bounds.Width -le 0 -or $Bounds.Height -le 0) { return }
    $flags = [System.Windows.Forms.TextFormatFlags]::NoPadding -bor [System.Windows.Forms.TextFormatFlags]::NoPrefix
    $textSize = [System.Windows.Forms.TextRenderer]::MeasureText($Text, $Font, [System.Drawing.Size]::Empty, $flags)
    $height = [Math]::Min($Bounds.Height - 4, $textSize.Height + 4)
    $width = [Math]::Min($Bounds.Width - 6, $textSize.Width + 16)
    if ($height -le 0 -or $width -le 0) { return }
    $x = $Bounds.X + [int](($Bounds.Width - $width) / 2)
    $y = $Bounds.Y + [int](($Bounds.Height - $height) / 2)
    $pill = New-Object System.Drawing.Rectangle($x, $y, $width, $height)
    $diameter = [Math]::Min($pill.Width, $pill.Height)
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $brush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::LightBlue)
    try {
        $path.AddArc($pill.X, $pill.Y, $diameter, $diameter, 180, 90)
        $path.AddArc(($pill.Right - $diameter), $pill.Y, $diameter, $diameter, 270, 90)
        $path.AddArc(($pill.Right - $diameter), ($pill.Bottom - $diameter), $diameter, $diameter, 0, 90)
        $path.AddArc($pill.X, ($pill.Bottom - $diameter), $diameter, $diameter, 90, 90)
        $path.CloseFigure()
        $Graphics.FillPath($brush, $path)
        [System.Windows.Forms.TextRenderer]::DrawText(
            $Graphics, $Text, $Font, $pill, [System.Drawing.Color]::Black,
            ($flags -bor [System.Windows.Forms.TextFormatFlags]::HorizontalCenter -bor
                [System.Windows.Forms.TextFormatFlags]::VerticalCenter))
    } finally {
        $brush.Dispose()
        $path.Dispose()
    }
}

# Returns the displayed cell text when available for copying.
function Get-MenuCellClipboardText {
    param($Cell)
    if ($null -eq $Cell -or $null -eq $Cell.FormattedValue) { return $null }
    $text = [string]$Cell.FormattedValue
    if ([string]::IsNullOrEmpty($text)) { return $null }
    return $text
}

# Highlights cells that correspond to a menu entry's validation problems.
function Set-MenuRowBroken {
    param($Row)
    $reasons = @($Row.Tag.BrokenReasons)
    if ($reasons.Count -eq 0) { return }
    $text = $reasons -join "`n"
    $indexes = New-Object 'System.Collections.Generic.HashSet[int]'
    foreach ($reason in $reasons) {
        switch -Exact ($reason) {
            'Missing executable' { [void]$indexes.Add(6); [void]$indexes.Add(8) }
            'Missing DLL' { [void]$indexes.Add(6); [void]$indexes.Add(9) }
            'Invalid command' { [void]$indexes.Add(8) }
            'Invalid CLSID registration' { [void]$indexes.Add(9) }
            'Empty command' { [void]$indexes.Add(8) }
            'Application no longer installed' { [void]$indexes.Add(6); [void]$indexes.Add(8) }
        }
    }
    foreach ($index in $indexes) {
        $Row.Cells[$index].Style.BackColor = [System.Drawing.Color]::MistyRose
        $Row.Cells[$index].Style.ForeColor = [System.Drawing.Color]::Red
        $Row.Cells[$index].Style.SelectionBackColor = [System.Drawing.Color]::LightCoral
        $Row.Cells[$index].Style.SelectionForeColor = [System.Drawing.Color]::DarkRed
        $Row.Cells[$index].ToolTipText = $text
    }
}

# Restarts the current session's Explorer desktop shell.
function Restart-ExplorerShell {
    if (-not ('WinMenuMaid.NativeShell' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace WinMenuMaid {
    public static class NativeShell {
        [DllImport("user32.dll")] public static extern IntPtr GetShellWindow();
        [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);
    }
}
'@
    }
    $window = [WinMenuMaid.NativeShell]::GetShellWindow()
    if ($window -eq [IntPtr]::Zero) { throw 'Could not find the Explorer desktop shell in this session.' }
    [uint32]$processId = 0
    [void][WinMenuMaid.NativeShell]::GetWindowThreadProcessId($window, [ref]$processId)
    if ($processId -eq 0) { throw 'Could not identify the Explorer desktop shell process.' }
    $process = Get-Process -Id $processId -ErrorAction Stop
    try {
        if ($process.ProcessName -ne 'explorer' -or $process.SessionId -ne (Get-Process -Id $PID).SessionId) {
            throw 'The desktop shell is not an Explorer process in this session.'
        }
        Stop-Process -Id $process.Id -ErrorAction Stop
        if (-not $process.WaitForExit(10000)) { throw 'Explorer did not exit within 10 seconds.' }
    } finally { $process.Dispose() }
    if ([WinMenuMaid.NativeShell]::GetShellWindow() -eq [IntPtr]::Zero) {
        Start-Process -FilePath (Join-Path $env:WINDIR 'explorer.exe') -ErrorAction Stop | Out-Null
    }
}

# Defines the versioned grid and menu renderer used by the interface.
function Initialize-MenuGridType {
    if ('WinMenuMaid.UIV2.MenuGrid' -as [type]) { return }
    $references = @(
        [System.Windows.Forms.DataGridView].Assembly.Location
        [System.ComponentModel.Component].Assembly.Location
        [System.Drawing.Color].Assembly.Location
    ) | Select-Object -Unique
    Add-Type -ReferencedAssemblies $references -TypeDefinition @'
using System;
using System.Drawing;
using System.Windows.Forms;
// A new namespace avoids stale types when the script is rerun in a PowerShell session.
namespace WinMenuMaid.UIV2 {
    public class DraculaColorTable : ProfessionalColorTable {
        private readonly Color background = Color.FromArgb(40, 42, 54);
        private readonly Color selection = Color.FromArgb(68, 71, 90);
        public override Color ToolStripDropDownBackground { get { return background; } }
        public override Color MenuStripGradientBegin { get { return background; } }
        public override Color MenuStripGradientEnd { get { return background; } }
        public override Color ImageMarginGradientBegin { get { return background; } }
        public override Color ImageMarginGradientMiddle { get { return background; } }
        public override Color ImageMarginGradientEnd { get { return background; } }
        public override Color MenuItemSelected { get { return selection; } }
        public override Color MenuItemSelectedGradientBegin { get { return selection; } }
        public override Color MenuItemSelectedGradientEnd { get { return selection; } }
        public override Color MenuItemPressedGradientBegin { get { return selection; } }
        public override Color MenuItemPressedGradientEnd { get { return selection; } }
        public override Color MenuItemBorder { get { return Color.FromArgb(189, 147, 249); } }
    }
    public class MenuGrid : DataGridView {
        public event EventHandler DetailsSpacePressed;
        public event DataGridViewColumnStateChangedEventHandler ColumnVisibilityChanged;
        private bool detailsSpaceDown;
        protected override void OnColumnStateChanged(DataGridViewColumnStateChangedEventArgs e) {
            base.OnColumnStateChanged(e);
            // Form hiding changes Displayed while the PowerShell pipeline may already be stopped.
            if ((e.StateChanged & DataGridViewElementStates.Visible) != 0 && ColumnVisibilityChanged != null)
                ColumnVisibilityChanged(this, e);
        }
        private bool HandleDetailsSpace(Keys keyData) {
            if (keyData != Keys.Space || !Focused || DetailsSpacePressed == null) return false;
            if (!detailsSpaceDown) {
                detailsSpaceDown = true;
                DetailsSpacePressed(this, EventArgs.Empty);
            }
            return true;
        }
        protected override bool ProcessDialogKey(Keys keyData) {
            return HandleDetailsSpace(keyData) || base.ProcessDialogKey(keyData);
        }
        protected override bool ProcessDataGridViewKey(KeyEventArgs e) {
            return HandleDetailsSpace(e.KeyData) || base.ProcessDataGridViewKey(e);
        }
        protected override void OnKeyUp(KeyEventArgs e) {
            if (detailsSpaceDown && e.KeyCode == Keys.Space) {
                detailsSpaceDown = false;
                e.Handled = true;
                e.SuppressKeyPress = true;
                return;
            }
            base.OnKeyUp(e);
        }
        protected override void OnLostFocus(EventArgs e) {
            detailsSpaceDown = false;
            base.OnLostFocus(e);
        }
    }
}
'@
}

# Runs the interface with saved appearance, deferred rows, and fonts retained until UI cleanup.
function Start-WinMenuMaid {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    Initialize-MenuGridType
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $form = New-Object System.Windows.Forms.Form
    $form.Name = 'WinMenuMaid'
    $form.Text = 'WinMenuMaid'
    $form.Size = New-Object System.Drawing.Size(1000, 600)
    $form.MinimumSize = New-Object System.Drawing.Size(650, 400)
    $form.StartPosition = 'CenterScreen'
    $form.KeyPreview = $true
    $appPreferencesPath = Join-Path $env:LOCALAPPDATA 'WinMenuMaid\settings.json'
    try {
        $appPreferences = Get-AppPreferences $appPreferencesPath
    } catch {
        Write-AppError "Could not load application settings: $($_.Exception.Message)"
        [void][System.Windows.Forms.MessageBox]::Show("Could not load application settings; defaults will be used:`n$($_.Exception.Message)", 'WinMenuMaid')
        $appPreferences = @{ Theme = 'Default'; Font = 'Default' }
    }
    $defaultFont = $form.Font
    try {
        $appFont = New-AppFont $appPreferences.Font $defaultFont
    } catch {
        Write-AppError "Could not load the saved font: $($_.Exception.Message)"
        [void][System.Windows.Forms.MessageBox]::Show("Could not load the saved font; a monospace fallback will be used:`n$($_.Exception.Message)", 'WinMenuMaid')
        $appPreferences.Font = 'Default'
        $appFont = New-Object System.Drawing.Font([System.Drawing.FontFamily]::GenericMonospace, $defaultFont.Size, $defaultFont.Style, $defaultFont.Unit)
    }
    $form.Font = $appFont
    $layoutPath = Join-Path $env:LOCALAPPDATA 'WinMenuMaid\layout.json'
    try {
        $savedLayout = Get-LayoutPreferences $layoutPath
        if ($savedLayout.Count -gt 0) {
            $screen = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
            $form.Size = New-Object System.Drawing.Size(
                ([Math]::Max($form.MinimumSize.Width, [Math]::Min($savedLayout.Width, $screen.Width))),
                ([Math]::Max($form.MinimumSize.Height, [Math]::Min($savedLayout.Height, $screen.Height))))
        }
    } catch {
        Write-AppError "Could not load layout preferences: $($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show("Could not load layout preferences; defaults will be used:`n$($_.Exception.Message)", 'WinMenuMaid') | Out-Null
        $savedLayout = @{}
    }
    $appLogo = New-AppLogo
    $appIcon = New-AppIcon $appLogo
    $form.Icon = $appIcon

    $menu = New-Object System.Windows.Forms.MenuStrip
    $menu.Font = $form.Font
    $fileMenu = New-Object System.Windows.Forms.ToolStripMenuItem
    $fileMenu.Text = '&File'
    $exportItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $exportItem.Text = 'Export'
    $exportItem.Enabled = $false
    $importItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $importItem.Text = 'Import'
    $importItem.Enabled = $false
    $settingsItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $settingsItem.Name = 'Settings'
    $settingsItem.Text = '&Settings'
    $exitItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $exitItem.Text = 'E&xit'
    $exitItem.ShortcutKeyDisplayString = 'Alt+F4'
    $exitItem.Add_Click({ $form.Close() })
    [void]$fileMenu.DropDownItems.Add($exportItem)
    [void]$fileMenu.DropDownItems.Add($importItem)
    [void]$fileMenu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    [void]$fileMenu.DropDownItems.Add($settingsItem)
    [void]$fileMenu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    [void]$fileMenu.DropDownItems.Add($exitItem)
    [void]$menu.Items.Add($fileMenu)
    $actionsMenu = New-Object System.Windows.Forms.ToolStripMenuItem
    $actionsMenu.Text = '&Actions'
    $refreshItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $refreshItem.Name = 'Refresh'
    $refreshItem.Text = '&Refresh'
    $refreshItem.ShortcutKeys = [System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::R
    $refreshItem.ShowShortcutKeys = $true
    $clearAllItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $clearAllItem.Name = 'ClearAll'
    $clearAllItem.Text = 'Clear all'
    $virusTotalItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $virusTotalItem.Text = 'Scan with VirusTotal (SHA-256 lookup)'
    $virusTotalItem.ToolTipText = 'Looks up the file hash; the file contents are not uploaded.'
    $virusTotalItem.Enabled = $false
    $regeditItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $regeditItem.Text = 'Open in regedit'
    $regeditItem.Enabled = $false
    $selectedRecordMenu = New-Object System.Windows.Forms.ToolStripMenuItem
    $selectedRecordMenu.Text = 'Selected record'
    $selectedRecordMenu.Enabled = $false
    [void]$selectedRecordMenu.DropDownItems.Add($regeditItem)
    [void]$selectedRecordMenu.DropDownItems.Add($virusTotalItem)
    $disableSelectedItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $disableSelectedItem.Text = 'Disable all selected'
    $enableSelectedItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $enableSelectedItem.Text = 'Enable all selected'
    $searchBrokenItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $searchBrokenItem.Name = 'SearchBroken'
    $searchBrokenItem.Text = 'Search broken records'
    $restartItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $restartItem.Text = 'Restart Windows Explorer'
    $restartItem.Add_Click({
        $choice = [System.Windows.Forms.MessageBox]::Show(
            $form, 'Restart Explorer in this session? Open Explorer windows may close. Explorer may start with the same permissions as WinMenuMaid.',
            'WinMenuMaid', [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Warning)
        if ($choice -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        try {
            Restart-ExplorerShell
            Set-FooterText $status 'Explorer restart requested.' $footerBoldFont
        } catch {
            Write-AppError "Could not restart Explorer: $($_.Exception.Message)"
            [System.Windows.Forms.MessageBox]::Show("Could not restart Explorer:`n$($_.Exception.Message)", 'WinMenuMaid') | Out-Null
        }
    })
    [void]$actionsMenu.DropDownItems.Add($refreshItem)
    [void]$actionsMenu.DropDownItems.Add($searchBrokenItem)
    [void]$actionsMenu.DropDownItems.Add($clearAllItem)
    [void]$actionsMenu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    [void]$actionsMenu.DropDownItems.Add($selectedRecordMenu)
    [void]$actionsMenu.DropDownItems.Add($enableSelectedItem)
    [void]$actionsMenu.DropDownItems.Add($disableSelectedItem)
    [void]$actionsMenu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    [void]$actionsMenu.DropDownItems.Add($restartItem)
    $viewMenu = New-Object System.Windows.Forms.ToolStripMenuItem
    $viewMenu.Text = '&View'
    $columnsMenu = New-Object System.Windows.Forms.ToolStripMenuItem
    $columnsMenu.Text = '&Columns'
    [void]$viewMenu.DropDownItems.Add($columnsMenu)
    $specialRecordsMenu = New-Object System.Windows.Forms.ToolStripMenuItem
    $specialRecordsMenu.Text = 'Show special records'
    [void]$viewMenu.DropDownItems.Add($specialRecordsMenu)
    $microsoftItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $microsoftItem.Name = 'ShowMicrosoft'
    $microsoftItem.Text = 'Show publisher Microsoft'
    $microsoftItem.CheckOnClick = $true
    $microsoftItem.Checked = $false
    [void]$specialRecordsMenu.DropDownItems.Add($microsoftItem)
    $unidentifiedItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $unidentifiedItem.Name = 'ShowUnidentified'
    $unidentifiedItem.Text = 'Show unidentified publishers'
    $unidentifiedItem.CheckOnClick = $true
    $unidentifiedItem.Checked = $false
    [void]$specialRecordsMenu.DropDownItems.Add($unidentifiedItem)
    $showDetailsItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $showDetailsItem.Name = 'ShowRecordDetails'
    $showDetailsItem.Text = 'Show record Details'
    $showDetailsItem.ShortcutKeyDisplayString = 'Space (table)'
    $showDetailsItem.CheckOnClick = $true
    [void]$viewMenu.DropDownItems.Add($showDetailsItem)
    [void]$menu.Items.Add($viewMenu)
    [void]$menu.Items.Add($actionsMenu)
    $helpMenu = New-Object System.Windows.Forms.ToolStripMenuItem
    $helpMenu.Text = '&Help'
    $aboutItem = New-Object System.Windows.Forms.ToolStripMenuItem
    $aboutItem.Text = '&About'
    $aboutItem.Add_Click({ Show-AboutDialog $form })
    [void]$helpMenu.DropDownItems.Add($aboutItem)
    [void]$menu.Items.Add($helpMenu)
    $form.MainMenuStrip = $menu

    $searchBar = New-Object System.Windows.Forms.Panel
    $searchBar.Dock = 'Top'
    $searchBar.Height = 40
    $searchLabel = New-Object System.Windows.Forms.Label
    $searchLabel.Text = 'Search:'
    $searchLabel.AutoSize = $true
    $searchLabel.Location = New-Object System.Drawing.Point(10, 12)
    $search = New-Object System.Windows.Forms.TextBox
    $search.Name = 'GlobalSearch'
    $search.Location = New-Object System.Drawing.Point(65, 9)
    $search.Width = 350
    $search.Anchor = 'Top, Left'
    Set-ColumnSearchPlaceholder $search 'global search'
    $form.Add_KeyDown({
        param($sender, $eventArgs)
        if ($eventArgs.KeyCode -eq [System.Windows.Forms.Keys]::F -and
            $eventArgs.Modifiers -eq [System.Windows.Forms.Keys]::Control) {
            [void]$search.Focus()
            $eventArgs.SuppressKeyPress = $true
        }
    })
    $searchBar.Controls.Add($searchLabel)
    $searchBar.Controls.Add($search)
    $searchBar.Add_Resize({
        $search.Width = [Math]::Max(150, ($searchBar.ClientSize.Width - $search.Left - 10))
    })

    $grid = New-Object WinMenuMaid.UIV2.MenuGrid
    $grid.Name = 'Entries'
    $grid.Font = $form.Font
    $grid.Add_DetailsSpacePressed({ $showDetailsItem.PerformClick() })
    $grid.Dock = 'Fill'
    $grid.AllowUserToAddRows = $false
    $grid.AllowUserToDeleteRows = $false
    $grid.AllowUserToResizeRows = $false
    $grid.AllowUserToOrderColumns = $true
    $grid.RowHeadersVisible = $false
    $grid.MultiSelect = $true
    $grid.AutoSizeColumnsMode = 'Fill'
    $grid.SelectionMode = 'FullRowSelect'
    $grid.GridColor = [System.Drawing.Color]::LightGray
    $grid.EnableHeadersVisualStyles = $false
    $headerFont = New-Object System.Drawing.Font($grid.Font, [System.Drawing.FontStyle]::Bold)
    $grid.ColumnHeadersDefaultCellStyle.Font = $headerFont
    $grid.ColumnHeadersDefaultCellStyle.BackColor = [System.Drawing.SystemColors]::Control
    $grid.ColumnHeadersDefaultCellStyle.ForeColor = [System.Drawing.SystemColors]::ControlText
    $grid.ColumnHeadersDefaultCellStyle.SelectionBackColor = [System.Drawing.SystemColors]::Control
    $grid.ColumnHeadersDefaultCellStyle.SelectionForeColor = [System.Drawing.SystemColors]::ControlText
    $grid.ColumnHeadersHeightSizeMode = 'DisableResizing'
    $searchHeight = $grid.Font.Height + 9
    $grid.ColumnHeadersHeight = $headerFont.Height + $searchHeight + 9
    $tableContainer = New-Object System.Windows.Forms.Panel
    $tableContainer.Dock = 'Fill'
    $tableContainer.Padding = New-Object System.Windows.Forms.Padding(10, 0, 10, 0)
    $loadingOverlay = New-Object System.Windows.Forms.Panel
    $loadingOverlay.Name = 'LoadingOverlay'
    $loadingOverlay.Dock = 'Fill'
    $loadingOverlay.Visible = $false
    $loadingOverlay.BackColor = [System.Drawing.Color]::FromArgb(235, 245, 245, 245)
    $loadingCard = New-Object System.Windows.Forms.Panel
    $loadingCard.Size = New-Object System.Drawing.Size(280, 162)
    $loadingCard.BackColor = [System.Drawing.Color]::White
    $loadingCard.BorderStyle = 'FixedSingle'
    $loadingTitle = New-Object System.Windows.Forms.Label
    $loadingTitle.Text = $form.Text
    $loadingTitle.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
    $loadingTitle.TextAlign = 'MiddleCenter'
    $loadingTitle.Location = New-Object System.Drawing.Point(4, 4)
    $loadingTitle.Size = New-Object System.Drawing.Size(270, 24)
    $loadingLabel = New-Object System.Windows.Forms.Label
    $loadingLabel.Text = 'Scanning registry...'
    $loadingLabel.Font = New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Regular)
    $loadingLabel.TextAlign = 'MiddleCenter'
    $loadingLabel.AutoSize = $false
    $loadingLabel.Location = New-Object System.Drawing.Point(4, 100)
    $loadingLabel.Size = New-Object System.Drawing.Size(270, 36)
    $loadingLogo = New-Object System.Windows.Forms.PictureBox
    $loadingLogo.Image = $appLogo
    $loadingLogo.Size = New-Object System.Drawing.Size(64, 64)
    $loadingLogo.Location = New-Object System.Drawing.Point(107, 34)
    $loadingProgress = New-Object System.Windows.Forms.ProgressBar
    $loadingProgress.Dock = 'Bottom'
    $loadingProgress.Height = 18
    $loadingProgress.Style = 'Marquee'
    $loadingProgress.MarqueeAnimationSpeed = 80
    [void]$loadingCard.Controls.Add($loadingTitle)
    [void]$loadingCard.Controls.Add($loadingLogo)
    [void]$loadingCard.Controls.Add($loadingLabel)
    [void]$loadingCard.Controls.Add($loadingProgress)
    [void]$loadingOverlay.Controls.Add($loadingCard)
    [void]$tableContainer.Controls.Add($grid)
    [void]$tableContainer.Controls.Add($loadingOverlay)
    $positionLoadingCard = {
        $loadingCard.Location = New-Object System.Drawing.Point(
            [Math]::Max(0, ($loadingOverlay.Width - $loadingCard.Width) / 2),
            [Math]::Max(0, ($loadingOverlay.Height - $loadingCard.Height) / 2))
    }
    $loadingOverlay.Add_Resize({ & $positionLoadingCard })
    $showLoadingOverlay = {
        param([string]$Message = 'Scanning registry...')
        $loadingLabel.Text = $Message
        & $positionLoadingCard
        $loadingOverlay.Visible = $true
        $loadingOverlay.BringToFront()
    }
    $hideLoadingOverlay = {
        $loadingOverlay.Visible = $false
        $loadingOverlay.SendToBack()
    }
    $check = New-Object System.Windows.Forms.DataGridViewCheckBoxColumn
    $check.HeaderText = 'Enabled'
    Set-EnabledColumnWidth $check $headerFont
    $check.FlatStyle = 'Flat'
    $check.SortMode = 'Programmatic'
    [void]$grid.Columns.Add($check)
    $preferencesPath = Join-Path $env:LOCALAPPDATA 'WinMenuMaid\columns.json'
    try {
        $preferences = Get-ColumnPreferences $preferencesPath
    } catch {
        Write-AppError "Could not load column preferences: $($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show("Could not load column preferences; defaults will be used:`n$($_.Exception.Message)", 'WinMenuMaid') | Out-Null
        $preferences = @{}
    }
    foreach ($heading in @('Name', 'Location', 'Publisher', 'Type', 'Scope', 'File path', 'Registry key', 'Command', 'CLSID', 'Access')) {
        $column = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $column.HeaderText = $heading
        $column.ReadOnly = $true
        $column.SortMode = 'Programmatic'
        if ($heading -in @('Scope', 'Access', 'Location')) {
            Set-CompactColumnWidth $column
        } else {
            $column.MinimumWidth = if ($heading -in @('File path', 'Registry key', 'Command', 'CLSID')) { 150 } else { 100 }
        }
        $column.Visible = if ($preferences.ContainsKey($heading)) { $preferences[$heading] } else { $heading -notin @('Type', 'CLSID') }
        [void]$grid.Columns.Add($column)
        $columnItem = New-Object System.Windows.Forms.ToolStripMenuItem
        $columnItem.Text = $heading
        $columnItem.Checked = $column.Visible
        $columnItem.CheckOnClick = $true
        $columnItem.Tag = $column
        $columnItem.Add_CheckedChanged({
            param($sender, $eventArgs)
            $sender.Tag.Visible = $sender.Checked
            if ($sender.Checked -and -not $state.Loading) { Update-CompactColumnWidths $grid }
            $values = @{}
            foreach ($item in $columnsMenu.DropDownItems) { $values[$item.Text] = $item.Checked }
            try {
                Save-ColumnPreferences $preferencesPath $values
            } catch {
                Write-AppError "Could not save column preferences: $($_.Exception.Message)"
                [System.Windows.Forms.MessageBox]::Show("The column changed, but preferences could not be saved:`n$($_.Exception.Message)", 'WinMenuMaid') | Out-Null
            }
        })
        [void]$columnsMenu.DropDownItems.Add($columnItem)
    }
    $displayOrder = @(0, 1, 2, 4, 3, 6, 8, 9, 7, 5, 10)
    for ($i = 0; $i -lt $displayOrder.Count; $i++) {
        $grid.Columns[$displayOrder[$i]].DisplayIndex = $i
    }
    if ($savedLayout.ContainsKey('ColumnOrder')) {
        $ordered = @($grid.Columns | Sort-Object DisplayIndex)
        $position = 0
        foreach ($heading in $savedLayout.ColumnOrder) {
            $column = $ordered | Where-Object { $_.HeaderText -eq $heading } | Select-Object -First 1
            if ($null -ne $column) { $column.DisplayIndex = $position; $position++ }
        }
    }
    Update-ColumnMenuOrder $columnsMenu
    $columnsMenu.Add_DropDownOpening({ Update-ColumnMenuOrder $columnsMenu })
    $columnSearchBoxes = @{}
    $columnSearchToolTip = New-Object System.Windows.Forms.ToolTip
    foreach ($column in $grid.Columns) {
        if ($column.Index -eq 0) {
            $column.HeaderCell.Style.Padding = New-Object System.Windows.Forms.Padding(0, 0, 0, ($searchHeight + 4))
            $column.HeaderCell.ToolTipText = 'Click to sort; click the lower-right arrow to filter.'
            continue
        }
        $column.HeaderCell.Style.Padding = New-Object System.Windows.Forms.Padding(0, 0, 20, ($searchHeight + 4))
        $column.HeaderCell.ToolTipText = 'Click to sort; click the arrow to filter.'
        $box = New-Object System.Windows.Forms.TextBox
        $box.Tag = $column.Index
        Set-ColumnSearchPlaceholder $box $column.HeaderText
        $columnSearchBoxes[$column.Index] = $box
        $columnSearchToolTip.SetToolTip($box, "Search $($column.HeaderText)")
        [void]$grid.Controls.Add($box)
    }
    $layoutColumnSearches = { Update-ColumnSearchLayout $grid $columnSearchBoxes }
    $layoutTimer = New-Object System.Windows.Forms.Timer
    $layoutTimer.Interval = 25
    $layoutTimer.Add_Tick({ $layoutTimer.Stop(); & $layoutColumnSearches })
    $scheduleColumnSearchLayout = { if (-not $layoutTimer.Enabled) { $layoutTimer.Start() } }
    $grid.Add_ColumnWidthChanged({ & $scheduleColumnSearchLayout })
    $grid.Add_ColumnDisplayIndexChanged({ & $scheduleColumnSearchLayout })
    $grid.Add_ColumnVisibilityChanged({
        param($sender, $eventArgs)
        if (-not $eventArgs.Column.Visible -and $columnSearchBoxes.ContainsKey($eventArgs.Column.Index)) {
            $columnSearchBoxes[$eventArgs.Column.Index].Clear()
        }
        & $scheduleColumnSearchLayout
    })
    $grid.Add_Scroll({ & $scheduleColumnSearchLayout })
    $grid.Add_Resize({ & $scheduleColumnSearchLayout })
    $bar = New-Object System.Windows.Forms.Panel
    $bar.Dock = 'Bottom'
    $bar.Height = 36
    $footerLayout = New-Object System.Windows.Forms.TableLayoutPanel
    $footerLayout.Dock = 'Fill'
    $footerLayout.ColumnCount = 2
    $footerLayout.RowCount = 1
    $footerLayout.Padding = New-Object System.Windows.Forms.Padding(10, 2, 10, 2)
    [void]$footerLayout.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 45)))
    [void]$footerLayout.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 55)))
    [void]$footerLayout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    $status = New-Object System.Windows.Forms.RichTextBox
    $status.Name = 'Status'
    $status.Dock = 'Fill'
    $status.BorderStyle = 'None'
    $status.BackColor = [System.Drawing.SystemColors]::Control
    $status.Font = $grid.Font
    $status.ReadOnly = $true
    $status.Multiline = $false
    $status.WordWrap = $false
    $status.ScrollBars = 'None'
    $status.DetectUrls = $false
    $status.TabStop = $false
    $counts = New-Object System.Windows.Forms.RichTextBox
    $counts.Name = 'Counts'
    $counts.Dock = 'Fill'
    $counts.BorderStyle = 'None'
    $counts.BackColor = [System.Drawing.SystemColors]::Control
    $counts.Font = $grid.Font
    $counts.ReadOnly = $true
    $counts.Multiline = $false
    $counts.WordWrap = $false
    $counts.ScrollBars = 'None'
    $counts.DetectUrls = $false
    $counts.TabStop = $false
    $footerBoldFont = New-Object System.Drawing.Font($grid.Font, [System.Drawing.FontStyle]::Bold)
    $fontRefs = @{ App = [ref]$appFont; Header = [ref]$headerFont; Footer = [ref]$footerBoldFont; SearchHeight = [ref]$searchHeight }
    $retiredFonts = New-Object 'System.Collections.Generic.List[System.Drawing.Font]'
    Set-FooterText $counts 'Detected: 0 | Shown: 0 | Filtered out: 0' $footerBoldFont -RightAlign
    [void]$footerLayout.Controls.Add($status, 0, 0)
    [void]$footerLayout.Controls.Add($counts, 1, 0)
    $detailsToolTip = New-Object System.Windows.Forms.ToolTip
    $detailsPanel = New-Object System.Windows.Forms.Panel
    $detailsPanel.Name = 'RecordDetails'
    $detailsPanel.Dock = 'Bottom'
    $detailsPanel.Height = 0
    $detailsPanel.Visible = $false
    $detailsPanel.AutoScroll = $true
    $detailsLayout = New-Object System.Windows.Forms.TableLayoutPanel
    $detailsLayout.Dock = 'Top'
    $detailsLayout.AutoSize = $true
    $detailsLayout.ColumnCount = 3
    $detailsLayout.RowCount = 8
    $detailsLayout.Padding = New-Object System.Windows.Forms.Padding(10, 4, 10, 4)
    [void]$detailsLayout.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, 95)))
    [void]$detailsLayout.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$detailsLayout.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, 120)))
    $detailFields = @{}
    $detailRow = 0
    foreach ($heading in @('Name', 'Location', 'Publisher', 'File path', 'Command', 'Registry key', 'Scope', 'Broken reasons')) {
        $label = New-Object System.Windows.Forms.Label
        $label.Text = $heading + ':'
        $label.AutoSize = $true
        $label.Anchor = 'Left'
        $value = New-Object System.Windows.Forms.TextBox
        $value.Name = 'Detail' + ($heading -replace ' ', '')
        $value.ReadOnly = $true
        if ($heading -eq 'Broken reasons') {
            $value.Multiline = $true
            $value.Height = 55
            $value.ScrollBars = 'Vertical'
        }
        $value.Dock = 'Fill'
        $detailFields[$heading] = $value
        [void]$detailsLayout.Controls.Add($label, 0, $detailRow)
        [void]$detailsLayout.Controls.Add($value, 1, $detailRow)
        $detailRow++
    }
    $openFolderButton = New-Object System.Windows.Forms.Button
    $openFolderButton.Name = 'DetailOpenFolder'
    $openFolderButton.Text = 'Open folder'
    $openFolderButton.Dock = 'Fill'
    $openFolderButton.Enabled = $false
    [void]$detailsLayout.Controls.Add($openFolderButton, 2, 3)
    $openRegeditButton = New-Object System.Windows.Forms.Button
    $openRegeditButton.Name = 'DetailOpenRegedit'
    $openRegeditButton.Text = 'Open in regedit'
    $openRegeditButton.Dock = 'Fill'
    $openRegeditButton.Enabled = $false
    [void]$detailsLayout.Controls.Add($openRegeditButton, 2, 5)
    [void]$detailsPanel.Controls.Add($detailsLayout)
    $detailsGrip = New-Object System.Windows.Forms.Panel
    $detailsGrip.Name = 'DetailsGrip'
    $detailsGrip.Dock = 'Bottom'
    $detailsGrip.Height = 8
    $detailsGrip.Cursor = [System.Windows.Forms.Cursors]::HSplit
    $detailsGrip.BackColor = [System.Drawing.SystemColors]::ControlDark
    $detailsToolTip.SetToolTip($detailsGrip, 'Drag up to show record details; drag down to hide them.')
    $detailsState = @{
        Height = if ($savedLayout.ContainsKey('DetailsHeight')) { $savedLayout.DetailsHeight } else { 190 }
        Dragging = $false; StartY = 0; StartHeight = 0
    }
    $setDetailsHeight = {
        param([int]$Height)
        $wasVisible = $detailsPanel.Visible
        $maximum = [Math]::Max(0, $tableContainer.Height + $detailsPanel.Height - 100)
        $height = [Math]::Min([Math]::Max(0, $Height), $maximum)
        if ($height -lt 30) { $height = 0 }
        if ($height -gt 0) { $detailsState.Height = $height }
        $detailsPanel.Height = $height
        $detailsPanel.Visible = $height -gt 0
        $showDetailsItem.Checked = $height -gt 0
        if ($detailsPanel.Visible -and -not $wasVisible) { & $updateRecordDetails }
    }
    $showDetailsItem.Add_Click({
        if ($showDetailsItem.Checked) { & $setDetailsHeight $detailsState.Height } else { & $setDetailsHeight 0 }
    })
    $detailsGrip.Add_MouseDown({
        param($sender, $eventArgs)
        if ($eventArgs.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
        $detailsState.Dragging = $true
        $detailsState.StartY = $detailsGrip.PointToScreen($eventArgs.Location).Y
        $detailsState.StartHeight = $detailsPanel.Height
        $detailsGrip.Capture = $true
    })
    $detailsGrip.Add_MouseMove({
        param($sender, $eventArgs)
        if (-not $detailsState.Dragging) { return }
        $currentY = $detailsGrip.PointToScreen($eventArgs.Location).Y
        & $setDetailsHeight ($detailsState.StartHeight + $detailsState.StartY - $currentY)
    })
    $detailsGrip.Add_MouseUp({
        if ($detailsState.Dragging) { $detailsState.Dragging = $false; $detailsGrip.Capture = $false }
    })
    $detailsGrip.Add_MouseCaptureChanged({ if (-not $detailsGrip.Capture) { $detailsState.Dragging = $false } })
    $updateRecordDetails = {
        $row = if ($grid.SelectedRows.Count -eq 1) { $grid.SelectedRows[0] } else { $null }
        foreach ($heading in $detailFields.Keys) { $detailFields[$heading].Clear() }
        if ($null -eq $row -or $null -eq $row.Tag) { return }
        $detailFields['Name'].Text = [string]$row.Tag.Name
        $detailFields['Location'].Text = [string]$row.Tag.Location
        $detailFields['Publisher'].Text = [string]$row.Cells[3].Value
        $detailFields['File path'].Text = [string]$row.Tag.File
        $detailFields['Command'].Text = [string]$row.Tag.Command
        $detailFields['Registry key'].Text = [string]$row.Cells[7].Value
        $detailFields['Scope'].Text = [string]$row.Cells[5].Value
        $reasons = @($row.Tag.BrokenReasons)
        $detailFields['Broken reasons'].Text = if ($reasons.Count -gt 0) { $reasons -join "`r`n" } else { 'None detected' }
    }
    $grid.Add_SelectionChanged({
        $virusTotalItem.Enabled = $grid.SelectedRows.Count -eq 1 -and $null -ne $grid.SelectedRows[0].Tag
        $regeditItem.Enabled = -not [string]::IsNullOrWhiteSpace((Get-SelectedRegistryPath $grid))
        $openRegeditButton.Enabled = $regeditItem.Enabled
        $openFolderButton.Enabled = -not [string]::IsNullOrWhiteSpace((Get-SelectedMenuFilePath $grid))
        $selectedRecordMenu.Enabled = $virusTotalItem.Enabled -or $regeditItem.Enabled
        if ($detailsPanel.Visible) { & $updateRecordDetails }
    })
    $bar.Controls.Add($footerLayout)
    $form.Controls.Add($tableContainer)
    $form.Controls.Add($detailsGrip)
    $form.Controls.Add($detailsPanel)
    $form.Controls.Add($bar)
    $form.Controls.Add($searchBar)
    $form.Controls.Add($menu)

    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
        $isAdmin = $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } finally { $identity.Dispose() }
    $state = @{
        Loading = $false; Clearing = $false; Closing = $false; ShowMicrosoft = $false; ShowUnidentified = $false
        BrokenOnly = $false; Scan = $null; Entries = $null; Next = 0; DeferredEntries = @(); PendingEntries = @(); DeferredNext = 0
        AllEntryCount = 0; Unidentified = 0; ScanWatch = $null; ScanElapsedMs = 0.0
        RowRenderElapsedMs = 0.0; FilterElapsedMs = 0.0; FilterWork = $null; FinishingLoad = $false
        Phase = 'Idle'; Warnings = @(); LastError = $null
    }
    $form.Tag = $state
    $columnFilters = @{}
    $columnSearches = @{}
    $sortState = @{ Column = $null; Descending = $false }
    $filterMenu = New-Object System.Windows.Forms.ContextMenuStrip
    $gridStyle = @{}
    $headerStyle = @{}
    foreach ($property in @('BackColor', 'ForeColor', 'SelectionBackColor', 'SelectionForeColor')) {
        $gridStyle[$property] = $grid.DefaultCellStyle.$property
        $headerStyle[$property] = $grid.ColumnHeadersDefaultCellStyle.$property
    }
    $themeState = @{
        Controls = @{}; Menus = @{}; GridBackground = $grid.BackgroundColor; GridLines = $grid.GridColor
        GridStyle = $gridStyle; HeaderStyle = $headerStyle
        Renderer = (New-Object System.Windows.Forms.ToolStripProfessionalRenderer((New-Object WinMenuMaid.UIV2.DraculaColorTable)))
    }
    Set-WindowTheme $form $grid $menu $filterMenu $appPreferences.Theme $themeState $columnFilters
    $updatePerformanceToolTip = {
        $text = 'Last timings (ms) - scan: {0:N1}; row creation: {1:N1}; filter: {2:N1}' -f `
            $state.ScanElapsedMs, $state.RowRenderElapsedMs, $state.FilterElapsedMs
        $detailsToolTip.SetToolTip($status, $text)
        if ($state.Warnings.Count -gt 0) {
            $warningsText = ($state.Warnings | ForEach-Object { "$($_.Hive)\$($_.Path): $($_.Message)" }) -join "`n"
            $detailsToolTip.SetToolTip($status, "$text`n`nAccess warnings:`n$warningsText")
        }
    }
    $filterWorkTimer = New-Object System.Windows.Forms.Timer
    $filterWorkTimer.Interval = 15
    $filterWorkTimer.Add_Tick({
        if ($state.Closing -or $null -eq $state.FilterWork) {
            $filterWorkTimer.Stop()
            return
        }
        try {
            $work = $state.FilterWork
            $filterWatch = [System.Diagnostics.Stopwatch]::StartNew()
            $result = Update-MenuFilter $grid $work.Search $work.Filters $work.ShowUnidentified $work.BrokenOnly $work.Searches $work.ShowMicrosoft $state.AllEntryCount $work.Progress 15
            $filterWatch.Stop()
            $state.FilterElapsedMs += $filterWatch.Elapsed.TotalMilliseconds
            if (-not $result.Completed) { return }
            $filterWorkTimer.Stop()
            $state.FilterWork = $null
            Update-CompactColumnWidths $grid
            $countText = "Detected: $($result.Detected) | Shown: $($result.Shown) | Filtered out: $($result.Filtered)"
            $filterDescriptions = @(Update-ColumnFilterIndicators $grid $columnFilters $appPreferences.Theme)
            if ($filterDescriptions.Count -gt 0) {
                $countText = "Header filters: $($filterDescriptions.Count) | $countText"
            }
            Set-FooterText $counts $countText $footerBoldFont -RightAlign
            $detailsToolTip.SetToolTip($counts, ($filterDescriptions -join "`n"))
            & $updatePerformanceToolTip
            $grid.Invalidate()
            if ($state.FinishingLoad) {
                $state.FinishingLoad = $false
                $state.Loading = $false
                $state.Phase = 'Idle'
                $grid.Enabled = $true
                $clearAllItem.Enabled = $true
                & $hideLoadingOverlay
                $statusText = if ($state.ShowUnidentified) {
                    "$($state.Unidentified) unidentified entries included. Publisher metadata is unverified."
                } else {
                    "$($state.Unidentified) unidentified entries hidden. Publisher metadata is unverified."
                }
                Set-FooterText $status $statusText $footerBoldFont
                if ($state.Warnings.Count -gt 0) {
                    Set-FooterText $status "Partial results: $($state.Warnings.Count) access warning(s)." $footerBoldFont
                }
            }
        } catch {
            $state.LastError = $_.Exception.Message
            Write-AppError "Could not filter the table: $($state.LastError)"
            $filterWorkTimer.Stop()
            $state.FilterWork = $null
            $state.FinishingLoad = $false
            $state.Loading = $false
            $state.Phase = 'Failed'
            $grid.Enabled = $true
            $clearAllItem.Enabled = $true
            & $hideLoadingOverlay
            Set-FooterText $status 'Filtering failed.' $footerBoldFont
            [System.Windows.Forms.MessageBox]::Show($form, "Could not filter the table:`n$($_.Exception.Message)", 'WinMenuMaid') | Out-Null
        }
    })
    $applyFilter = {
        $filterTimer.Stop()
        $filterWorkTimer.Stop()
        $state.FilterElapsedMs = 0.0
        $state.FilterWork = @{
            Search = $search.Text; Filters = $columnFilters.Clone(); Searches = $columnSearches.Clone()
            ShowUnidentified = $state.ShowUnidentified; ShowMicrosoft = $state.ShowMicrosoft
            BrokenOnly = $state.BrokenOnly; Progress = @{ Next = 0; Shown = 0 }
        }
        $filterWorkTimer.Start()
        if ($state.FinishingLoad) { $state.Phase = 'Filtering' }
    }
    $filterTimer = New-Object System.Windows.Forms.Timer
    $filterTimer.Interval = 200
    $filterTimer.Add_Tick({
        $filterTimer.Stop()
        if (-not $state.Loading -and -not $state.Clearing) { & $applyFilter }
    })
    $scheduleFilter = {
        if ($state.Clearing) { return }
        if ($state.FinishingLoad) { & $applyFilter; return }
        if ($state.Loading) { return }
        $filterWorkTimer.Stop()
        $state.FilterWork = $null
        $filterTimer.Stop()
        $filterTimer.Start()
    }
    $search.Add_TextChanged({
        & $scheduleFilter
    })
    foreach ($box in $columnSearchBoxes.Values) {
        $box.Add_TextChanged({
            param($sender, $eventArgs)
            if ($sender.Text.Length -eq 0) {
                $columnSearches.Remove([int]$sender.Tag)
            } else {
                $columnSearches[[int]$sender.Tag] = $sender.Text
            }
            & $scheduleFilter
        })
    }
    $syncPublisherRows = {
        if ($state.Closing -or $state.Phase -eq 'Scanning') { return }
        $filterTimer.Stop()
        $filterWorkTimer.Stop()
        $state.FilterWork = $null
        $state.FinishingLoad = $false
        for ($i = $grid.Rows.Count - 1; $i -ge 0; $i--) {
            $entry = $grid.Rows[$i].Tag
            if ((-not $state.ShowUnidentified -and $entry.IsUnidentified) -or
                (-not $state.ShowMicrosoft -and $entry.Publisher -eq 'Microsoft Corporation')) {
                $grid.Rows.RemoveAt($i)
            }
        }
        $state.PendingEntries = @(Get-PendingMenuEntries $grid $state.DeferredEntries $state.ShowMicrosoft $state.ShowUnidentified)
        $state.DeferredNext = 0
        $state.Loading = $true
        $state.Phase = 'Populating'
        $grid.Enabled = $false
        $clearAllItem.Enabled = $false
        & $showLoadingOverlay 'Updating publisher records...'
        $scanTimer.Start()
    }
    $unidentifiedItem.Add_Click({
        $state.ShowUnidentified = $unidentifiedItem.Checked
        & $syncPublisherRows
    })
    $microsoftItem.Add_Click({
        $state.ShowMicrosoft = $microsoftItem.Checked
        & $syncPublisherRows
    })
    $scanTimer = New-Object System.Windows.Forms.Timer
    $scanTimer.Interval = 15
    $scanTimer.Add_Tick({
        try {
            if ($state.Closing) { return }
            $filterWorkTimer.Stop()
            $state.FilterWork = $null
            if ($null -ne $state.Scan) {
                if (-not $state.Scan.Handle.IsCompleted) { return }
                $scan = $state.Scan
                $state.Scan = $null
                try {
                    $output = $scan.PowerShell.EndInvoke($scan.Handle)
                    if ($output.Count -ne 1) { throw 'The scan returned an unexpected result.' }
                    $result = $output[0]
                } finally { $scan.PowerShell.Dispose() }
                $state.ScanWatch.Stop()
                $state.ScanElapsedMs = $state.ScanWatch.Elapsed.TotalMilliseconds
                $state.Phase = 'Populating'
                $state.Warnings = @($result.Warnings)
                foreach ($warning in $state.Warnings) {
                    Write-AppError "Registry scan: $($warning.Hive)\$($warning.Path): $($warning.Message)"
                }
                $state.Entries = @($result.Entries | Where-Object {
                    -not $_.IsUnidentified -and $_.Publisher -ne 'Microsoft Corporation'
                })
                $state.DeferredEntries = @($result.Entries | Where-Object {
                    $_.IsUnidentified -or $_.Publisher -eq 'Microsoft Corporation'
                })
                $state.AllEntryCount = $result.Entries.Count
                $state.Unidentified = $result.Unidentified
                $state.Next = 0
                $grid.Rows.Clear()
                $state.PendingEntries = @(Get-PendingMenuEntries $grid $state.DeferredEntries $state.ShowMicrosoft $state.ShowUnidentified)
                $state.DeferredNext = 0
            }
            if ($null -ne $state.Entries) {
                $batchWatch = [System.Diagnostics.Stopwatch]::StartNew()
                try {
                    $state.Next = Add-MenuEntryRowsSlice $grid $state.Entries $state.Next
                } finally {
                    $batchWatch.Stop()
                    $state.RowRenderElapsedMs += $batchWatch.Elapsed.TotalMilliseconds
                }
                if ($state.Next -lt $state.Entries.Count) {
                    Set-FooterText $status "Loading entries: $($state.Next) of $($state.Entries.Count)..." $footerBoldFont
                    & $showLoadingOverlay "Loading entries: $($state.Next) of $($state.Entries.Count)..."
                    return
                }
                $state.Entries = $null
                if ($state.DeferredNext -lt $state.PendingEntries.Count) { return }
            }
            if ($state.DeferredNext -lt $state.PendingEntries.Count) {
                $batchWatch = [System.Diagnostics.Stopwatch]::StartNew()
                try {
                    $state.DeferredNext = Add-MenuEntryRowsSlice $grid $state.PendingEntries $state.DeferredNext
                } finally {
                    $batchWatch.Stop()
                    $state.RowRenderElapsedMs += $batchWatch.Elapsed.TotalMilliseconds
                }
                if ($state.DeferredNext -lt $state.PendingEntries.Count) {
                    Set-FooterText $status "Loading special records: $($state.DeferredNext) of $($state.PendingEntries.Count)..." $footerBoldFont
                    return
                }
            }
            if ($state.Loading) {
                $state.FinishingLoad = $true
                & $showLoadingOverlay 'Applying filters...'
            }
            $scanTimer.Stop()
            & $applyFilter
        } catch {
            $state.LastError = $_.Exception.Message
            $scanTimer.Stop()
            if ($null -ne $state.ScanWatch -and $state.ScanWatch.IsRunning) {
                $state.ScanWatch.Stop()
                $state.ScanElapsedMs = $state.ScanWatch.Elapsed.TotalMilliseconds
            }
            $failedScan = $state.Scan
            $state.Scan = $null
            try {
                Dispose-MenuScan $failedScan
            } catch {
                $state.LastError += "`nScan cleanup failed: $($_.Exception.Message)"
            }
            Write-AppError "Could not scan the registry: $($state.LastError)"
            $state.Entries = $null
            $state.PendingEntries = @()
            $state.DeferredNext = 0
            $state.Loading = $false
            $state.FinishingLoad = $false
            $state.Phase = 'Failed'
            $grid.Enabled = $true
            $clearAllItem.Enabled = $true
            & $hideLoadingOverlay
            Set-FooterText $status 'Scan failed.' $footerBoldFont
            [System.Windows.Forms.MessageBox]::Show("Could not scan the registry:`n$($state.LastError)", 'WinMenuMaid') | Out-Null
        }
    })
    $load = {
        if ($state.Closing) { return }
        $scanTimer.Stop()
        $filterTimer.Stop()
        $filterWorkTimer.Stop()
        $state.FilterWork = $null
        $state.FinishingLoad = $false
        $state.Loading = $true
        $state.Phase = 'Scanning'
        $state.LastError = $null
        $state.Entries = $null
        $state.PendingEntries = @()
        $grid.Enabled = $false
        $clearAllItem.Enabled = $false
        Set-FooterText $status 'Scanning registry...' $footerBoldFont
        & $showLoadingOverlay 'Scanning registry...'
        try {
            $previousScan = $state.Scan
            $state.Scan = $null
            Dispose-MenuScan $previousScan
            $state.ScanElapsedMs = 0.0
            $state.RowRenderElapsedMs = 0.0
            $state.FilterElapsedMs = 0.0
            $state.ScanWatch = [System.Diagnostics.Stopwatch]::StartNew()
            $state.Scan = Start-MenuScan $script:WinMenuMaidScriptPath $isAdmin
            $scanTimer.Start()
        } catch {
            $state.LastError = $_.Exception.Message
            Write-AppError "Could not start registry scan: $($state.LastError)"
            if ($null -ne $state.ScanWatch -and $state.ScanWatch.IsRunning) {
                $state.ScanWatch.Stop()
                $state.ScanElapsedMs = $state.ScanWatch.Elapsed.TotalMilliseconds
            }
            Set-FooterText $status 'Scan failed.' $footerBoldFont
            $state.Loading = $false
            $state.Phase = 'Failed'
            $grid.Enabled = $true
            $clearAllItem.Enabled = $true
            & $hideLoadingOverlay
            [System.Windows.Forms.MessageBox]::Show("Could not scan the registry:`n$($_.Exception.Message)", 'WinMenuMaid') | Out-Null
        }
    }
    $refreshItem.Add_Click({
        $state.BrokenOnly = $false
        $searchBrokenItem.Text = 'Search broken records'
        & $load
    })
    $clearAllItem.Add_Click({
        $wasBrokenOnly = $state.BrokenOnly
        $filterTimer.Stop()
        Clear-MenuFilters $search $columnSearchBoxes $columnFilters $columnSearches $state
        $microsoftItem.Checked = $true
        $unidentifiedItem.Checked = $true
        $searchBrokenItem.Text = 'Search broken records'
        & $applyFilter
        if ($wasBrokenOnly) {
            & $load
        } else {
            Set-FooterText $status "$($state.Unidentified) unidentified entries included. Publisher metadata is unverified." $footerBoldFont
        }
        if (-not $wasBrokenOnly) { & $syncPublisherRows }
    })
    $virusTotalItem.Add_Click({
        $selected = @($grid.SelectedRows | Where-Object { $null -ne $_.Tag })
        if ($selected.Count -ne 1) {
            $virusTotalItem.Enabled = $false
            [System.Windows.Forms.MessageBox]::Show($form, 'Select exactly one entry first.', 'VirusTotal') | Out-Null
            return
        }
        try {
            $url = Get-VirusTotalLookupUrl ([string]$selected[0].Tag.File)
            Start-Process -FilePath $url -ErrorAction Stop | Out-Null
            Set-FooterText $status 'Opened VirusTotal hash lookup; the file contents were not uploaded.' $footerBoldFont
        } catch {
            Write-AppError "Could not open the VirusTotal lookup: $($_.Exception.Message)"
            [System.Windows.Forms.MessageBox]::Show(
                $form, "Could not open the VirusTotal lookup:`n$($_.Exception.Message)", 'VirusTotal') | Out-Null
        }
    })
    $openSelectedRegistry = {
        $path = Get-SelectedRegistryPath $grid
        if ([string]::IsNullOrWhiteSpace($path)) {
            $regeditItem.Enabled = $false
            [System.Windows.Forms.MessageBox]::Show($form, 'Select exactly one entry with a registry path first.', 'WinMenuMaid') | Out-Null
            return
        }
        try {
            Open-RegistryEditor $path
            Set-FooterText $status 'Registry Editor launch requested.' $footerBoldFont
        } catch {
            Write-AppError "Could not open Registry Editor: $($_.Exception.Message)"
            [System.Windows.Forms.MessageBox]::Show($form, "Could not open Registry Editor:`n$($_.Exception.Message)", 'WinMenuMaid') | Out-Null
        }
    }
    $regeditItem.Add_Click($openSelectedRegistry)
    $openRegeditButton.Add_Click($openSelectedRegistry)
    $openFolderButton.Add_Click({
        $path = Get-SelectedMenuFilePath $grid
        if ([string]::IsNullOrWhiteSpace($path)) {
            $openFolderButton.Enabled = $false
            [System.Windows.Forms.MessageBox]::Show($form, 'Select exactly one entry with a file path first.', 'WinMenuMaid') | Out-Null
            return
        }
        try {
            Open-MenuFileDirectory $path
            Set-FooterText $status 'File location opened in Windows Explorer.' $footerBoldFont
        } catch {
            Write-AppError "Could not open the file location: $($_.Exception.Message)"
            [System.Windows.Forms.MessageBox]::Show($form, "Could not open the file location:`n$($_.Exception.Message)", 'WinMenuMaid') | Out-Null
        }
    })
    $searchBrokenItem.Add_Click({
        $choice = Show-BrokenRecordsPrompt $form
        if ($choice -eq [System.Windows.Forms.DialogResult]::Yes) {
            Clear-MenuFilters $search $columnSearchBoxes $columnFilters $columnSearches $state
            $microsoftItem.Checked = $true
            $unidentifiedItem.Checked = $true
        }
        $state.BrokenOnly = $true
        $searchBrokenItem.Text = 'Search broken records (active)'
        & $load
    })
    $setSelectedEnabled = {
        param([bool]$Enabled)
        $verb = if ($Enabled) { 'Enable' } else { 'Disable' }
        $past = if ($Enabled) { 'Enabled' } else { 'Disabled' }
        $selected = @($grid.SelectedRows | Where-Object { $null -ne $_.Tag })
        if ($selected.Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show($form, 'Select one or more rows first.', 'WinMenuMaid',
                [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
            return
        }
        $eligible = @($selected | Where-Object { -not $_.Cells[0].ReadOnly -and [bool]$_.Cells[0].Value -ne $Enabled })
        if ($eligible.Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show($form, "No selected writable entries need to be $($past.ToLowerInvariant()).", 'WinMenuMaid',
                [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
            return
        }
        $choice = Show-MenuBulkConfirmation $form $Enabled $eligible
        if ($choice -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        $direct = @($eligible | Where-Object { $_.Tag.Hive -eq [Microsoft.Win32.RegistryHive]::CurrentUser -or $isAdmin })
        $elevated = @($eligible | Where-Object { $_.Tag.Hive -eq [Microsoft.Win32.RegistryHive]::LocalMachine -and -not $isAdmin })
        try {
            if ($elevated.Count -gt 0) {
                $entries = @($elevated | ForEach-Object { $_.Tag })
                if (-not (Set-MenuEntriesElevated $entries $Enabled)) {
                    Set-FooterText $status 'Administrator approval was cancelled; no selected entries were changed.' $footerBoldFont
                    return
                }
                foreach ($row in $elevated) {
                    $row.Cells[0].Value = $Enabled
                    $null = Get-MenuRowSearchText $row -Refresh
                }
            }
            foreach ($row in $direct) {
                Set-MenuEntryEnabled $row.Tag $Enabled
                $row.Tag.Enabled = $Enabled
                $row.Cells[0].Value = $Enabled
                $null = Get-MenuRowSearchText $row -Refresh
            }
            Set-FooterText $status "$past $($eligible.Count) selected item(s)." $footerBoldFont
            & $applyFilter
        } catch {
            Write-AppError "Could not $($verb.ToLowerInvariant()) selected entries: $($_.Exception.Message)"
            [System.Windows.Forms.MessageBox]::Show(
                $form, "Could not $($verb.ToLowerInvariant()) all selected entries. Some entries may have changed; the list will refresh.`n`n$($_.Exception.Message)", 'WinMenuMaid') | Out-Null
            & $load
        }
    }
    $enableSelectedItem.Add_Click({ & $setSelectedEnabled $true })
    $disableSelectedItem.Add_Click({ & $setSelectedEnabled $false })
    $filterMenu.Add_ItemClicked({
        param($sender, $eventArgs)
        $index = [int]$sender.Tag
        if ($eventArgs.ClickedItem.Tag.Clear) {
            $columnFilters.Remove($index)
        } else {
            $columnFilters[$index] = $eventArgs.ClickedItem.Tag.Value
        }
        & $applyFilter
    })
    $grid.Add_ColumnHeaderMouseClick({
        param($sender, $eventArgs)
        if ($eventArgs.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
        $column = $grid.Columns[$eventArgs.ColumnIndex]
        $filterClick = if ($eventArgs.ColumnIndex -eq 0) {
            $eventArgs.Y -ge $grid.ColumnHeadersHeight - $searchHeight - 4 -and $eventArgs.X -ge ($column.Width / 2)
        } else {
            $eventArgs.X -ge $column.Width - 20
        }
        if ($filterClick) {
            foreach ($item in @($filterMenu.Items)) { $themeState.Menus.Remove($item); $item.Dispose() }
            $filterMenu.Items.Clear()
            $filterMenu.Tag = $eventArgs.ColumnIndex
            $allItem = New-Object System.Windows.Forms.ToolStripMenuItem
            $allItem.Text = '(All values)'
            $allItem.Tag = @{ Clear = $true }
            $allItem.Checked = -not $columnFilters.ContainsKey($eventArgs.ColumnIndex)
            [void]$filterMenu.Items.Add($allItem)
            foreach ($value in @(Get-ColumnFilterValues $grid $eventArgs.ColumnIndex $state.DeferredEntries)) {
                $item = New-Object System.Windows.Forms.ToolStripMenuItem
                $item.Text = if ($value -eq '') { '(Blank)' } else { $value }
                $item.Tag = @{ Clear = $false; Value = $value }
                $item.Checked = $columnFilters.ContainsKey($eventArgs.ColumnIndex) -and
                    [string]::Equals($columnFilters[$eventArgs.ColumnIndex], $value, [StringComparison]::OrdinalIgnoreCase)
                [void]$filterMenu.Items.Add($item)
            }
            $rect = $grid.GetCellDisplayRectangle($eventArgs.ColumnIndex, -1, $true)
            Set-ThemeMenu $filterMenu $appPreferences.Theme $themeState.Menus $themeState.Renderer
            $filterMenu.Show($grid, (New-Object System.Drawing.Point(($rect.Right - 20), $rect.Bottom)))
        } else {
            Sort-MenuGrid $grid $column $sortState
            & $applyFilter
        }
    })
    $grid.Add_CellDoubleClick({
        param($sender, $eventArgs)
        if ($eventArgs.RowIndex -lt 0 -or $eventArgs.ColumnIndex -lt 0) { return }
        $text = Get-MenuCellClipboardText $grid.Rows[$eventArgs.RowIndex].Cells[$eventArgs.ColumnIndex]
        if ($null -eq $text) { return }
        try {
            [System.Windows.Forms.Clipboard]::SetText($text, [System.Windows.Forms.TextDataFormat]::UnicodeText)
            Set-FooterText $status 'Copied cell content to the clipboard.' $footerBoldFont
        } catch {
            Write-AppError "Could not copy the cell content: $($_.Exception.Message)"
            [System.Windows.Forms.MessageBox]::Show(
                $form, "Could not copy the cell content to the clipboard:`n$($_.Exception.Message)", 'WinMenuMaid') | Out-Null
        }
    })
    $grid.Add_CellPainting({
        param($sender, $eventArgs)
        if ($eventArgs.RowIndex -eq -1 -and $eventArgs.ColumnIndex -ge 0) {
            if ($eventArgs.ColumnIndex -eq 0) {
                $eventArgs.Paint($eventArgs.ClipBounds, [System.Windows.Forms.DataGridViewPaintParts]::All -band
                    (-bnot [System.Windows.Forms.DataGridViewPaintParts]::ContentForeground))
                $labelBounds = New-Object System.Drawing.Rectangle(
                    ($eventArgs.CellBounds.X + 2), $eventArgs.CellBounds.Y,
                    ($eventArgs.CellBounds.Width - 4), ($eventArgs.CellBounds.Height - $searchHeight - 4))
                $flags = [System.Windows.Forms.TextFormatFlags]::NoPadding -bor [System.Windows.Forms.TextFormatFlags]::NoPrefix -bor
                    [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::EndEllipsis
                [System.Windows.Forms.TextRenderer]::DrawText($eventArgs.Graphics, $grid.Columns[0].HeaderText,
                    $eventArgs.CellStyle.Font, $labelBounds, $eventArgs.CellStyle.ForeColor, $flags)
            } else {
                $eventArgs.Paint($eventArgs.ClipBounds, [System.Windows.Forms.DataGridViewPaintParts]::All)
            }
            $color = if ($appPreferences.Theme -eq 'Dracula') {
                if ($columnFilters.ContainsKey($eventArgs.ColumnIndex)) { [System.Drawing.Color]::FromArgb(255, 121, 198) }
                else { [System.Drawing.Color]::FromArgb(248, 248, 242) }
            } elseif ($columnFilters.ContainsKey($eventArgs.ColumnIndex)) { [System.Drawing.Color]::RoyalBlue }
            else { [System.Drawing.SystemColors]::ControlText }
            $pen = New-Object System.Drawing.Pen($color, 1.5)
            try {
                $x = $eventArgs.CellBounds.Right - 13
                $y = if ($eventArgs.ColumnIndex -eq 0) {
                    $eventArgs.CellBounds.Bottom - [int](($searchHeight + 4) / 2) - 2
                } else {
                    $eventArgs.CellBounds.Top + [int](($eventArgs.CellBounds.Height - $searchHeight - 4) / 2) - 2
                }
                $eventArgs.Graphics.DrawLine($pen, ($x - 3), $y, $x, ($y + 3))
                $eventArgs.Graphics.DrawLine($pen, $x, ($y + 3), ($x + 3), $y)
            } finally { $pen.Dispose() }
            if ($eventArgs.ColumnIndex -eq 0 -and $sortState.Column -eq $grid.Columns[0]) {
                $sortColor = if ($appPreferences.Theme -eq 'Dracula') { [System.Drawing.Color]::FromArgb(248, 248, 242) } else { [System.Drawing.SystemColors]::ControlText }
                $sortPen = New-Object System.Drawing.Pen($sortColor, 1.5)
                try {
                    $sortX = $eventArgs.CellBounds.Left + 12
                    $tip = if ($sortState.Descending) { $y + 3 } else { $y }
                    $base = if ($sortState.Descending) { $y } else { $y + 3 }
                    $eventArgs.Graphics.DrawLine($sortPen, ($sortX - 3), $base, $sortX, $tip)
                    $eventArgs.Graphics.DrawLine($sortPen, $sortX, $tip, ($sortX + 3), $base)
                } finally { $sortPen.Dispose() }
            }
            $eventArgs.Handled = $true
            return
        }
        if ($eventArgs.RowIndex -ge 0 -and $eventArgs.ColumnIndex -eq 10 -and
            $null -ne $grid.Rows[$eventArgs.RowIndex].Tag -and
            $grid.Rows[$eventArgs.RowIndex].Tag.Access -eq 'Elevated') {
            $eventArgs.Paint($eventArgs.ClipBounds, [System.Windows.Forms.DataGridViewPaintParts]::All -band
                (-bnot [System.Windows.Forms.DataGridViewPaintParts]::ContentForeground))
            Paint-AccessPill $eventArgs.Graphics $eventArgs.CellBounds $eventArgs.CellStyle.Font ([string]$eventArgs.FormattedValue)
            $eventArgs.Handled = $true
            return
        }
        if ($eventArgs.RowIndex -lt 0 -or $eventArgs.ColumnIndex -ne 0 -or
            -not $grid.Rows[$eventArgs.RowIndex].Cells[0].ReadOnly) { return }
        $eventArgs.Paint($eventArgs.ClipBounds, [System.Windows.Forms.DataGridViewPaintParts]::All -band
            (-bnot [System.Windows.Forms.DataGridViewPaintParts]::ContentForeground))
        $checkState = if ([bool]$eventArgs.Value) {
            [System.Windows.Forms.VisualStyles.CheckBoxState]::CheckedDisabled
        } else {
            [System.Windows.Forms.VisualStyles.CheckBoxState]::UncheckedDisabled
        }
        $size = [System.Windows.Forms.CheckBoxRenderer]::GetGlyphSize($eventArgs.Graphics, $checkState)
        $point = New-Object System.Drawing.Point(
            ($eventArgs.CellBounds.X + [int](($eventArgs.CellBounds.Width - $size.Width) / 2)),
            ($eventArgs.CellBounds.Y + [int](($eventArgs.CellBounds.Height - $size.Height) / 2)))
        [System.Windows.Forms.CheckBoxRenderer]::DrawCheckBox($eventArgs.Graphics, $point, $checkState)
        $eventArgs.Handled = $true
    })
    $grid.Add_CurrentCellDirtyStateChanged({
        if ($grid.IsCurrentCellDirty) { [void]$grid.CommitEdit([System.Windows.Forms.DataGridViewDataErrorContexts]::Commit) }
    })
    $grid.Add_CellValueChanged({
        param($sender, $eventArgs)
        if ($state.Loading -or $eventArgs.RowIndex -lt 0 -or $eventArgs.ColumnIndex -ne 0) { return }
        $row = $grid.Rows[$eventArgs.RowIndex]
        $entry = $row.Tag
        if ($null -eq $entry) { return }
        $enabled = [bool]$row.Cells[0].Value
        if ($enabled -eq $entry.Enabled) { return }
        try {
            if ($entry.Hive -eq [Microsoft.Win32.RegistryHive]::LocalMachine -and -not $isAdmin) {
                if (-not (Set-MenuEntryElevated $entry $enabled)) {
                    $state.Loading = $true
                    try { $row.Cells[0].Value = $entry.Enabled } finally { $state.Loading = $false }
                    Set-FooterText $status 'Administrator approval was cancelled; no change was made.' $footerBoldFont
                    return
                }
            } else {
                Set-MenuEntryEnabled $entry $enabled
            }
            $entry.Enabled = $enabled
            $null = Get-MenuRowSearchText $row -Refresh
            Set-FooterText $status 'Updated. Reopen the context menu to see the change.' $footerBoldFont
        } catch {
            Write-AppError "Could not update $($entry.Hive)\$($entry.Path): $($_.Exception.Message)"
            $state.Loading = $true
            try { $row.Cells[0].Value = $entry.Enabled } finally { $state.Loading = $false }
            [System.Windows.Forms.MessageBox]::Show("Could not update the entry. Check permissions and refresh the list before trying again.`n`n$($_.Exception.Message)", 'WinMenuMaid') | Out-Null
            return
        }
        & $applyFilter
    })
    $settingsItem.Add_Click({
        try {
            $chosen = Show-AppSettings $form $appPreferences
            if ($null -eq $chosen) { return }
            $newFont = New-AppFont $chosen.Font $defaultFont
            $newHeader = New-Object System.Drawing.Font($newFont, [System.Drawing.FontStyle]::Bold)
            $newFooter = New-Object System.Drawing.Font($newFont, [System.Drawing.FontStyle]::Bold)
            try {
                Save-AppPreferences $appPreferencesPath $chosen
            } catch {
                $newFooter.Dispose()
                $newHeader.Dispose()
                $newFont.Dispose()
                throw
            }
            $oldFont = $fontRefs.App.Value
            $oldHeader = $fontRefs.Header.Value
            $oldFooter = $fontRefs.Footer.Value
            # WinForms can retain an equal old font instead of accepting its replacement.
            $retiredFonts.Add($oldFont)
            $retiredFonts.Add($oldHeader)
            $retiredFonts.Add($oldFooter)
            $fontRefs.App.Value = $newFont
            $fontRefs.Header.Value = $newHeader
            $fontRefs.Footer.Value = $newFooter
            $fontRefs.SearchHeight.Value = $newFont.Height + 9
            $form.Font = $newFont
            $menu.Font = $newFont
            $grid.Font = $newFont
            $grid.ColumnHeadersDefaultCellStyle.Font = $newHeader
            $grid.ColumnHeadersHeight = $newHeader.Height + $searchHeight + 9
            foreach ($column in $grid.Columns) {
                $right = if ($column.Index -eq 0) { 0 } else { 20 }
                $column.HeaderCell.Style.Padding = New-Object System.Windows.Forms.Padding(0, 0, $right, ($searchHeight + 4))
            }
            Set-EnabledColumnWidth $check $newHeader
            $status.Font = $newFont
            $counts.Font = $newFont
            Set-FooterText $status $status.Text $newFooter
            Set-FooterText $counts $counts.Text $newFooter -RightAlign
            if (-not $state.Loading) { Update-CompactColumnWidths $grid }
            & $layoutColumnSearches
            Set-WindowTheme $form $grid $menu $filterMenu $chosen.Theme $themeState $columnFilters
            $appPreferences.Theme = $chosen.Theme
            $appPreferences.Font = $chosen.Font
        } catch {
            Write-AppError "Could not apply application settings: $($_.Exception.Message)"
            [void][System.Windows.Forms.MessageBox]::Show("Could not save or apply settings:`n$($_.Exception.Message)", 'WinMenuMaid')
        }
    })
    $form.Add_Shown({ & $layoutColumnSearches; & $load; [void]$search.Focus() })
    try {
        [void]$form.ShowDialog()
    } finally {
        $state.Closing = $true
        $state.Phase = 'Closing'
        $scanTimer.Stop()
        $filterTimer.Stop()
        $filterWorkTimer.Stop()
        $layoutTimer.Stop()
        try {
            $size = if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Normal) { $form.Size } else { $form.RestoreBounds.Size }
            $layout = @{
                Width = $size.Width; Height = $size.Height; DetailsHeight = $detailsState.Height
                ColumnOrder = @($grid.Columns | Sort-Object DisplayIndex | ForEach-Object { $_.HeaderText })
            }
            Save-LayoutPreferences $layoutPath $layout
        } catch {
            Write-AppError "Could not save layout preferences: $($_.Exception.Message)"
            [System.Windows.Forms.MessageBox]::Show("Could not save layout preferences:`n$($_.Exception.Message)", 'WinMenuMaid') | Out-Null
        }
        $state.FilterWork = $null
        $closingScan = $state.Scan
        $state.Scan = $null
        try {
            Dispose-MenuScan $closingScan
        } finally {
            $scanTimer.Dispose()
            $filterTimer.Dispose()
            $filterWorkTimer.Dispose()
            $layoutTimer.Dispose()
            $filterMenu.Dispose()
            $detailsToolTip.Dispose()
            $columnSearchToolTip.Dispose()
            $hideLoadingOverlay = $null
            $form.Dispose()
            $footerBoldFont.Dispose()
            $headerFont.Dispose()
            $appFont.Dispose()
            foreach ($font in $retiredFonts) { $font.Dispose() }
            $appIcon.Dispose()
            $appLogo.Dispose()
        }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    if (-not [string]::IsNullOrEmpty($ElevatedRequest)) {
        try {
            $request = ConvertFrom-ElevatedRequest $ElevatedRequest
            foreach ($singleRequest in @($request)) {
                Set-MenuEntryEnabled $singleRequest.Entry $singleRequest.Enabled
            }
            exit 0
        } catch {
            Write-AppError "Could not update the machine entry: $($_.Exception.Message)"
            Add-Type -AssemblyName System.Windows.Forms
            [System.Windows.Forms.MessageBox]::Show("Could not update the machine entry:`n$($_.Exception.Message)", 'WinMenuMaid') | Out-Null
            exit 1
        }
    }
    try {
        Start-WinMenuMaid
    } catch {
        Write-AppError "Unexpected application error: $($_.Exception.Message)"
        throw
    }
}
