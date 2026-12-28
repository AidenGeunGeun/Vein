# What can Blood do for this app, and where does it stop?

Read from the source of 0.0.19 on 2026-12-23, except where [evidence.md](evidence.md) says it was run. Issue numbers refer
to [anomalyco/blood](https://github.com/anomalyco/blood/issues), which takes no outside pull requests.

## New versions of Blood

Blood's makers release every few days and change things without backward compatibility. Vein follows them closely:
the pin in `workspace.blood` moves soon after each release, by itself and never together with other work.

1. Read the release's notes and its `api-diff.txt`. `blood toolchain install X` puts it beside the pinned one.
2. In a worktree of its own change the pin, then run `blood check`, `blood lint`, `make app`, all tests, and one transcription.
3. Try whether the traps in `AGENTS.md` and the faults at the end of this page are gone. What is gone goes from the code and from here.
4. Merge, tell the branches that are under way, run `blood toolchain default X`, and only then remove the older one from `~/.blood/toolchains`.

## Metal and Objective-C

- `extern service` binds C functions and `@objc("selector:")` methods directly. `engine/metal` is a working example.
- List every selector, class and C symbol in the package's `ffi.symbols`; a trailing `*` is allowed.
- A handle is a `@repr(transparent)` struct with one private `u64`. Declare returns that may be nil as `Option<Handle>`.
- A string returned from C is `Option<str>` or `std.ffi.CStr`, never plain `str`.
- Closures cannot be stored in locals or fields, so build kernel tables from data.
- Pass a struct that holds a pointer to C as a plain parameter, `list: AudioBufferList`: C still gets its address. Written
  `mut list`, the call refuses to compile with `?`.
- A number that C takes by address, as vDSP does, must be `@ptr [T]`. By value it compiles and reads garbage.
- An Objective-C exception aborts the program unless it goes through `objc.try_c_fn`.
- Make an object that must be closed a `linear struct` and close it with `defer X.close(move x)?`; the compiler then
  refuses a path that forgets it. An owner whose memory only Metal still reads lives until that `defer`.
- Memory that C returns cannot become a slice. Bind `memcpy` once per element type to copy it in or out.
- What Objective-C hands back autoreleased stays in memory until the pool around the call closes, and without one until the
  program ends. `engine/metal` opens a pool for each command buffer, `engine/neural` one for each call of a model. What comes
  from `new`, `alloc` or `copy` is ours to release.
- There is no attribute for embedding a file. Shaders are compiled to a metallib beside the binary, found through
  `std.os.self_path`.
- Depending on `pkg/objc` makes `blood check` and `blood lint` refuse the project (#417). Declare our own bindings, or
  copy its MIT files in as a workspace member.

## Files and numbers

- For the weights, use one [shared mapping](metal-kernels.md#the-model-file) for Blood and Metal, not a private `std.ReadMap`.
  `metal.Mapping.bytes` copies out the few tables the CPU reads. The GPU's buffer length rounds up to 16 KB.
- `Fs.stat` and `stat_os` do not follow links and `Fs.copy_file` refuses them, and the Hugging Face cache is all links: use
  `stat_follow_os`, and `read` with `write`.
- `std.json.Cursor` and `@derive(std.Json)` cover safetensors headers. `pkg/gguf` is a zero-copy reader to copy from.
- There is no safetensors reader and no tokenizer.
- The built-in FFT is radix-2 with approximate twiddles. Use Apple's vDSP through `extern service` for the mel
  spectrogram, and compare it with the reference.
- `pkg/audio` has a streaming resampler, WAV reading and voice-activity endpointing.
- `pkg/blas` wraps Accelerate, and `std.simd` has fp16 lanes.

## Audio callbacks

- Blood can serve Core Audio's realtime thread: `record/handover.blood` is a plain `AudioDeviceIOProc`, a bare `@c_fn` with
  `signal_safe: true` whose address `@c_symbol` gives. Compiled, it is some 105 instructions that call `memcpy`, `bzero`,
  `vDSP_vadd` and three functions for atomics of macOS, none of which locks, allocates or enters the system. Its only trap is for a
  missing input list, time or client address.
- An earlier one that only copied, run on that thread on 2026-12-24 with sound of our own: 1.3 µs on average and 6 µs at most of the
  10.7 ms allowed, over 16,900 callbacks in three minutes at a load average of 12 on 12 cores; nothing late, lost or allocated. With
  the real tap nothing was lost in 37 minutes, at 4,096 frames per callback, which allow 85 ms. Adding up 4,096 frames takes
  another 3 µs for two channels and at most 153 µs for 32 (measured on an ordinary thread).
- A `signal_safe` function may not `provide` anything or hold `std.Unsafe`, so it does arithmetic on addresses that are plain
  `u64`. Blood does not check what the functions it calls do: give it an `extern service` of its own with only what is safe.
- `std.sync.Atomic` cannot lie in a struct that C sees, and `std.rt`'s atomics are closed to us. Bind `__atomic_load_8` and its
  siblings.
- Do not let a block or an ordinary `@c_fn` serve that thread: Blood wraps every Objective-C block in an autorelease pool, and a
  foreign thread that enters the runtime takes and frees a 1 MiB block each time. A dispatch queue given to
  `AudioDeviceCreateIOProcIDWithBlock` does not lift the deadline: Apple's `AudioHardware.h` says its blocks are "dispatched
  synchronously".
- `@objc_block("repeatable")` closures may run on another thread. They capture copyable values, not atomics or linear values.
  `@c_fn` functions capture nothing. Any bounds or overflow trap ends the process.
- A linear struct of ours cannot be shared with a `fork`, even around a `Mutex`. Put shared state into the layer of a
  `shareable service`: every task then reaches it through `needs`, and tests can put another layer in its place. What such a layer
  keeps in a `let` needs its type written out.
- A function that is only found while the program runs (`dlsym`) is called through an `@indirect` method, which takes its address
  first. The service that holds it can only be provided inside `provide { std.Unsafe } { ... }`.
- A layer cannot replace an `extern service`. For a test without the real thing, put a service of your own before it, as `Devices` in
  `record/device.blood`.
- A bundle of layers cannot be named in one package and provided in another.
- Where Objective-C wants a block that may outlive the call, `record/permission.blood` lays one out in memory by hand, around a
  `signal_safe` function.

## The window

- Vein binds AppKit itself (`app/window`) and does without `pkg/ui`, which draws its own text: labels cannot be selected or
  copied (#477), files cannot be dropped (#166), and nothing tells it when the system turns dark. AppKit's views bring
  selection, the find bar, the keyboard and both appearances, and need no code besides the calls.
- A C function that AppKit calls (`@c_fn`) holds no state. Ours put an event into the application's queue, where the loop on
  the main thread takes it (`app/window/events.blood`). Any thread may do that, so the app's other tasks wake the window in
  the same way. What such a function must know about a view hangs on the view (`keep` and `kept` in `app/window/appkit.blood`).
- A view of our own is a class made while the program runs (`class_of` in `app/window/appkit.blood`), with C functions for the
  methods it needs.
- Everything that moves goes through `app/window/motion.blood`, with the durations of `app/window/design.blood`. A layer gets its new value at
  once, and an additive spring runs out from the old one. So whatever is turned round goes on from where it is, and macOS's
  window server draws it, also while our loop is busy.
- `AVPlayer` plays the sound of a page (`app/window/player.blood`). It opens a file with the options of `engine/audio/file.blood`, because only then
  a time means the same in both. For about 30 ms after a jump it still tells the old place, at the end its `rate` turns 0, and 7 s
  after a pause it gives the audio device back.
- List the name of every `@c_symbol` in `ffi.symbols` too. Without it `blood check` passes and `blood build` says only
  "cannot resolve native inputs".
- The colours and the icon are compiled by `actool`, which comes with Xcode, not with its command line tools. The icon needs a white
  line of its own for `tinted`, or macOS shows it grey on grey when the person has chosen clear or tinted icons.

What AppKit did that we did not expect (macOS 26 and 27, 2026-12-24):

- The Dock, other apps and the end of a session ask Vein to quit with an Apple event. Where `applicationShouldTerminate:` says no, AppKit answers
  that the person refused, and by Apple's documentation a logout ends with that. `NSTerminateLater` starts a loop of AppKit's own inside
  ours. So Vein leaves the event without an answer (`suspendCurrentAppleEvent`) and quits through its loop, in 60 ms (`may_quit` in `app/window/delegate.blood`).
- While an open panel runs, events that we post are lost.
- `NSTextView` guesses the height of text it has not shown. With a transcript of three hours the scroller then missed its place
  by an hour. Once asked for its `layoutManager`, it lays out everything, in 80 ms. Another width still moves the reader, so
  `rearrange` in `app/window/page.blood` puts the line at the top back.
- `setMinSize:` adds 34 points in a window with a toolbar and content up to its top edge, and the window grew by them when the
  appearance changed. `setContentMinSize:` does not.
- With a black accent colour, selected words in a text field are white on light grey. The accent is our grey instead.
- While a find bar searches as one types, it greys out the text, and at the top it lies over it. Ours is at the bottom and
  searches on Return.
- In full screen a toolbar stays and covers the content below it, unless the window's delegate hides it.
- The system's own sidebar (`NSSplitViewController`) is almost opaque and moves at its own pace, and one cannot read on
  `NSGlassEffectView`. Ours is an `NSVisualEffectView` over the whole window with the colour `haze` on it. Recorded alone, a window
  shows this blur as plain grey; only the screen shows it.
- A blur that macOS's window server draws needs `CAFilter`, which Apple keeps to itself. `haze` in `app/window/motion.blood` looks it up while
  running and only fades where it is missing. Without radius it leaves letters as they are, pixel by pixel.
- A table lets go of rows that lie outside the window, also while they still slide out. So the list keeps its frame and only its
  layer moves aside. It lets go of rows that a search leaves out too, so the list holds their views itself.
- `setFrame:` moves a view's layer at once and undoes its transform. The anchor of such a layer is its corner.
- A view on top of a button keeps the click, unless its `hitTest:` gives nil. A transparent button ignores `highlight:`, but not `setHighlighted:`.
- `scrollPoint:` glides while AppKit handles a key, and a second key then sends it too far. So `go_to` in `app/window/page.blood` moves the clip view.
- New room in a window is shared out in proportion to what is on each side, which pulls things in its middle apart (`resized` in
  `app/window/design.blood`).
- A disabled button is pale whatever colour it was given. The times beside a text without a sound have no action instead.
- VoiceOver reads the names of a slider from its cell, and finds nothing that lies in a text view unless the scroll view names it as its child.
- A field does not say that its text changed while a keyboard still puts a letter together, as the Korean one does with every
  syllable. But the cursor moves, and that is what `app/window/find.blood` listens to.
- The click that brings the window to the front reaches a label and a button, but not a plain view unless its `acceptsFirstMouse:` says so.
- A display link starts in `kCFRunLoopCommonModes` only with that very constant, not with a string that reads the same.
- What a search marks on the page is a temporary attribute of the layout manager, and `VeinLayout` in `app/window/page.blood` draws it with round corners.
  It costs no layout, survives another width, and is no selection, so ⌘C still copies what the person has selected.
- An app may move a file back out of the Trash that it put there itself, although macOS doesn't let it list the Trash (tried with an app
  without any permission, macOS 27.4). `/usr/bin/trash` doesn't say where the file went, `trashItemAtURL:` does.
- A label without a background has thinner letters than its picture on paper (`on_paper` in `app/window/page.blood`).

## Tasks and sockets

- A task from `fork` must be joined, so a loop cannot start one per caller. Four tasks accept callers instead: one can hang
  while macOS asks the person about a folder.
- A linear value such as `std.os.Fd` cannot be moved into a `fork`, and a linear struct of ours cannot even be read there,
  also when all its fields could. State that tasks share is held by the layer of a `shareable service` (`app/desk.blood`).
- `std.sys.Env` and `std.sys.Unix` are not shareable, and `std.sys.Host` may be provided in `main` only. A `fork` provides its
  own bundle of layers, `Machine` in `app/main.blood`, with `std.sys.Env.Snapshot` for the environment.
- Whatever can wait for hours waits on a `std.sync.Channel`, not on a `Semaphore` or `Barrier`: Blood wakes whoever waits on those 20 times a
  second, on purpose (`SEM_WRAP_SLICE_NS`, our issue #3621; the same in 0.0.26). With four such tasks Vein woke 84 to 89 times a second while it did nothing,
  and with channels 6 to 11 times (0.0.21, 2026-12-24). With the window closed, what is left is Blood's watch over its own threads, every 230 ms;
  an open window adds a few. By its source 0.0.22 looks less and less often, down to once in 5 s.
- A caught failure without a type name, `problem => ...`, takes whatever is left. It has to be the last arm.

## Building and shipping

- `@derive(cli.Command)` on an enum gives subcommands, options, checks between options and help; see `engine/main.blood`.
- The app depends on the engine, so `vein.main` must be the `entry` of the root `package.blood` to provide `std.sys.Host`.
  An `entry` in `engine/package.blood` alone no longer makes it a program root (0.0.26, #8271).
- `blood build` optimizes unless told `--dev`; `blood test` does not unless told `--release`.
- What Blood keeps of a checkout lies in `~/.cache/blood/v1/ws/<key>`, about 350 MB for Vein, with the checkout's path in `origin`. It stays
  when a worktree is removed, so delete it too, until Blood does (not yet in 0.0.26).
- `priv fn T.method` is visible in its own file only, and a call from elsewhere says there is no such method. A plain `fn`
  is visible in the package.
- One program is both the app and the command `vein`: macOS starts it by its path inside the bundle, everybody else through a
  link (`app/main.blood`). `make app` builds and signs the bundle.

## Compiler faults to work around

- C reads freed memory if the Blood owner had its last use earlier (#717; confirmed in 0.0.26's generated IR).
- `x += f(mut x)` loses writes (#1215; tried again on 0.0.26).
- A layer holding a `view str` can pass `check` but fail `build` with `view_escapes` (#859; tried again on 0.0.26).
