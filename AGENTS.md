# WinMenuMaid - Agent Instructions and Project Specification

## 1. Project Overview

**WinMenuMaid** declutters Windows context menus safely. It finds unwanted right-click entries and lets users disable them without deleting anything.

### Technology
- PowerShell-based application.
- Windows Forms (WinForms) user interface.
- Maintain compatibility with Windows PowerShell 5.1 and PowerShell 7.x.

### Source of Truth
This file intentionally contains both agent instructions and the complete known functional/UI specification so that no existing requirements are lost. If the project later adopts separate `ARCHITECTURE.md`, `FUNCTIONALITY.md`, or `UI.md` documents, move the corresponding details without dropping them, keep references here, and avoid conflicting sources of truth. Do not assume those files already exist.

## 2. Non-Negotiable Principles

- **Non-destructive and reversible:** Never permanently delete registry entries as a means of disabling context-menu entries. Preserve the original data needed to re-enable them.
- **Explicit consent:** Never modify registry entries without an explicit user-initiated action and the confirmation required by the relevant workflow. Bulk enable/disable operations require confirmation.
- **Registry fidelity:** Preserve existing registry keys, values, data, and relevant metadata unless a narrowly scoped, documented change is required. Do not silently overwrite unexpected values.
- **Backups and recovery:** Preserve backup and restore capabilities; do not treat a backup as a substitute for reversible operations.
- **Transparent failures:** Report access-denied, inaccessible, or partial-scan conditions rather than silently discarding them. Unexpected errors must remain visible.
- **Minimal changes:** Prefer small, targeted modifications. Preserve existing functionality and UI behavior unless the task explicitly requires a change.
- **No unnecessary dependencies:** Use existing project facilities where practical; justify any new dependency.
- **Safe execution:** Do not run destructive registry operations or alter real user context-menu registrations in automated tests.

## 3. Architecture and Concurrency Rules

The actual file/module paths and function names must be established by inspecting the repository; do not invent them. Before modifying a component, locate the entry point, registry scan and mutation code, UI implementation, configuration persistence, and relevant tests.

- Keep registry discovery and mutation logic distinct from UI presentation where the existing architecture allows it.
- Never update WinForms controls directly from background runspaces; marshal changes to the UI thread.
- Keep long-running scans, population, and filtering responsive; do not block the UI thread.
- Ensure superseded scans are cancelled and released during refresh.
- Ensure shutdown stops timers and releases runspaces and UI resources after the modal window closes.
- Keep replaced fonts alive until the form is disposed: WinForms may retain the original object when a replacement font compares equal.
- Preserve partial results from accessible branches while reporting inaccessible branches and their errors.
- Do not simplify away batching, time-budgeted UI work, deferred row creation, filtering optimizations, or layout coalescing without proving equivalent behavior.

### Repository Map (fill in only after verifying actual paths)
- Entry point: **Not documented here; inspect repository.**
- Registry scanning: **Not documented here; inspect repository.**
- Registry modification and backup/restore: **Not documented here; inspect repository.**
- WinForms UI: **Not documented here; inspect repository.**
- Settings/preferences: **Not documented here; inspect repository.**
- Tests and CI workflows: **Not documented here; inspect repository.**

## 4. Functional Requirements

### Discovery and Display
- Show the current context-menu entries.
- Include incomplete or broken entries by default.
- Hide records published by **Microsoft Corporation** and records with unidentified publishers on startup; make both groups available via **View > Show special records**.
- Retain every successfully scanned record, but defer creation of Microsoft and unidentified publisher grid rows until their respective publisher options are checked.
- Report inaccessible records or branches as partial results, including registry paths and error details in the status tooltip. Unexpected scan errors must fail visibly.
- Searching broken records offers to include both special publisher groups and clear other filters; declining the offer retains the current filters.

### Registry and Context-Menu Actions
- Create a backup of all related registry keys.
- Restore a backup.
- Disable existing context handlers without deleting them.
- Re-enable existing disabled context handlers.
- Enable or disable selected writable entries in bulk, with confirmation.
- Log each successful enable/disable and application errors to the Application event log using the existing Application source; identify WinMenuMaid in the message and report logging failures.
- Restart/re-run Windows Explorer so users can see and test the outcome.

### Selected-Record Actions
- Look up exactly one selected entry in VirusTotal by its **SHA-256 hash**, without uploading the file contents.
- Open exactly one selected entry that has a registry path in Registry Editor. This action updates Registry Editor's last-key setting and opens a separate Registry Editor instance.
- Open the containing folder of exactly one selected entry's file in a new Windows Explorer window.

### Refresh and Shutdown
- Refresh cancels and releases superseded scans.
- Shutdown stops timers and guarantees runspace and UI-resource cleanup after the modal window closes.

## 5. UI Specification

### Main Window
- Provide a menu with **File**, **View**, **Actions**, and **Help**.
- Persist window size and column display order on exit.
- Allow column display order to be changed by dragging headers and restore it on the next launch.
- Continue using the existing preferences for column visibility.
- Offer **File > Settings** with Default and Dracula themes and Default, Segoe UI, and Consolas fonts; the default font is Consolas. Apply changes immediately and persist both settings.

### Global Search
- Provide a global search input with placeholder text **"global search"**.
- Keep a **10-pixel right margin**.
- **Ctrl+F** focuses global search.
- Cache global-search text per row and refresh the cache when the enabled state changes.
- Match search characters in order within an individual cell, case-insensitively; support `*` and `?` wildcards.

### Records Table
- Use **10-pixel left and right spacing** and light-grey grid lines.
- Provide search/filter controls for each column except **Enabled**.
- Double-clicking a cell copies its displayed content.
- Display elevated access as a light-blue pill with black text.
- Add rows in batches.
- Yield during loading and filtering between time-budgeted UI slices; keep the refresh overlay visible until filtering completes.
- Skip rejected rows early in filters and change row visibility only when it actually changes.
- Measure compact **Scope**, **Access**, and **Location** columns after completed population/filter passes, not continuously during insertion; measure newly shown compact columns once.
- Coalesce header-search layout updates during resizing, scrolling, and column changes.

### Record Details
- Keep the details panel collapsed by default.
- Open/close it via **View > Show record Details** or the draggable bar above the footer.
- **Space** toggles details only when the table itself has focus; it must not intercept input in searches, buttons, or menus.
- Show the selected record's **name, location, publisher, file path, command, registry key, scope, and detected broken reasons**.
- Clear details unless exactly one row is selected.
- Provide aligned action buttons to open the selected file's folder or registry key; other rows reserve the same button space.
- Remember the last expanded height while still starting collapsed.

### Footer and Status
- Show numbers in **bold** and other text in normal weight.
- Align the second footer block to the right.
- Include scan, row-creation, and filtering timings in the status tooltip.
- Include inaccessible registry paths and error details in the status tooltip when reporting partial results.

## 6. PowerShell Coding Standards

- Preserve support for Windows PowerShell 5.1 and PowerShell 7.x; avoid syntax and APIs incompatible with either supported runtime unless guarded appropriately.
- Use approved PowerShell verbs for new functions where feasible.
- Use PascalCase for function names and parameters; follow existing repository conventions for local variables and formatting.
- Use descriptive names and avoid unnecessary global state.
- Prefer focused, reusable functions over duplicated logic, without introducing needless abstractions.
- Handle expected errors explicitly; do not suppress errors without a documented reason.
- Document non-obvious decisions, particularly registry safety, threading, cancellation, and UI responsiveness.
- Create basic in-code documentation for functions.
- Update function headers/help when modifying a function in ways that affect its purpose, parameters, outputs, side effects, or behavior; keep existing accurate documentation intact when no relevant contract changed.

## 7. Testing and Validation

### Existing CI Expectations
- GitHub Actions runs helper tests and real WinForms lifecycle tests under **Windows PowerShell 5.1** and **PowerShell 7.x**.
- Lifecycle tests use **synthetic asynchronous scans** and **bounded slow UI work** to exercise:
  - Record-details actions.
  - Broken-record search.
  - Resizing.
  - Publisher toggles.
  - Filtering.
  - Mid-load refresh.
  - Closing during scan, population, and filter phases.
- Lifecycle tests must not scan real context-menu entries.

### Agent Validation Rules
- Run the smallest relevant test set first; broaden only if the change affects shared components or creates material regression risk.
- Validate PowerShell syntax for changed scripts.
- Use isolated test keys/mocks for registry mutation tests; never modify production registrations in automated tests.
- Validate both supported PowerShell versions when the affected code could behave differently across runtimes.
- For UI/concurrency changes, verify relevant cancellation, responsiveness, selection, and cleanup behavior.
- Do not run the full suite for documentation-only changes unless there is a specific reason.
- Clearly report what was run, what passed/failed, and what could not be run. Never claim unexecuted tests passed.

## 8. Protected Behaviors

Do not alter the following without an explicit requirement and corresponding validation:
- Non-destructive enable/disable and re-enable behavior.
- Backup and restore behavior.
- Registry access, elevation, and error/partial-result handling.
- Deferred special-publisher row creation and startup visibility defaults.
- Background scan cancellation and refresh semantics.
- UI-thread safety, batched/time-budgeted work, and filtering behavior.
- Timer, runspace, and UI-resource cleanup during shutdown.
- User preferences for window size, column order, and column visibility.

## 9. Agent Workflow and Efficiency

### Before Editing
- Inspect the relevant code and existing patterns before proposing or making changes.
- Identify the smallest set of files and behaviors affected.
- Be conservative: favor safe, focused changes over broad refactoring.
- Do not add dependencies or abstractions without a concrete benefit.

### During Editing
- Preserve existing functionality unless explicitly requested otherwise.
- Keep edits focused and reviewable; avoid unrelated cleanup.
- Follow established naming, formatting, UI, and architectural patterns.
- Update affected function documentation as described above.

### After Editing
- Run only the relevant validation, expanding scope when justified.
- Summarize changes and important decisions concisely.
- Report tests actually executed, failures, unverified behavior, and remaining risks.
- Avoid repeatedly reading unchanged files or exploring unrelated areas; minimize unnecessary token and compute use.
- Model selection is controlled by the agent's execution environment, not by this file; choose an appropriately efficient model there when that choice is available.

## 10. Documentation Maintenance

### Do
- Update the relevant specification in this file when functionality, architecture, or UI behavior changes, so it remains accurate.
- Update agent instructions and engineering rules when those rules change.
- If specifications are later split into separate documents, maintain the correct document and its reference here without dropping requirements.
- Maintain basic in-code function documentation and update affected function headers as appropriate.

### Do Not
- Do **not** update the project's `README.md` on every edit. Update it only when the user-facing documentation actually needs to change or the task explicitly requests it.
- Do not silently remove or weaken documented behavior when reorganizing documentation.

## 11. Definition of Done

A code change is complete when:
- The requested behavior is implemented and existing protected behaviors remain intact.
- Relevant validation has been performed, or any inability to validate is explicitly disclosed.
- No known new PowerShell syntax errors have been introduced.
- Function documentation and affected specifications are updated where necessary.
- Any remaining risks, limitations, or unverified behavior are clearly communicated.
