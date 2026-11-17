# ADR-010: A split view of our own

- Status: Proposed; the owner reviews it with slice 5 (owner adjustment 3 of the M3.5 plan asked for this comparison)
- Date: 2026-11-17
- Spike: `docs/spikes/M3.5-split-view.md`, code in `spikes/split_spike/`

## Context

Slice 5 of M3.5 adds horizontal and vertical splits with resizable dividers, nested, keyboard-accessible, and restored after a restart. The owner asked to prototype `multi_split_view` against a custom widget before choosing.

## Decision

Use a split widget written for Plumo, not `multi_split_view`.

- A split has two children, an axis, and a ratio (the first child's share). More panes are nested splits; the workspace's layout tree stores exactly this.
- The divider is a focusable control: drag it, or focus it and use the arrow keys. It is a slider for accessibility, shows a resize cursor on desktop, and draws a focus ring from the tokens.
- Each side keeps a minimum size in logical pixels.

## Reasons

- `multi_split_view` 3.6.2 has no keyboard or semantics support for its dividers; M3.5 requires keyboard-accessible resizing.
- With flexible sizes its minimums are not in pixels.
- It imports `package:flutter/material.dart`, which Flutter 3.50 deprecates.
- Our widget is about 120 lines and needs no dependency.

## Consequences

- We maintain the widget, its gestures, and its accessibility.
- Splits of three or more panes are nested two-way splits; equal thirds need two ratios. That is acceptable for a notes workspace.
- Drag-to-split and tab groups build on this widget and the layout tree; they are optional in M3.5.
