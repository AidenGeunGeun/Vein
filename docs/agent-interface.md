# How do coding agents drive Vein?

Through the command `vein`, or `/Applications/Vein.app/Contents/Helpers/vein` where nobody has put it on the PATH. Without arguments it says
what Vein is doing and prints one page with everything an agent has to know. That page is `PAGE` in `app/guide.blood`, and is not repeated here.
What the rules rest on is in [evidence.md](evidence.md#agents-and-command-lines). Rules marked (opinion) have no published source.

## Shape

- The command is a thin client. It sends one request over a Unix socket, and the app answers it: the app owns the model, the
  queue, the recording and every write to the library. A recording survives the command and the agent ending.
- A request and its answer are one line each. Do not end them with `shutdown` instead: macOS 27.4 lost 36 of 90,000 such ends in a
  plain C program, and each time the app would wait for ever. With lines none of 90,000 was lost.
- Every action is one variant of `Request`. The window and the command line both send these, so an agent can do what the window can.
- No answer waits for a recording to be transcribed, for the download or for the tuning. The command asks again until it is done, or
  until its time is up, so any number of agents can wait at once.
- The first command starts the app with `open -g` and the path of its own bundle, which takes no focus. Of several at once,
  one does this and the others wait for it. Bare `vein`, `--help` and `quit` do not start it. Nor does a command that
  is waiting when the person quits Vein: it ends with the code `ended`.
- The socket lies in `~/Library/Application Support/Vein`. macOS closes `~/Library` to other users, so nothing else guards it.
  Its path must stay under 104 bytes.
- Sandboxes that block sockets answer `EPERM`. That is not a closed app: the command says `blocked_by_sandbox`, and that the
  transcripts can be read as plain files.

- `Contents/Helpers/vein` is a link to the app's own program, which opens the window when it is called without arguments. `next` names the
  command as it was called, because `vein` alone is not found outside of the PATH.

## The library

`~/Vein` holds a Markdown file per transcript: `2026-12-22 Title.md`, or `Recording-2026-Dec-22-1405.md` until someone names it.
The library is outside Documents, which macOS can sync to iCloud. `Audio` holds recordings made in Vein, files handed over by another app
and copies requested with `--keep`. Files opened from Finder normally stay in place.

- The header has the ID, date, length, language and source. The title is the file's name, not in the header: whoever renames the
  file has renamed the recording. The ID stays the same wherever the file moves.
- Each paragraph starts with the time of its first word, `[1:02:35]`. Sentences stay whole.
- In a recording of both sides, `sides: apart` in the header says that they were heard apart. There a paragraph of the microphone begins with
  `Mic:`, as in `[1:02:35] Mic: 네, 들립니다.`, and all else is what the Mac played. `sides: together` says that the microphone heard the
  loudspeakers too, so both became one text, and nothing tells who spoke. Without the line there was only one side.
  `vein transcript` prints the line above the text.
- Where words are missing, the paragraph ends with `[missing until 0:31:44]`, and `missing:` in the header lists all such places.
  `gaps:` names those of them where the recording itself has no sound, and `ended:` why it ended before anybody stopped it.
  Where only one of two sides is missing, it is named, as in `[microphone missing until 0:31:44]` and
  `microphone 0:31:10-0:31:44`: the other was heard there. A side that was off is not missing.
  Without any speech the header says `speech: none`, and `sound: none` where all of it is exact silence.
- `speech: unknown language` means that at least one in ten parts of the recording hit the decoder's limit, so Vein possibly does not
  support the language ([measured](evidence.md#languages-that-the-model-does-not-know-2026-12-24)). Don't trust the text. Those places
  are not listed as missing.
- Files without this header are left alone and not listed.
- The window, search, copy and `vein transcript` use the **current Markdown**. Correct it in place or replace the file, preserving the
  header, times and `Mic:`. The open window checks the displayed file twice a second. It allows 2 s for an editor to replace an empty or
  missing file before removing the row. If a file returns later, bring the window to the front to refresh the list.

## The original

Since 0.2.0 each successful transcription also writes `~/Vein/Originals/ID.json`. This is the app's text after processing, including
echo removal and a second listen to uncertain passages, not the raw decoder output. Editing the Markdown does not update this file.
**It can contain words the person has removed.** Read and quote the current Markdown instead.

```json
{"version":1,"id":"7k2m9xqa","language":"auto","duration":50.25,"heard":"speech","sides":"apart","ended":"stopped","gaps":[{"start":12.0,"end":20.0,"side":"microphone"}],"sentences":[
{"side":"microphone","start":1.9,"end":2.4,"words":[{"text":"네,","start":1.9,"end":2.1},{"text":" 들립니다.","start":2.1,"end":2.4}]},
{"side":"mac","start":40.0,"end":40.7,"missing_until":47.5,"words":[{"text":"Then","start":40.0,"end":40.3},{"text":" stop.","start":40.3,"end":40.7}]}
]}
```

- This is one UTF-8 JSON object. Times are in seconds from the start of playback. Word boundaries are
  [estimates](evidence.md#when-a-word-is-said-2026-12-26), sometimes off by seconds. A word can have the same start and end.
- `sentences` are in reading order. Join each sentence's `words[].text` without inserting spaces: the words include spacing and punctuation.
  The two sides of a call can overlap.
- `side` is `mac` or `microphone`, only where `sides` is `apart`. `one` and `together` mean the same as in the header above.
- `gaps` lists where the recording itself has no sound, in whole seconds. `missing_until`: the model lost the words from the end of this
  sentence to there. `ended` is `stopped`, `disk_full` or `interrupted`.
- `heard` is `speech`, `unknown` (a language that Vein possibly does not support), `no_speech` or `no_sound`. The last two have no sentences.
- `language` is the setting, not what was spoken. A reader has to refuse a `version` that it does not know.

What happens to it:

- For a finished recording, `vein wait ID` and `vein transcribe` return `path` for the Markdown and `original` for the JSON. If the words,
  paragraph times or sides no longer match, or the original is missing or invalid, `note` explains why `original` is absent. A new title
  alone is fine. Use `wait ID` to check availability without starting a transcription.
- Deleting in Vein moves the Markdown, original and any audio Vein keeps to the Trash. Undo in the window restores files deleted there.
  Deleting the Markdown in Finder leaves the original and audio intact. Vein never recreates a deleted transcript from the original.
- There is no automatic backfill for older transcripts. Transcribing again needs the audio. It moves the previous Markdown and original
  to the Trash, including all corrections. Ask the person before doing this. If saving fails, look for the previous files in the library
  or Trash. The recording remains available for another attempt.

## Exports

`vein export ID FILE` writes a new file without opening the audio or running the model. For example, `vein export 7k2m9xqa lecture.vtt`
writes WebVTT in the current directory. Use `.srt` for SubRip or `.json` for an exact copy of the original. The reply gives the output
path as `file`, plus a `note` if the transcript has warnings.

- `transcript_changed` means the Markdown has changed. Vein cannot time the edits. Only use `--original` if the person explicitly wants
  the unedited words, including any they removed. `next` never grants permission. File › Export asks the person and checks again after
  they choose a destination. `no_original` and `invalid_original` cannot be overridden. All three errors exit 3.
- The command writes with the caller's permissions. `file_exists` means nothing was replaced. On volumes without hard links such as
  exFAT, `no_links` means to export to the Mac first and copy the file. The window can save there and asks before replacing a file.
  Neither interface writes exports to `Originals`.
- A cue has at most two lines of 42 columns, of which a Korean, Chinese or Japanese letter takes two, and lasts at most 7 s. It ends with a
  sentence, a clause or a pause where it can. Only a word longer than a line goes over that.
- Some editors drop overlapping cues. Vein puts simultaneous speech on separate lines of one cue instead, so a remark can appear early.
  For separate sides, `Mic:` marks the microphone. A second line continues the first unless it has its own `Mic:` or `Mac:` label.
  A cue with no label is the Mac's sound only when the sides are separate.
- A cue can linger briefly for readability, but never joins words across a `missing_until` break. SubRip readers can interpret text as
  formatting, so Vein inserts an invisible word joiner (U+2060) after `<` and `{` and inside `-->`.

## Files from other programs

Vein transcribes what a player would play of a file. AVFoundation reads it, as in QuickTime, so a time in the text is the time in the
player. How each kind of file fared is in [evidence.md](evidence.md).

- What macOS opens, Vein opens; there is no list of endings, and one that lies does no harm. Every track that is switched on is
  mixed in, for example the Mac's sound and the microphone in a screen recording. A track that is switched off stays out, unless
  all are.
- The beginning of a file is read before it is queued, so one without sound, or of a kind that macOS does not know, fails at once:
  `unknown_kind`, `unreadable_sound` or `no_sound`. In the window it gets a row that says why.
- A file that breaks off, or whose end cannot be read, is transcribed as far as it goes, and the rest stands under `missing:` and
  `gaps:`. How much that is comes from the file's header, or is estimated from its size. Where nobody can know how much came after
  the cut, as in an mp3 without a header, the header has `ended: "Interrupted"`.
- The date is the one on which the file says it was recorded: the name of a Zoom folder, or else `com.apple.quicktime.creationdate` or
  the creation date of an MPEG-4 file. Before 2001 a clock was not set, and after the last writing one was wrong; then, and where a
  file says nothing, it is the date of the last writing. A file is known again by its path and this date. If another one takes its place
  with the same date, `vein transcribe --force` transcribes it.
- A file from the Finder stays where it is, and deleting its transcript leaves it alone. One that another app hands over does not stay.
  Vein takes in its sound before it does anything else, keeps it in `Audio`, and moves it to the Trash with the transcript. The
  same sound handed over twice is known. The command does this with `--keep`.
- Many apps promise a file and write it after the drop: [Voice Memos](https://github.com/altic-dev/FluidVoice/pull/716), Mail,
  Photos, and
  [Chrome](https://source.chromium.org/chromium/chromium/src/+/main:content/app_shim_remote_cocoa/web_drag_source_mac.mm) for an
  attachment. Chrome names it with the first bytes of the download there, so Vein waits until nobody has written in it for two
  seconds and no app has it open. A promise that fails gets a row, `not_handed_over`.
- What other apps hand over comes into `~/Library/Application Support/Vein/inbox`, each drop into a folder of its own. macOS lets an app in a
  sandbox write there too, for its promise (tried with a stand-in). If Vein quits before the file comes, it takes that up at the next start, or
  when it comes after that. An app gets an hour to keep its promise. Nothing else waits for it.

## On the way into the library

- Every recording that has no transcript yet has a folder in `~/Library/Application Support/Vein/recordings`: with the path of the
  file that was given, or with the sound that Vein records or keeps. It goes only when the transcript is in the library, and what Vein
  finds there at the start it goes on with. So neither a crash, quitting nor a failed transcription loses one.
- Whether somebody asked for the transcript is written there too. What a command brings in or records was asked for. What ends, opens or is
  dropped in the window was too, unless Vein has no model yet: then it is only `saved`, until somebody asks. `cancel` makes it saved again.
- A recording at which Vein went down twice waits for `vein transcribe ID`, because one that Vein cannot survive must not keep it from starting.
  Quitting does not count, whether the person, the Dock, `vein quit` or the end of a session asks for it. While Vein records, it refuses
  them all.
- An agent must never end somebody's lecture because it followed `next`. So `stop` and `cancel` without an ID end nothing and say what runs,
  for how long and who began it. `next` is `stop ID` only where a command did, else `wait ID`.

## The first start

- Vein works only from a volume that can be written to. Its disk image is none, and macOS runs a download that nobody has moved from a
  read-only folder that is new at each start, which would leave 1.5 GB of compiled encoder behind each time
  ([metal-kernels.md](metal-kernels.md)). There the app shows one picture, and a click on it moves Vein to Applications. It never listens
  or downloads there, and every command answers `not_installed`.
- The copy in Applications must lose the mark of a download, `com.apple.quarantine`, or macOS goes on running it from such folders.
  `ditto --noqtn` leaves the mark on files that carry it themselves (measured, macOS 27.4), so Vein removes it with `xattr`.
- The window shows nothing but the page that asks for both permissions until macOS allows them, at every opening and whoever opens it.
  Commands do not wait for that: one records what macOS allows it to, and while it does the window shows the recording.
- No command takes the keyboard from the app that the person is using. `vein open` puts the window above all others and leaves the keyboard
  where it is (measured, 2026-12-24).
- Vein downloads its model by itself, from one revision on Hugging Face, into `~/Library/Application Support/Vein`. Recordings and files
  are taken from the first second and wait for it. The encoder for the Neural Engine follows in the same download, and macOS prepares it,
  while the tuning already measures the GPU alone. Then it finds out how both work best together. None of that holds up a transcript. On
  chips with a small GPU a last piece may come later, and counts from the next start. Until a Mac has
  tuned itself it uses the GPU alone, because nobody has seen the Neural Engine's text there.
- A download that breaks off goes on where it was, by itself. There is nothing to retry, so an answer has only a `note` about it. Whole
  files are known by their size alone; the tuning compares text, so a broken model shows there.
- An empty window shows all this as it happens, until the speed of this Mac stands there. Nothing in it is played or guessed: the numbers
  are those of the turns that still count, and the text is what is transcribed in them.
- The tuning runs only while no recording waits, and a recording that comes ends it. The next start tunes once more, and the faster of the two
  stays, because other apps can only make Vein slower. `tuning.json` keeps it for this version of macOS. A new
  version of Vein goes on with it until it has tuned itself, and then its own result counts. If Vein ends three times in
  the middle, it leaves the Neural Engine alone until somebody runs `vein tune`.
- `vein tune` is for people: it prints a line of a Markdown table instead of JSON, and how far the download is on standard error. It
  returns when the tuning is done.
- `vein tune try` and `keep` are for agents and answer in JSON. A chip nobody has tuned gives the person a prompt for their agent in the window;
  the agent needs only `vein tune --help`. Settings that were kept stay until a tuning finds better ones: after an update of Vein or macOS it
  begins with them. The person sees the gain once in the window.
- `faster` means every turn beat every turn of the current settings. If `inconclusive` is true, neither side won and speeds varied by more
  than 10% on at least one side. If `text_right` is true, try once more later. Never repeat a race until it wins.
- Where even the GPU's text was wrong, Vein goes on. A note in `status` and `transcript` says so, and a line over every text in the window.

## Rules

- The names came from what twelve agents typed before seeing any help. Suggestions in `next` use meaning, not spelling: the closest
  spelling to `show` was `stop`. Vein never suggests `--force` or `--original` to correct a command.
- One page has every command with its options, because agents given such a page did better than those that had to ask for help. Every line of it
  costs all of them, so add one only for what they turn out to miss. A test compares it with the parser. Only `tune` has a help of its own.
- `vein transcript ID --from TIME` begins with whoever is still speaking then, which may be the paragraph before a remark.
- A transcript is Markdown, whole paragraphs, with the command for the next part as its last line. A page has 20,000 bytes: what agents show of
  one output [differs](evidence.md#agents-and-command-lines), and one that is cut unnoticed is a wrong answer.
- Everything else is JSON, one recording on each line, so that `grep` and `head` work as well as `jq`. `next` and what else there is come before
  the recordings. Only what is needed next is in it; output changes only add fields.
- `next` holds an exact command wherever there is one to run. A recording that is only saved has none, or an agent
  that follows it would undo what somebody cancelled. Unfinished work exits 0.
- Errors are JSON on standard output with a stable code, the cause and `next`. Exit status: 0 done or still going on, 1 failed, 2 wrong
  command, 3 only a person can help.
- Several files in one command get one answer each. One that fails does not stop the others.
- Repeating a command is safe: what has a transcript keeps it, unless `--force` or another `--language` is given. `source` says what a
  recording shall hear from now on, not what to switch. The old side goes only when the new one is heard. If that takes longer than 3 s both
  go on, and `next` is the same command.
- If a second transcription failed, `state` reports that failure. `vein transcript ID` still reads the saved text.
  A plain `vein transcribe ID` won't retry the replacement. `--keep` is for bringing in audio before the first transcription.
- What changes, ends or deletes something needs an ID. `quit` refuses while there is work. Deleting moves to the Trash.
- A command that waits for transcripts returns after 50 s, or what `--wait` says, and `next` waits on (opinion, set below common timeouts).
- `status` says under `displays` what the person has open, has selected and reads, or null, and never names the newest recording instead.
  `reads` is the first paragraph in sight, `at` where the sound stands or plays, and `playing` is there while it does.
- `open ID --at TIME` shows them a place and answers with it as `at`. Nothing plays, and the keyboard stays where it is. The place waits for
  a transcript that is still to come. Where the window does not show the recording, the command fails.
- `config` has the settings of the window: `language`, for every recording that nobody named one for, `appearance`, `updates` (`on` or
  `off`, where Vein updates itself), and `microphone`:
  `automatic` or the chosen one. `microphones` has all that are there, and `used` is true for the one that Vein hears, or would. Two of the
  same name differ by their `id`. A choice that is not in the list is gone, and is taken again once it is back.
- `config set microphone` refuses while something records, so that nobody changes by accident what a recording hears. `source ID --device`
  does it on purpose, and stays the choice afterwards. While Vein records, `status` has the name of the one it hears as `microphone`.
- `update` fetches a newer Vein, refuses like `quit` while there is work, and answers when the newer one is in place. A window that was open
  comes back without the keyboard. Any command given meanwhile waits for the newer Vein and starts it. `status` names a newer version once Vein knows
  of one.

## What only a person can do

Exit status 3 comes with `tell_person`, a sentence to pass on.

- **Folders:** macOS asks the first time Vein opens one such as Documents. Meanwhile the app keeps answering other requests; the
  command that waits for the person gives up after a minute and says so.
- **Installing:** `not_installed`, from a Vein that lies in its disk image or was never moved.
- **An update in a folder that needs a password:** `password_needed`. The Update button in the window leads there.
- **Recording:** no question of macOS appears unless `--ask` is given, because nobody may be there to answer it. Then `record` and `source` wait
  a minute for each answer. After a refusal only System Settings helps, and Vein has to start anew before it sees that change. No command
  opens System Settings: that would take the keyboard, again with each try.

## Testing

- `blood test app` compares the page with the parser, and runs every example of the help for tuning and the `next` of typical errors, through the real parser.
- With agents: give several of them only a goal and the text that people copy for theirs (`introduction` in `app/guide.blood`). Judge from the
  app's final state, never from the agent's report. When one fails, fix the page or the error, not the prompt.
- An agent does whatever gets its task done: asked to show something, it opened windows on the real screen, and the person took one for
  their Vein (2026-12-25). So its app runs on [`person`](../CONTRIBUTING.md#changing-the-window), and the agent itself in a `sandbox-exec` that
  denies the services for windows, sound, clipboard, Apple events and starting apps, and its own memory. Try each of them in there first.
- The prompt for tuning (2026-12-25): with nothing else to go by, Claude Code and Codex found two settings that we had made wrong and proved it
  with `keep`, 159x to 286x and 317x. Where all were right, Claude raced 16 others in 7 minutes, kept none and opened no pull request.
  Until the help said that other work slows both sides, agents waited up to 45 minutes for a quiet Mac.
