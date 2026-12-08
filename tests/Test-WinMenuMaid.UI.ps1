param([string[]]$Scenarios = @('Settings', 'Restore settings', 'Full lifecycle', 'Restore layout', 'Close during scanning', 'Close during population', 'Close during filtering'))

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\src\WinMenuMaid.ps1"
Add-Type -AssemblyName System.Windows.Forms
[System.Windows.Forms.Application]::SetUnhandledExceptionMode([System.Windows.Forms.UnhandledExceptionMode]::ThrowException)
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class WinMenuMaidKeyboardTest {
    [DllImport("user32.dll")]
    public static extern IntPtr SendMessage(IntPtr window, int message, IntPtr wParam, IntPtr lParam);
}
'@
if (-not ('WinMenuMaid.MenuGrid' -as [type])) {
    Add-Type -TypeDefinition 'namespace WinMenuMaid { public class MenuGrid { public int Legacy { get; set; } } }'
}
if (-not ('WinMenuMaid.DraculaColorTable' -as [type])) {
    Add-Type -TypeDefinition 'namespace WinMenuMaid { public class DraculaColorTable { public int Legacy { get; set; } } }'
}

# Fails the lifecycle scenario with a useful assertion message.
function Assert-UI($Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

# Forces label painting so invalid drawing resources fail the test immediately.
function Assert-UILabelRendering {
    param($Control)
    if ($Control -is [System.Windows.Forms.Label] -and $Control.Width -gt 0 -and $Control.Height -gt 0) {
        $bitmap = New-Object System.Drawing.Bitmap($Control.Width, $Control.Height)
        try {
            $Control.DrawToBitmap($bitmap, (New-Object System.Drawing.Rectangle(0, 0, $Control.Width, $Control.Height)))
        } finally { $bitmap.Dispose() }
    }
    foreach ($child in $Control.Controls) { Assert-UILabelRendering $child }
}

$originalScan = ${function:Start-MenuScan}
$originalPreferences = ${function:Get-ColumnPreferences}
$script:originalSlice = ${function:Add-MenuEntryRowsSlice}
$script:originalFilter = ${function:Update-MenuFilter}
$script:originalLayout = ${function:Update-ColumnSearchLayout}
$originalPrompt = ${function:Show-BrokenRecordsPrompt}
$originalRegedit = ${function:Open-RegistryEditor}
$originalFolder = ${function:Open-MenuFileDirectory}
$originalLayoutPreferences = ${function:Get-LayoutPreferences}
$originalSaveLayout = ${function:Save-LayoutPreferences}
$originalAppPreferences = ${function:Get-AppPreferences}
$originalSaveAppPreferences = ${function:Save-AppPreferences}
$originalWriteAppEvent = ${function:Write-AppEvent}
$originalBulkConfirmation = ${function:Show-MenuBulkConfirmation}
$originalSetEntry = ${function:Set-MenuEntryEnabled}
$script:nextLayout = @{}
$script:nextAppPreferences = @{ Theme = 'Default'; Font = 'Default' }
$script:uiFixture = @(0..119 | ForEach-Object {
    $publisher = if ($_ -lt 60) { 'Acme' } elseif ($_ -lt 90) { $null } else { 'Microsoft Corporation' }
    [pscustomobject]@{
        Hive = [Microsoft.Win32.RegistryHive]::CurrentUser; Path = "Software\Classes\Test\shell\Entry$_"
        Name = if ($_ -eq 0) { 'needle' } else { "Entry$_" }; Location = 'Directory'; Publisher = $publisher
        Type = 'Verb'; Enabled = $_ -ne 1 -and $_ -ne 2; File = 'C:\Test\app.exe'; Command = 'C:\Test\app.exe'
        RegisteredValue = $null; IsUnidentified = $null -eq $publisher
        BrokenReasons = if ($_ -eq 0) { ,@('Synthetic broken entry', 'Second reason') } elseif ($_ -in @(60, 90)) { ,@('Synthetic broken entry') } else { ,@() }
        Access = if ($_ -eq 2) { 'ReadOnly' } else { 'Direct' }; AccessReason = ''
    }
})

# Provides cancellable asynchronous fixture scans, never reading or modifying user registry keys.
function Start-MenuScan {
    param([string]$ScriptPath, [bool]$IsAdmin)
    $worker = [System.Management.Automation.PowerShell]::Create()
    [void]$worker.AddScript({
        param($Entries, $Delay)
        Start-Sleep -Milliseconds $Delay
        [pscustomobject]@{
            Entries = $Entries; Unidentified = 30
            Warnings = @([pscustomobject]@{ Hive = 'CurrentUser'; Path = 'Test\Denied'; Message = 'Synthetic access warning.' })
        }
    }).AddArgument($script:uiFixture).AddArgument($(if ($script:uiHarness.Scenario -eq 'Close during scanning') { 1500 } else { 200 }))
    $scan = [pscustomobject]@{
        Worker = $worker; Disposed = $false; EndState = $null; Handle = $worker.BeginInvoke()
    }
    $scan | Add-Member -MemberType ScriptMethod -Name EndInvoke -Value {
        param($handle)
        return ,$this.Worker.EndInvoke($handle)
    }
    $scan | Add-Member -MemberType ScriptMethod -Name Dispose -Value {
        $this.Worker.Dispose()
        $this.Disposed = $true
        $this.EndState = $this.Worker.InvocationStateInfo.State
    }
    $script:uiHarness.Scans.Add($scan)
    return [pscustomobject]@{ PowerShell = $scan; Handle = $scan.Handle }
}

# Uses defaults without reading user preferences.
function Get-ColumnPreferences { param([string]$Path) return @{} }
function Get-LayoutPreferences { param([string]$Path) return $script:nextLayout }
function Save-LayoutPreferences { param([string]$Path, [hashtable]$Preferences) $script:nextLayout = $Preferences }
function Get-AppPreferences { param([string]$Path) return $script:nextAppPreferences.Clone() }
function Save-AppPreferences { param([string]$Path, [hashtable]$Preferences) $script:nextAppPreferences = $Preferences.Clone() }
function Write-AppEvent { param([string]$Message, [System.Diagnostics.EventLogEntryType]$Type) }

# Supplies dialog choices and records launches without opening external applications.
function Show-BrokenRecordsPrompt { param($Owner) $script:uiHarness.PromptCalls++; return $script:uiHarness.PromptChoice }
function Open-RegistryEditor { param([string]$Path) $script:uiHarness.RegistryPath = $Path }
function Open-MenuFileDirectory { param([string]$Path) $script:uiHarness.FilePath = $Path }
function Show-MenuBulkConfirmation {
    param($Owner, [bool]$Enabled, $Rows)
    $script:uiHarness.BulkRows = @($Rows | ForEach-Object { $_.Tag.Name })
    return $script:uiHarness.BulkChoice
}
function Set-MenuEntryEnabled {
    param($Entry, [bool]$Enabled)
    $script:uiHarness.ChangedEntries.Add("$($Entry.Name):$Enabled")
}

# Makes intermediate population states deterministic while preserving real row creation.
function Add-MenuEntryRowsSlice {
    param($Grid, [object[]]$Entries, [int]$StartIndex, [int]$BudgetMilliseconds = 15)
    $firstRow = $Grid.Rows.Count
    $next = & $script:originalSlice $Grid $Entries $StartIndex 0
    $Grid.CurrentCell = $null
    for ($i = $firstRow; $i -lt $Grid.Rows.Count; $i++) { $Grid.Rows[$i].Visible = $false }
    $next
}

# Uses a smaller real filter budget alongside the simulated slow visibility observer.
function Update-MenuFilter {
    param($Grid, [string]$Search, [hashtable]$ColumnFilters, [bool]$ShowUnidentified, [bool]$BrokenOnly,
        [hashtable]$ColumnSearches, [bool]$ShowMicrosoft, [int]$DetectedCount, [hashtable]$Progress, [int]$BudgetMilliseconds)
    & $script:originalFilter $Grid $Search $ColumnFilters $ShowUnidentified $BrokenOnly $ColumnSearches $ShowMicrosoft $DetectedCount $Progress 1
}

# Counts real header layouts to verify resize events are coalesced.
function Update-ColumnSearchLayout {
    param($Grid, $SearchBoxes)
    $script:uiHarness.LayoutCalls++
    & $script:originalLayout $Grid $SearchBoxes
}

# Delivers a mouse event to the grip using its normal WinForms event pipeline.
function Send-GripMouseEvent($Grip, [string]$Event, [int]$X, [int]$Y) {
    $mouseEvent = New-Object System.Windows.Forms.MouseEventArgs([System.Windows.Forms.MouseButtons]::Left, 1, $X, $Y, 0)
    $method = [System.Windows.Forms.Control].GetMethod("OnMouse$Event", [System.Reflection.BindingFlags]'Instance,NonPublic')
    [void]$method.Invoke($Grip, [object[]]@($mouseEvent.PSObject.BaseObject))
}

# Runs the normal WinForms key preprocessing before delivering a Space key.
function Send-TestSpace($Control) {
    $message = [System.Windows.Forms.Message]::Create($Control.Handle, 0x100, [IntPtr]32, [IntPtr]1)
    $result = $Control.PreProcessControlMessage([ref]$message)
    $script:uiHarness.KeyPreProcess = $result
    if ($result -ne [System.Windows.Forms.PreProcessControlState]::MessageProcessed) {
        [void][WinMenuMaidKeyboardTest]::SendMessage($Control.Handle, 0x100, [IntPtr]32, [IntPtr]1)
        [void][WinMenuMaidKeyboardTest]::SendMessage($Control.Handle, 0x102, [IntPtr]32, [IntPtr]1)
    }
    [void][WinMenuMaidKeyboardTest]::SendMessage($Control.Handle, 0x101, [IntPtr]32, [IntPtr]1)
}

try {
    foreach ($scenario in $Scenarios) {
        if ($scenario -ne 'Restore layout') { $script:nextLayout = @{} }
        if ($scenario -ne 'Restore settings') { $script:nextAppPreferences = @{ Theme = 'Default'; Font = 'Default' } }
        $script:uiHarness = @{
            Scenario = $scenario; Step = 0; Error = $null; Form = $null
            Scans = (New-Object 'System.Collections.Generic.List[object]')
            Watch = [System.Diagnostics.Stopwatch]::StartNew(); Completed = $false; LayoutCalls = 0
            PromptCalls = 0; PromptChoice = [System.Windows.Forms.DialogResult]::No; RegistryPath = $null; FilePath = $null
            BulkChoice = [System.Windows.Forms.DialogResult]::No; BulkRows = @()
            ChangedEntries = (New-Object 'System.Collections.Generic.List[string]')
        }
        $driver = New-Object System.Windows.Forms.Timer
        $driver.Interval = 10
        $driver.Add_Tick({
            try {
                if ($script:uiHarness.Watch.Elapsed.TotalSeconds -gt 60) {
                    $lastPhase = if ($null -ne $script:uiHarness.Form) { $script:uiHarness.Form.Tag.Phase } else { 'No form' }
                    throw "UI lifecycle timed out: $($script:uiHarness.Scenario), step $($script:uiHarness.Step), phase $lastPhase. $($script:uiHarness.Form.Tag.LastError)"
                }
                $settingsDialog = [System.Windows.Forms.Application]::OpenForms['SettingsDialog']
                if ($null -ne $settingsDialog) {
                    $fontChoices = $settingsDialog.Controls.Find('Font', $true)[0]
                    $themeChoices = $settingsDialog.Controls.Find('Theme', $true)[0]
                    Assert-UI (($fontChoices.Items -join '|') -eq 'Default|Segoe UI|Consolas' -and
                        ($themeChoices.Items -join '|') -eq 'Default|Dracula') 'Settings choices are incorrect.'
                    $fontChoices.SelectedItem = 'Default'
                    $themeChoices.SelectedItem = if ($script:uiHarness.Scenario -eq 'Restore settings') { 'Default' } else { 'Dracula' }
                    $settingsDialog.AcceptButton.PerformClick()
                    return
                }
                $window = [System.Windows.Forms.Application]::OpenForms['WinMenuMaid']
                if ($null -eq $window) { return }
                $script:uiHarness.Form = $window
                $uiState = $window.Tag
                if ($script:uiHarness.Scans.Count -eq 0) { return }
                $window.Opacity = 0
                if ($uiState.Phase -eq 'Failed') { throw "UI work failed: $($uiState.LastError)" }
                $table = $window.Controls.Find('Entries', $true)[0]
                if ($null -eq $table.Tag) {
                    $table.Tag = 'Lifecycle test'
                    $table.Add_RowStateChanged({
                        param($sender, $eventArgs)
                        if (($eventArgs.StateChanged -band [System.Windows.Forms.DataGridViewElementStates]::Visible) -ne 0) {
                            Start-Sleep -Milliseconds 2
                        }
                    })
                }
                $overlay = $window.Controls.Find('LoadingOverlay', $true)[0]
                $globalSearch = $window.Controls.Find('GlobalSearch', $true)[0]
                $actions = $window.MainMenuStrip.Items[2]
                $special = $window.MainMenuStrip.Items[1].DropDownItems[1]
                $showMicrosoft = $special.DropDownItems['ShowMicrosoft']
                $showUnidentified = $special.DropDownItems['ShowUnidentified']
                $refresh = $actions.DropDownItems['Refresh']
                if ($uiState.Loading) {
                    Assert-UI ($overlay.Visible -and -not $table.Enabled) 'Table became available before loading/filtering completed.'
                    Assert-UI ($overlay.Left -eq 10 -and $overlay.Right -eq $overlay.Parent.ClientSize.Width - 10) 'Loading overlay did not match the table spacing.'
                }
                if ($script:uiHarness.Scenario -eq 'Settings') {
                    if ($uiState.Phase -ne 'Idle') { return }
                    if ($script:uiHarness.Step -eq 0) {
                        Assert-UI ($window.Font.FontFamily.Name -eq 'Consolas') 'Startup default font is not monospace.'
                        $script:defaultWindowColor = $window.BackColor.ToArgb()
                        $script:defaultGridColor = $table.DefaultCellStyle.BackColor.ToArgb()
                        $script:defaultSearchForeColor = $globalSearch.ForeColor.ToArgb()
                        $script:defaultMenuForeColor = $window.MainMenuStrip.Items[0].ForeColor.ToArgb()
                        $window.MainMenuStrip.Items[0].DropDownItems['Settings'].PerformClick()
                        Assert-UILabelRendering $window
                        $window.MainMenuStrip.Items[0].DropDownItems['Settings'].PerformClick()
                        Assert-UILabelRendering $window
                        Assert-UI ($window.Font.FontFamily.Name -eq 'Consolas' -and $table.Font.FontFamily.Name -eq 'Consolas' -and
                            $script:nextAppPreferences.Font -eq 'Default' -and $script:nextAppPreferences.Theme -eq 'Dracula' -and
                            $window.BackColor.ToArgb() -eq [System.Drawing.Color]::FromArgb(40,42,54).ToArgb() -and
                            $table.DefaultCellStyle.ForeColor.ToArgb() -eq [System.Drawing.Color]::FromArgb(248,248,242).ToArgb()) 'Appearance settings were not applied and saved.'
                        $script:uiHarness.SettleWatch = [System.Diagnostics.Stopwatch]::StartNew()
                        $script:uiHarness.Step = 1
                        return
                    }
                    if ($script:uiHarness.Step -eq 1) {
                        if ($script:uiHarness.SettleWatch.ElapsedMilliseconds -lt 200) { return }
                        $box = @($table.Controls | Where-Object { $_ -is [System.Windows.Forms.TextBox] -and $_.Tag -eq 1 })[0]
                        $rect = $table.GetCellDisplayRectangle(1, -1, $true)
                        Assert-UI ($table.ColumnHeadersDefaultCellStyle.Font.FontFamily.Name -eq 'Consolas' -and
                            $box.Left -eq $rect.X + 1 -and $box.Width -eq $rect.Width - 2) "Font change did not update and align the table header: font=$($table.ColumnHeadersDefaultCellStyle.Font.FontFamily.Name), box=$($box.Left):$($box.Width), expected=$($rect.X + 1):$($rect.Width - 2)."
                        $globalSearch.Text = 'needle'
                        $script:uiHarness.Step = 2
                        return
                    }
                    $counts = $window.Controls.Find('Counts', $true)[0]
                    if ($counts.Text -notmatch 'Shown: 1\b') { return }
                    Assert-UI (@($table.Rows | Where-Object { $_.Visible }).Count -eq 1 -and $table.Rows[0].Visible) 'Filtering failed after switching themes.'
                    $script:uiHarness.Completed = $true
                    $window.Close()
                    return
                }
                if ($script:uiHarness.Scenario -eq 'Restore settings') {
                    if ($uiState.Phase -ne 'Idle') { return }
                    Assert-UI ($window.Font.FontFamily.Name -eq 'Consolas' -and $table.Font.FontFamily.Name -eq 'Consolas' -and
                        $window.BackColor.ToArgb() -eq [System.Drawing.Color]::FromArgb(40,42,54).ToArgb()) 'Saved appearance was not restored.'
                    $window.MainMenuStrip.Items[0].DropDownItems['Settings'].PerformClick()
                    Assert-UI ($script:nextAppPreferences.Theme -eq 'Default' -and $window.BackColor.ToArgb() -eq $script:defaultWindowColor -and
                        $table.DefaultCellStyle.BackColor.ToArgb() -eq $script:defaultGridColor -and
                        $globalSearch.ForeColor.ToArgb() -eq $script:defaultSearchForeColor -and
                        $window.MainMenuStrip.Items[0].ForeColor.ToArgb() -eq $script:defaultMenuForeColor) 'Default theme colors were not restored.'
                    $script:uiHarness.Completed = $true
                    $window.Close()
                    return
                }
                if ($script:uiHarness.Scenario -eq 'Restore layout') {
                    if ($uiState.Phase -ne 'Idle') { return }
                    $saved = $script:nextLayout
                    Assert-UI ($window.Width -eq $saved.Width -and $window.Height -eq $saved.Height) 'Window size was not restored.'
                    $currentOrder = @($table.Columns | Sort-Object DisplayIndex | ForEach-Object { $_.HeaderText }) -join '|'
                    Assert-UI ($currentOrder -eq ($saved.ColumnOrder -join '|') -and $table.AllowUserToOrderColumns) 'Column order was not restored or draggable.'
                    $details = $window.Controls.Find('RecordDetails', $true)[0]
                    Assert-UI (-not $details.Visible) 'Details did not remain collapsed at startup.'
                    $window.MainMenuStrip.Items[1].DropDownItems['ShowRecordDetails'].PerformClick()
                    Assert-UI ($details.Visible -and $details.Height -eq $saved.DetailsHeight) 'Details height was not restored.'
                    $script:uiHarness.Completed = $true
                    $window.Close()
                    return
                }
                if ($script:uiHarness.Scenario -ne 'Full lifecycle') {
                    $target = switch ($script:uiHarness.Scenario) {
                        'Close during scanning' { 'Scanning' }
                        'Close during population' { 'Populating' }
                        default { 'Filtering' }
                    }
                    if ($uiState.Phase -eq $target) {
                        $script:uiHarness.Completed = $true
                        $window.Close()
                    }
                    return
                }
                switch ($script:uiHarness.Step) {
                    0 {
                        Assert-UI (-not $showMicrosoft.Checked -and -not $showUnidentified.Checked) 'Startup publisher toggles were checked.'
                        $fileItems = $window.MainMenuStrip.Items[0].DropDownItems
                        Assert-UI ($fileItems[2] -is [System.Windows.Forms.ToolStripSeparator]) 'File menu separator is missing.'
                        Assert-UI ($null -ne $fileItems['Settings']) 'Settings menu item is missing.'
                        Assert-UI ((@($window.MainMenuStrip.Items | ForEach-Object { $_.Text }) -join '|') -eq '&File|&View|&Actions|&Help') 'Main menu order is incorrect.'
                        $actionOrder = @($actions.DropDownItems | ForEach-Object {
                            if ($_ -is [System.Windows.Forms.ToolStripSeparator]) { '---' } else { $_.Text }
                        }) -join '|'
                        Assert-UI ($actionOrder -eq '&Refresh|Search broken records|Clear all|---|Selected record|Enable all selected|Disable all selected|---|Restart Windows Explorer') 'Actions menu order or grouping is incorrect.'
                        $script:uiHarness.Step = 1
                    }
                    1 {
                        if ($uiState.Phase -ne 'Idle') { return }
                        Assert-UI ($table.Rows.Count -eq 60 -and $uiState.DeferredEntries.Count -eq 60) 'Startup created hidden publisher rows or lost deferred entries.'
                        Assert-UI ($window.Controls.Find('Status', $true)[0].Text -like 'Partial results:*') 'Partial scan warning was not visible.'
                        $details = $window.Controls.Find('RecordDetails', $true)[0]
                        $grip = $window.Controls.Find('DetailsGrip', $true)[0]
                        $showDetails = $window.MainMenuStrip.Items[1].DropDownItems['ShowRecordDetails']
                        Assert-UI (-not $details.Visible -and -not $showDetails.Checked -and $grip.Visible) 'Details did not start collapsed with a visible grip.'
                        Assert-UI ($table.Parent.Padding.Left -eq 10 -and $table.Parent.Padding.Right -eq 10 -and
                            $table.Left -eq 10 -and $table.Right -eq $table.Parent.ClientSize.Width - 10 -and
                            $table.GridColor.ToArgb() -eq [System.Drawing.Color]::LightGray.ToArgb()) 'Table spacing or grid color is incorrect.'
                        $table.ClearSelection()
                        $globalSearch.Focus()
                        Send-TestSpace $globalSearch
                        Assert-UI ($globalSearch.Text -eq ' ' -and -not $details.Visible) 'Space did not remain available in global search.'
                        $globalSearch.Clear()
                        $columnSearch = @($table.Controls | Where-Object { $_ -is [System.Windows.Forms.TextBox] -and $_.Tag -eq 1 })[0]
                        $columnSearch.Focus()
                        Send-TestSpace $columnSearch
                        Assert-UI ($columnSearch.Text -eq ' ' -and -not $details.Visible) 'Space did not remain available in column search.'
                        $columnSearch.Clear()
                        $table.CurrentCell = $table.Rows[0].Cells[0]
                        $table.Focus()
                        $originalEnabled = [bool]$table.Rows[0].Cells[0].Value
                        Send-TestSpace $table
                        Assert-UI ($details.Visible -and $showDetails.Checked -and [bool]$table.Rows[0].Cells[0].Value -eq $originalEnabled -and
                            $script:uiHarness.ChangedEntries.Count -eq 0) "Space failed: visible=$($details.Visible), checked=$($showDetails.Checked), before=$originalEnabled, after=$($table.Rows[0].Cells[0].Value), writes=$($script:uiHarness.ChangedEntries.Count), focus=$($table.Focused), preprocess=$($script:uiHarness.KeyPreProcess)."
                        Send-TestSpace $table
                        Assert-UI (-not $details.Visible -and -not $showDetails.Checked -and
                            $script:uiHarness.ChangedEntries.Count -eq 0) 'Space did not close details without changing the Enabled cell.'
                        $table.Rows[0].Selected = $true
                        $showDetails.PerformClick()
                        Assert-UI ($details.Visible -and $showDetails.Checked) 'View menu did not open details.'
                        foreach ($pair in @(
                            @('DetailName', 'needle'), @('DetailLocation', 'Directory'),
                            @('DetailPublisher', 'Acme (unverified)'), @('DetailFilepath', 'C:\Test\app.exe'),
                            @('DetailCommand', 'C:\Test\app.exe'),
                            @('DetailRegistrykey', 'HKEY_CURRENT_USER\Software\Classes\Test\shell\Entry0'),
                            @('DetailScope', 'Current user'), @('DetailBrokenreasons', "Synthetic broken entry`r`nSecond reason")
                        )) {
                            Assert-UI ($window.Controls.Find($pair[0], $true)[0].Text -eq $pair[1]) "Incorrect details field: $($pair[0])."
                        }
                        $folderButton = $window.Controls.Find('DetailOpenFolder', $true)[0]
                        $registryButton = $window.Controls.Find('DetailOpenRegedit', $true)[0]
                        Assert-UI ($folderButton.Enabled -and $registryButton.Enabled -and
                            $folderButton.Width -eq $registryButton.Width) 'Details buttons are disabled or differently sized.'
                        $folderButton.Focus()
                        Send-TestSpace $folderButton
                        Assert-UI ($details.Visible -and $script:uiHarness.FilePath -eq 'C:\Test\app.exe') 'Space did not activate the focused button normally.'
                        $script:uiHarness.FilePath = $null
                        $reasonBox = $window.Controls.Find('DetailBrokenreasons', $true)[0]
                        Assert-UI ($reasonBox.Multiline -and $reasonBox.Height -ge 40) 'Broken reasons cannot display multiple lines.'
                        $widths = @('DetailName', 'DetailLocation', 'DetailPublisher', 'DetailFilepath', 'DetailCommand', 'DetailRegistrykey', 'DetailScope', 'DetailBrokenreasons' |
                            ForEach-Object { $window.Controls.Find($_, $true)[0].Width } | Select-Object -Unique)
                        Assert-UI ($widths.Count -eq 1) 'Details fields do not reserve equal button space.'
                        $folderButton.PerformClick()
                        $registryButton.PerformClick()
                        Assert-UI ($script:uiHarness.FilePath -eq 'C:\Test\app.exe' -and
                            $script:uiHarness.RegistryPath -eq 'HKEY_CURRENT_USER\Software\Classes\Test\shell\Entry0') 'Details actions did not use the selected entry.'
                        $table.Rows[0].Tag.File = $null
                        $savedRegistryPath = $table.Rows[0].Cells[7].Value
                        $table.Rows[0].Cells[7].Value = ''
                        $table.ClearSelection()
                        $table.Rows[0].Selected = $true
                        Assert-UI (-not $folderButton.Enabled -and -not $registryButton.Enabled) 'Details actions were enabled without paths.'
                        $table.Rows[0].Tag.File = 'C:\Test\app.exe'
                        $table.Rows[0].Cells[7].Value = $savedRegistryPath
                        $table.ClearSelection()
                        $table.Rows[0].Selected = $true
                        $table.Rows[1].Selected = $true
                        Assert-UI ($window.Controls.Find('DetailName', $true)[0].Text -eq '') 'Details remained populated for multiple rows.'
                        Assert-UI ($reasonBox.Text -eq '') 'Broken reasons remained populated for multiple rows.'
                        Assert-UI (-not $folderButton.Enabled -and -not $registryButton.Enabled) 'Details actions remained enabled for multiple rows.'
                        $table.ClearSelection()
                        Assert-UI ($window.Controls.Find('DetailName', $true)[0].Text -eq '') 'Details remained populated without a selection.'
                        $showDetails.PerformClick()
                        Assert-UI (-not $details.Visible -and -not $showDetails.Checked) 'View menu did not hide details.'
                        Send-GripMouseEvent $grip 'Down' 10 4
                        Send-GripMouseEvent $grip 'Move' 10 -96
                        Send-GripMouseEvent $grip 'Up' 10 4
                        Assert-UI ($details.Visible -and $showDetails.Checked -and $details.Height -ge 90) 'Dragging up did not open details.'
                        Assert-UI ($table.Parent.Bottom -le $grip.Top -and $grip.Bottom -le $details.Top -and
                            $details.Bottom -le $window.Controls.Find('Status', $true)[0].Parent.Parent.Top) 'Details were not placed between the table and footer.'
                        $table.Rows[1].Selected = $true
                        Assert-UI ($window.Controls.Find('DetailName', $true)[0].Text -eq 'Entry1') 'Details did not follow the selected row.'
                        Assert-UI ($window.Controls.Find('DetailBrokenreasons', $true)[0].Text -eq 'None detected') 'Healthy record did not show an empty diagnosis.'
                        Send-GripMouseEvent $grip 'Down' 10 4
                        Send-GripMouseEvent $grip 'Move' 10 ($details.Height + 4)
                        Send-GripMouseEvent $grip 'Up' 10 4
                        Assert-UI (-not $details.Visible -and -not $showDetails.Checked) 'Dragging down did not hide details.'
                        $showDetails.PerformClick()
                        Assert-UI ($details.Visible -and $window.Controls.Find('DetailName', $true)[0].Text -eq 'Entry1') 'Reopened details did not show the current selection.'
                        $showDetails.PerformClick()
                        $table.ClearSelection()
                        $table.Rows[0].Selected = $true
                        $table.Rows[1].Selected = $true
                        $table.Rows[2].Selected = $true
                        $enableItem = @($actions.DropDownItems | Where-Object { $_.Text -eq 'Enable all selected' })[0]
                        $disableItem = @($actions.DropDownItems | Where-Object { $_.Text -eq 'Disable all selected' })[0]
                        $enableItem.PerformClick()
                        Assert-UI ($script:uiHarness.ChangedEntries.Count -eq 0 -and
                            ($script:uiHarness.BulkRows -join '|') -eq 'Entry1') 'Cancelled bulk enable changed entries or included ineligible rows.'
                        $script:uiHarness.BulkChoice = [System.Windows.Forms.DialogResult]::Yes
                        $enableItem.PerformClick()
                        Assert-UI ($script:uiHarness.ChangedEntries.Count -eq 1 -and $script:uiHarness.ChangedEntries[0] -eq 'Entry1:True' -and
                            $table.Rows[1].Tag.Enabled -and [bool]$table.Rows[1].Cells[0].Value -and
                            (Get-MenuRowSearchText $table.Rows[1]) -match ' enabled') 'Bulk enable did not update only eligible rows and their search cache.'
                        $disableItem.PerformClick()
                        Assert-UI ($script:uiHarness.ChangedEntries.Count -eq 3 -and -not $table.Rows[0].Tag.Enabled -and
                            -not $table.Rows[1].Tag.Enabled -and -not $table.Rows[2].Tag.Enabled -and
                            (Get-MenuRowSearchText $table.Rows[1]) -match ' disabled') 'Bulk disable did not update eligible rows and their search cache.'
                        $table.Focus()
                        $keyEvent = New-Object System.Windows.Forms.KeyEventArgs([System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::F)
                        $keyMethod = [System.Windows.Forms.Control].GetMethod('OnKeyDown', [System.Reflection.BindingFlags]'Instance,NonPublic')
                        [void]$keyMethod.Invoke($window, [object[]]@($keyEvent.PSObject.BaseObject))
                        Assert-UI ($keyEvent.SuppressKeyPress -and $globalSearch.Focused) 'Ctrl+F did not focus global search.'
                        $script:uiHarness.Step = 'After bulk'
                    }
                    'After bulk' {
                        if ($null -ne $uiState.FilterWork) { return }
                        $script:uiHarness.SettleWatch = [System.Diagnostics.Stopwatch]::StartNew()
                        $script:uiHarness.Step = 'Resize start'
                    }
                    'Resize start' {
                        if ($script:uiHarness.SettleWatch.ElapsedMilliseconds -lt 100) { return }
                        $script:uiHarness.LayoutBefore = $script:uiHarness.LayoutCalls
                        foreach ($width in @(970, 990, 1010, 1000)) { $window.Width = $width }
                        Assert-UI ($script:uiHarness.LayoutCalls -eq $script:uiHarness.LayoutBefore) 'Resize performed synchronous repeated header layouts.'
                        $script:uiHarness.ResizeWatch = [System.Diagnostics.Stopwatch]::StartNew()
                        $script:uiHarness.Step = 'Resize checks'
                    }
                    'Resize checks' {
                        if ($script:uiHarness.ResizeWatch.ElapsedMilliseconds -lt 500) { return }
                        Assert-UI (($script:uiHarness.LayoutCalls - $script:uiHarness.LayoutBefore) -le 2 -and
                            $script:uiHarness.LayoutCalls -gt $script:uiHarness.LayoutBefore) 'Resize did not coalesce header layouts.'
                        $box = @($table.Controls | Where-Object { $_ -is [System.Windows.Forms.TextBox] -and $_.Tag -eq 1 })[0]
                        $rect = $table.GetCellDisplayRectangle(1, -1, $true)
                        Assert-UI ($box.Left -eq $rect.X + 1 -and $box.Width -eq $rect.Width - 2) 'Header search did not align after resizing.'
                        $globalSearch.Text = 'needle'
                        $box.Text = 'needle'
                        $script:uiHarness.NameSearch = $box
                        $actions.DropDownItems['SearchBroken'].PerformClick()
                        $script:uiHarness.Step = 'Broken no'
                    }
                    'Broken no' {
                        if ($uiState.Phase -ne 'Idle') { return }
                        Assert-UI ($script:uiHarness.PromptCalls -eq 1 -and $uiState.BrokenOnly -and
                            -not $showMicrosoft.Checked -and -not $showUnidentified.Checked -and
                            $globalSearch.Text -eq 'needle' -and $script:uiHarness.NameSearch.Text -eq 'needle') 'No did not retain the current search and publisher filters.'
                        Assert-UI (@($table.Rows | Where-Object { $_.Visible }).Count -eq 1) 'No did not show the matching broken record.'
                        $script:uiHarness.PromptChoice = [System.Windows.Forms.DialogResult]::Yes
                        $actions.DropDownItems['SearchBroken'].PerformClick()
                        $script:uiHarness.Step = 'Broken yes'
                    }
                    'Broken yes' {
                        if ($uiState.Phase -ne 'Idle') { return }
                        Assert-UI ($script:uiHarness.PromptCalls -eq 2 -and $uiState.BrokenOnly -and
                            $showMicrosoft.Checked -and $showUnidentified.Checked -and
                            $globalSearch.Text -eq '' -and $script:uiHarness.NameSearch.Text -eq '') 'Yes did not include all publishers and clear searches.'
                        $visibleBroken = @($table.Rows | Where-Object { $_.Visible })
                        Assert-UI ($table.Rows.Count -eq 120 -and $visibleBroken.Count -eq 3 -and
                            @($visibleBroken | Where-Object { $_.Tag.IsUnidentified }).Count -eq 1 -and
                            @($visibleBroken | Where-Object { $_.Tag.Publisher -eq 'Microsoft Corporation' }).Count -eq 1) 'Yes did not show broken records across publisher groups.'
                        $refresh.PerformClick()
                        $script:uiHarness.Step = 'Broken reset'
                    }
                    'Broken reset' {
                        if ($uiState.Phase -ne 'Idle') { return }
                        Assert-UI (-not $uiState.BrokenOnly) 'Refresh did not clear the broken-record filter.'
                        $showUnidentified.PerformClick()
                        $showMicrosoft.PerformClick()
                        $script:uiHarness.Step = 'Publishers reset'
                    }
                    'Publishers reset' {
                        if ($uiState.Phase -ne 'Idle') { return }
                        Assert-UI ($table.Rows.Count -eq 60) 'Publisher reset did not hide special records.'
                        $showUnidentified.PerformClick()
                        $script:uiHarness.Step = 2
                    }
                    2 {
                        if ($uiState.Phase -ne 'Idle') { return }
                        Assert-UI ($table.Rows.Count -eq 90) 'Showing unidentified records lost or duplicated rows.'
                        $showMicrosoft.PerformClick()
                        $script:uiHarness.Step = 3
                    }
                    3 {
                        if ($uiState.Phase -ne 'Idle') { return }
                        Assert-UI ($table.Rows.Count -eq 120) 'Showing both publisher groups did not restore all records.'
                        $showUnidentified.PerformClick()
                        $showMicrosoft.PerformClick()
                        $script:uiHarness.Step = 4
                    }
                    4 {
                        if ($uiState.Phase -ne 'Idle') { return }
                        Assert-UI ($table.Rows.Count -eq 60) 'Rapid publisher toggles left hidden rows in the grid.'
                        $globalSearch.Text = 'needle'
                        $script:uiHarness.Step = 5
                    }
                    5 {
                        if (@($table.Rows | Where-Object { $_.Visible }).Count -ne 1) { return }
                        Assert-UI ($table.Rows[0].Tag.Name -eq 'needle') 'Live filtering did not retain the matching record.'
                        $actions.DropDownItems['ClearAll'].PerformClick()
                        $script:uiHarness.Step = 6
                    }
                    6 {
                        if ($uiState.Phase -ne 'Idle') { return }
                        Assert-UI ($table.Rows.Count -eq 120 -and $showMicrosoft.Checked -and $showUnidentified.Checked) 'Clear all did not restore both deferred publisher groups.'
                        $refresh.PerformClick()
                        $firstScan = $script:uiHarness.Scans[$script:uiHarness.Scans.Count - 1]
                        $refresh.PerformClick()
                        Assert-UI $firstScan.Disposed 'Refresh during scanning did not release the superseded scan.'
                        $script:uiHarness.Step = 7
                    }
                    7 {
                        if ($uiState.Phase -ne 'Populating') { return }
                        $refresh.PerformClick()
                        Assert-UI ($uiState.Phase -eq 'Scanning') 'Refresh during population did not restart scanning.'
                        $script:uiHarness.Step = 8
                    }
                    8 {
                        if ($uiState.Phase -ne 'Filtering') { return }
                        $refresh.PerformClick()
                        Assert-UI ($uiState.Phase -eq 'Scanning' -and $null -eq $uiState.FilterWork) 'Refresh during filtering left stale work.'
                        $script:uiHarness.Step = 9
                    }
                    9 {
                        if ($uiState.Phase -ne 'Idle') { return }
                        Assert-UI ($table.Rows.Count -eq 120 -and -not $overlay.Visible -and $table.Enabled) 'Refresh did not finish with a usable, complete table.'
                        $table.Columns[5].DisplayIndex = 1
                        $script:uiHarness.ExpectedOrder = @($table.Columns | Sort-Object DisplayIndex | ForEach-Object { $_.HeaderText })
                        $script:uiHarness.ExpectedWidth = $window.Width
                        $script:uiHarness.ExpectedHeight = $window.Height
                        $refresh.PerformClick()
                        Assert-UI ($uiState.Phase -eq 'Scanning') 'Final scan did not start.'
                        $script:uiHarness.Completed = $true
                        $window.Close()
                    }
                }
            } catch {
                $script:uiHarness.Error = $_
                Write-Host $_.Exception.Message
                $driver.Stop()
                if ($null -ne $script:uiHarness.Form) { $script:uiHarness.Form.Close() }
            }
        })
        try {
            $driver.Start()
            Start-WinMenuMaid
        } finally { $driver.Stop(); $driver.Dispose() }
        if ($null -ne $script:uiHarness.Error) { throw $script:uiHarness.Error }
        Assert-UI $script:uiHarness.Completed "Scenario did not complete: $scenario; step $($script:uiHarness.Step); elapsed $($script:uiHarness.Watch.Elapsed.TotalSeconds); scans $($script:uiHarness.Scans.Count)."
        Assert-UI ($script:uiHarness.Form.IsDisposed -and $script:uiHarness.Form.Tag.Phase -eq 'Closing') 'Form cleanup did not finish.'
        Assert-UI (@($script:uiHarness.Scans | Where-Object { -not $_.Disposed }).Count -eq 0) 'A scan was not disposed.'
        if ($scenario -eq 'Close during scanning') {
            Assert-UI ($script:uiHarness.Scans[0].EndState -eq 'Stopped') 'Closing during scanning did not cancel the worker.'
        }
        if ($scenario -eq 'Full lifecycle') {
            Assert-UI ($script:uiHarness.Scans[$script:uiHarness.Scans.Count - 1].EndState -eq 'Stopped') 'Closing during scanning did not cancel the worker.'
            Assert-UI ($script:nextLayout.Width -eq $script:uiHarness.ExpectedWidth -and
                $script:nextLayout.Height -eq $script:uiHarness.ExpectedHeight -and $script:nextLayout.DetailsHeight -ge 90 -and
                ($script:nextLayout.ColumnOrder -join '|') -eq ($script:uiHarness.ExpectedOrder -join '|')) 'Closing did not save the window size, column order, and details height.'
        }
        Write-Host "$scenario passed."
    }
} finally {
    Set-Item Function:\Start-MenuScan $originalScan
    Set-Item Function:\Get-ColumnPreferences $originalPreferences
    Set-Item Function:\Add-MenuEntryRowsSlice $script:originalSlice
    Set-Item Function:\Update-MenuFilter $script:originalFilter
    Set-Item Function:\Update-ColumnSearchLayout $script:originalLayout
    Set-Item Function:\Show-BrokenRecordsPrompt $originalPrompt
    Set-Item Function:\Open-RegistryEditor $originalRegedit
    Set-Item Function:\Open-MenuFileDirectory $originalFolder
    Set-Item Function:\Get-LayoutPreferences $originalLayoutPreferences
    Set-Item Function:\Save-LayoutPreferences $originalSaveLayout
    Set-Item Function:\Get-AppPreferences $originalAppPreferences
    Set-Item Function:\Save-AppPreferences $originalSaveAppPreferences
    Set-Item Function:\Write-AppEvent $originalWriteAppEvent
    Set-Item Function:\Show-MenuBulkConfirmation $originalBulkConfirmation
    Set-Item Function:\Set-MenuEntryEnabled $originalSetEntry
}
