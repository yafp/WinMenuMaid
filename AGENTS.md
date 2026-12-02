# WinMenuMaid - AGENTS.md

## About WinMenuMaid
Declutter your Windows context menus, safely. WinMenuMaid finds unwanted right-click entries and lets you disable them without deleting anything.

## Technologies
- Powershell-based
- UI - using Windows Forms

## Functionality
- Show the current menu entries
- Include incomplete or broken entries by default; Microsoft Corporation and unidentified publishers are hidden on startup and can be shown from View > Show special records
- Retain every successfully scanned record, but defer creating Microsoft and unidentified grid rows until their publisher options are checked
- Report inaccessible records or branches as partial results, with registry paths and error details in the status tooltip; unexpected scan errors still fail visibly
- Refresh cancels and releases superseded scans; shutdown stops timers and guarantees runspace and UI-resource cleanup after the modal window closes
- Create backup of all related keys
- Restore a backup
- Disable existing context handlers
- Re-enable existing disabled context handlers
- Enable or disable selected writable entries in bulk with confirmation
- Rerun explorer to see and test the outcome
- Look up a single selected entry in VirusTotal by its SHA-256 hash without uploading its file contents
- Open one selected entry with a registry path in Registry Editor; this updates Registry Editor's last-key setting and opens a separate instance
- Open the containing folder of one selected entry's file in a new Windows Explorer window
- Searching broken records offers to include both special publisher groups and clear other filters; declining retains current filters

## UI
### Core UI Layout/Design
- Window
	- Menu
		- File
		- View
		- Actions
		- Help
	- Global search
		- Placeholder: "global search"
		- 10-pixel right margin
		- Ctrl+F focuses the global search
	- Table
		- 10-pixel left and right spacing and light-grey grid lines
		- search/filter on each column (exclude 'Enabled')
		- double-click a cell to copy its displayed content
		- elevated access uses a light-blue, black-text pill
		- global search text is cached per row and refreshed when enabled state changes
		- rows are added in batches
		- loading and filtering yield between time-budgeted UI slices; the refresh overlay remains until filtering completes
		- filters skip rejected rows early and only update visibility when it changes
		- compact Scope, Access, and Location columns are measured after completed population/filter passes, not continuously during insertion; newly shown compact columns are measured once
		- header search layout updates are coalesced during resizing, scrolling, and column changes
		- column display order can be changed by dragging headers and is restored on the next launch
	- Record details
		- collapsed by default; open or close through View > Show record Details or the draggable bar above the footer
		- Space toggles details when the table itself has focus; it does not intercept searches, buttons, or menus
		- shows the selected record's name, location, publisher, file path, command, registry key, scope, and detected broken reasons; clears when selection is not exactly one row
		- aligned action buttons open the selected file's folder or registry key; other rows reserve the same button space
		- remembers its last expanded height but remains collapsed at startup
	- Footer
		- numbers in bold
		- text normal
		- second block aligned right
		- status tooltip shows scan, row creation, and filtering timings
- Window size and column order are saved on exit; column visibility continues to use its existing preferences

## Validation
- GitHub Actions runs helper and real WinForms lifecycle tests under Windows PowerShell 5.1 and PowerShell 7.x
- Lifecycle tests use synthetic asynchronous scans and bounded slow UI work to exercise details actions, broken-record search, resizing, publisher toggles, filtering, mid-load refresh, and closing in scan, population, and filter phases without scanning real context-menu entries

## Do's and Don'ts
### Do
- Update the AGENTS.md file if a change introduces a new design/architecture/functionality aspect

### Do not
- Update the projects README.md on each edit

## AI-Usage
- Be conservative
- Test only what is really needed
- Dont overspend tokens
- Use the model which fits best to spend less
- Create basic in-code documentation for functions
- Update function-headers once a function gets updated

