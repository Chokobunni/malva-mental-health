# Chat, Check-in, and Session Completion Adjustments

## Intent

Align the professional and patient chat UI with the supplied references, move check-in history access into the header, restore saved session-note text when the professional reopens it, and make the completed-session prompt usable with the keyboard open.

The three attached images are visual references. The written request defines behavior and scope.

## Goals

- Keep the existing clinical notification card dimensions, rounded corners, padding, content, buttons, and internal dividers while removing the outer top, right, and bottom borders. Preserve the original left accent for the purple session-note card and blue/teal clinical-profile card.
- Make only text-message bubbles content-sized with minimum widths of 124 dp for patient messages and 240 dp for professional messages, a maximum width of 85% of the padded chat area, and wrapping that remains readable on narrow screens.
- Leave WHO-5 and other structured cards on their existing layout path.
- Put one history icon in the Check-in Mood & Obat header. Its destination, tooltip, and semantics follow the active tab, and returning from history restores the previously active tab. Remove the medication-history action below the consistency card.
- Reopen the professional session-note editor with the last saved note for the same session.
- Make the Sesi Selesai prompt resize to the space above the keyboard, scroll its content, preserve form state, keep schedule options easy to tap, scroll the focused text field into view, and keep a 12 dp gap between Kirim and Isi Catatan Sesi whenever both are shown.

## Non-goals

- No database schema, API route, DTO, or migration changes.
- No redesign of WHO-5, structured record cards, or unrelated chat message kinds.
- No changes to the existing recommendation-toggle visibility rule for Kirim.

## Design

### Chat notification cards

`lib/src/screens/chat/clinical_chat_card.dart` remains the owner of the two notification cards. The outer decoration will use the existing gradient as the left accent and a transparent/absent outer border, with the white content surface, dimensions, radius, padding, buttons, and divider kept intact. The card will continue to select purple for `session_summary` and blue/teal for `clinical_profile`.

### Text bubbles

`lib/src/screens/chat_screen.dart` will separate text bubbles from file, voice, and structured card rendering. Text bubbles will use an intrinsic/content width constrained between the role-specific minimum and the 85% maximum. Their internal rows will use flexible text and wrapping so professional identity content can break onto a second line on narrow widths. Alignment remains right for the current user and left for the other participant.

### Check-in history

`lib/src/screens/mood_medication_checkin_screen.dart` will own the active tab and header action. The header action will push `HistoryLogScreen` for Mood and `MedicationHistoryScreen` for Obat, with tab-specific tooltip and semantic label. The page will refresh its tab state after the pushed route returns. The existing medication history button in `medication_screen.dart` will be suppressed only when embedded in the combined check-in page. The mood history title will read `Riwayat Mood`.

### Session-note editor

`lib/src/screens/professional_session_notes_screen.dart` will initialize or refresh its text controller from the `BackendCareSession` value for the same session, preserving the stored note when opened from the completed-session prompt. The existing save path remains authoritative and will return the updated session to callers.

### Completed-session prompt

`lib/src/widgets/care_session_card.dart` will replace the fixed scrollable dialog content with a layout that reads the available height from `MediaQuery.viewInsets.bottom`, keeps the header and actions visible, and places the form body in a scrollable region. The focus field will use a `FocusNode` and post-focus scroll adjustment. Schedule choices keep at least a 44 dp tap target and their current visual height. The recommendation toggle remains the source of whether Kirim appears. When both actions appear, a fixed `SizedBox(height: 12)` separates them. Controllers and selected schedule stay in the state object across keyboard insets.

## Verification

- Add or update widget tests for card decoration intent, role-specific text-bubble minimum and maximum constraints, active-tab history routing and labels, saved-note hydration, and the 12 dp action gap.
- Run focused Flutter tests, the full Flutter test suite, and `flutter analyze`.
- Run the app on a standard emulator size and a narrow size. Exercise `Test.`, `Helo`, `Halo Emi`, and one long message from both roles, then capture screenshots.
- Exercise the completed-session prompt with the keyboard closed and open, focus the text field, change the schedule, type text, dismiss the keyboard, and confirm values remain visible and the field stays above the keyboard.

## Approaches considered

1. Surgical edits on the latest clinical-chat branch. Chosen because the requested cards and flows already exist there and the change can stay inside the named Flutter components.
2. Rebuild the prior clinical-chat and check-in history features on the current older branch. Rejected because it expands the diff into already released behavior.
3. Introduce a broad new responsive layout abstraction. Rejected because it would alter unrelated cards and increase regression surface.

## Impact

- Radius is limited to the chat card, text-bubble, combined check-in, session-note editor, and completed-session prompt components.
- Runtime contracts remain compatible because all changes use existing models and navigation routes.
- Effort is medium. The visual changes are small, while keyboard and saved-note behavior require focused widget coverage and emulator verification.
