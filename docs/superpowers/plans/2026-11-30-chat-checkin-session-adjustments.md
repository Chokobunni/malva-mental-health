# Chat, Check-in, and Session Completion Adjustments Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Align the professional/patient chat cards and text bubbles with the supplied references, move check-in history access into the active-tab header, restore saved session notes on reopen, and make the completed-session prompt keyboard-safe.

**Architecture:** Keep the existing Flutter component boundaries. Change notification-card decoration and text-bubble constraints in the chat components, keep tab-specific history routing in the combined check-in screen, fetch the current session before opening the professional note editor, and make the completed-session dialog own a scrollable body plus fixed actions that respond to `viewInsets`.

**Tech Stack:** Flutter/Dart, Riverpod, `flutter_test`, existing Malva API client and `BackendCareSession` model.

**Spec:** `docs/superpowers/specs/2026-11-30-chat-checkin-session-adjustments-design.md`

## Global Constraints

- Do not change database schema, API routes, DTOs, or migrations.
- Apply the card-border change only to `session_summary` and `clinical_profile` notification cards.
- Apply sizing rules only to text-message bubbles. Keep WHO-5 and structured cards on their existing layout path.
- Patient text bubbles align right. Professional text bubbles align left.
- Use a 124 dp patient minimum and 240 dp professional minimum, capped by 85% of the padded chat area when that cap is smaller.
- Keep the recommendation toggle as the condition for showing `Kirim`.
- Keep schedule options at least 44 dp high and preserve selection and typed text across keyboard insets.
- Use WIB helpers already present in the repository for displayed times.

---

### Task 1: Clinical notification cards and content-sized text bubbles

**Files:**
- Modify: `lib/src/screens/chat/clinical_chat_card.dart` in `_ClinicalNotificationCard` and `_PublishedNoteCard`.
- Modify: `lib/src/screens/chat_screen.dart` in `_ChatBubble` and the text-message branch of the message list.
- Create: `test/chat_text_bubble_sizing_test.dart`.
- Modify: `test/clinical_chat_card_test.dart` with border and accent assertions.

**Interfaces:**
- Consumes the existing `ChatMessage.kind`, `ChatMessage.metadata`, `message.isMine`, and role fields passed by `ChatScreen`.
- Produces the same `ClinicalChatCard` and `_ChatBubble` entry points. No model or API changes.

- [ ] **Step 1: Add a failing card-decoration test**

Add a widget test that pumps `ClinicalChatCard` for both `clinical_profile` and `session_summary`, finds the outer decorated render object, and asserts its `BoxDecoration.border` is null or transparent while the card still contains the expected title, action, divider, and a left accent decoration. Keep the existing screenshot-style tests unchanged.

- [ ] **Step 2: Run the focused card test and verify it fails**

Run `flutter test test/clinical_chat_card_test.dart --plain-name "notification keeps the left accent without an outer border"`.

Expected result is a failure against the current `Border.all(...)` decoration.

- [ ] **Step 3: Remove only the outer card border**

In the two notification-card builders, keep the current gradient, white content surface, `BorderRadius.circular(20)`, padding, divider, button, and clock. Remove the full outer `Border.all(...)` and retain the gradient strip created by `padding: EdgeInsets.only(left: 4)`. Do not touch other `ChatSharedRecordCard` borders.

- [ ] **Step 4: Add failing sizing tests for short and long text**

Create a `ChatScreen` widget test with a mocked `/v1/messages` response containing a patient `Test.`, a professional `Test.`, `Halo Emi`, and one long text message. Pump at 390 dp and 260 dp widths. Assert the short patient bubble width is at least 124 dp, the short professional bubble width is at least 240 dp on the standard width, every text bubble stays at or below `availableWidth * .85`, and the long message wraps without an exception. Use `tester.getRect` on the text finder’s ancestor container.

- [ ] **Step 5: Run the sizing test and verify it fails**

Run `flutter test test/chat_text_bubble_sizing_test.dart`.

Expected result is a failure because the current bubble uses a single 88% maximum with no role-specific minimum.

- [ ] **Step 6: Implement role-specific intrinsic sizing**

Update `_ChatBubble` so the text-only path uses an intrinsic/content-sized child inside a `ConstrainedBox` whose maximum is `MediaQuery.sizeOf(context).width * .85` after the surrounding list padding and whose minimum is `124` for a patient outgoing message and `240` for a professional incoming message. Clamp the minimum to the maximum on narrow screens. Keep the existing `Align` direction, colors, gradient, radii, timestamp/checkmark, avatar, role label, and all non-text card paths. Use `Flexible`/`Wrap` in the identity row so the professional name can wrap instead of overflowing.

- [ ] **Step 7: Run card and sizing tests**

Run `flutter test test/clinical_chat_card_test.dart test/chat_text_bubble_sizing_test.dart`. Expected result is PASS with no overflow exceptions.

- [ ] **Step 8: Commit the chat changes**

```bash
git add lib/src/screens/chat/clinical_chat_card.dart lib/src/screens/chat_screen.dart test/clinical_chat_card_test.dart test/chat_text_bubble_sizing_test.dart
git commit -m "fix(chat): align clinical cards and text bubble sizing"
```

### Task 2: Active-tab check-in history navigation

**Files:**
- Modify: `lib/src/screens/mood_medication_checkin_screen.dart`.
- Modify: `lib/src/screens/medication_screen.dart` in `_MedicationConsistencyCard` and its embedded rendering.
- Modify: `lib/src/screens/history_log_screen.dart` to rename the app-bar title to `Riwayat Mood`.
- Create: `test/checkin_history_header_test.dart`.

**Interfaces:**
- Consumes existing `AuthSession`, `MalvaApiClient`, `MedicationHistoryScreen`, and `HistoryLogScreen` routes.
- Produces the same combined check-in screen and preserves `_tab` after a pushed history route returns.

- [ ] **Step 1: Add failing route and label tests**

Pump `MoodMedicationCheckinScreen` with a patient session and a mock API. Assert the initial header action exposes tooltip and semantic label `Riwayat Mood`, tapping it opens `HistoryLogScreen` with title `Riwayat Mood`, then returning and switching to `Obat` changes the same header action to `Riwayat Obat` and opens `MedicationHistoryScreen`. Assert the lower `Lihat riwayat obat` action is absent while `MedicationScreen` is embedded.

- [ ] **Step 2: Run the check-in test and verify it fails**

Run `flutter test test/checkin_history_header_test.dart`.

Expected result is a failure because the current header has no history action and the lower medication consistency action remains present in embedded mode.

- [ ] **Step 3: Move the action into the header**

Replace the static `GradientHeader` in `MoodMedicationCheckinScreen` with its existing `trailing` action. Build the tooltip, `Semantics(label: ...)`, and route from `_tab`. Await `Navigator.push` so the state remains the same after returning. Pass `showHistoryAction: false` or the equivalent existing `embedded` condition to the medication screen so only the header exposes history on the combined page.

- [ ] **Step 4: Remove the embedded lower action and rename history**

Keep `_MedicationConsistencyCard`’s lower history row for standalone `MedicationScreen`, but omit it when `checkinLayout` is true. Change `HistoryLogScreen`’s app-bar title to `Riwayat Mood` and keep its existing data and refresh behavior.

- [ ] **Step 5: Run focused check-in tests**

Run `flutter test test/checkin_history_header_test.dart test/medication_checklist_ui_test.dart test/medication_history_screen_test.dart`. Expected result is PASS.

- [ ] **Step 6: Commit the check-in changes**

```bash
git add lib/src/screens/mood_medication_checkin_screen.dart lib/src/screens/medication_screen.dart lib/src/screens/history_log_screen.dart test/checkin_history_header_test.dart
git commit -m "fix(checkin): route active tab history from header"
```

### Task 3: Reload the current session before opening saved notes

**Files:**
- Modify: `lib/src/widgets/care_session_card.dart` in `_CareSessionCardState._notes`.
- Modify: `lib/src/screens/professional_session_notes_screen.dart` only if the focused test shows controller hydration is incomplete.
- Modify: `test/care_session_detail_states_test.dart` or create `test/session_note_reopen_test.dart`.

**Interfaces:**
- Consumes existing `MalvaApiClient.listCareSessions`, `BackendCareSession.id`, and the current professional session token.
- Produces the existing `ProfessionalSessionNotesScreen` navigation result with an updated `BackendCareSession`.

- [ ] **Step 1: Add a failing reopen test**

Mock `listCareSessions` so the first session object has an empty `summary_for_patient` and a later fetch for the same ID returns `summary_for_patient: 'Catatan tersimpan'`. Open the completed-session prompt, invoke `Isi Catatan Sesi`, and assert the note editor shows `Catatan tersimpan` in the matching section instead of an empty field.

- [ ] **Step 2: Run the reopen test and verify it fails**

Run `flutter test test/session_note_reopen_test.dart`.

Expected result is a failure because `_notes` currently navigates with the stale `_session` object.

- [ ] **Step 3: Fetch the same session before navigation**

In `_notes`, call the existing API with `sessionId: _session.id` using `_token` and `_api`, select the response whose ID equals `_session.id`, and use it as the `session` argument to `ProfessionalSessionNotesScreen`. Fall back to `_session` only when the fetch cannot return a matching record. Preserve ownership checks and refresh the card with the updated session after the editor returns.

- [ ] **Step 4: Verify controller hydration and saved return value**

Confirm `ProfessionalSessionNotesScreen.initState` parses `summaryForPatient` into `_fields` and `_save` returns the updated `BackendCareSession`. Add a small assertion to the reopen test that the returned session retains the saved summary after a save.

- [ ] **Step 5: Run focused note tests**

Run `flutter test test/session_note_reopen_test.dart test/professional_session_notes_flow_test.dart test/care_session_detail_states_test.dart`. Expected result is PASS.

- [ ] **Step 6: Commit the note-flow change**

```bash
git add lib/src/widgets/care_session_card.dart lib/src/screens/professional_session_notes_screen.dart test/session_note_reopen_test.dart test/care_session_detail_states_test.dart
git commit -m "fix(care): reload saved session notes before editing"
```

### Task 4: Keyboard-safe completed-session prompt

**Files:**
- Modify: `lib/src/widgets/care_session_card.dart` in `_CompletedSessionPromptState`.
- Modify: `test/care_session_detail_states_test.dart` or create `test/completed_session_prompt_keyboard_test.dart`.

**Interfaces:**
- Consumes the existing `_focus`, `_days`, `_recommend`, `_sent`, `_sending`, `sessionFollowUpIntervals`, and `BackendCareSession` state.
- Produces the same `showCompletedSessionPrompt` result and recommendation message behavior.

- [ ] **Step 1: Add failing keyboard and spacing tests**

Pump the prompt at 390x844 and 320x600. Turn on `Rekomendasikan sesi lanjutan`, assert `Kirim` and `Isi Catatan Sesi` have exactly 12 dp between their button rectangles, focus `Fokus & Tujuan Pendampingan`, set a long value, and change the selected schedule. Simulate a keyboard with `tester.binding.window.viewInsetsTestValue` or the current Flutter test view API and assert the text field’s bottom remains above the inset while the chosen schedule and text persist after the inset is cleared.

- [ ] **Step 2: Run the keyboard test and verify it fails**

Run `flutter test test/completed_session_prompt_keyboard_test.dart`.

Expected result is a failure against the current `AlertDialog(scrollable: true)` layout and 8 dp action spacing.

- [ ] **Step 3: Add a focus node and scroll controller**

Create and dispose a `FocusNode` and `ScrollController` in `_CompletedSessionPromptState`. Attach the focus node to the `TextField`. On focus, schedule `Scrollable.ensureVisible` for the field using the current keyboard inset and a small bottom alignment target.

- [ ] **Step 4: Replace fixed dialog content with inset-aware scrollable body**

Use `MediaQuery.viewInsetsOf(context).bottom` to compute the available height. Keep the dialog title and actions outside a `Flexible` `SingleChildScrollView`, wrap the form content in that scroll view, and preserve `_days`, `_focus`, `_recommend`, `_sent`, and `_sending` in state. Keep schedule buttons with `minimumSize: const Size(0, 44)` and the existing labels and selected colors.

- [ ] **Step 5: Set the action gap to 12 dp**

When `_recommend` is true, insert `const SizedBox(height: 12)` between the `Kirim` button and `Isi Catatan Sesi`. Keep the existing `Kirim` visibility rule and loading/sent states.

- [ ] **Step 6: Run focused prompt tests**

Run `flutter test test/completed_session_prompt_keyboard_test.dart test/care_session_detail_states_test.dart test/care_session_card_test.dart`. Expected result is PASS without overflow or lost-input exceptions.

- [ ] **Step 7: Commit the prompt change**

```bash
git add lib/src/widgets/care_session_card.dart test/completed_session_prompt_keyboard_test.dart test/care_session_detail_states_test.dart
git commit -m "fix(care): keep completed session prompt usable above keyboard"
```

### Task 5: Full verification and reference captures

**Files:**
- Modify: no production files unless verification exposes a regression.
- Create: screenshots under `_qa_2026_11_30_chat_checkin_session`.

- [ ] **Step 1: Run formatting and static analysis**

Run `dart format --output=none --set-exit-if-changed lib test` and `flutter analyze`. Expected result is exit code 0 with no analyzer errors.

- [ ] **Step 2: Run the full Flutter test suite**

Run `flutter test`. Expected result is exit code 0 with all tests passing.

- [ ] **Step 3: Exercise standard and narrow chat layouts**

Run the app on a standard emulator and a narrow emulator. Capture one screen containing short patient and professional messages, the WHO-5 card, and a long message. Use `Test.`, `Helo`, `Halo Emi`, and one long message. Record the final minimum widths measured from the rendered bubbles.

- [ ] **Step 4: Exercise check-in history routing**

Capture the Check-in Mood & Obat page with Mood active and with Obat active. Verify the header tooltip/semantic label and route title change, and verify the lower medication-history action is absent in the combined page.

- [ ] **Step 5: Exercise saved notes and keyboard prompt**

On a professional account, save a session note, reopen it from the Sesi Selesai prompt, and capture the prefilled note. Repeat with the keyboard closed and open, focus the purpose field, change schedule, type text, dismiss the keyboard, and capture the preserved values.

- [ ] **Step 6: Review the requirement checklist**

Compare the implementation and captures against every item in the design doc, note any unverified physical-device or pixel-perfect limitation, and report the exact files, tests, final minimum widths, and screenshot paths.

