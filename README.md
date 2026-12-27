# phone: HRun Live · Voz

The runner's phone app. It reads aloud, through the headphones and over the runner's own music, the messages
that reach the watch, and plays the voice cheers of the people who follow him. It asks the web for them, works
for hours with the screen locked, and tells the server what it did with each one. Android and iPhone.

Design: `docs/superpowers/specs/2026-12-22-app-del-movil-design.md`. The server side, and how to link a phone:
«El móvil del corredor» in `docs/operations.md`; the voice cheers and their contract, in «Los ánimos de voz». It grew
from the test app of the 10-01 street test (branch `feat/app-test`), which is still another app.

It lives in `phone/` and not in `app/` because Next.js takes a root folder called `app/` as the web's
routes. The root's lint, typecheck, tests and build do not look in here, and nothing here reads from the root.

**Everything in git under `phone/` is public**: `tools/mirror.sh` copies it to a public repo to build the
iPhone app. No names of people, keys or addresses other than live.hudsn.app.

## Pieces

| Where | What |
|---|---|
| `App.tsx` | Which screen is shown, linking, and links from outside |
| `src/*-screen.tsx`, `src/ui.tsx` | The screens «Enlazar», «Antes de salir», «En carrera» and «Detalles», and what they are made of |
| `src/screen.ts`, `checklist.ts`, `cheers.ts`, `code.ts`, `pair.ts`, `session.ts`, `text.ts` | What the screens decide and say. Pure, with tests |
| `src/report.ts` | From the log to the report. Pure, with tests |
| `modules/race/` | The part that works during the race, as a local Expo module. `index.ts` is all that JavaScript can ask of it |
| `modules/race/race-rules.cases.json` | The queue's rules as cases: Kotlin and Swift both run them |
| `modules/race/android/`, `modules/race/ios/` | Kotlin and Swift, file by file: `RaceRules` (the queue, pure), `RaceStore` (what outlives the process), `Exchange` (the calls), `Linked` (the calls without a race), `RaceService`/`RaceRunner` (the loop), `Speaker` (the voice, and the recording of a cheer), `CheerFetch` and `CheerSounds` (the recordings: bringing them and keeping them), `Phone`, `RaceLog`, `Vault` |
| `modules/race/ios-tests/` | The Swift that runs on Linux: the shared rules, and `Speaker.swift` against stand-ins for AVFoundation. And `sounds.swift`, which runs only on a Mac |
| `app.config.ts` | Name, id, icon, permissions, and the address |
| `assets/` | The icon, drawn from `src/lib/logo-icon.tsx`, and the marks of the checklist |
| `tools/build-apk.sh` | The APK |
| `tools/mirror.sh`, `tools/mirror-ios.yml` | The iPhone build: a snapshot of this folder goes to the public repo `SGT-Hudson/hrun-live-phone`, where GitHub's Macs build it for free (this account's private repos are blocked by billing). Deleted or made private after the race |

## Commands

Node 22.18 or later (`nvm use 22`).

- `npm ci`, then `npm run typecheck` and `npm test`
- `npm run apk`: needs JDK 17 and the Android SDK in `~/Android/Sdk` or `ANDROID_HOME`. It also runs the Kotlin
  tests. The first time it downloads about 5 GB and takes a good while.
- `PHONE_TEST_URL=http://10.0.2.2:3100 npm run apk`: a test build for that address. It is another app, «HRun
  Live (prueba)», with its own id, so it never takes the real one's place. `10.0.2.2` is the computer, seen from an
  emulator. The real app only talks to `https://live.hudsn.app` and there is no way to change it on the phone.
- `tools/mirror.sh`: the iPhone build. `gh run watch -R SGT-Hudson/hrun-live-phone`, then `gh run download`. The IPA is
  not signed: whoever installs it signs it.
- Swift rules, with any Swift compiler, from `modules/race`:
  `swiftc ios/RaceRules.swift ios-tests/main.swift -o /tmp/race-rules && /tmp/race-rules race-rules.cases.json`
- The voice, with a Swift 6 compiler for Linux (not on a Mac, where the real AVFoundation is the check), from
  `modules/race`: `ios-tests/check-speaker.sh`. It checks the bookkeeping of the three variants, not how iOS behaves.
  The toolchain for Ubuntu 24.04 also wants `libncurses.so.6`: `apt download libncurses6`, unpack it with
  `dpkg-deb -x` and point `LD_LIBRARY_PATH` at it, without installing anything.
- Whether Apple's audio opens the cheers' formats, on a Mac, from `modules/race`:
  `swiftc ios-tests/sounds.swift -o /tmp/sounds && /tmp/sounds ios-tests/sounds`. The iPhone build runs it as its last step.

`android/` and `ios/` are generated: change `app.config.ts` or the module, never them.

**The signing key.** The APK is signed with a key that never changes: one signed with another does not install over it.
It is not in git, and `docs/operations.md` says about it what there is to know.

## How it works

**The loop.** `POST /api/phone/exchange` every `every` seconds (the server says how often), with the last id that it
dealt with (`since`), what was done with the earlier messages (`r`) and how the phone is (`st`). Times are the
server's: the phone works them out from `now` and its own time since boot, so its clock can be wrong. A call that
fails is tried again at the next turn with the same `since` and the same reports. 401: this phone is out, it stops
and erases its key. 410: the race is over, it stops. 400: the server will never take those reports, they are dropped.

**The queue** is all in `RaceRules`, the same in both languages. The voice asks it for the next thing each time it is
free, so whether something is still worth saying is decided at its turn and not when it arrives. In short: the
copilot's messages first, then who waits by the road, then the automatic ones; an automatic one takes the place of an
earlier one of its kind; `expires` and `valid` drop what is late; the copilot's own say «Hace N minutos» when they are; «Silenciar» and
the phone's own speaker are silence, not delay; three minutes without an answer are said once per cut. The cases say the rest.

**The voice cheers** come after everything else, and never two within 20 s of each other. The voice says «Ánimo de Pau.» and
the recording follows; for the music it is one thing. A message that arrives waits until it ends, but for one kind (below). What for a message is
silence, for a cheer is waiting: with «Silenciar», without headphones or without coverage it is kept, until the finish. Each answer
brings the whole list: one that is no longer in it is forgotten and its file deleted. A cheer is announced only when its file is
on the phone and the player has opened it, away from the main thread and in 5 s at most. If the headphones go in the middle it stops,
because it is somebody's voice on the phone's own speaker; «Silenciar» in the middle stops it too, and it counts as heard. «Repetir»
repeats the last message, never a cheer.

None begins in the 90 s after a warning that somebody waits at 200 m: the one at 50 m is worth 10 s, and a cheer would take its place.
The wait ends as soon as that one is said or is late. The server tells the two warnings apart in `k`, `200m` and `50m`, and whose they are in
`near`: with two people waiting, each 50 m one ends its own wait (without `near`, from an older server, the oldest one).

A 50 m warning can come with a cheer on: with no 200 m one before it, or with one that came when the cheer had begun. It is the only
thing that stops a cheer, and only if it would be late at its end. The cheer waits for its turn again, 20 s at least, and sounds whole:
what had sounded is heard twice, but nothing of it is lost and nobody is told that it was heard when it was not. One that is only being
announced stops always, and does not count as a try.

Each try of a cheer is counted and saved before its file is opened, so one that closes the app is left at the third, and told as 3. The
headphones, «Silenciar» or a call that stop it while it is announced are not a try: it waits. Another app that takes the audio then is one, or
it could be announced without end.

**Their sound comes in pieces** of 8 KB (`?from=`), and what has come stays, also if the line is cut in the middle of a piece
or the app is closed. After a piece that took 2 s or
more, the next one waits for an answer of the race: on a slow line a whole recording left no room for those calls. Each piece says
what it is a piece of (`X-Cheer-Of`, the length and a hash of the whole): if that changes, it starts again. One that fails because of the line
is asked for after the next answer; for any other reason (the phone is full, a 503), after 1, 2, 4… up to 32 minutes. Over 300,000 bytes it
is not read, and is told as 3.

The recordings are kept in a folder that no backup takes, one file per cheer, with its number for a name, and are deleted when the race
ends, when the phone is unlinked and as soon as the list drops them. They are AAC in MP4, or WAV (G.711 µ-law). Safari and Edge
record the MP4 in fragments, and neither Android nor Apple promises to play one from a file: the server puts it together before
handing it over (`src/lib/cheer-plain.ts`), so the app never sees fragments.

**The test cheers** are in «Antes de salir», under the list, each with ▶. They sound through whatever output there is, as
often as wanted, and the server is told of each one that is heard. They go when the race starts.

**Nothing is said twice, and nothing is lost quietly.** The queue, `since` and the reports are saved after each
change and before the voice gets anything. If the phone kills the app in the middle of a message, that one is told
as failed (nobody knows how much was heard), and so is a cheer whose recording had begun; the ones waiting are said when
it comes back, if they are still in time. «Empezar» without coverage is the same: a linked phone that waits keeps the last
id of each answer, and the race asks from there. What was made before «Empezar» is not said, and is told as not said. When a
link ends, what stays is the numbers of the cheers that the server was not told of: if the same phone is linked again to the
race, it is told then and they do not sound twice.

**Where the key is.** Android: encrypted with a key of the Android Keystore. iPhone: in the Keychain, only for this
phone. It is given to the native half once and never comes back to JavaScript, nor goes into the log. «Desenlazar»
moves it to a list of keys still to be taken out (`DELETE /api/phone/pair`), and so does linking it to another race. The
list is kept in the same place and tried again while the app is open and each time it opens, until the server says 200.

**Android.** Foreground service of type `mediaPlayback`. It has no daily limit (`dataSync` is cut at six hours),
and it is the one that the rules of Android 17 for [background audio][bg] ask for. The music goes down with
`AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK`, like a navigator. If another app takes the audio for itself, for good or for a moment, the
recording of a cheer stops, as with a call; a message goes on. A foreground service does not keep the processor awake: Android's
guide says to [take a wake lock][awake] if that would spoil the work, and it would: with the screen locked and no music
playing, the pause between two calls stops with the processor. So it is taken from «Empezar» on, for 9 hours at most. A switch in
«Detalles» leaves it out, and the log says how it was.

**When nothing is read, it says so.** With no headphones, or with a voice that does not answer (`VoiceHealth`: two
failures in a row), the screen and Android's notification stop saying «Escuchando». A voice that gives no answer is
thrown away and made again, and on the iPhone also when iOS starts its audio services again.

**When the race ends by itself** (401, 410, or the key is lost) it is told aloud, once, if there are headphones, and in
a notification that sounds: «Se ha parado», a channel of its own on Android; on the iPhone only if notifications are
allowed, which the app never asks for. A safe of the phone that fails once does not end anything: it is asked again at
the next turn.

**iPhone.** iOS stops an app that is not on the screen unless it gets its location, so it asks for a rough one and only
counts the fixes: where the phone is is never kept nor sent. If iOS closes the app there is no way back by itself: when it is opened
it goes on with the race. The recording of a cheer goes through `AVAudioPlayer`, on the session that the voice has.

The voice can sound in three ways, chosen in «Detalles» (A until the street test decides). Each line of the log
that the voice writes says which:

- **A.** `AVSpeechSynthesizer` speaks by itself with the es-ES voice, on the app's own session, active only
  while a message sounds.
- **B.** The same synthesiser renders to buffers (`write(_:toBufferCallback:)`), and `AVAudioEngine` plays them as
  ordinary audio. `say` is written when the first buffer starts to play and `said` when the last one has been played,
  so lateness compares with A. A message that has not ended 10 s after the end of its sound is given up.
- **C.** B, plus a silent loop on a session that mixes and lowers nothing (`.mixWithOthers`), started at «Empezar» and kept
  between messages. For each run of messages the session is let go, set to `.duckOthers` and activated again.

## The log

One JSON object per line in the app's private folder (the last three races), each written in one go, so a crash does not
take it. It leaves the phone only with «Compartir el informe». `t` is the phone's clock, `m` the time since
boot, `s` the server's time. It carries no words of any message, no name, no key and no address.

| `e` | What |
|---|---|
| `start`, `restart`, `stop`, `found dead`, `destroyed`, `cut` | The race. `restart` is going on after the app was closed; `exit` is why it had ended. `cut`: Android did not let the service come back |
| `phone`, `voice` | What it runs on, and with which voice |
| `base` | The first answer since the app was opened: only messages after `last` are said |
| `req` | A call: `ok`, `ms`, and `why` when it fails |
| `msg`, `say`, `said`, `sayfail` | A message: arrived, starts to sound, finished, failed. `what` tells a repeat and the phone's own phrases apart. On the iPhone in B and C, `say` carries `format`, and `sayfail` how far it got |
| `done` | What the server is told of a message (`id`): 1 said, 2 dropped, 3 the voice failed, 4 in silence; and `lag`. Of a cheer (`cheer`): 1 heard, 3 it could not be heard, 4 in silence until the end |
| `cheer`, `sound` | A cheer is in the list for the first time; its file has come whole (`ms` is the last piece), or a piece has not and why. `bytes`: what is here |
| `play`, `played`, `playfail` | The recording of a cheer: starts, finished (`ms`), failed or stopped halfway (`somebody at 50 m`: for a warning that could not wait; it sounds again). Before it, `say` and `said` with `cheer` are its announcement |
| `tap` | «Repetir» and «Silenciar» |
| `asleep`, `gap` | The app did nothing, or got no answer, for 10 s more than the pause between calls. `cpu` is how much of it the processor was suspended |
| `bat` | Every minute. `slept` is how long the processor has been suspended since boot; `fixes`, how many locations came |
| `audio` | Something about the sound that is not a message: `why` says what. `output`: other headphones, or none (`out`) |
| `screen`, `app`, `doze`, `saver`, `net`, `awake`, `location` | What the phone does |

What the log cannot know is whether a person heard it: `say` comes from the voice engine, and Android 17 can silence
an app without telling it.

[bg]: https://developer.android.com/about/versions/17/changes/bg-audio
[awake]: https://developer.android.com/develop/background-work/background-tasks/awake
