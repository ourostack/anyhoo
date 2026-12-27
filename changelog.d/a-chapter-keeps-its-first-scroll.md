---
title: A Chapter Opens Where You Left It, Not at Its Start
kind: fix
try: Leave a book deep in a chapter, close the app and open the book again, a few times over. It opens on your page each time.
---
A chapter that opened on your page could slip back to its start as it finished loading: the page had moved to your place before the app's side of it knew how long the chapter was, and the app then put it back. Now the move waits until both agree, usually less than a tenth of a second. And after a jump or a page turn, the page number and the chapter name no longer wait up to a tenth of a second to hear where you are.
