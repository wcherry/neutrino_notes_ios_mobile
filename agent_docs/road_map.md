After reviewing your Neutrino Drive iOS MVP, I think the Notes app should follow the same philosophy and architecture. Unlike a standalone notes app, Neutrino Notes is fundamentally a document editor for the Neutrino ecosystem. The app should not invent its own authentication, synchronization, encryption, or storage model—it should reuse the existing platform services.

The roadmap below assumes:

* Reuse the existing Neutrino Auth service.
* Reuse Neutrino Drive as the storage layer.
* Reuse the existing E2EE key model and key import process.
* Support Markdown as the native document format.
* Be fully compatible with the web version so users can seamlessly switch between devices.
* Follow the phased approach used by the Neutrino Drive iOS MVP. mvp.md

Vision

Phase 1 (MVP)

A secure, offline-capable Markdown editor for Neutrino Drive.

Users can:

* Login
* Import encryption keys
* Browse notes stored in Drive
* Create/edit Markdown notes
* Sync automatically
* Read and edit offline

⸻

Phase 2

Native iOS editing experience.

⸻

Phase 3

Deep Apple ecosystem integration.

⸻

Phase 4

Advanced Notes features equivalent to the web application.

⸻

Architecture

Existing Neutrino Services

Reuse:

* Authentication
* Drive APIs
* Encryption APIs
* Key management
* Version history
* Sharing
* Search APIs

The Notes app should not maintain a separate backend.

⸻

iOS Components

SwiftUI Application

Responsible for

* Authentication
* UI
* Markdown editor
* Navigation

⸻

Encryption Layer

Responsible for

* Local encryption
* Local decryption
* Key access
* Secure Keychain integration

⸻

Local Cache

Responsible for

* Notes
* Metadata
* Sync queue
* Offline edits

⸻

Sync Engine

Responsible for

* Downloading changes
* Uploading edits
* Conflict handling
* Background synchronization

⸻

Phase 1 — Core Platform

Goal: Deliver a secure shell that connects to the Neutrino ecosystem.

✅ Epic 1 — Application Shell

Features

* ✅ SwiftUI app
* ✅ Navigation
* ✅ Settings
* ✅ Recent Notes
* ✅ Offline Notes
* ✅ Favorites

Milestone

Application launches with navigation and empty states.

⸻

✅ Epic 2 — Authentication

Reuse the browser-based login flow from Neutrino Drive.

Features

* ✅ Login
* ✅ Refresh tokens
* ✅ Logout
* ✅ Session persistence

Milestone

Users remain authenticated after app restart.

⸻

✅ Epic 3 — Key Import & Encryption

Reuse the identical workflow from the Drive app.

Features

* ✅ Import JSON key file
* ✅ Validate key pair
* ✅ Store in Keychain
* ⬜ Secure Enclave integration where available
* ✅ Delete temporary import file

Milestone

Device can encrypt and decrypt notes.

⸻

✅ Epic 4 — Drive Integration

The Notes app should browse only Markdown documents while using Drive as the storage backend.

Features

* ✅ Browse Notes folder
* ✅ Create folders
* ✅ Rename
* ✅ Move
* ✅ Delete
* ✅ Restore from Trash

Milestone

Users can organize notes exactly as they do in the web application.

⸻

Phase 2 — Markdown Editing

Goal: Build a first-class Markdown editor.

✅ Epic 5 — Editor

Features

* ✅ Live Markdown editing
* ✅ Autosave
* ✅ Undo/Redo
* ✅ Word count
* ✅ Character count
* ✅ Reading time
* ✅ Find
* ✅ Replace

Milestone

A reliable editor that supports large Markdown documents.

⸻

✅ Epic 6 — Markdown Rendering

Support

* ✅ Headers
* ✅ Lists
* ✅ Checklists
* ✅ Tables
* ✅ Images
* ✅ Code blocks
* ✅ Quotes
* ✅ Links
* ✅ Horizontal rules
* ✅ Footnotes
* ✅ Task lists

Milestone

Rendering matches the web version.

⸻

⬜ Epic 7 — Split View

Modes

* ⬜ Edit
* ⬜ Preview
* ⬜ Split View (iPad)

Milestone

Users can switch seamlessly between writing and previewing.

⸻

Phase 3 — Synchronization

Goal: Make editing feel seamless across devices.

⬜ Epic 8 — Sync Engine

Features

* ⬜ Background uploads
* ⬜ Background downloads
* ⬜ Delta synchronization
* ⬜ Retry queue
* ⬜ Conflict detection

Milestone

Edits made on the phone appear on the web version automatically.

⸻

✅ Epic 9 — Offline Editing

Features

* ✅ Download notes
* ✅ Edit offline
* ✅ Queue changes
* ✅ Sync when online

Milestone

Offline editing behaves identically to the web app.

⸻

✅ Epic 10 — Version History

Reuse existing Drive version APIs.

Features

* ✅ Previous versions
* ✅ Restore version
* ✅ Compare versions
* ✅ Save named version (Drive's autosave endpoint doesn't snapshot, so the other three
  need an explicit save to have anything to work with — same as the web app)

Milestone

Users can recover earlier revisions.

⸻

Phase 4 — Search & Organization

🟡 Epic 11 — Search

Reuse existing search APIs where appropriate while maintaining a local index for offline content.

Search

* ✅ Title — a search field on My Notes, Shared and Trash (issue #6) matching note and folder
  names, case- and diacritic-insensitively, over a device-side walk of the drive (the same one the
  `[[` picker uses), so a note in a folder nobody has opened this session is still found. Nothing is
  sent to the server that its listings don't already return
* ⬜ Markdown body — bodies are end-to-end encrypted; see `plans/feat-epic-11-search.md`
* ⬜ Tags
* ✅ Folder — folders match by name, and a search started inside a folder covers its subtree
* ✅ Aliases — a note's front-matter aliases (issue #22) match like its name, read from
  `GET /api/v1/links/aliases`
* ⬜ Favorites

Milestone

Fast, offline-capable search.

⸻

✅ Epic 12 — Organization

Features

* ✅ Favorites — Drive's `isStarred` on files and folders, so a star set here shows up in the
  web app and vice versa
* ✅ Pinning — **device-local only.** Drive has no `is_pinned` column and no endpoint that could
  carry one, and the web app has no pin concept, so there is nothing to sync with; pins live in
  `UserDefaults` and float items to the top of the current list. Favorites is the cross-device
  mechanism
* ✅ Recent Notes — the server's own `view=recent` listing, so an edit made in the web app shows
  up here
* ✅ Trash — delivered in Epic 4 (trash, restore, delete forever, empty trash)
* ✅ Tags — full CRUD plus per-note assignment against Drive's tag APIs, with tag counts, paged
  tag listings, and a searchable picker that writes one idempotent request per changed tag. Note
  that a tag's *name* is stored on the server in the clear, exactly like a file's name; note
  bodies stay encrypted. The web app has since shipped its own Drive tag UI, so tags now round-trip
  between the two. Tag chips on browser rows stay blocked on a bulk "tags for these files" endpoint
* ✅ Nested folders — delivered in Epic 4 (create, navigate, move)

Milestone

Organization matches the web application.

⸻

Phase 5 — Native iOS Experience

⬜ Epic 13 — Share Sheet

Users can create notes directly from:

* ⬜ Safari
* ⬜ Photos
* ⬜ Files
* ⬜ Other apps

⸻

⬜ Epic 14 — Widgets

Widgets

* ⬜ Recent notes
* ⬜ Favorites
* ⬜ Daily note
* ⬜ Quick capture

⸻

⬜ Epic 15 — Spotlight

Index

* ⬜ Titles
* ⬜ Recent notes
* ⬜ Favorites

⸻

⬜ Epic 16 — Siri Shortcuts

Examples

* ⬜ Create note
* ⬜ Search notes
* ⬜ Open today’s note
* ⬜ Append to note

⸻

Phase 6 — Advanced Notes Features

⬜ Epic 17 — Attachments

Support

* ⬜ Images
* ⬜ PDFs
* ⬜ Audio
* ⬜ Video
* ⬜ Documents

Attachments are stored in Neutrino Drive with the note referencing them.

⸻

⬜ Epic 18 — Drawing

PencilKit integration.

Features

* ⬜ Embedded sketches
* ⬜ Handwritten notes
* ⬜ Annotation

⸻

⬜ Epic 19 — Tables

Rich table editing

* ⬜ Insert rows
* ⬜ Delete rows
* ⬜ Formatting
* ⬜ Alignment

⸻

✅ Epic 20 — Internal Links

Wiki-style links — `[[Meeting Notes]]`, `[[Project Plan]]`, `[[Architecture]]` — against Drive's
generic link graph (`/api/v1/links/…`), which notes, docs and sheets all share.

* ✅ Rendering — a link resolves to a note or renders as broken, and either way it is tappable;
  `[[…]]` inside inline code or a fenced block stays literal
* ✅ Following — a resolved note opens on the current tab's stack; a backlink from a *doc* hands off
  to Neutrino Docs through the same Universal Link vocabulary the Drive hand-off uses
* ✅ Creating by linking — tapping an unresolved link offers to create that note, in the same folder.
  The web app leaves broken links inert; on a phone, sending someone off to find a New Note button
  is the wrong answer
* ✅ `[[` autocomplete over a device-side title index, rebuilt by walking the folder tree (the
  backend has no whole-drive listing since the listing redesign, and no title search at all)
* ✅ Backlinks — "Linked from" under a note in Preview, including links from other file types
* ✅ Offline — a queued edit's links are published when `SyncEngine` uploads it, never before
* ⚠️ **Note names carry `.md` here and don't on the web**, and the server matches titles exactly.
  Both spellings are sent and indexed, so links resolve across the two clients; without that, every
  link written on a phone would resolve to nothing, silently
* ⚠️ The link titles travel to the server **in the clear** — text out of an encrypted body. Narrow
  (a resolved title is a file name the server already holds) and deliberate; `FeatureFlags.noteLinks`
  is the switch. See `agent_docs/plans/feature-note-links-and-collaboration.md` §3.2

⸻

✅ Front Matter (issue #22, with the web's wcherry/neutrino#257)

* ✅ A `---` YAML block at the top of a note is kept out of the editor and the preview
* ✅ Properties panel: text, list, number, checkbox and date fields, Add Property, Edit as YAML
* ✅ Untouched front matter is written back byte for byte; an edit rewrites only its own property
* ✅ `title` names the note on screen; `tags` sync to Drive tags; `aliases` resolve `[[links]]` and
  match in search; `created`/`updated` are shown, never written by the app
* ⚠️ Tag and alias names are plaintext server-side, as note titles are — the trade-off agreed on #257

⸻

⬜ Epic 21 — Templates

Examples

* ⬜ Meeting Notes
* ⬜ Daily Journal
* ⬜ Project Plan
* ⬜ Brainstorm
* ⬜ To-do List

⸻

Phase 7 — Collaboration

Reuse existing Neutrino sharing infrastructure.

✅ Epic 22 — Sharing & Permissions

* ✅ Share notes — a permission grant *plus* the note's DEK re-wrapped on-device for the
  recipient's public key (`POST /drive/files/{id}/key/share`), which is what actually makes an
  encrypted note readable. Someone who hasn't imported keys yet can't be given a readable note at
  all; the share sheet says so rather than sharing something undecryptable, and **Send Key** fixes
  it once they have
* ✅ Shared folders — the folder grant *and* the same treatment for every note inside it, because
  Drive's folder listings are owner-scoped: a recipient cannot enumerate someone else's folder, so
  without per-note sharing they would see a folder they can't open. Notes added later need the
  sheet's "Re-share folder contents" — a DEK can only be re-sealed on a device that can unseal it
* ✅ Permissions — viewer / commenter / editor, granted, changed and revoked from the share sheet
  (owner-only, as the server enforces). Notes shared *with* this account appear in the Notes tab's
  new **Shared** section; they open read-only unless `GET /files/{id}/info` reports an editable
  role, and the owner-scoped actions (Favorites, rename, version history) are disabled on them
* ⬜ Public share links — **deliberately not shipped.** Drive's link endpoints serve the stored
  bytes, which for a note is ciphertext; a link recipient has no key ref and no way to obtain one,
  so a "copy link" button would reliably deliver an unreadable file. The web app has the same hole.
  Person sharing re-wraps the key and works

Milestone

Notes and folders can be shared with other Neutrino accounts, with roles, and stay end-to-end
encrypted while shared.

⸻

⬜ Epic 23

* ⬜ Comments
* ⬜ Mentions
* ⬜ Activity history

The endpoints exist and work (`/files/{id}/comments`, `/files/{id}/activity`, `/notifications`), but
two things need deciding before this can be planned, and neither is an implementation question:
comment bodies are stored **plaintext** server-side — a comment on an E2EE note is note content —
and `anchor_json` addresses the web's block model, which this app doesn't have. See
`agent_docs/plans/feature-note-links-and-collaboration.md` §5.

⸻

⬜ Epic 24

Real-time collaboration

* ⬜ Live cursors
* ⬜ Live editing
* ⬜ Conflict resolution
* ✅ **Live updates** — an open note follows edits made elsewhere, over Drive's file-events relay
  (`GET /api/v1/files/{id}/ws`). The relay carries a *signal* and never content, so the note is
  re-read and decrypted on the device; that is the only shape live updates can take while the server
  holds no key. Mid-edit the change is offered, never applied: replacing what somebody is typing is
  the one thing an editor must not do. Not collaboration — no cursors, no merge, no CRDT (Docs has
  one, `src/docs/collab/`, and it is deliberately a different mechanism). What is closed is "an edit
  made in the web app shows up here without a manual refresh"

⸻

Phase 8 — Polish

* ✅ Face ID / Touch ID lock — opt-in app lock in Settings (`AppLockService`, `LockScreenView`),
  with a configurable auto-lock grace period and an app-switcher privacy shield. Evaluates
  `deviceOwnerAuthentication`, so the device passcode is always a fallback and a failed sensor
  never strands a user; turning the lock off requires the same check as turning it on. This
  protects the *screen*, not the notes — the notes are already end-to-end encrypted
* ⬜ Handoff
* ⬜ Universal Clipboard
* ⬜ Multi-window (iPad)
* ⬜ Drag & Drop
* ⬜ Stage Manager
* ⬜ Accessibility
* ⬜ Localization
* ⬜ Performance optimization

⸻

MVP Success Criteria

I would define the MVP as complete when a user can:

* ✅ Log in using the existing Neutrino authentication flow
* ✅ Import and securely store E2EE keys using the same process as Neutrino Drive
* ✅ Browse their Notes folder in Neutrino Drive
* ✅ Create, edit, rename, move, and delete Markdown notes
* ✅ Autosave changes locally and sync them back to Drive
* ✅ Encrypt all note content before upload and decrypt it locally after download
* ✅ Access and edit notes offline with automatic synchronization when connectivity returns
* ✅ Render Markdown consistently with the web application
* ✅ Search notes by title and content
* ✅ Access version history through the existing Drive APIs

This roadmap deliberately mirrors the Neutrino Drive iOS MVP by making the Neutrino platform (authentication, Drive, encryption, key management, and synchronization) the foundation, while keeping the Notes app focused on delivering a best-in-class Markdown editing experience that remains fully compatible with the web version. mvp.md
