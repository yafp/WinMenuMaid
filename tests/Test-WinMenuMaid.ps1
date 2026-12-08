$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\..\src\WinMenuMaid.ps1"

# Throws the supplied message when a test condition is false.
function Assert-True($Condition, $Message) {
    if (-not $Condition) { throw $Message }
}

Assert-True (Test-GlobalSearch 'VLC' 'VLC') 'Exact global search failed.'
Assert-True (Test-GlobalSearch 'VLLC' 'VLC') 'Global search did not match characters in order.'
Assert-True (Test-GlobalSearch 'VLLC' 'V*?C') 'Global search wildcards failed.'
Assert-True (-not (Test-GlobalSearch 'VC' 'V?C')) 'Question mark did not require a character.'
Assert-True (-not (Test-GlobalSearch 'CLV' 'VLC')) 'Global search ignored character order.'
Assert-True (Test-GlobalSearch '[test]' '[test]') 'Global search did not preserve literal brackets.'
Assert-True (-not (Test-GlobalSearch "VL`nC" 'VLC')) 'Global search matched across separate cells.'
Assert-True ((Format-AppEventMessage 'Test failure') -eq "Application: WinMenuMaid`r`nVersion: 0.1.1`r`nTest failure") `
    'Event data did not identify the application and version.'

$verb = [pscustomobject]@{
    Hive = [Microsoft.Win32.RegistryHive]::CurrentUser; Path = 'Software\Classes\Directory\shell\Test'
    Name = 'Test'; Location = 'Directory'; Publisher = 'Acme'; Type = 'Verb'; Enabled = $true
    File = 'C:\Test\app.exe'; Command = '"C:\Test\app.exe" "%1"'; RegisteredValue = $null
}
$row = Get-MenuRowValues $verb 'Direct'
Assert-True ($row.Count -eq 11 -and $row[6] -eq 'C:\Test\app.exe' -and
    $row[7] -eq 'HKEY_CURRENT_USER\Software\Classes\Directory\shell\Test' -and
    $row[8] -eq $verb.Command -and $row[9] -eq '' -and $row[10] -eq 'Editable') 'Verb details are incorrect.'
$handler = [pscustomobject]@{
    Hive = [Microsoft.Win32.RegistryHive]::LocalMachine; Path = 'Software\Classes\Directory\shellex\ContextMenuHandlers\Test'
    Name = 'Test'; Location = 'Directory'; Publisher = 'Acme'; Type = 'Handler'; Enabled = $false
    File = 'C:\Test\handler.dll'; Command = $null; RegisteredValue = '-{01234567-89AB-CDEF-0123-456789ABCDEF}'
}
$row = Get-MenuRowValues $handler 'Elevated'
Assert-True ($row.Count -eq 11 -and $row[6] -eq 'C:\Test\handler.dll' -and
    $row[7] -eq 'HKEY_LOCAL_MACHINE\Software\Classes\Directory\shellex\ContextMenuHandlers\Test' -and
    $null -eq $row[8] -and $row[9] -eq '{01234567-89AB-CDEF-0123-456789ABCDEF}' -and
    $row[10] -eq 'Requires UAC') 'Handler details are incorrect.'
$row = Get-MenuRowValues $handler 'ReadOnly'
Assert-True ($row[10] -eq 'Read-only: registry write denied') 'Read-only access is incorrect.'

# A closing form must dispose an active scan without calling Stop(), which can
# rethrow PipelineStoppedException through the WinForms close event.
$scanDisposed = $false
$mockPowerShell = [pscustomobject]@{}
$mockPowerShell | Add-Member -MemberType ScriptMethod -Name Dispose -Value { $script:scanDisposed = $true }
$mockScan = [pscustomobject]@{ PowerShell = $mockPowerShell }
Dispose-MenuScan $mockScan
Assert-True $scanDisposed 'Active scan runspace was not disposed.'

$brokenVerb = [pscustomobject]@{
    Hive = [Microsoft.Win32.RegistryHive]::CurrentUser; Path = 'Software\Classes\Directory\shell\Broken'
    Name = 'Broken'; Location = 'Directory'; Publisher = $null; Type = 'Verb'; Enabled = $true
    File = $null; Command = '"C:\No Such App\missing.exe" "%1"'; RegisteredValue = $null
}
$brokenReasons = @(Get-BrokenReasons $brokenVerb)
Assert-True ($brokenReasons -contains 'Missing executable' -and
    $brokenReasons -contains 'Application no longer installed') 'Missing executable reasons are incorrect.'
$brokenVerb.Command = ''
$brokenReasons = @(Get-BrokenReasons $brokenVerb)
Assert-True ($brokenReasons -contains 'Empty command') 'Empty command reason is missing.'
$brokenHandler = [pscustomobject]@{
    Hive = [Microsoft.Win32.RegistryHive]::LocalMachine; Path = 'Software\Classes\Directory\shellex\ContextMenuHandlers\Broken'
    Name = 'Broken handler'; Location = 'Directory'; Publisher = $null; Type = 'Handler'; Enabled = $true
    File = $null; Command = $null; RegisteredValue = 'not-a-clsid'
}
$brokenReasons = @(Get-BrokenReasons $brokenHandler)
Assert-True ($brokenReasons -contains 'Invalid CLSID registration') 'Invalid CLSID reason is missing.'
$brokenHandler.RegisteredValue = $null
$nullHandlerRow = Get-MenuRowValues $brokenHandler 'Elevated'
Assert-True ($nullHandlerRow.Count -eq 11 -and $nullHandlerRow[9] -eq '') 'Null CLSID handler row construction failed.'
Assert-True ((Get-ShellScopeBadge 'Directory\Background') -eq 'BACKGROUND') 'Background scope badge is incorrect.'
Assert-True ((Get-ShellScopeBadge 'Directory') -eq 'FOLDER(S)') 'Directory scope badge is incorrect.'

$samplePath = [System.IO.Path]::GetTempFileName()
try {
    [System.IO.File]::WriteAllText($samplePath, 'WinMenuMaid VirusTotal lookup test')
    $expectedHash = (Get-FileHash -LiteralPath $samplePath -Algorithm SHA256).Hash
    $lookupUrl = Get-VirusTotalLookupUrl $samplePath
    Assert-True ($lookupUrl -eq "https://www.virustotal.com/gui/file/$expectedHash") 'VirusTotal lookup URL is incorrect.'
    $rejected = $false
    try { Get-VirusTotalLookupUrl "$samplePath.missing" | Out-Null } catch { $rejected = $true }
    Assert-True $rejected 'A missing file was accepted for VirusTotal lookup.'
    Write-Host 'VirusTotal hash lookup tests passed.'
} finally {
    Remove-Item -LiteralPath $samplePath -ErrorAction Stop
}

Add-Type -AssemblyName System.Windows.Forms
[System.Windows.Forms.Application]::EnableVisualStyles()
$defaultFont = New-AppFont 'Default' ([System.Windows.Forms.Control]::DefaultFont)
try {
    Assert-True ($defaultFont.FontFamily.Name -eq 'Consolas') 'The default font is not monospace.'
} finally { $defaultFont.Dispose() }
if (-not ('WinMenuMaid.MenuGrid' -as [type])) {
    Add-Type -TypeDefinition 'namespace WinMenuMaid { public class MenuGrid { public int Legacy { get; set; } } }'
}
if (-not ('WinMenuMaid.DraculaColorTable' -as [type])) {
    Add-Type -TypeDefinition 'namespace WinMenuMaid { public class DraculaColorTable { public int Legacy { get; set; } } }'
}
Initialize-MenuGridType
Initialize-MenuGridType
$visibilityForm = New-Object System.Windows.Forms.Form
$visibilityGrid = New-Object WinMenuMaid.UIV2.MenuGrid
$visibilityColumn = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
$displayedColumn = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
$script:visibilityChanges = 0
$script:displayedChanges = 0
try {
    [void]$visibilityGrid.Columns.Add($visibilityColumn)
    [void]$visibilityGrid.Columns.Add($displayedColumn)
    [void]$visibilityForm.Controls.Add($visibilityGrid)
    $visibilityGrid.Add_ColumnVisibilityChanged({ $script:visibilityChanges++ })
    $visibilityGrid.Add_ColumnStateChanged({
        param($sender, $eventArgs)
        if (($eventArgs.StateChanged -band [System.Windows.Forms.DataGridViewElementStates]::Displayed) -ne 0) {
            $script:displayedChanges++
        }
    })
    $visibilityForm.Show()
    [System.Windows.Forms.Application]::DoEvents()
    $visibilityColumn.Visible = $false
    Assert-True ($script:visibilityChanges -eq 1) 'A column visibility change was not forwarded.'
    $displayedBefore = $script:displayedChanges
    $visibilityForm.Hide()
    [System.Windows.Forms.Application]::DoEvents()
    Assert-True ($script:displayedChanges -gt $displayedBefore) 'The close-path displayed-state change was not exercised.'
    Assert-True ($script:visibilityChanges -eq 1) 'Hiding the form forwarded a displayed-state change to PowerShell.'
} finally {
    $visibilityForm.Dispose()
}
$placeholder = New-Object System.Windows.Forms.TextBox
try {
    Set-ColumnSearchPlaceholder $placeholder 'Registry key'
    $null = $placeholder.Handle
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class CueBannerTest {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr SendMessage(IntPtr handle, int message, StringBuilder text, int length);
}
'@
    $banner = New-Object System.Text.StringBuilder 128
    $result = [CueBannerTest]::SendMessage($placeholder.Handle, 0x1502, $banner, $banner.Capacity)
    Assert-True ($result -ne [IntPtr]::Zero -and $banner.ToString() -eq 'Registry key' -and
        $placeholder.Text -eq '') "Column search placeholder failed: result=$result banner='$banner' text='$($placeholder.Text)'."
    Set-ColumnSearchPlaceholder $placeholder 'global search'
    $banner.Clear() | Out-Null
    $result = [CueBannerTest]::SendMessage($placeholder.Handle, 0x1502, $banner, $banner.Capacity)
    Assert-True ($result -ne [IntPtr]::Zero -and $banner.ToString() -eq 'global search' -and
        $placeholder.Text -eq '') "Global search placeholder failed: result=$result banner='$banner' text='$($placeholder.Text)'."
} finally { $placeholder.Dispose() }

Assert-True ((Get-MenuCellClipboardText ([pscustomobject]@{ FormattedValue = 'Copied text' })) -eq 'Copied text') `
    'Cell clipboard text was not read correctly.'
Assert-True ($null -eq (Get-MenuCellClipboardText ([pscustomobject]@{ FormattedValue = '' }))) `
    'An empty cell produced clipboard text.'

$pillBitmap = New-Object System.Drawing.Bitmap(160, 34)
$pillGraphics = [System.Drawing.Graphics]::FromImage($pillBitmap)
$pillFont = New-Object System.Drawing.Font('Segoe UI', 9)
try {
    $pillGraphics.Clear([System.Drawing.Color]::White)
    Paint-AccessPill $pillGraphics (New-Object System.Drawing.Rectangle(0, 0, 160, 34)) $pillFont 'Requires UAC'
    $lightBluePixels = 0
    for ($x = 0; $x -lt $pillBitmap.Width; $x++) {
        for ($y = 0; $y -lt $pillBitmap.Height; $y++) {
            if ($pillBitmap.GetPixel($x, $y).ToArgb() -eq [System.Drawing.Color]::LightBlue.ToArgb()) { $lightBluePixels++ }
        }
    }
    Assert-True ($lightBluePixels -gt 0 -and $pillBitmap.GetPixel(0, 0).ToArgb() -eq [System.Drawing.Color]::White.ToArgb()) `
        'Access status was not rendered as a light-blue pill.'
} finally {
    $pillGraphics.Dispose()
    $pillBitmap.Dispose()
    $pillFont.Dispose()
}

$footerTextBox = New-Object System.Windows.Forms.RichTextBox
$footerBoldFont = New-Object System.Drawing.Font($footerTextBox.Font, [System.Drawing.FontStyle]::Bold)
try {
    Set-FooterText $footerTextBox 'Disabled 12 entries.' $footerBoldFont
    $footerTextBox.Select(9, 2)
    Assert-True $footerTextBox.SelectionFont.Bold 'Footer numeric values were not bold.'
    $footerTextBox.Select(0, 8)
    Assert-True (-not $footerTextBox.SelectionFont.Bold) 'Footer text was unexpectedly bold.'
    Set-FooterText $footerTextBox 'Detected: 2 | Shown: 1' $footerBoldFont -RightAlign
    Assert-True ($footerTextBox.SelectionAlignment -eq [System.Windows.Forms.HorizontalAlignment]::Right) `
        'Footer counts block was not right-aligned.'
} finally {
    $footerTextBox.Dispose()
    $footerBoldFont.Dispose()
}

$singlePath = 'HKEY_CURRENT_USER\Software\Classes\Directory\shell\Test'
$selectionCells = @($null, $null, $null, $null, $null, $null, $null, [pscustomobject]@{ Value = $singlePath })
$selectionRow = [pscustomobject]@{ Cells = $selectionCells }
$selection = [pscustomobject]@{ SelectedRows = @() }
Assert-True ($null -eq (Get-SelectedRegistryPath $selection)) 'No selection was accepted for Registry Editor.'
$selection.SelectedRows = @($selectionRow)
Assert-True ((Get-SelectedRegistryPath $selection) -eq $singlePath) 'A single registry path was not selected.'
$selection.SelectedRows = @($selectionRow, $selectionRow)
Assert-True ($null -eq (Get-SelectedRegistryPath $selection)) 'Multiple selections were accepted for Registry Editor.'
$selection.SelectedRows = @($selectionRow)
$selectionCells[7].Value = '  '
Assert-True ($null -eq (Get-SelectedRegistryPath $selection)) 'A blank registry path was accepted for Registry Editor.'

$registryRoot = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::CurrentUser, [Microsoft.Win32.RegistryView]::Registry64)
$registryTestPath = 'Software\WinMenuMaid-RegeditTest-' + [guid]::NewGuid().ToString()
$originalRegistryRoot = ${function:Get-RegistryRoot}
try {
    $registryTestKey = $registryRoot.CreateSubKey($registryTestPath)
    $registryTestKey.Dispose()
    # Redirects Registry Editor settings to an isolated test key.
    function Get-RegistryRoot { param($Hive) $registryRoot.OpenSubKey($registryTestPath, $true) }
    # Captures the Registry Editor launch without opening an application.
    function Start-Process {
        param($FilePath, $ArgumentList, $ErrorAction)
        $script:regeditLaunch = @{ FilePath = $FilePath; ArgumentList = $ArgumentList }
    }
    Open-RegistryEditor $singlePath
    $key = $registryRoot.OpenSubKey("$registryTestPath\Software\Microsoft\Windows\CurrentVersion\Applets\Regedit")
    try { Assert-True ($key.GetValue('LastKey') -eq "Computer\$singlePath") 'Registry Editor did not receive the selected key.' }
    finally { $key.Dispose() }
    Assert-True ($script:regeditLaunch.FilePath -eq (Join-Path $env:WINDIR 'regedit.exe') -and
        $script:regeditLaunch.ArgumentList -eq '/m') 'Registry Editor was not launched in a separate instance.'
    $filePath = Join-Path $env:TEMP 'file with spaces.exe'
    Open-MenuFileDirectory $filePath
    Assert-True ($script:regeditLaunch.FilePath -eq (Join-Path $env:WINDIR 'explorer.exe') -and
        $script:regeditLaunch.ArgumentList -eq ('/n,"{0}"' -f $env:TEMP.TrimEnd('\'))) 'Explorer did not receive the quoted containing folder in new-window mode.'
    foreach ($invalidPath in @('relative\app.exe', (Join-Path $env:TEMP ([guid]::NewGuid().ToString() + '\app.exe')))) {
        $rejected = $false
        try { Open-MenuFileDirectory $invalidPath } catch { $rejected = $true }
        Assert-True $rejected "Invalid or missing containing folder was accepted: $invalidPath"
    }
    $rejected = $false
    try { Open-RegistryEditor 'not a registry path' } catch { $rejected = $true }
    Assert-True $rejected 'An invalid registry path was accepted.'
} finally {
    Set-Item Function:\Get-RegistryRoot $originalRegistryRoot
    Remove-Item Function:\Start-Process
    $registryRoot.DeleteSubKeyTree($registryTestPath, $false)
    $registryRoot.Dispose()
}

$grid = New-Object System.Windows.Forms.DataGridView
# A deliberately slow visibility change makes the slice boundary deterministic.
$sliceRows = @(1..3 | ForEach-Object {
    $row = [pscustomobject]@{
        Tag = [pscustomobject]@{ IsUnidentified = $true }
        VisibleState = $true; Writes = 0
    }
    $row | Add-Member -MemberType ScriptProperty -Name Visible -Value { $this.VisibleState } -SecondValue {
        param($value)
        $this.Writes++
        $this.VisibleState = $value
        Start-Sleep -Milliseconds 5
    }
    $row
})
$sliceGrid = [pscustomobject]@{ CurrentCell = $null; Rows = $sliceRows }
$sliceProgress = @{ Next = 0; Shown = 0 }
$sliceResult = Update-MenuFilter $sliceGrid 'unused' @{ 99 = 'unused' } $false $false @{} $true -1 $sliceProgress 1
Assert-True (-not $sliceResult.Completed -and $sliceProgress.Next -eq 1) 'Filtering did not yield after its time budget.'
while (-not $sliceResult.Completed) {
    $sliceResult = Update-MenuFilter $sliceGrid 'unused' @{ 99 = 'unused' } $false $false @{} $true -1 $sliceProgress 1
}
Assert-True ($sliceProgress.Next -eq 3 -and $sliceResult.Shown -eq 0 -and $sliceResult.Filtered -eq 3) `
    'Resumed filtering skipped rows or produced incorrect counts.'
$null = Update-MenuFilter $sliceGrid 'unused' @{ 99 = 'unused' } $false
Assert-True (@($sliceRows | Where-Object { $_.Writes -ne 1 }).Count -eq 0) `
    'Filtering rewrote unchanged visibility or failed to short-circuit excluded rows.'

try {
    $grid.AllowUserToAddRows = $false
    $enabledColumn = New-Object System.Windows.Forms.DataGridViewCheckBoxColumn
    $enabledColumn.HeaderText = 'Enabled'
    $testHeaderFont = New-Object System.Drawing.Font($grid.Font, [System.Drawing.FontStyle]::Bold)
    Set-EnabledColumnWidth $enabledColumn $testHeaderFont
    $grid.AutoSizeColumnsMode = 'Fill'
    [void]$grid.Columns.Add($enabledColumn)
    1..10 | ForEach-Object { [void]$grid.Columns.Add((New-Object System.Windows.Forms.DataGridViewTextBoxColumn)) }
    $flags = [System.Windows.Forms.TextFormatFlags]::NoPadding -bor [System.Windows.Forms.TextFormatFlags]::NoPrefix
    $expectedWidth = [System.Windows.Forms.TextRenderer]::MeasureText('EnabledM', $testHeaderFont, [System.Drawing.Size]::Empty, $flags).Width
    $grid.Width = 2000
    Assert-True ($enabledColumn.Width -eq $expectedWidth -and $enabledColumn.AutoSizeMode -eq 'None' -and
        $enabledColumn.Resizable -eq 'False') 'Enabled column grew beyond the header and one character.'
    $grid.AutoSizeColumnsMode = 'None'
    [void]$grid.Rows.Add(@($true, 'Open [test]', 'Directory', 'Acme', 'Verb', 'Current user'))
    [void]$grid.Rows.Add(@($false, 'Other', 'Drive', 'Example', 'Handler', 'Machine'))
    foreach ($term in @('open', 'DIRECTORY', 'acme', 'verb', 'current user', '[test]', 'enabled', 'true')) {
        $null = Update-MenuFilter $grid $term
        Assert-True ($grid.Rows[0].Visible -and -not $grid.Rows[1].Visible) "Filter failed for '$term'."
    }
    foreach ($term in @('other', 'drive', 'example', 'handler', 'machine', 'disabled', 'false')) {
        $null = Update-MenuFilter $grid $term
        Assert-True (-not $grid.Rows[0].Visible -and $grid.Rows[1].Visible) "Filter failed for '$term'."
    }
    $null = Update-MenuFilter $grid 'OPN'
    Assert-True ($grid.Rows[0].Visible -and -not $grid.Rows[1].Visible) 'Grid global search did not match a subsequence.'
    $null = Update-MenuFilter $grid 'O?EN'
    Assert-True ($grid.Rows[0].Visible -and -not $grid.Rows[1].Visible) 'Grid global search did not match a wildcard.'
    $null = Update-MenuFilter $grid 'no match'
    Assert-True (-not $grid.Rows[0].Visible -and -not $grid.Rows[1].Visible) 'Unmatched rows remained visible.'
    $null = Update-MenuFilter $grid ''
    Assert-True ($grid.Rows[0].Visible -and $grid.Rows[1].Visible) 'Clearing the filter did not restore rows.'
    $filters = @{ 2 = 'directory' }
    $counts = Update-MenuFilter $grid '' $filters
    Assert-True ($grid.Rows[0].Visible -and -not $grid.Rows[1].Visible) 'Exact column filter failed.'
    Assert-True ($counts.Detected -eq 2 -and $counts.Shown -eq 1 -and $counts.Filtered -eq 1) 'Filtered counts are incorrect.'
    $counts = Update-MenuFilter $grid 'example' $filters
    Assert-True ($counts.Shown -eq 0 -and $counts.Filtered -eq 2) 'Search and column filters did not combine.'
    $filters[4] = 'verb'
    $counts = Update-MenuFilter $grid '' $filters
    Assert-True ($counts.Shown -eq 1) 'Multiple column filters did not combine.'
    $filters[4] = 'handler'
    $counts = Update-MenuFilter $grid '' $filters
    Assert-True ($counts.Shown -eq 0) 'Conflicting column filters did not combine.'
    $counts = Update-MenuFilter $grid 'open' @{ 2 = 'directory' } $true $false @{ 1 = '[TEST]'; 0 = 'abled' }
    Assert-True ($counts.Shown -eq 1 -and $grid.Rows[0].Visible) 'Partial column searches did not combine with other filters.'
    $counts = Update-MenuFilter $grid '' @{ 2 = 'directory' } $true $false @{ 3 = 'example' }
    Assert-True ($counts.Shown -eq 0) 'Conflicting partial and exact column filters did not combine.'
    $counts = Update-MenuFilter $grid '' @{} $true $false @{ 0 = 'DISABLED' }
    Assert-True ($counts.Shown -eq 1 -and $grid.Rows[1].Visible) 'Enabled-column text search failed.'
    $globalBox = New-Object System.Windows.Forms.TextBox
    $columnBox = New-Object System.Windows.Forms.TextBox
    try {
        $globalBox.Text = 'open'
        $columnBox.Text = 'directory'
        $resetFilters = @{ 0 = 'enabled' }
        $resetSearches = @{ 2 = 'directory' }
        $resetState = @{ Clearing = $false; BrokenOnly = $true; ShowUnidentified = $false }
        Clear-MenuFilters $globalBox @{ 2 = $columnBox } $resetFilters $resetSearches $resetState
        $grid.Rows[0].Tag = [pscustomobject]@{ IsUnidentified = $false; BrokenReasons = @() }
        $grid.Rows[1].Tag = [pscustomobject]@{ IsUnidentified = $true; BrokenReasons = @('Missing DLL') }
        $counts = Update-MenuFilter $grid $globalBox.Text $resetFilters $resetState.ShowUnidentified $resetState.BrokenOnly $resetSearches
        Assert-True ($globalBox.Text -eq '' -and $columnBox.Text -eq '' -and $resetFilters.Count -eq 0 -and
            $resetSearches.Count -eq 0 -and -not $resetState.Clearing -and -not $resetState.BrokenOnly -and
            $resetState.ShowUnidentified -and $counts.Shown -eq 2) 'Clear all did not restore all filter states and rows.'
    } finally { $globalBox.Dispose(); $columnBox.Dispose() }
    $values = @(Get-ColumnFilterValues $grid 2)
    Assert-True ($values.Count -eq 2 -and $values -contains 'Directory' -and $values -contains 'Drive') 'Filter values did not include hidden rows.'
    $filters.Clear()
    $filters[0] = 'disabled'
    $counts = Update-MenuFilter $grid '' $filters
    Assert-True ($counts.Shown -eq 1 -and $grid.Rows[1].Visible) 'Enabled-column filtering failed.'
    $null = Update-MenuFilter $grid ''
    $grid.Columns[2].SortMode = 'Programmatic'
    $grid.Sort($grid.Columns[2], [System.ComponentModel.ListSortDirection]::Descending)
    $counts = Update-MenuFilter $grid '' @{ 2 = 'directory' }
    Assert-True ($counts.Shown -eq 1 -and $grid.Rows[1].Visible) 'Filtering failed after sorting.'
    $null = Update-MenuFilter $grid ''
    $grid.Sort($grid.Columns[2], [System.ComponentModel.ListSortDirection]::Ascending)
    $sortState = @{ Column = $null; Descending = $false }
    Sort-MenuGrid $grid $grid.Columns[1] $sortState
    Assert-True ($grid.Rows[0].Cells[1].Value -eq 'Open [test]' -and $grid.Columns[1].HeaderCell.SortGlyphDirection -eq 'Ascending') 'First header sort was not ascending.'
    Sort-MenuGrid $grid $grid.Columns[1] $sortState
    Assert-True ($grid.Rows[0].Cells[1].Value -eq 'Other' -and $grid.Columns[1].HeaderCell.SortGlyphDirection -eq 'Descending') 'Second header sort did not reverse direction.'
    Sort-MenuGrid $grid $grid.Columns[2] $sortState
    Assert-True ($grid.Rows[0].Cells[2].Value -eq 'Directory' -and $grid.Columns[1].HeaderCell.SortGlyphDirection -eq 'None') 'Changing sort columns did not reset direction or glyph.'
    $null = Update-MenuFilter $grid '' @{} $true $false @{ 1 = 'open' }
    Sort-MenuGrid $grid $grid.Columns[1] $sortState
    Assert-True (@($grid.Rows | Where-Object { $_.Visible }).Count -eq 1 -and
        @($grid.Rows | Where-Object { $_.Visible })[0].Cells[1].Value -eq 'Open [test]') 'Sorting changed the filtered rows.'
    $null = Update-MenuFilter $grid ''
    $grid.Sort($grid.Columns[2], [System.ComponentModel.ListSortDirection]::Ascending)
    $grid.Rows[0].Tag = [pscustomobject]@{ Hive = [Microsoft.Win32.RegistryHive]::CurrentUser }
    $grid.Rows[1].Tag = [pscustomobject]@{ Hive = [Microsoft.Win32.RegistryHive]::LocalMachine }
    Set-MenuRowAccess $grid.Rows[0] 'Direct'
    Set-MenuRowAccess $grid.Rows[1] 'Elevated'
    Assert-True (-not $grid.Rows[0].Cells[0].ReadOnly) 'Writable entry is read-only.'
    Assert-True (-not $grid.Rows[1].Cells[0].ReadOnly) 'Machine entry requiring UAC is read-only.'
    Assert-True ($grid.Rows[1].Cells[5].Style.ForeColor -ne [System.Drawing.Color]::SteelBlue) 'Machine scope requiring elevation should not be blue.'
    Assert-True ($grid.Rows[1].Cells[10].Style.ForeColor -eq [System.Drawing.Color]::Black -and
        $grid.Rows[1].Cells[10].Style.SelectionForeColor -eq [System.Drawing.Color]::Black) 'Access requiring elevation does not use black text.'
    Assert-True ($grid.Rows[0].Cells[10].Style.ForeColor -ne [System.Drawing.Color]::Red) 'Editable access should not be red.'
    Set-MenuRowAccess $grid.Rows[1] 'ReadOnly'
    Assert-True ($grid.Rows[1].Cells[0].ReadOnly) 'Inaccessible entry is editable.'
    Assert-True ($grid.Rows[1].Cells[5].Style.ForeColor -ne [System.Drawing.Color]::SteelBlue) 'Inaccessible machine scope should not be blue.'
    Assert-True ($grid.Rows[1].Cells[10].Style.ForeColor -eq [System.Drawing.Color]::SteelBlue) 'Read-only access is not blue.'
    Assert-True ($grid.Rows[1].Cells[10].ToolTipText -match 'denied') 'Read-only reason is missing.'
    $grid.Rows[0].Tag = [pscustomobject]@{ IsUnidentified = $false }
    $grid.Rows[1].Tag = [pscustomobject]@{ IsUnidentified = $true }
    $counts = Update-MenuFilter $grid '' @{} $false
    Assert-True ($counts.Detected -eq 2 -and $counts.Shown -eq 1 -and $counts.Filtered -eq 1) 'Unidentified entry was not hidden.'
    $counts = Update-MenuFilter $grid '' @{} $true
    Assert-True ($counts.Shown -eq 2 -and $grid.Rows[1].Visible) 'Unidentified entry was not shown.'
    $grid.Rows[0].Tag = [pscustomobject]@{ IsUnidentified = $false; Publisher = 'Microsoft Corporation' }
    $grid.Rows[1].Tag = [pscustomobject]@{ IsUnidentified = $false; Publisher = 'Acme' }
    $counts = Update-MenuFilter $grid '' @{} $true $false @{} $false
    Assert-True ($counts.Shown -eq 1 -and -not $grid.Rows[0].Visible -and $grid.Rows[1].Visible) 'Microsoft publisher entries were not hidden.'
    $counts = Update-MenuFilter $grid '' @{} $true $false @{} $true
    Assert-True ($counts.Shown -eq 2 -and $grid.Rows[0].Visible) 'Microsoft publisher entries were not shown.'
    $counts = Update-MenuFilter $grid '' @{} $true $false @{} $false 3
    Assert-True ($counts.Detected -eq 3 -and $counts.Shown -eq 1 -and $counts.Filtered -eq 2) 'Counts did not include deferred Microsoft records.'
    $deferredEntry = [pscustomobject]@{
        Hive = [Microsoft.Win32.RegistryHive]::CurrentUser; Path = 'Software\Classes\Directory\shell\Deferred'
        Name = 'Deferred'; Location = 'Directory'; Publisher = 'Microsoft Corporation'; Type = 'Verb'; Enabled = $true
        File = 'C:\Test\microsoft.exe'; Command = '"C:\Test\microsoft.exe" "%1"'; RegisteredValue = $null
        Access = 'Direct'; AccessReason = ''; BrokenReasons = @()
    }
    Assert-True (@(Get-ColumnFilterValues $grid 3 @($deferredEntry)) -contains 'Microsoft Corporation (unverified)') `
        'Column filters omitted deferred Microsoft publisher values.'
    Add-MenuEntryRow $grid $deferredEntry
    Assert-True ($grid.Rows.Count -eq 3 -and $grid.Rows[2].Tag -eq $deferredEntry) 'Deferred entry row was not materialized correctly.'
    $batchEntries = @(
        [pscustomobject]@{
            Hive = [Microsoft.Win32.RegistryHive]::CurrentUser; Path = 'Software\Classes\Directory\shell\BatchOne'
            Name = 'Batch one'; Location = 'Directory'; Publisher = 'Acme'; Type = 'Verb'; Enabled = $true
            File = 'C:\Test\one.exe'; Command = '"C:\Test\one.exe" "%1"'; RegisteredValue = $null
            Access = 'Direct'; AccessReason = ''; BrokenReasons = @()
        },
        [pscustomobject]@{
            Hive = [Microsoft.Win32.RegistryHive]::CurrentUser; Path = 'Software\Classes\Directory\shell\BatchTwo'
            Name = 'Batch two'; Location = 'Directory'; Publisher = 'Acme'; Type = 'Verb'; Enabled = $false
            File = 'C:\Test\two.exe'; Command = '"C:\Test\two.exe" "%1"'; RegisteredValue = $null
            Access = 'Direct'; AccessReason = ''; BrokenReasons = @()
        }
    )
    Add-MenuEntryRows $grid $batchEntries 0 $batchEntries.Count
    Assert-True ($grid.Rows.Count -eq 5 -and $grid.Rows[3].Tag.Name -eq 'Batch one' -and
        $grid.Rows[4].Tag.Name -eq 'Batch two') 'Batch row insertion changed the entries or order.'
    Assert-True ($grid.Rows[3].Tag.SearchText -match 'enabled' -and $grid.Rows[4].Tag.SearchText -match 'disabled') `
        'Rows did not cache searchable enabled-state text.'
    $grid.Rows[3].Cells[0].Value = $false
    $null = Get-MenuRowSearchText $grid.Rows[3] -Refresh
    Assert-True ($grid.Rows[3].Tag.SearchText -match 'disabled') 'Search text cache did not refresh after an enabled-state change.'
    $sliceEntries = @($batchEntries[0]) * 12
    $initialCount = $grid.Rows.Count
    $nextEntry = Add-MenuEntryRowsSlice $grid $sliceEntries 0 0
    Assert-True ($nextEntry -eq 5 -and $grid.Rows.Count -eq $initialCount + 5) 'Loading did not yield after its first small batch.'
    while ($nextEntry -lt $sliceEntries.Count) {
        $nextEntry = Add-MenuEntryRowsSlice $grid $sliceEntries $nextEntry 0
    }
    Assert-True ($grid.Rows.Count -eq $initialCount + $sliceEntries.Count) 'Resumed loading lost or duplicated records.'
    Write-Host 'Search filter tests passed.'
} finally {
    $grid.Dispose()
    $testHeaderFont.Dispose()
}

$orderGrid = New-Object System.Windows.Forms.DataGridView
$orderMenu = New-Object System.Windows.Forms.ToolStripMenuItem
$orderForm = New-Object System.Windows.Forms.Form
try {
    foreach ($heading in @('Enabled', 'Name', 'Location', 'Publisher', 'Type', 'Scope', 'File path', 'Registry key', 'Command', 'CLSID', 'Access')) {
        $column = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $column.HeaderText = $heading
        [void]$orderGrid.Columns.Add($column)
        if ($heading -eq 'Enabled') { continue }
        $item = New-Object System.Windows.Forms.ToolStripMenuItem
        $item.Text = $heading
        $item.Tag = $column
        $item.Checked = $heading -ne 'Type'
        [void]$orderMenu.DropDownItems.Add($item)
    }
    $orderGrid.Columns[4].Visible = $false
    $displayOrder = @(0, 1, 2, 4, 3, 6, 8, 9, 7, 5, 10)
    for ($i = 0; $i -lt $displayOrder.Count; $i++) { $orderGrid.Columns[$displayOrder[$i]].DisplayIndex = $i }
    Update-ColumnMenuOrder $orderMenu
    $expectedOrder = 'Name|Location|Type|Publisher|File path|Command|CLSID|Registry key|Scope|Access'
    Assert-True (($orderMenu.DropDownItems | ForEach-Object { $_.Text }) -join '|' -eq $expectedOrder) 'Column menu did not match table order.'
    Assert-True (-not $orderMenu.DropDownItems[2].Checked -and -not $orderGrid.Columns[4].Visible) 'Reordering changed a hidden column preference.'
    $orderGrid.Columns[5].DisplayIndex = 1
    Update-ColumnMenuOrder $orderMenu
    Assert-True ($orderMenu.DropDownItems[0].Text -eq 'Scope') 'Column menu did not follow a changed display order.'
    $orderMenu.Add_DropDownOpening({ Update-ColumnMenuOrder $orderMenu })
    $orderGrid.Columns[2].DisplayIndex = 1
    $strip = New-Object System.Windows.Forms.MenuStrip
    [void]$strip.Items.Add($orderMenu)
    [void]$orderForm.Controls.Add($strip)
    $orderForm.ShowInTaskbar = $false
    $orderForm.Opacity = 0
    $orderForm.Show()
    $orderMenu.ShowDropDown()
    Assert-True ($orderMenu.DropDownItems[0].Text -eq 'Location') 'Opening the column menu did not synchronize the final display order.'
} finally {
    $orderForm.Dispose()
    $orderGrid.Dispose()
}

$indicatorGrid = New-Object System.Windows.Forms.DataGridView
try {
    foreach ($heading in @('Enabled', 'Scope', 'Location')) {
        $column = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $column.HeaderText = $heading
        [void]$indicatorGrid.Columns.Add($column)
    }
    $indicatorGrid.Columns[2].Visible = $false
    $descriptions = @(Update-ColumnFilterIndicators $indicatorGrid @{ 0 = 'Enabled'; 1 = 'Current user'; 2 = '' })
    Assert-True ($descriptions.Count -eq 3 -and $descriptions -contains 'Scope: Current user' -and
        $descriptions -contains 'Location: (Blank)') 'Active filters, including hidden and blank values, were not described.'
    Assert-True ($indicatorGrid.Columns[1].HeaderCell.Style.BackColor -eq [System.Drawing.Color]::LightSkyBlue -and
        $indicatorGrid.Columns[1].HeaderCell.ToolTipText -match 'Active filter: Current user') 'Active header filter was not highlighted.'
    $null = @(Update-ColumnFilterIndicators $indicatorGrid @{ 1 = 'Current user' } 'Dracula')
    Assert-True ($indicatorGrid.Columns[1].HeaderCell.Style.BackColor.ToArgb() -eq [System.Drawing.Color]::FromArgb(98,114,164).ToArgb() -and
        $indicatorGrid.Columns[0].HeaderCell.Style.BackColor.ToArgb() -eq [System.Drawing.Color]::FromArgb(68,71,90).ToArgb()) `
        'Dracula filter indicators did not distinguish active headers.'
    $descriptions = @(Update-ColumnFilterIndicators $indicatorGrid @{})
    Assert-True ($descriptions.Count -eq 0 -and
        $indicatorGrid.Columns[1].HeaderCell.Style.BackColor -eq [System.Drawing.SystemColors]::Control -and
        $indicatorGrid.Columns[1].HeaderCell.ToolTipText -notmatch 'Active filter') 'Cleared header filter remained highlighted.'
} finally { $indicatorGrid.Dispose() }

$compactGrid = New-Object System.Windows.Forms.DataGridView
$compactForm = New-Object System.Windows.Forms.Form
try {
    $compactGrid.AllowUserToAddRows = $false
    $compactGrid.AutoSizeColumnsMode = 'Fill'
    $compactGrid.Width = 1000
    $compactForm.ShowInTaskbar = $false
    $compactForm.Opacity = 0
    [void]$compactForm.Controls.Add($compactGrid)
    $compactForm.Show()
    $compactColumn = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $compactColumn.HeaderText = 'Access'
    Set-CompactColumnWidth $compactColumn
    [void]$compactGrid.Columns.Add($compactColumn)
    [void]$compactGrid.Columns.Add((New-Object System.Windows.Forms.DataGridViewTextBoxColumn))
    [void]$compactGrid.Rows.Add(@('Editable', 'Other'))
    Update-CompactColumnWidths $compactGrid
    $shortWidth = $compactColumn.Width
    $compactGrid.Rows[0].Cells[0].Value = 'Read-only: registry write denied'
    Assert-True ($compactColumn.Width -eq $shortWidth) 'Compact column resized while its cell was changing.'
    Update-CompactColumnWidths $compactGrid
    $longWidth = $compactColumn.Width
    Assert-True ($compactColumn.AutoSizeMode -eq 'None' -and $shortWidth -lt 200 -and
        $longWidth -gt $shortWidth -and $longWidth -lt $compactGrid.Width / 2) 'Predictable column did not size to its content.'
    $compactColumn.Visible = $false
    $compactColumn.Visible = $true
    Assert-True ($compactColumn.Width -eq $longWidth) 'Compact width was lost after hiding and showing the column.'
} finally { $compactForm.Dispose() }

$layoutBox = New-Object System.Windows.Forms.TextBox
try {
    $layoutGrid = [pscustomobject]@{
        Columns = @([pscustomobject]@{ Index = 0; Visible = $true }, [pscustomobject]@{ Index = 1; Visible = $true })
        Rectangle = (New-Object System.Drawing.Rectangle(50, 0, 100, 50))
    }
    $layoutGrid | Add-Member -MemberType ScriptMethod -Name GetCellDisplayRectangle -Value { param($index, $row, $cut) $this.Rectangle }
    Update-ColumnSearchLayout $layoutGrid @{ 1 = $layoutBox }
    Assert-True ($layoutBox.Left -eq 51 -and $layoutBox.Width -eq 98 -and
        $layoutBox.Bottom -eq 48 -and $layoutBox.Visible) 'Header search did not align below its label.'
    $layoutGrid.Rectangle = New-Object System.Drawing.Rectangle(0, 0, 20, 50)
    Update-ColumnSearchLayout $layoutGrid @{ 1 = $layoutBox }
    Assert-True ($layoutBox.Left -eq 1 -and $layoutBox.Width -eq 18) 'Header search did not follow a clipped column.'
    $layoutGrid.Columns[1].Visible = $false
    Update-ColumnSearchLayout $layoutGrid @{ 1 = $layoutBox }
    Assert-True (-not $layoutBox.Visible) 'Search remained visible after its column was hidden.'
} finally { $layoutBox.Dispose() }

$logo = New-AppLogo
try {
    $icon = New-AppIcon $logo
    try { Assert-True ($logo.Width -eq 64 -and $icon.Width -gt 0) 'Application logo or icon was not created.' }
    finally { $icon.Dispose() }
} finally { $logo.Dispose() }

$settingsPath = [System.IO.Path]::GetTempFileName()
try {
    Remove-Item -LiteralPath $settingsPath -ErrorAction Stop
    Assert-True ((Get-ColumnPreferences $settingsPath).Count -eq 0) 'Missing preferences did not use defaults.'
    Save-ColumnPreferences $settingsPath @{ Name = $false; Scope = $true }
    $preferences = Get-ColumnPreferences $settingsPath
    Assert-True (-not $preferences.Name -and $preferences.Scope) 'Column preferences did not round-trip.'
    [System.IO.File]::WriteAllText($settingsPath, '{"Name":"yes"}')
    $rejected = $false
    try { Get-ColumnPreferences $settingsPath | Out-Null } catch { $rejected = $true }
    Assert-True $rejected 'Invalid column settings were accepted.'
    Write-Host 'Column preference tests passed.'
} finally {
    Remove-Item -LiteralPath $settingsPath -ErrorAction Stop
}

$appSettingsPath = [System.IO.Path]::GetTempFileName()
try {
    Remove-Item -LiteralPath $appSettingsPath -ErrorAction Stop
    Assert-True ((Get-AppPreferences $appSettingsPath).Font -eq 'Default') 'Missing application settings did not use defaults.'
    Save-AppPreferences $appSettingsPath @{ Theme = 'Dracula'; Font = 'Consolas' }
    $appSettings = Get-AppPreferences $appSettingsPath
    Assert-True ($appSettings.Theme -eq 'Dracula' -and $appSettings.Font -eq 'Consolas') 'Application settings did not round-trip.'
    [System.IO.File]::WriteAllText($appSettingsPath, '{"Theme":"Default","Font":"Unknown"}')
    $rejected = $false
    try { Get-AppPreferences $appSettingsPath | Out-Null } catch { $rejected = $true }
    Assert-True $rejected 'Invalid application settings were accepted.'
    [System.IO.File]::WriteAllText($appSettingsPath, '{"Theme":["Default"],"Font":"Consolas"}')
    $rejected = $false
    try { Get-AppPreferences $appSettingsPath | Out-Null } catch { $rejected = $true }
    Assert-True $rejected 'Non-string application settings were accepted.'
} finally {
    Remove-Item -LiteralPath $appSettingsPath -ErrorAction Stop
}

$layoutSettingsPath = [System.IO.Path]::GetTempFileName()
try {
    Remove-Item -LiteralPath $layoutSettingsPath -ErrorAction Stop
    Assert-True ((Get-LayoutPreferences $layoutSettingsPath).Count -eq 0) 'Missing layout did not use defaults.'
    Save-LayoutPreferences $layoutSettingsPath @{
        Width = 1050; Height = 720; DetailsHeight = 210; ColumnOrder = @('Name', 'Enabled', 'Scope')
    }
    $savedLayout = Get-LayoutPreferences $layoutSettingsPath
    Assert-True ($savedLayout.Width -eq 1050 -and $savedLayout.Height -eq 720 -and
        $savedLayout.DetailsHeight -eq 210 -and ($savedLayout.ColumnOrder -join '|') -eq 'Name|Enabled|Scope') 'Layout did not round-trip.'
    [System.IO.File]::WriteAllText($layoutSettingsPath, '{"Width":1050,"Height":720,"DetailsHeight":210,"ColumnOrder":["Name","Name"]}')
    $rejected = $false
    try { Get-LayoutPreferences $layoutSettingsPath | Out-Null } catch { $rejected = $true }
    Assert-True $rejected 'Duplicate saved column positions were accepted.'
    [System.IO.File]::WriteAllText($layoutSettingsPath, '{"Width":"wide","Height":720,"DetailsHeight":210,"ColumnOrder":["Name"]}')
    $rejected = $false
    try { Get-LayoutPreferences $layoutSettingsPath | Out-Null } catch { $rejected = $true }
    Assert-True $rejected 'Invalid saved window size was accepted.'
} finally {
    Remove-Item -LiteralPath $layoutSettingsPath -ErrorAction Stop
}

$realRoot = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::CurrentUser, [Microsoft.Win32.RegistryView]::Registry64)
$testRootPath = 'Software\WinMenuMaid-ScanTest-' + [guid]::NewGuid().ToString()
$originalRoot = ${function:Get-RegistryRoot}
$originalPublisher = ${function:Get-Publisher}
$originalHandler = ${function:Get-HandlerFile}
try {
    $testRoot = $realRoot.CreateSubKey($testRootPath)
    foreach ($class in @('A', 'B', 'C', 'D')) {
        $key = $testRoot.CreateSubKey("Software\Classes\$class\shell\Test\command")
        $command = if ($class -in @('A', 'B')) { 'C:\Test\known.exe' } else { 'C:\Test\missing.exe' }
        $key.SetValue('', $command)
        $key.Dispose()
    }
    $key = $testRoot.CreateSubKey('Software\Classes\E\shell\Test\command')
    $key.SetValue('', 'C:\Test\microsoft.exe')
    $key.Dispose()
    $key = $testRoot.CreateSubKey('Software\Classes\F\shell\Test')
    $key.Dispose()
    foreach ($class in @('A', 'B')) {
        $key = $testRoot.CreateSubKey("Software\Classes\$class\shellex\ContextMenuHandlers\Test")
        $key.SetValue('', '{01234567-89AB-CDEF-0123-456789ABCDEF}')
        $key.Dispose()
    }
    $testRoot.Dispose()
    $script:publisherCalls = 0
    $script:handlerCalls = 0
    # Redirects registry reads to the isolated test key.
    function Get-RegistryRoot { param($Hive) $realRoot.OpenSubKey($testRootPath) }
    # Counts publisher lookups and returns a controlled test value.
    function Get-Publisher {
        param([string]$Path)
        $script:publisherCalls++
        if ($Path -eq 'C:\Test\known.exe') { return 'Acme' }
        if ($Path -eq 'C:\Test\microsoft.exe') { return 'Microsoft Corporation' }
        return $null
    }
    # Counts handler lookups and returns a controlled test module path.
    function Get-HandlerFile {
        param([string]$Clsid)
        $script:handlerCalls++
        return 'C:\Test\known.exe'
    }
    $result = Get-MenuEntries
    Assert-True ($result.Entries.Count -eq 8 -and $result.Unidentified -eq 3) 'Scan did not retain all entries.'
    Assert-True ($script:publisherCalls -eq 4 -and $script:handlerCalls -eq 1) 'Repeated lookup was not cached.'
    Assert-True (@($result.Entries | Where-Object { $_.IsUnidentified }).Count -eq 3) 'Unidentified entries were not marked.'
    Assert-True (@($result.Entries | Where-Object { $_.Publisher -eq 'Microsoft Corporation' }).Count -eq 1) 'Microsoft entry was excluded.'
    Assert-True (@($result.Entries | Where-Object { $_.Location -eq 'F' -and $_.BrokenReasons -contains 'Empty command' }).Count -eq 1) 'Incomplete entry was not retained and marked broken.'
    $null = Get-MenuEntries
    Assert-True ($script:publisherCalls -eq 8 -and $script:handlerCalls -eq 2) 'Refresh did not clear scan caches.'
    # Simulates denied file metadata without changing real registry permissions.
    function Get-Publisher {
        param([string]$Path)
        if ($Path -eq 'C:\Test\microsoft.exe') { throw [System.UnauthorizedAccessException]::new('Test metadata access denied.') }
        if ($Path -eq 'C:\Test\known.exe') { return 'Acme' }
        return $null
    }
    $partial = Get-MenuEntries
    Assert-True ($partial.Entries.Count -eq 7 -and $partial.Warnings.Count -eq 1 -and
        $partial.Warnings[0].Path -eq 'Software\Classes\E\shell\Test') 'Denied record aborted the scan or lost its warning.'
    function Get-Publisher { param([string]$Path) throw [System.InvalidOperationException]::new('Unexpected test failure.') }
    $unexpectedPropagated = $false
    try { $null = Get-MenuEntries } catch [System.InvalidOperationException] { $unexpectedPropagated = $true }
    Assert-True $unexpectedPropagated 'Unexpected scan failures were silently converted to partial results.'
    function Get-Publisher { param([string]$Path) return 'Acme' }
    Add-Type -TypeDefinition @'
public sealed class WinMenuMaidDeniedBranchRoot : System.IDisposable {
    private readonly Microsoft.Win32.RegistryKey key;
    public WinMenuMaidDeniedBranchRoot(Microsoft.Win32.RegistryKey key) { this.key = key; }
    public Microsoft.Win32.RegistryKey OpenSubKey(string path) {
        if (path == @"Software\Classes\E\shell") {
            throw new System.Security.SecurityException("Test branch denied.");
        }
        return key.OpenSubKey(path);
    }
    public void Dispose() { key.Dispose(); }
}
'@
    # Denies one registry branch while forwarding all other reads to the isolated test keys.
    function Get-RegistryRoot {
        param($Hive)
        return [WinMenuMaidDeniedBranchRoot]::new($realRoot.OpenSubKey($testRootPath))
    }
    $partialBranch = Get-MenuEntries
    Assert-True ($partialBranch.Entries.Count -eq 7 -and $partialBranch.Warnings.Count -eq 2 -and
        @($partialBranch.Warnings | Where-Object { $_.Path -ne 'Software\Classes\E\shell' }).Count -eq 0) 'A denied registry branch aborted sibling enumeration or lost its warnings.'
    Write-Host 'Scan cache and unidentified tests passed.'
} finally {
    Set-Item Function:\Get-RegistryRoot $originalRoot
    Set-Item Function:\Get-Publisher $originalPublisher
    Set-Item Function:\Get-HandlerFile $originalHandler
    $realRoot.DeleteSubKeyTree($testRootPath, $false)
    $realRoot.Dispose()
}

$machineEntry = [pscustomobject]@{
    Hive = [Microsoft.Win32.RegistryHive]::LocalMachine
    Path = 'Software\Classes\Directory\shellex\ContextMenuHandlers\Test'
    Type = 'Handler'; Enabled = $true; Command = $null
    RegisteredValue = '{01234567-89AB-CDEF-0123-456789ABCDEF}'
}
$request = @{
    Path = $machineEntry.Path; Type = $machineEntry.Type; PreviousEnabled = $true
    Enabled = $false; Command = $null; RegisteredValue = $machineEntry.RegisteredValue
}
# Encodes a request payload for elevation validation tests.
function Encode-TestRequest($Data) {
    [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($Data | ConvertTo-Json -Compress)))
}
$parsed = ConvertFrom-ElevatedRequest (Encode-TestRequest $request)
Assert-True ($parsed.Entry.Path -eq $machineEntry.Path -and $parsed.Entry.Hive -eq $machineEntry.Hive -and -not $parsed.Enabled) 'Valid request did not round-trip.'
$request.Path = 'Software\Classes\Directory\shell\Test\command'
$rejected = $false
try { ConvertFrom-ElevatedRequest (Encode-TestRequest $request) | Out-Null } catch { $rejected = $true }
Assert-True $rejected 'An unrelated registry path was accepted.'
$request.Path = $machineEntry.Path
$request.PreviousEnabled = $false
$request.Enabled = $true
$rejected = $false
try { ConvertFrom-ElevatedRequest (Encode-TestRequest $request) | Out-Null } catch { $rejected = $true }
Assert-True $rejected 'An inconsistent handler state was accepted.'
$verbRequest = @{
    Path = 'Software\Classes\Directory\Background\shell\Test'; Type = 'Verb'
    PreviousEnabled = $true; Enabled = $false; Command = '"C:\Program Files\Test\app.exe" "%1"'
    RegisteredValue = $null
}
$parsed = ConvertFrom-ElevatedRequest (Encode-TestRequest $verbRequest)
Assert-True ($parsed.Entry.Command -eq $verbRequest.Command -and -not $parsed.Enabled) 'Valid verb request did not round-trip.'
$verbRequest.Path = 'Software\Classes\Other\Background\shell\Test'
$rejected = $false
try { ConvertFrom-ElevatedRequest (Encode-TestRequest $verbRequest) | Out-Null } catch { $rejected = $true }
Assert-True $rejected 'An unsupported background registry path was accepted.'

$script:mockStart = 'success'
# Mocks process launch to test elevated requests without starting another process.
function Start-Process {
    param($FilePath, $ArgumentList, $Verb, $WindowStyle, [switch]$Wait, [switch]$PassThru)
    if ($script:mockStart -eq 'cancel') { throw (New-Object System.ComponentModel.Win32Exception(1223)) }
    Assert-True ($Verb -eq 'RunAs' -and $Wait -and $PassThru) 'Elevation did not request a waited RunAs process.'
    $script:capturedRequest = ConvertFrom-ElevatedRequest $ArgumentList[-1]
    $result = [pscustomobject]@{ ExitCode = if ($script:mockStart -eq 'failure') { 1 } else { 0 } }
    $result | Add-Member -MemberType ScriptMethod -Name Dispose -Value {}
    return $result
}
try {
    $script:mockStart = 'cancel'
    Assert-True (-not (Set-MenuEntryElevated $machineEntry $false)) 'Cancelled elevation was not reported.'
    Assert-True ($machineEntry.RegisteredValue -eq '{01234567-89AB-CDEF-0123-456789ABCDEF}') 'Cancellation changed the entry.'
    $script:mockStart = 'failure'
    $rejected = $false
    try { Set-MenuEntryElevated $machineEntry $false | Out-Null } catch { $rejected = $true }
    Assert-True $rejected 'Failed elevated process was reported as success.'
    $script:mockStart = 'success'
    Assert-True (Set-MenuEntryElevated $machineEntry $false) 'Successful elevation was not reported.'
    Assert-True (-not $script:capturedRequest.Enabled -and $script:capturedRequest.Entry.Enabled) 'Incorrect change sent to elevated process.'
    Assert-True ($machineEntry.RegisteredValue -eq '-{01234567-89AB-CDEF-0123-456789ABCDEF}') 'Successful handler state was not synchronized.'
    $machineEntry.Enabled = $false
    Assert-True (Set-MenuEntryElevated $machineEntry $true) 'Re-enabling through elevation failed.'
    Assert-True ($machineEntry.RegisteredValue -eq '{01234567-89AB-CDEF-0123-456789ABCDEF}') 'Re-enabled handler state was not synchronized.'
    $machineEntry.Enabled = $true
    $machineEntry2 = [pscustomobject]@{
        Hive = [Microsoft.Win32.RegistryHive]::LocalMachine
        Path = 'Software\Classes\Directory\shell\Test2'; Type = 'Verb'
        Enabled = $true; Command = '"C:\Test\app.exe" "%1"'; RegisteredValue = $null
    }
    $script:mockStart = 'success'
    Assert-True (Set-MenuEntriesElevated @($machineEntry, $machineEntry2) $false) 'Batch elevation did not succeed.'
    Assert-True (@($script:capturedRequest).Count -eq 2) 'Batch elevation did not use one payload with both entries.'
    Write-Host 'Elevation request tests passed.'
} finally {
    Remove-Item Function:\Start-Process
}

$root = Get-RegistryRoot ([Microsoft.Win32.RegistryHive]::CurrentUser)
$path = 'Software\WinMenuMaid-Test-' + [guid]::NewGuid().ToString()
$originalWriteAppEvent = ${function:Write-AppEvent}
$script:recordedEvents = New-Object 'System.Collections.Generic.List[object]'
function Write-AppEvent {
    param([string]$Message, [System.Diagnostics.EventLogEntryType]$Type)
    $script:recordedEvents.Add([pscustomobject]@{ Message = $Message; Type = $Type })
}
try {
    $key = $root.CreateSubKey($path)
    $key.SetValue('', '{01234567-89AB-CDEF-0123-456789ABCDEF}', [Microsoft.Win32.RegistryValueKind]::String)
    $key.Dispose()
    $entry = [pscustomobject]@{
        Hive = [Microsoft.Win32.RegistryHive]::CurrentUser; Path = $path; Type = 'Handler'; Enabled = $true
        RegisteredValue = '{01234567-89AB-CDEF-0123-456789ABCDEF}'; Command = 'test.exe'
    }
    Assert-True (Test-MenuEntryWritable $entry $false) 'Writable user entry was not recognized.'
    Set-MenuEntryEnabled $entry $false
    $key = $root.OpenSubKey($path)
    Assert-True ($key.GetValue('') -eq '-{01234567-89AB-CDEF-0123-456789ABCDEF}') 'Handler was not disabled.'
    $key.Dispose()
    $entry.Enabled = $false
    Set-MenuEntryEnabled $entry $true
    $key = $root.OpenSubKey($path)
    Assert-True ($key.GetValue('') -eq '{01234567-89AB-CDEF-0123-456789ABCDEF}') 'Handler was not restored.'
    $key.Dispose()
    $key = $root.OpenSubKey($path, $true)
    $commandKey = $key.CreateSubKey('command')
    $commandKey.SetValue('', 'test.exe')
    $commandKey.Dispose()
    $key.Dispose()
    $entry.Type = 'Verb'
    $entry.Enabled = $true
    Set-MenuEntryEnabled $entry $false
    $key = $root.OpenSubKey($path)
    Assert-True ($key.GetValueNames() -contains 'LegacyDisable') 'Verb was not disabled.'
    $key.Dispose()
    $entry.Enabled = $false
    Set-MenuEntryEnabled $entry $true
    $key = $root.OpenSubKey($path)
    Assert-True ($key.GetValueNames() -notcontains 'LegacyDisable') 'Verb was not restored.'
    $key.Dispose()
    $entry.Enabled = $false
    $rejected = $false
    try { Set-MenuEntryEnabled $entry $true } catch { $rejected = $true }
    Assert-True $rejected 'A stale entry was not rejected.'
    $entry.Enabled = $true
    $key = $root.OpenSubKey("$path\command", $true)
    $key.SetValue('', 'different.exe')
    $key.Dispose()
    $rejected = $false
    try { Set-MenuEntryEnabled $entry $false } catch { $rejected = $true }
    Assert-True $rejected 'A changed command was not rejected.'
    Assert-True ($script:recordedEvents.Count -eq 4 -and
        $script:recordedEvents[0].Message -like "Disabled *$path*" -and
        $script:recordedEvents[1].Message -like "Enabled *$path*" -and
        $script:recordedEvents[0].Type -eq [System.Diagnostics.EventLogEntryType]::Information) `
        'Successful changes were not logged exactly once, or rejected changes were logged.'
    Write-AppError 'Synthetic application failure'
    Assert-True ($script:recordedEvents.Count -eq 5 -and
        $script:recordedEvents[4].Type -eq [System.Diagnostics.EventLogEntryType]::Error -and
        $script:recordedEvents[4].Message -eq 'Synthetic application failure') 'Application error was not logged as an error event.'
    Write-Host 'Registry toggle tests passed.'
} finally {
    Set-Item Function:\Write-AppEvent $originalWriteAppEvent
    $root.DeleteSubKeyTree($path, $false)
    $root.Dispose()
}
