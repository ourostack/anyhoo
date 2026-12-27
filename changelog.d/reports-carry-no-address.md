---
title: Diagnostic Reports No Longer Carry Your Internet Address
kind: fix
---
The service that receives Anyhoo's diagnostic counts was storing the internet address each report came from. Anyhoo never used it, and now sends 0.0.0.0 in its place.
