---
title: Sign In Opens Without Holding Its Breath
kind: fix
try: Sign out, then tap Connect PocketBook Cloud on the welcome page.
---
On iOS 27.2, a page made the way our sign-in page was could be built again and again as it slid in, and the whole app would stop until it was done. We never saw it happen here. Now the page is handed over in a plain wrapper, so it can't.
