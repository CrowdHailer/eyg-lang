---
name: Artifact isolation and navigation
description: Why Cloud uses sandboxed srcdoc today and what sharing navigation state would require.
date: 2026-12-15
---

# Artifacts

Artifacts are a subset of a full web page or web application.
The first goal is for them to work as visual outputs.
They must not have access to any origin sensitive values such as localstorage.
In the future linking would be good to recreate, so that an artifact can have state and deep linking.

Artifacts are HTML rendered in a sandboxed `srcdoc` iframe.


### srcdoc (chosen)


For HTML render an iframe with `sandbox="allow-scripts"` and `referrerpolicy="no-referrer"`.
The template carries the base64 payload in a data attribute.
A script checks for `sandbox`, `srcdoc` and
`TextDecoder`, decodes the payload into `frame.srcdoc`.
Base64 keeps markup out of the viewer's parser.
The iframe sandbox supplies the opaque origin.
The response Content Security Policy (CSP) also sandboxes the viewer and restricts resource loads.

Missing features leave the fallback message.

### URL-backed iframe

Serve a trusted page with `<iframe sandbox="allow-scripts" src="…">`.
Two ways to choose the frame response came up.

* **Separate URLs.** Map `/artifacts/abc/page1` to a wrapper and
  `/artifacts/abc/_files/page1` to the actual document. 
* **One URL.** Return the wrapper for `Sec-Fetch-Dest: document` and the
  document for `iframe`. Handle assets separately.

Older clients fail open, and a shared url with `_file` has direct access to the origin.

### Direct documents

**On Cloud.** Serve publisher HTML directly with an HTTP
`Content-Security-Policy: sandbox allow-scripts` plus the resource restrictions
used by the viewer. Ordinary links, refresh and bookmarks work at the top
level.
A browser that ignores the sandbox, or a proxy that strips it, can
give publisher code Cloud's origin.

### Separate site

A separate site allows top level navigation and is isolated from the cloud origin.

## Navigation state from iframe

These are alternatives to the current frame-local navigation. None is enabled.

### Native top-level links

Add `allow-top-navigation-by-user-activation` to both the iframe and the
response sandbox. Put `<base target="_top">` before publisher links in the
content document. Ordinary user-activated links without an explicit target
then load a fresh viewer at the destination.

### Bridge

Inject a script that replaces pushState and watches url changes and posts them outside the iframe.