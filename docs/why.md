# Why is Vein shaped this way?

## Direction

Aiden Kim, who began Vein, decides these. Open an issue before working against one.

- **Long recordings in, a good transcript out.** Several recordings of hours, from Zoom, a Mac or an iPhone, become text to study from:
  Markdown files with a time at every paragraph. The first use was university classes, in Korean with English terms.
- **It records too, and simply:** what the Mac plays, a microphone, or both, each with a switch that also works while it runs. Transcription starts
  when the recording has ended, so there is no live text.
- **What the microphone heard stands apart from what the Mac played,** in the order of time and with a small sign. Who speaks on one side is not told.
- **The microphone is the Mac's own, whatever macOS has chosen,** so that earbuds keep their good sound. A menu beside the button has the others.
- **One model, all in Blood, faster than other engines.** The Mac it is made for is an M4 Pro. There is one build of the model, with an 8-bit encoder:
  a 4-bit one proved no faster and a little less accurate.
- **The opponent is the chip, not another engine.** Passing a rival does not finish the work.
- **The whole chip works,** the GPU and the Neural Engine. But the GPU alone must be excellent by itself, and is always measured against the best
  rival too. The Neural Engine adds to a fast GPU engine and does not make up for a slow one.
- **Vein should be comfortable on an 8 GB Mac beside other apps,** without a mode to choose. Leaving out the Neural Engine would save little, because the GPU
  then needs all weights, and would be three times slower on an M1. Opening the Neural Engine's sections in turn would save more, at the cost of speed ([evidence.md](evidence.md#memory-during-transcription-2026-12-29)).
- **Rounding may change words.** What counts is the error rate on speech, not text identical to the original's.
- **The Neural Engine has models for one length only, 35 s,** so that they need 3 GB of disk instead of 8.
- **Benchmarks stay short.** A few turns tell enough.
- **Every Mac finds its best settings by measuring.** It begins with ones prepared for its chip; where nobody has measured that chip they are arithmetic, and say
  so. A check that fails there costs a sentence and never stops Vein.
- **Other chips get faster through people who have them, and their agents.** On a chip that nobody has tuned, Vein offers a prompt for one's coding agent,
  which looks for faster settings and opens a pull request if it finds some. Vein itself sends nothing.
- **A window with almost no words:** black and white, light and dark, one open font. A few words stand where a button alone is hard to understand, as at the
  first start, and when somebody records before the model is there. The words are English on every Mac; what Vein transcribes is not.
- **Both permissions come first.** Switching the microphone and the Mac's sound on and off while one records is a main part of Vein, so nothing goes on
  before both are allowed.
- **What comes in before the model is there waits for a button,** because a pile of recordings would heat up a Mac that nobody asked to work.
- **A transcript appears all at once,** not part by part while it is made.
- **A recording is called by its day and time** until somebody names it, written so that nobody can mistake them, as in Recording-2026-Dec-24-2245.
- **Red like Blood,** in the icon, the README and the film.
- **Every movement follows one system,** and buttons stay where they are.
- **Agents are users too.** The command has the names that agents guess, and explains itself well enough to work without a manual.
- **Sleep ends a recording,** and what was recorded until then is kept and transcribed. A device that comes or goes does not end it.
- **No separate switch for recording by agents.** The permission of macOS and the visible state are the control.
- **Vein updates itself,** quietly while nobody looks, with one button in an open window and one switch in the settings.
- **Few parts, each of them finished.** Less to go wrong and to maintain.
- **Rough edges are handled from the start:** permissions, sleep, broken files, full disks.
- **Vein follows Blood closely,** although new versions break old code.

## Design

These are choices. Better evidence changes them.

- **In the window only what is alive is red:** the record button, the moving line, progress, and while a sound
  plays its position, the time of the paragraph one hears and a light red behind the word. The rest stays black and white.
- **Movement has six values,** by the rule "0.15 answers, 0.3 moves, 0.5 introduces". Pressing a key moves nothing, and nothing moves by itself except
  the line, and the mark behind the word one hears. The line is the same everywhere, from the disk image to a recording. The one exception is how
  fast this Mac is: Vein finds that out live in an empty window, once, and plays it again for whoever asks. It never covers a recording by itself,
  because it may not stand in the way of work.
- **Nothing plays while Vein records.** The tap hears every app, also Vein itself. A recording that starts pauses the sound, and until it
  ends the page has nothing to play it with.
- **Finding a word reads every transcript each time.** An index would have to be kept right, and reading is fast enough
  ([evidence.md](evidence.md)).
- **The Markdown is the text to read, search and copy.** People and their agents can correct it in any editor. Word times belong to
  [the original](agent-interface.md#the-original) from that same transcription. A second pass might hear different words, or the sound might be gone.
- **Export never guesses how an edit fits the audio.** A removed name might be a correction or a redaction. Vein asks before using the original,
  rather than putting the name back or assigning its time to another word.
- **The mark follows a word only where Vein knows its time.** It slides along a line, appears anew in the next one and fades in a silence of about two
  seconds or more; in shorter ones it would blink. When both sides of a call speak it is with whoever began last. After any edit of the text the whole
  transcript goes without it, for the reason above.
- **Looking at what a search finds moves nothing.** The page shows the first place while one types, what plays goes on, and Escape leads back to where
  the person was. Return, a click or ⌘G means that they want to be there, and Space then plays from that point.
- **In Korean words of four syllables or more a search ignores spaces,** because the model writes 중간고사 and 중간 고사 as it likes. Shorter ones stay
  exact, or 고사 would be found in 하고 사실. The search within one page (⌘F) is that of macOS, and exact.
- **A click on a word stays a click in a text,** because one selects and copies while listening. Who wants to hear a word finds Play from
  Here in its menu. Where the word is said is an estimate ([evidence.md](evidence.md)).
- **Vein has its own mark, the line,** and not Blood's drop, so that nobody takes it for an app of Blood's makers.
- **The 8-bit build keeps the decoder at 4-bit.** The encoder is limited by arithmetic and the decoder by memory
  traffic, so 4-bit pays in the decoder and hardly in the encoder. See [metal-kernels.md](metal-kernels.md).
- **Vein writes its own matrix multiply** instead of handing int8 to Metal's `matmul2d`, which has no int8 speed
  advantage on an M4 Pro. A second one goes through `matmul2d`, because nothing else reaches the matrix hardware of M5 and M6.
- **The app owns the microphone, the model and every write to the library.** The command writes its exports with the caller's permissions. macOS charges a
  recording to the app responsible for the process, so a tool that records by itself would depend on the terminal's
  permission and could record silence.
- **System audio comes from a Core Audio process tap, not ScreenCaptureKit.** It needs a narrower permission.
- **A recording can have both sides of a call. One hears them as one sound, and the model hears them apart.** Whoever records a call wants to be in
  it, and in one mix short remarks were lost. The two are recorded apart, so that a fault of one never costs the other. The transcript says
  what came from the microphone, not who spoke: several people can sit before it.
- **A transcript marks only what the microphone heard,** by a small sign beside its time, and by "Mic:" where text is copied or a file is read.
  When the sides are separate, subtitles label both `Mac:` and `Mic:` so you can tell them apart even if you start watching halfway through.
- **One of the two switches is always on, and the window never turns on a microphone that the person did not click.** So the only one that is
  on cannot be pressed. A side that is off is not missing, so nothing is said of it.
- **Vein looks like the Mac until somebody clicks the button for light and dark,** and again once a click makes it look like the Mac. So there
  is no third state to explain. The button gives way to words in the foot that need its place.
- **No filter against the echo of loudspeakers.** Even a perfect one would give back under 1% of the words
  ([macos-audio.md](macos-audio.md)).
- **Recording never waits for transcription.** The writer comes first; the transcriber starts when the recording has ended.
- **A command line first, one request type underneath.** An MCP server can then be added as a small adapter. App
  Intents reach Siri and Shortcuts, not coding agents.
