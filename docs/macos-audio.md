# How must recording and permissions behave on macOS?

"Measured" was seen on one Mac, an M4 Pro with macOS 27.4 and wired headphones, on 2026-12-24. "Reported" is what others saw and
we have not reproduced. How the recorder does it stands in the code of `record/`, not here.

## The hazard that shapes everything

- Without the permission for the Mac's sound every call succeeds and delivers exact silence
  ([reported](https://dev.to/puritanic/capturing-macos-system-audio-with-a-core-audio-process-tap-11ka)). A tap that was created
  proves nothing.
- A tap that worked can turn to exact silence in the middle, while its callback goes on. Reported on macOS 26 in one of two runs on an
  M4 Pro short of memory ([analysis](https://gist.github.com/danteissaias/f5a4733ecd224ff4b5ba15d026418661)) and for 70 of 81 minutes
  on an M1 ([Muesli 611](https://github.com/Muesli-HQ/muesli/issues/611)); not yet on 27. Only a new tap in a new device ends it.
- An app that has an output open may play silence itself, so exact silence is a doubt and no proof. After 10 s of it, then after ever
  longer waits, Vein opens a second tap beside the first and lets it take over. Meanwhile the window says that it hears nothing.
- What shows that a tap was dead is that the new one has sound at a moment for which the old one brought silence. Only then the time since
  the old one's last sound is reported as missing. Otherwise nothing is: what nobody knows is not called missing. Two taps side by side work
  in one app, but both have been silent together for minutes (reported, the analysis above), so a dead tap can stay untold.

## Permissions

| | Microphone | The Mac's sound |
|---|---|---|
| Info.plist key | `NSMicrophoneUsageDescription` | `NSAudioCaptureUsageDescription` |
| Entitlement (hardened runtime) | `com.apple.security.device.audio-input` | none found |
| Check | `AVCaptureDevice.authorizationStatus(for: .audio)` | private `TCCAccessPreflight`: 0 yes, 1 no, 2 not asked |
| Ask | `requestAccess(for: .audio)` | private `TCCAccessRequest`, or start a tap |
| Key missing | the app is terminated | silent refusal (reported) |

- Measured: both questions come up at once, name Vein, and the running program sees the answer within 2 s. The permission belongs to the
  bundle identifier and the certificate, so it survived rebuilding and holds for a copy of the app in another folder.
- The question gives our reason, from `app/Info.plist`, in English on every Mac, like all of Vein's interface.
- On the page that asks for both permissions Vein listens to a source as soon as the person has allowed it there, so that they see it work.
  It keeps the level of a moment and writes nothing, and it stops when that page goes, the window is hidden or a recording starts.
- On macOS 26 the check said "not asked" until the next start, although the person had allowed it (reported, first link). So the answer
  that `TCCAccessRequest` hands to its block counts too.
- macOS asks once. After a refusal, open Settings with
  `x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone`, or `?Privacy_ScreenCapture` for the list
  "System Audio Recording Only". Then offer "Quit & Reopen": the running process keeps the old answer.
- macOS charges a request to the responsible app, normally the terminal that hosts an agent. A program started from a shell asks for the
  terminal, one started with `open` for itself. Always record in the app.

## The Mac's sound

- A private, unmuted, global tap (`initStereoGlobalTapButExcludeProcesses:`) in a private aggregate device of its own, with drift
  compensation and without the output device. Measured: with the output device in it, a tone at 21 kHz kept a third of its level.
- It hears what an app plays before the volume control, also on an output that is not the chosen one (measured on one). At volume 0 and
  muted it hears the same (reported).
- By Apple's code an unmuted tap changes nothing of what the person hears; we have not measured that at the output. One app does react:
  SoundSource [turns its own processing off](https://rogueamoeba.com/support/ping/SS-othercapture.php) while another app captures.
- **Never rely on a tap to keep a test silent.** One with `CATapMuted` mutes nothing until an aggregate device contains it (read from
  Apple's code, [heard by others too](https://github.com/sbetko/catap/blob/main/docs/mute-behavior.md)), although creating it
  reports success. So test sentences were heard in the room for parts of 40 minutes. Play test sound only to a device with no speaker behind it.
- Taps on single apps miss browser and FaceTime sound, which plays from helper processes.
- `kAudioAggregateDeviceTapAutoStartKey` stays off: with it on, starting waits until some app makes sound, and Zoom hung on joining
  ([reported](https://github.com/Muesli-HQ/muesli/pull/605)).
- The callback sums the channels into a preallocated slot. 4,096 frames per callback are accepted and allow 85 ms.
- While no app has an output open, the callbacks go on and bring exact silence (measured for 90 s), so a pause is no gap.
- On outputs with more than two channels a stereo tap can be quieter, 12 dB on a display with 8
  ([reported](https://github.com/yassersutojoyo/audiosync/issues/6)). Vein leaves that as it is; we have not tried one.
- ScreenCaptureKit is no way out: it hears nothing of FaceTime ([reported](https://github.com/altic-dev/FluidVoice/issues/1530)).

## The microphone

- **Vein hears the microphone that the person chose, else the Mac's own, else the one macOS prefers, else any other.** An iPhone counts
  only when it was chosen. So a headset that comes in changes nothing. The rule is in `record/microphones.blood`.
- The Mac's own is the one whose transport is built-in and whose source is `imic`: a headset in the jack is built-in as well. While the
  lid is closed it does not count, because it stays in the list and brings exact silence
  ([measured by others](https://github.com/saurabhav88/EnviousWispr/issues/1853)).
- The list has what may be the default input, as in System Settings, without Vein's own devices around the taps. Reading it opens nothing.
- One that does not open, has no format or brings nothing at all for 5 s counts as gone until the person chooses again, turns the microphone on or
  begins a recording, or it is connected anew. The next one is taken. Exact silence never is a reason to take another.
- A microphone that takes over is opened beside the one that is heard, and is used once it brings sound, or after 1.5 s of silence, which a
  headset brings first. So changing it makes no gap, and one that macOS holds up costs nothing of the other (simulated). One that has just been connected is left alone for 1.5 s.
- Silence of a microphone is never missing, because it may be muted. After 10 s of it Vein closes it and opens it anew, then after longer
  waits: the Mac's own was left silent after a call by WhatsApp, and opening it anew
  [helped some](https://github.com/anomalyco/hex/issues/1122) and [not others](https://github.com/anomalyco/hex/issues/1575).
- A recording with both sides begins also where there is no microphone, and the time before the first one comes is not missing.
- It goes through the same callback as the Mac's sound, not through `AVAudioEngine`: one way for gaps, changes and loss. There a chosen
  microphone can fail with -10868 while the default works
  ([reported](https://github.com/janisbelozerovs-dev/murmur/issues/2)).
- A built-in microphone may deliver three channels, some devices bring several streams at once, and the number can change while they run.
  The callback adds up all of them, so such a change needs no new opening (simulated).
- Leave out Apple's voice processing: it lowers other sound, and it stopped one project's tap from starting.
- Muting oneself in Zoom does not reach Vein: a muted person is recorded, until they turn off the microphone in Vein. In the window the lower
  half of the line shows it.
- Opening the microphone of a Bluetooth headset switches its playback to the quality of a call.
- Closing a MacBook's lid [disconnects the built-in microphone in hardware](https://support.apple.com/guide/security/hardware-microphone-disconnect-secbbd20b00b/web).
  A Mac mini or Studio has none.

## Both at once

How well the engine hears such a mix was tried without the app: with real echoes of 78 devices from the
[AEC Challenge](https://github.com/microsoft/AEC-Challenge) in English, and with FLEURS voices in a made-up room in English and Korean.

- Each device is opened, written and closed by a task of its own, because macOS can hold up whoever does that. So neither side waits for
  the other: a recording starts when the first is heard, and ends without one that is still being opened.
- Each can be turned on and off while Vein records. The log keeps the moments, and the sound is cut there to the sample. A side that is off
  has no gap. A gap of the only one that is on is one of everything.
- Whether a side is late or silent for too long counts from the moment it was turned on.
- A device that is turned off is let go as soon as its last block is there. One can be turned off only while sound comes from the other, be
  it silence, so that Vein always hears something.
- After the end the engine hears each side by itself, one after the other, and the transcript [puts them together](evidence.md#both-sides-apart-2026-12-26).
  In one mix a fifth to a half of the words were lost while both spoke at once: neither a filter nor other loudnesses got below that.
- **Where the microphone hears the loudspeakers, everything of the Mac would stand there twice, so there both are heard as one mix.** Vein decides it from
  the text: it first hears half a minute from each quarter of the recording, there where both sides have most sound. In an echo more than half of
  what the Mac says stands in the microphone's text too, at the same moment. If at least half of the quarters are so, it is the mix. Otherwise only the
  words of an echo are left out.
- The M4A plays the mix. Two more tracks, `Vein mac` and `Vein microphone`, keep each side at 16 kHz, for transcribing it again. They are switched off, so
  players leave them alone. Vein goes by these names, so a video with two sound tracks stays one sound. An hour takes 57 MB instead of 29.
- A person's microphone is often far quieter than the call. Vein makes that voice as loud as the call. It judges it only where
  both are on and the call is silent, because the microphone hears the loudspeakers too, and leaves its noise 25 dB below the call. Peaks are
  bent, not cut.
- The echo of loudspeakers stays in. Taking it out perfectly would give back 0.8% of the call's words, and the filter we tried did harm
  when the echo's way changed. An echo that comes 200 ms late, as it may from loudspeakers over Bluetooth, costs 1 to 2% of the call's
  words, and 4 to 6% in an echoing room.
- Both cost 0.27 s of one core per minute, one source 0.16 s (simulated devices, at real speed and with real questions to Core Audio).

## Clocks, other devices and sleep

- Every device counts samples on a clock of its own. So each time one is opened it gets a file of its own, which begins at its time in the
  recording. Inside a file a block lies where the device's count puts it. The count runs on through lost blocks, so a gap is exact. The
  host's clock only decides when the two differ by more than 50 ms.
- Every 5 s the log notes how many samples a device has brought by the host's clock, and the M4A stretches its sound by that. Two sides
  whose clocks differed by 200 millionths, which is 2 s in three hours, lay together in every tenth of a second (simulated).
- Do not leave this stretching to Core Audio. Its converter ends a file early and without an error at some rates a hair above the
  usual ones, such as 24,000.00001 Hz (measured). Vein lets it convert the usual rates only, and checks that each file lasts to its end.
- Measured: the tap's count follows the host's clock exactly.
- A device that already runs for another app can bring sound from before Vein began. It is left out.
- When the Mac falls asleep, the recording ends there and is kept, as if somebody had stopped it: who closes the lid after a class must
  not find it recording at home. Core Audio's times stand still during sleep while another clock runs on, so the difference tells. A
  Mac that something keeps awake with its lid closed goes on recording.
- A tap goes on when another output is chosen. Measured on wired headphones pulled out and put in again: no gap, and nothing of the song
  missing beside an earlier pass of it. The player itself was silent for 0.1 s and 1.6 s.
- A tap also keeps its rate when the output changes its own: one at 48 kHz went on for 6.5 minutes beside a headset at 24
  ([reported](https://github.com/Muesli-HQ/muesli/pull/843)).
- So Vein opens a device anew only when it changes its own rate. It looks before it takes sound, 20 times a second and without
  notifications, so that no sound of another rate gets into a file. Then it waits until nothing has changed for 1.5 s, which makes a
  gap of about 1.7 s.
- While Vein records, an activity (`beginActivityWithOptions:reason:`) keeps the Mac from falling asleep by itself.
  `pmset -g assertions` shows it as "recording". The lid, the Apple menu and an empty battery still put it to sleep.

## Files that survive a crash

- 16-bit mono PCM in CAF, and one log for all devices with a line of JSON for each file, gap, switch and the end. The data size is -1, so that
  a file is valid at every moment. `F_FULLFSYNC` every 5 s, because plain `fsync` does not cover a loss of power.
- After the end, encode one M4A over the whole time and compare its length before anything is deleted. The engine does not wait for it:
  it hears the same sound straight from the files.
- Arithmetic: PCM takes 346 MB per hour and device at 48 kHz, 64 kbit/s AAC takes 29 MB.

## From the end to the text

**The text of an hour from one source is in the library as soon after its end as that of the same hour as a file, and that of both
1 to 2 s later, when both were still heard as one.** [Heard apart](evidence.md#both-sides-apart-2026-12-26) they take longer, the
more the microphone hears. Seconds, medians of three turns in one command, the engine loaded, while other programs kept the Mac
busy:

| An hour of FLEURS sentences | One source | Both | Their M4As as files |
|---|---|---|---|
| Before: the engine waited for the M4A, no window open | 47.9 | 54.8 | 26.9, 57.1 |
| The same, but at full speed | 18.0 | 20.1 | |
| Now: the engine reads the recording beside the encoder, no window open | 11.4 | 13.5 | 12.1, 12.0 |

- **macOS leaves an app without a visible window only the slow cores** (App Nap), here 30 s after its start. So while Vein transcribes it
  holds an activity, "transcribing". It has to be one for work that cannot wait, as recording is: with a plain one Vein got no more of the
  fast cores than background programs do.
- The error rate (CER) stayed: 4.77 before and 4.73 now for one source, 4.96 and 4.83 for both. What the engine hears lies in the M4A at the
  same sample of 16 kHz, in the first minute as in the last.
- Killed at 13 moments before the text was there, Vein had one whole transcript with its sound after the next start.

## Signing

- An ad hoc signature changes with every build, so macOS forgets the permission each time. With a self-signed
  certificate for code signing that the keychain trusts, which `make app` then uses, it stays.
- `tccutil reset AudioCapture BUNDLE_ID`, and the same with `Microphone`, forgets the answers. That brings up the questions again.
- A public download needs a Developer ID certificate, the hardened runtime, notarization and stapling. It is another certificate, so
  whoever allowed a local build is asked again.

## Letting people know

- Show the state and the elapsed time as long as a recording runs, whoever started it. Never start automatically.
- macOS shows an orange dot for the microphone and purple for the Mac's sound, but only one at a time. It keeps a dot for up to 2 s
  after the last use: Vein let go of the microphone 0.08 s after the click (measured 2026-12-24).
- Ask the lecturer before you record. Vein does not remind you.

## How well it records

Measured on 2026-12-24 with speech from FLEURS, played on this Mac and heard through the tap.

- Ten minutes, 46 sentences: nothing missing or repeated, no gap, level 0.98 to 1.00 of the source. The engine's character error rate is
  5.82 on the recording and on the source, with the same text for every sentence.
- 37 minutes at a load average of 8.5 to 11.5 on 12 cores: nothing missing or repeated, no gap.
- 94 minutes from both sources of a pretended Mac (2026-12-25): nothing lost, both sides in step with what was played to the millisecond from the
  first minute to the last, memory flat at 90 to 133 MB, and 2% of one core. The text came 20 s after the model had it.
- An hour of music from another app, at a load average of 6 to 50: Vein found no block lost and no false silence. Its four gaps were the
  headphones pulled out and put in twice, which make none any more. It used 23 MB of memory and 0.24 s of one core per minute. A log
  of every block agreed for the first 42 minutes. The rest of that log and the hour's M4A were lost before anybody judged them.
- The finished app with the hardened runtime, 35 s of speech in Korean and in English, played at 0.15 of its level: the level stays within
  1%, nothing shifts by more than 0.06 ms, and the length is that of the clock. The English text is that of the source, letter for
  letter. In the Korean one 6% of the letters differ, because the engine cut the longer recording at another place, inside a sentence.
- The microphone in a quiet room, 9 s: "No speech", and no invented words.
- Both sides, made of ten Korean sentences in turns instead of recorded, and left behind as after a crash. The own voice was 25 dB quieter, on
  another clock, and away for ten seconds. The finished app wrote all ten in their order and named the gap, and the two voices were
  equally loud within 1.5 dB.

## What can go wrong, and how far that is checked

"Simulated" means the recorder with devices of our own in place of the tap and the microphone. Both at once has only been simulated.

| What happens | What Vein does | Checked |
|---|---|---|
| No permission | names it and does not start; starts when macOS does not say | both questions and "Allow" seen, a refusal not |
| The tap turns silent | opens another beside it, reports the gap if that one has sound at the same moment | simulated, also in the app |
| Another microphone is chosen, or a chosen one comes back | changes without a gap | simulated, also in the app |
| The microphone goes away | goes on with the next one at once, reports the gap | simulated, also in the app |
| No microphone at the start | records the Mac's sound, the first microphone joins | simulated, also in the app |
| The lid closes while something keeps the Mac awake | leaves the Mac's own microphone, returns to it later | simulated, also in the app |
| Another output | goes on without a gap | measured with the same rate and channels, simulated with others |
| Another rate of the device heard | opens it anew, reports the gap | simulated |
| One of two sides is missing or silent | goes on with the other, and names the side in the window and in the transcript | simulated |
| A side is turned off and on, also within a block, held up by macOS or before a crash | every part lies at its time, and time off is no gap | simulated, sample by sample |
| macOS holds up a device for a minute | goes on with the other, and begins and ends within 3 s in any case | simulated |
| Anything with Bluetooth, also in a call | the same | not checked: nobody here has such a headset |
| The Mac falls asleep | ends as if stopped, keeps all up to there | simulated |
| Blocks are lost | silence of the same length, reports the gap | simulated |
| Less than 500 MB free | ends, so that the M4A still fits | simulated on a small disk |
| Something else fills the disk | ends, and `vein transcribe` works once there is room | simulated on a small disk |
| Vein is killed | keeps all but the last moment, and transcribes it at the next start | measured, 0.11 s lost; in the app at most 0.2 s; both sides simulated |
| The microphone is switched off and on by hand | is silent in between, and loses nothing after it | measured with a MacBook Pro's, 2026-12-24 |
| A device is no longer wanted while macOS still sets it up or starts it | does not start it, or lets go of it at once | simulated |
| The power fails | is written through to the disk every 5 s | not checked |

Still to do by hand, in the finished app: while Vein records both sides, join a Zoom call and press the volume keys, once with headphones
and once with loudspeakers. Zoom does not hang, the call sounds as it would without Vein, and all voices are in the recording and equally loud.

Whoever has a Bluetooth headset or a second microphone can help. While Vein records both, connect the headset, choose it in the menu beside
the microphone, and take it away again. The level in the window moves again after a few seconds, only taking it away makes a gap, and in the
M4A what follows a gap lies at its time.
