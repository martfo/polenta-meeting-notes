# Changes

Newest first. "Runtime" is the backend version the app sets up; a new runtime means the app shows
the setup screen once after updating, and you click **Set up the backend** then **Continue**.

## 2026-12-16: the call side is kept when the system audio capture goes silent

The capture of the call audio could go silent for a whole meeting: it heard other sounds on the
Mac, but not the call app, so only your own voice was recorded. Now the app checks this once a
second while it records. If the call audio has been exact silence for 30 seconds while another
app plays sound, the app restarts the call audio capture. It tries again after 1, 2 and then
every 4 minutes until the call audio comes back. After one minute of silence, the recording bar
shows "The call audio isn't being recorded. Reconnecting…". The capture now keeps its start-up
details in the Mac's log, to help find the cause if it happens again. No new runtime.

## 2026-12-03: one vault on two Macs (runtime 48)

You can now run the app on two Macs that share one vault through a sync tool such as Syncthing.
Each Mac keeps its own library index, its own search index and its own audio. Each Mac looks for
the meetings that the other Mac added, changed or deleted: when it starts, every 2 minutes while
it is idle, and when you click **Rescan the vault** in Settings. A meeting from the other Mac has
no audio on this Mac, which is normal. Its summary is written on the Mac that recorded it. You
can edit a meeting on either Mac. A meeting you delete on one Mac is deleted on both. New meeting
folder names carry a short name for the Mac, so the two Macs never pick the same name. The
start-up clean-up never removes a meeting from the other Mac or a folder with text in it. The sync
tool's own files (conflict copies, temporary files) are ignored. The update shows the setup
screen once.

## 2026-12-02: the stop pop-up shows when the call ends, also with sound in the room

The pop-up that asks whether to stop a recording showed only after 5 minutes of silence. After
a call, people often talk, type or play music, so that silence never came and the recording ran
on. Now the pop-up shows when one of these is true: a call app (Teams, Zoom, a browser and so
on) stopped using the microphone 5 minutes ago; the calendar meeting ended 5 minutes ago and no
call is active; or the recording heard 5 minutes of silence. The pop-up says which reason
applies. After **Keep recording**, it asks again after 30 minutes if the meeting still looks
over. No new runtime.

## 2026-11-30: summaries no longer hang on a slow model; choose the model in Settings (runtime 47)

A summary from a slow model on a long meeting could take more than 10 minutes. The app then
stopped waiting, kept the summary as "pending", and tried again 10 minutes later, for ever.
Now the reply from LM Studio comes in a stream, so a model that is still writing is never cut
off. If a model sends nothing for 10 minutes, the summary fails with a reason, and you can
click Retry. Settings has a new **Summary model** section: choose the LM Studio model for
summaries and questions, or leave it on **Automatic** to use the first loaded model.

## 2026-11-30: a reminder to stop a recording after the meeting ends

If a recording hears only silence for 5 minutes, on both the microphone and the call audio,
a pop-up asks whether the meeting has ended. It is the same pop-up as "Record this meeting?",
in the top-right corner over any app. Click **Stop recording**, or click **Keep recording** to
be asked again only after there is sound and then another 5 minutes of silence. If someone
speaks while the pop-up shows, it goes away by itself.

A calendar meeting past its scheduled end used to stop on its own after 5 minutes of silence
on the call audio, with no question. Now the pop-up comes first, and the recording stops on
its own only if the pop-up has no answer for 10 more minutes. It never stops on its own after
**Keep recording**. Silence now means silence on the microphone too, so an in-person meeting
that runs over is no longer cut off. Recordings still stop at the maximum length.

Turn the reminder off in **Settings**, under **Meeting detection**. No setup screen after this
update.

## 2026-11-30: LM Studio with an API token, and with several models loaded (runtime 46)

LM Studio can be set to require authentication (Developer, Server Settings, Require
Authentication). Before this update the app could not reach it and reported it as "not
reachable". Now you can paste LM Studio's API token in **Settings**, under **LM Studio**. The
token is kept in the macOS Keychain, never in the vault, and goes with every request to LM
Studio. If the token is missing or wrong, a banner says so, and summaries wait. When the token
works, the waiting summaries are written with no further action. You can replace or remove the
token in the same place.

When LM Studio has more than one model loaded, it refuses a request that does not name a
model, and summaries and chat failed with a general error. The app now names a loaded chat
model in each request. To choose the model yourself, set `lmstudio_model` in the vault's
`config.json`, for example `"publisher/model-name"`. If LM Studio refuses a request for any
other reason, the chat now shows LM Studio's own reason.

After updating, the setup screen appears once: click **Set up the backend**, then **Continue**.

## 2026-11-25: pasted images show at once

A pasted image sometimes left an empty gap in the notes and appeared only after the next
change, so it looked as if the paste had failed. It now shows as soon as it is pasted. No
setup screen after this update.

## 2026-11-24: resize images in the notes (runtime 44)

Hover over an image in the notes to see a handle at its bottom-right corner. Drag the handle
to make the image smaller or larger (up to the width of the pane); the text below moves with
it. Double-click the handle to put the image back to its own size. Undo works for both. The
width is kept in the image's link the way Obsidian writes it, `![pasted image|320](...)`, so
the notes open at the same size in Obsidian. Resizing an image doesn't count as changing the
notes, so it never sets off a new summary.

After updating, the setup screen appears once: click **Set up the backend**, then **Continue**.

## 2026-11-24: screenshots show inline in the notes (runtime 43)

A pasted screenshot or image now appears in the notes where you paste it, at the width of the
pane (tall ones are shown shorter), instead of as a strip of thumbnails below. You can type
above and below it, and move or delete it like text. Copy, cut and undo keep the image.
Pasting from an app that puts both a picture and text on the clipboard, such as a spreadsheet,
pastes the text; the **Paste image** button still pastes the picture. Notes are stored as
before, as text with image links, so the summary, search and text read from screenshots work
unchanged, and existing notes show their images inline straight away.

After updating, the setup screen appears once: click **Set up the backend**, then **Continue**.

## 2026-11-23: keep the library from outgrowing the disk (runtime 42)

Each recording used to be stored twice: once as a raw capture and once in its meeting. The raw
capture is now removed as soon as the meeting holds an identical copy, and the copies left by
earlier versions are cleared on first start. Anything with no identical copy in a meeting is
kept. This roughly halves how much each hour of recording uses.

Settings has a new **Storage** section. It shows how big the library is, what takes the space,
how much was recorded in the last 30 days, and how much disk is free. It also has a **Keep
recordings for** setting: Forever (the default), 1 year, 6 months, 90 days or 30 days. Past
that age, a meeting's recording is either deleted or moved to a folder you choose, such as an
external drive. Transcripts, summaries, notes, screenshots and search are always kept.
Meetings still processing, or with a problem, keep their recording. Before a new setting
removes anything, you're shown how many meetings, hours and gigabytes it affects. A meeting
whose recording has gone says so, and can't be transcribed again.

An orange banner appears when the disk holding the library has less than 10 GB free, saying
roughly how many hours of recording are left.

After updating, the setup screen appears once: click **Set up the backend**, then **Continue**.

## 2026-11-19: take notes during a call (runtime 41)

When you start recording, the meeting appears in the library straight away, marked
**recording**, and opens on its Notes tab. Type notes, paste links (they are listed below the
notes and open with a click) and paste screenshots while the call is going; notes save on
their own as you type. When you stop, the recording is attached to the same meeting, and the
transcript and summary follow as usual, with your notes and screenshots feeding the summary.
If a recording captures no audio, the meeting is kept only if you wrote something in it.

After updating, the setup screen appears once: click **Set up the backend**, then **Continue**.

## 2026-11-18: your microphone is kept for the whole meeting

Your side of a meeting could go missing when a call app switched AirPods to their call mode or
the microphone changed, while the other side was recorded as normal. The microphone now
restarts on its own within a second or two, and if it is missing for more than a few seconds an
orange note beside the level meters says so until it is back. No setup screen after updating.

## 2026-10-28: first public release (runtime 40)

Record or import meetings, transcribe them locally with speaker labels, write structured
summaries with a local LLM, and search or chat across your library. Everything runs on your Mac.
