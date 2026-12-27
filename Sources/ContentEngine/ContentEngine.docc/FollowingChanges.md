# Following changes

Show new content without a reload button, and keep the last valid state if something breaks.

## Overview

``LiveContent`` refreshes a client when something gives a reason, and hands out each new state:

```swift
let live = try LiveContent(client, following: [ContentSignal(fileEvents)])
let task = Task { await live.run() }          // until it is cancelled

for await state in live.states() {
    if let publication = state.publication { show(publication) }
    if let error = state.error { report(error) }   // the last valid publication stays
}
```

A ``ContentSignal`` carries no content. It only says that it is time to look, so a signal that comes late or twice does no
harm. Changes that follow each other quickly are published together.

### What nobody signals

The engine watches no directory. Call ``LiveContent/check()`` when your app learns of a change, for example from a file
watcher. Everything else is found by the timer of ``RefreshPolicy``, 60 seconds after the last success by default. A
check reads the sources again but validates only if a file differs.

After a failure the wait starts at 200 milliseconds and doubles up to 30 seconds.
