# Benchmarks

Embark renders pages with Chromium, the same engine as Chrome, so page and JavaScript speed
can at best tie with Chrome of the same Chromium version. Where Embark can be faster is
everything around the engine: how quickly it starts, how quickly tabs switch, how much memory
it keeps, and how many requests pages make (Embark blocks ads and trackers). These tests
measure exactly that, the same way for every browser.

## Running them

On a Mac with Embark and Chrome in /Applications (a Release build of Embark; Debug builds
are much slower):

```sh
scripts/bench/bench.py all
# or pick browsers and tests:
scripts/bench/bench.py launch --browser /Applications/Embark.app --browser "/Applications/Google Chrome.app"
```

Each browser is quit first and runs with a throwaway profile, so your own tabs, logins and
history are untouched and neither browser has a head start. Results are printed as a table and
saved in `scripts/bench/results/` (not committed). The whole run takes about half an hour; keep
the browser windows in front during Speedometer and JetStream, since background tabs are
throttled.

| Test | What it measures |
|---|---|
| `launch` | From launching the app to a local test page having loaded, 10 times. Includes creating the profile, the same for both. |
| `memory` | Memory (resident size) of every process the browser runs, with the 20 sites in `sites.txt` open, after a minute. |
| `pageload` | Load time, request count and data transferred for the ad-heavy sites in `ad-heavy-sites.txt`, over the DevTools protocol. |
| `speedometer` | Speedometer 3.1, page and JavaScript responsiveness. |
| `jetstream` | JetStream 2.2, JavaScript and WebAssembly. |

For a fair comparison, compare against the Chrome whose major version matches Embark's
Chromium (open chrome://version in each).

## Tab switching

Chrome can't be timed from outside for this, so Embark times itself: from the click (or
shortcut) to the new tab's page being on screen.

```sh
EMBARK_PERF_LOG=/tmp/embark-perf.log /Applications/Embark.app/Contents/MacOS/Embark
# switch between tabs for a minute, then:
scripts/bench/bench.py tabs --log /tmp/embark-perf.log
```

The same log has `launch.appReady`, `launch.windowShown` and `launch.firstPageLoaded`, in
milliseconds from the process starting.

## Instruments

Every timing is also a signpost in subsystem `dev.embark.browser`. Record Embark with the
Time Profiler or Points of Interest template and the launch milestones and each tab switch
show up on the timeline.

## Switches for testing

- `EMBARK_DATA_DIR=/some/folder` runs Embark with spaces, history and Chromium profiles from
  that folder instead of `~/Library/Application Support/Embark`.
- `EMBARK_REMOTE_DEBUGGING_PORT=9333` opens the Chromium DevTools protocol on 127.0.0.1, which
  `bench.py` uses to drive pages. Leave it off for everyday browsing.
