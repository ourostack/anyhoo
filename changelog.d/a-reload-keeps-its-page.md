---
title: A chapter being loaded again isn't dropped for another device's place
kind: fix
try: Nothing to do. This needed a chapter that failed to load just as your place arrived from another device.
---
When a chapter fails to load, the app loads it again behind the page. If your place from another device arrived at that moment, its page took over and the chapter you were waiting for was thrown away. It could then come up on a page whose turns did nothing. The two now wait their turn.
