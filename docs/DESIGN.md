# Voice Mill design

Let the writer stay in the destination app. During setup explain the model download and what each platform permission enables. Keep optional model choices in Advanced.

- **iPhone** — Keep dictation on the keyboard. Hold the microphone and release to insert, or tap to start and tap to finish. The collapsed row contains the globe when needed, emoji, Talk, Backspace, Return and the keyboard toggle on the far right. Return follows the active field’s action. When the collapsed keyboard opens with Full Access in a nonsecure field, prepare the selected offline recognizer in the background. Wait for a microphone press to request audio. Emoji search uses the letter keys temporarily and keeps the query out of the destination field. Remember the last layout across fields and show the full keyboard for typing practice.
- **Mac** — Use a configurable shortcut for both short and hands-free dictation. Hold to speak briefly or double-tap for longer passages. Show recording state, elapsed time and live text without taking focus. Keep Escape available to cancel by default.

Offer Smart Clean in iPhone Dictation settings, off by default, and in the existing Mac style picker. Keep drafts unchanged. [Shared formatting](../Shared/SmartClean.swift) runs on the assembled transcript before cursor handling. Keep explicit line breaks, use numbering for ordered steps and bullets for unordered items, and put a closing thought outside the list. Reject optional Mac model edits that change wording beyond a recognized correction.

Keep personal vocabulary and calibration under the writer’s control. Let people review practice text before sharing it.

## Dictation feedback

On iPhone, turn on **Advanced → Track corrections locally** and open **Dictation feedback** to review or clear counts. On Mac, use **Settings → Privacy & Permissions → Measure dictation edits**. Keep each device independent.

Show word edits per 100 original words alongside coverage. A verified dictation belongs to one group. Word changes take precedence, then capitalization alone, punctuation alone, other formatting or unchanged. Keep historical combined formatting counts in the other group. See the [measurement limits](../Tests/VocabularyLab/README.md#daily-use).

## Meetings

Open Meetings to a searchable library grouped by date. Show a preview beside the list where space allows. Keep recording separate from dictation. Explain which sources are active before recording. Show elapsed time and live levels, with pause and stop controls. Start review with one voice sample and a speaker list. Keep initials and colors consistent in the transcript. Name the speaker once, then advance or read the full conversation in time order. The Mac sidebar and iPhone tabs keep Settings in reach without losing the active review. Play a turn from its timestamp. A small pencil changes the speaker for one line. Keep the transcript readable after review and put Copy beside Share in both the result and library.
