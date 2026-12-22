---
target: Utter hub and flow bar
total_score: 24
p0_count: 0
p1_count: 3
timestamp: 2026-12-22T16-48-55Z
slug: sources-utterapp
---
# Critique: Utter hub and flow bar (Sources/UtterApp)

## Design health: 24/40 (before fixes)
| # | Heuristic | Score | Key issue |
|---|---|---|---|
| 1 | Visibility of system status | 3 | Error dot identical to the recording dot |
| 2 | Match with the real world | 3 | Formal and Casual samples barely differ |
| 3 | User control and freedom | 2 | Deletes are instant with no undo; Undo after cancel is mouse-only |
| 4 | Consistency and standards | 2 | Disabled buttons look live; title-case "Command Mode" |
| 5 | Error prevention | 2 | Option+digit shortcuts captured system-wide by default |
| 6 | Recognition rather than recall | 2 | Esc, Space and Ctrl+Cmd+V never shown in the bar |
| 7 | Flexibility and efficiency | 2 | No Cmd+1..6, Cmd+F or Edit menu |
| 8 | Aesthetic and minimalist design | 3 | AI page listed 12 providers, 9 not found |
| 9 | Error recovery | 3 | Timeout notice has no action |
| 10 | Help and documentation | 2 | No shortcut reference or Accessibility troubleshooting |

## Priority issues
- [P1] Disabled buttons looked enabled (InkButtonStyle). Fixed: fades when disabled; "In use" is now a label.
- [P1] No main menu, so Cmd+V/C/A did nothing in text fields. Fixed: App, Edit and Window menus; Cmd+1..6 for pages; Cmd+F for search.
- [P1] Placeholders drawn in full ink; field borders 1.3:1. Fixed: soft-ink placeholders, stronger field stroke.
- [P2] AI page overloaded. Fixed: ready providers first, the rest behind "More ways to clean up"; Antigravity no longer borrows Gemini's mark.
- [P2] Text contrast below AA (faint ink 2.5-3.7:1, caution 3.8:1). Fixed: faint ink reserved for icons; caution and ready darkened in light mode.
- [P2] Welcome had two equal primary buttons. Fixed: only the next step is prominent; "Finish later" vs "Start dictating".
- [P3] Settings polish: system font group titles, one pop-up width, sentence case. Fixed.

## Still open
- Deleting history, words or snippets has no undo.
- Option+digit rewrite shortcuts are on by default and intercept typing of special characters on some layouts.
- The bar shows no key hints for Esc or Space.
