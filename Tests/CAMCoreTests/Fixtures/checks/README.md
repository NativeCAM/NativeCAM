# Checks under toolpaths

Projects for `CheckPresentationTests` (#220), written by NativeCAM from the demo sign (run the suite with
`NATIVECAM_UPDATE_GOLDENS=1` to write a missing one; existing ones are never replaced). Each test asserts how the job's
checks are sorted under its toolpaths and what export's review decides:

- `mixed-checks.nativecam`: the pocket's spindle set to 30,000 RPM (a warning: past the spindle's range) and the
  cut-out's end mill given 1/2" flutes (a warning: deeper than its cutting length), beside the demo's notes that the
  drill and the cut-out cut through. Export needs the warnings acknowledged.
- `job-wide-only.nativecam`: the title V-carved, the plaque pocketed, then the title V-carved again. No toolpath has a
  check; the job notes that another run order saves a tool change. Information only, so export asks nothing.
- `error.nativecam`: the V-bit renumbered T1, so the pocket just after it uses T1 for a different bit and the tool change
  would be skipped. An error under the pocket naming the V-carve, which blocks every export, one of the V-carve alone
  too.
- `duplicate-names.nativecam`: the drill named "Cut out sign", like the cut-out, so their checks show under both.
