---
project: message-paging-refactor
status: active
priority: high
created: 2026-08-28
tags: [performance, swift, sqlite, macos]
description: Replace eager full-conversation loading with paged SQLite queries and streaming export.
next: Review the phase 1 SPEC before implementation.
---

# Project: Message Paging Refactor

## Goal

Make large Message Extract conversations responsive by loading recent messages first, fetching older messages on demand, and keeping search, selection, and export independent from the rendered page.

## Status

- [x] Planning artifact created
- [ ] In Progress
- [ ] Testing
- [ ] Completed

## Current Progress

- Read the repository instructions and current message loading, view, search, selection, and export paths.
- Wrote and revised the phase 1 implementation SPEC with bidirectional paging, bounded windows, and explicit SQLite ownership.

## Next Steps

- [ ] Review `phase-1-paged-message-data-layer.spec.md`.
- [ ] Implement it in a fresh context.
