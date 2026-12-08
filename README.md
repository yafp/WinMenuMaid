# WinMenuMaid

## About
Declutter your Windows context menus, safely. 
WinMenuMaid finds unwanted right-click entries and lets you disable them without deleting anything.

![WinMenuMaid Screenshot](https://raw.githubusercontent.com/yafp/WinMenuMaid/refs/heads/main/.github/screenshots/WinMenuMaid.png)

## Functions
- Search for context menu entries
- Enable or disable context menu entries
- Detect broken entries
- Check binary checksum using VirusTotal
- Lookup entries in regedit
- Log entry changes and errors in the Windows Application event log (source: Application, event data identifies WinMenuMaid and its version)

Global search matches characters in order within a cell: `VLC` also finds `VLLC`.
Use `*` for any text and `?` for one character. Searches are case-insensitive.
Choose Default or Dracula theme and a font in **File > Settings**; choices are saved for the next launch. The default font is Consolas.
Because the shared Application source is used, Event Viewer may show a missing-description warning; the event data contains the WinMenuMaid message.

## Columns
- Name
- Location
- Type
- Publisher
- File path
- Command
- CLSID
- Registry keys
- Scope
- Access

## UI
### Shortcuts
- ALT 	+ 	F4				to exit WMM
- CTRL 	+ 	CLICK 		to select multiple records 
- CTRL 	+ 	R				  to reload the data
- CTRL 	+	  F				to focus global search
