---
slug: browser
title: Browser
description: 'A full headless Chrome as a universal adapter for web applications with no target-system plugin of their own: the agent navigates, reads, clicks and types like a user.'
---

A practical runbook for the `browser` plugin: a **full headless Chrome** as a
universal adapter for web applications that have no target-system plugin of
their own. The agent navigates, reads page content, takes screenshots, clicks
and types — like a user, only without a visible window. A real Chromium is
driven over the DevTools protocol (chromedp, pure Go); "headless" means the
same engine, full rendering.

> Short version: every agent has it. Add the target hosts to the **egress
> allowlist**. No secrets needed — the browser runs locally in the sandbox.

---

## 1. When the browser, when a plugin?

- **A target-system plugin of its own** (Zammad, Nextcloud, GitLab …) for
  systems worth a first-class, finely guard-railed integration: stable
  actions, clean `system:action` guard rails, brokered credentials.
- **The browser** for the **long tail**: internal web tools, portals and
  dashboards for which a plugin is not worth it. Application-agnostic — what a
  human can operate in a browser, the agent can too, without an API or a plugin.

The price: per-action guard rails apply more coarsely in the browser (a click is
opaque). The **egress allowlist** is the hard, load-bearing limit here.

## 2. The actions at a glance

| Action | Parameters | Effect |
|---|---|---|
| `navigate` | `url` | Load a page, returns the title + final URL (http/https only) |
| `content` | `selector` (optional) | Deliver the visible text (the whole page or by CSS selector, up to 20k characters) |
| `screenshot` | `to`, `full`, `hires`, `highlight` (all optional) | Write a PNG into the sandbox (default `browser/shot-N.png`); `full=true` = the whole scrollable page. In CSS pixels by default (a phone is 390 px wide, not 1170); `hires=true` keeps the device pixels. The result names the image size, the window size and the emulation, and `zoomed_out` when a mobile page is wider than the screen |
| `click` | `selector` | Click an element |
| `type` | `selector`, `text` | Type text into a field |
| `scroll` | `by`, `edge`, `selector` (all optional) | Scroll the page (by a distance, to `top`/`bottom`, or most of a screen), bring an element into view, or scroll inside an element with `selector` + `by` |
| `press` | `key`, `selector` (optional) | Press a key such as `Enter`, `Escape`, `ArrowDown` or `Shift+Tab`, on the focused element or on `selector` |
| `hover` | `selector` | Move the mouse onto an element — menus and tooltips that only open on hover |
| `select` | `selector`, `option` | Choose in a native `<select>` by value or visible label |
| `viewport` | `preset` or `width`, `height`, `mobile`, `scale` | Change the window size for the session. Presets: `phone-small`, `phone`, `phone-landscape`, `tablet`, `tablet-landscape`, `laptop`, `desktop`, `wide`, `ultrawide`; phones and tablets run as real mobile devices (touch, a mobile user agent, `<meta name="viewport">` honoured) |
| `emulate` | `color_scheme`, `reduced_motion`, `contrast`, `vision`, `locale`, `timezone`, `reset` | Change what the page is told about its user for the session; a field left out stays, `""` turns it off, `reset=true` clears all |
| `console` | — | List the console errors and warnings, uncaught exceptions, failed requests and HTTP ≥ 400 responses since the last call |

The browser session **persists across several actions** (cookies/login, window
size and emulation are preserved) and is ended when the sandbox falls asleep.
The agent then reads screenshots as images — that is how it "sees" the page.
`navigate`, `click`, `press` and `select` add `new_problems` to their result
when the page reported errors while they ran, so the agent does not have to
ask `console` after every step.

## 3. Setup

1. Nothing to enable: the browser is on for every organisation and every
   agent. An organisation switches it off under target systems.
2. The agent's `ACCESS.md` only has to mention it to limit it or to go
   without:
   ```
   - system: browser scope: navigate,content,screenshot,click,type
   - system: browser scope: none
   ```
3. **Egress:** add every host the agent should call to the org's egress
   allowlist. Without approval no page loads — a failed navigation is almost
   always a missing egress rule.
4. **Sandbox image:** must contain `chromium` (already added in the bundled
   `Dockerfile.sandbox`). `COVEY_BROWSER_CHROME_PATH` overrides the browser
   path if necessary.

### Searching the web

An agent with a browser searches and reads the web with it, so that the live
view shows what it looks up. Claude Code's own `WebFetch` and `WebSearch` are not
offered to such a run. The search page is Bing (`www.bing.com`), because it
answers a browser without a window; most others ask it to prove it is no robot.

In an organisation with a closed network, put `www.bing.com` on the allowlist
together with the hosts the agent may read. Without it the agent keeps
`WebSearch` and reads the hits in the browser. A `COVEY_RUNTIME_TOOLS` of your
own is taken as it is ([Deployment](../operations/deployment.md)).

## 4. Security model

- **No long-lived secret in the sandbox:** the browser gets no brokered
  credentials automatically. If the agent has to sign in on a site, covey fills
  in the login stored for exactly that site (`browser:login`). If it needs an
  account there first, covey makes up the password, keeps it and sends the
  registration form (`browser:sign_up`), only in a task a person gave. The
  agent sees neither password.
- **Egress is the hard limit:** the browser is the most powerful egress tool
  there is; the sandbox's network barrier gates every request.
- **Guard rails per action:** one subject per action — `browser:navigate`,
  `browser:click`, `browser:type`, `browser:content`, `browser:screenshot`,
  `browser:emulate` and so on — e.g. make
  `browser:type` subject to approval while `browser:navigate`/`content` stay
  free.
- **No local file access:** `navigate` only allows `http`/`https` —
  `file://` & co. are refused.
- **`--no-sandbox`:** Chromium's own setuid sandbox needs kernel capabilities
  the container does not have; since the container itself is the isolation
  boundary, Chromium runs with `--no-sandbox`. The hard limit remains the
  sandbox, not the browser's own sandbox.

## 5. Limits & expansion

- **Anti-bot/CAPTCHA:** some sites block automation. DOM control over CDP hits
  its limits there; the later pixel level (a computer-use runtime, `spec/16`)
  fares better, because it looks like a real user.
- **A visible window / live view:** `COVEY_BROWSER_HEADFUL` starts Chromium in
  visible mode — which then needs an X server/Xvfb in the image. That is the
  bridge to the live-view/takeover expansion stage (noVNC).
- **Timeout:** `COVEY_BROWSER_TIMEOUT_SECS` caps a single action
  (default 45 s).

## 6. Typical failure patterns

| Symptom | Cause | Remedy |
|---|---|---|
| "chromium start … " | Chromium missing in the image / wrong path | install `chromium` or set `COVEY_BROWSER_CHROME_PATH` |
| Navigation hangs/times out | The target host is not in the egress allowlist | add an egress rule |
| `nur http/https erlaubt` | A `file://`/`javascript:` URL | use a real web URL |
| A click finds nothing | The selector is invisible/absent | check with `content`/`screenshot`, correct the selector |
