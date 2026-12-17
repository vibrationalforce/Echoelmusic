# MIDI clip length: release acceptance

Shortening the right edge in Arrange or choosing a shorter Length in the clip editor changes
playback, not the source performance. The source remains in the song file. The editor offers
Restore Hidden MIDI, including lengths that are not whole bars. Extending near a following clip
still respects the next clip. Dragging the repeat handle remains a separate action.

On an iPhone, use a throwaway four-bar clip: put a short late note and two same-tick controller
changes in bar four; hold a note across the proposed bar-two boundary. Link the clip from Session
as well as Arrange. Drag Arrange's lower right edge to two bars; the other linked use must be
unchanged. Play the shortened slice; its crossing note and sustain must release at the edge,
with no late note or controller. Save, leave the app, reopen, extend back to four bars and confirm
the original playback returns. Repeat in the note editor using Length and Restore Hidden MIDI.
Do it both with touch and with VoiceOver's Shorten/Lengthen End actions; the saved tail must be
discoverable in the Length control. Undo once must restore the pre-edit state.

Confirm a shortened Project, MIDI export, and WAV disagree only by intent: the project preserves
its source, exports reflect what plays. Current older readers must reject format 8; a document
without a hidden MIDI suffix keeps its previous minimum version. After an output switch, check
Bio Pan ends, reports the reason, and keeps only the pre-change automation when sufficient.

This update does not implement a non-destructive left trim. With hidden MIDI, an action that
would rebase/delete that source (left trim, split, consolidate or repeat) first requires exposing
it. The right edge remains adjustable. A pre-existing cropped and reopened file does not
contain the deleted data; this update cannot reconstruct it.
