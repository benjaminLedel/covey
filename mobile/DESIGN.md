---
name: covey mobile
description: The Flutter companion to the covey control plane — five places, Team, Conversations, Tasks, Knowledge and Administration, under a floating glass capsule.
colors:
  surface-0: "#FFFFFF"
  surface-1: "#ECEAE7"
  surface-2: "#F6F5F3"
  text-primary: "#1C1B1A"
  text-secondary: "#575552"
  text-muted: "#686561"
  hairline: "#3C383221"
  border-strong: "#3C383242"
  fill: "#78746C1F"
  fill-2: "#78746C33"
  text-accent: "#1C1B1A"
  bg-accent: "#78746C33"
  accent-solid: "#1C1B1A"
  on-accent: "#FFFFFF"
  text-wait: "#A84A00"
  bg-wait: "#FDF1E2"
  fill-wait: "#C25100"
  on-wait: "#FFFFFF"
  signal: "#FF9500"
  text-danger: "#C4001A"
  text-success: "#1A7431"
  glass: "#F6F5F3CC"
  shadow: "#00000024"
  dark-surface-0: "#1C1C1B"
  dark-surface-1: "#333331"
  dark-surface-2: "#2A2A28"
  dark-text-primary: "#F5F4F2"
  dark-text-secondary: "#B2B0AC"
  dark-text-muted: "#A09D98"
  dark-hairline: "#FFFCF61F"
  dark-border-strong: "#FFFCF638"
  dark-fill: "#88847C3D"
  dark-fill-2: "#88847C5C"
  dark-text-accent: "#F5F4F2"
  dark-bg-accent: "#88847C5C"
  dark-accent-solid: "#F5F4F2"
  dark-on-accent: "#1C1B1A"
  dark-text-wait: "#FF9F0A"
  dark-bg-wait: "#3A2A12"
  dark-fill-wait: "#FF9F0A"
  dark-on-wait: "#1D1D1F"
  dark-signal: "#FF9F0A"
  dark-text-danger: "#FF6961"
  dark-text-success: "#30D158"
  dark-glass: "#2A2A28CC"
  dark-shadow: "#00000066"
  mark-ink: "#0B0B0F"
  on-plumage: "#1C1B1A"
typography:
  display:
    fontFamily: "system-ui"
    fontSize: "34px"
    fontWeight: 700
    lineHeight: 1.12
    letterSpacing: "-0.4px"
  headline:
    fontFamily: "system-ui"
    fontSize: "26px"
    fontWeight: 700
    lineHeight: 1.18
    letterSpacing: "-0.3px"
  title-large:
    fontFamily: "system-ui"
    fontSize: "20px"
    fontWeight: 600
    lineHeight: 1.25
    letterSpacing: "-0.2px"
  title:
    fontFamily: "system-ui"
    fontSize: "17px"
    fontWeight: 600
    lineHeight: 1.3
    letterSpacing: "-0.2px"
  body:
    fontFamily: "system-ui"
    fontSize: "17px"
    fontWeight: 400
    lineHeight: 1.42
    letterSpacing: "-0.2px"
  body-secondary:
    fontFamily: "system-ui"
    fontSize: "15px"
    fontWeight: 400
    lineHeight: 1.4
    letterSpacing: "-0.1px"
  caption:
    fontFamily: "system-ui"
    fontSize: "13px"
    fontWeight: 400
    lineHeight: 1.35
  label:
    fontFamily: "system-ui"
    fontSize: "15px"
    fontWeight: 600
    lineHeight: 1.3
    letterSpacing: "-0.1px"
  label-small:
    fontFamily: "system-ui"
    fontSize: "12px"
    fontWeight: 500
    lineHeight: 1.3
rounded:
  tile: "11px"
  control: "12px"
  composer: "14px"
  inset-group: "18px"
  card: "20px"
  dialog: "24px"
  sheet: "28px"
  pill: "999px"
spacing:
  hairline: "0.6px"
  xs: "4px"
  sm: "10px"
  md: "14px"
  gutter: "16px"
  section-top: "26px"
  capsule-clearance: "112px"
components:
  button-primary:
    backgroundColor: "{colors.accent-solid}"
    textColor: "{colors.on-accent}"
    typography: "{typography.label}"
    rounded: "{rounded.pill}"
    height: "50px"
  button-second:
    backgroundColor: "{colors.fill}"
    textColor: "{colors.text-primary}"
    typography: "{typography.label}"
    rounded: "{rounded.pill}"
    height: "50px"
  button-text:
    textColor: "{colors.text-accent}"
    typography: "{typography.label}"
    rounded: "{rounded.pill}"
    height: "44px"
  button-answer:
    backgroundColor: "{colors.fill-wait}"
    textColor: "{colors.on-wait}"
    rounded: "{rounded.pill}"
    padding: "0 18px"
    height: "40px"
  input:
    backgroundColor: "{colors.fill}"
    textColor: "{colors.text-primary}"
    typography: "{typography.body}"
    rounded: "{rounded.control}"
    padding: "14px 16px"
  inset-group:
    backgroundColor: "{colors.surface-2}"
    rounded: "{rounded.inset-group}"
  group-row:
    typography: "{typography.title}"
    padding: "10px 14px"
    height: "62px"
  decision-card:
    backgroundColor: "{colors.surface-2}"
    rounded: "{rounded.inset-group}"
    padding: "12px 14px"
  composer:
    backgroundColor: "{colors.fill}"
    rounded: "{rounded.composer}"
    padding: "4px"
  entry:
    textColor: "{colors.text-primary}"
    typography: "{typography.body}"
  entry-question:
    backgroundColor: "{colors.surface-2}"
    textColor: "{colors.text-primary}"
    typography: "{typography.body}"
    rounded: "16px"
    padding: "13px 16px"
  kind-mark-question:
    backgroundColor: "{colors.bg-wait}"
    textColor: "{colors.text-wait}"
    typography: "{typography.label-small}"
    rounded: "{rounded.pill}"
  panel:
    backgroundColor: "{colors.surface-0}"
    width: "360px"
  capsule:
    backgroundColor: "{colors.glass}"
    rounded: "{rounded.pill}"
    padding: "5px"
  capsule-item-selected:
    backgroundColor: "{colors.fill-2}"
    textColor: "{colors.text-primary}"
    typography: "{typography.label}"
    rounded: "{rounded.pill}"
    padding: "0 18px"
    height: "48px"
  capsule-add:
    backgroundColor: "{colors.glass}"
    textColor: "{colors.text-accent}"
    rounded: "{rounded.pill}"
    size: "58px"
  kind-mark:
    backgroundColor: "{colors.fill}"
    textColor: "{colors.text-secondary}"
    rounded: "{rounded.tile}"
    size: "36px"
  kind-mark-meeting:
    backgroundColor: "{colors.bg-accent}"
    textColor: "{colors.text-accent}"
    rounded: "{rounded.tile}"
    size: "36px"
  rail:
    backgroundColor: "{colors.surface-2}"
    width: "72px"
  rail-item-selected:
    backgroundColor: "{colors.fill-2}"
    textColor: "{colors.text-primary}"
    rounded: "{rounded.control}"
    size: "44px"
---

# Design System: covey mobile

Scope: the Flutter app under `mobile/` only. The web interface at the repository root has its own implementation and is not described here. The source of truth is `mobile/lib/theme.dart` (`CoveyColors`, the type scale) and `mobile/lib/ui.dart` (the space primitives); the values are the web's tokens (`web/src/styles.css`, the 2027 design) carried over, light and dark.

## Overview

**Creative North Star: "A Few Spaces and a Capsule"**

The app is five places (#886) — Team, Conversations, Tasks, Knowledge, Administration — each a single scroll under a large left-aligned title, with a frosted capsule floating over the content to switch between them. A place with several views names them all in its title (Live, List, Org chart), the open one in ink and the others muted; a tap switches. The + and the person stand at the end of that line. It deliberately reads as a native app rather than stock Material: iOS large-title metrics (44 pt bar, 34 pt title, collapse after ~40 pt of scroll), grouped lists, Cupertino icons on Apple platforms, bouncing scroll.

From 920 pt the page is white (`#1C1C1B` in dark) and what stands on it is a soft warm fill; below that the two change places in the light appearance (`CoveyColors.lightGrouped`): white cards on the warm grey, as the platform's grouped lists have it. A card, a group, a sheet is `surface-2`, a control or a field the translucent `fill`. Structure comes from these fills, not from strokes; a hairline remains only between the rows of one list. The accent is ink. Orange says one thing only — an agent is waiting for the person. Every other colour belongs to the birds, which come from each agent's slug or from the look chosen for it, and a place that belongs to an agent may take its tint from the plumage.

The window's width decides between four layouts (#869, #878):

- **Below 600 pt — one column.** A phone, and a foldable phone's outer display (466 pt). The capsule floats over the space; a conversation or a note is a page pushed over it.
- **600 pt to 919 pt — list and detail.** A foldable's inner display upright (669 pt), a tablet upright or sharing its screen, a narrow desktop window. The list is a column of 42% of the width, between 280 and 360 pt, with the capsule under it; the capsule has no room for names there and shows icons only. The detail takes the rest. Only conversations, notes and the administration have a detail; the other places take the width. The notes' table and board take the window whole, and a note then opens as a page.
- **920 pt to 1119 pt — rail, list and detail.** The capsule becomes a 72 pt rail, the list pane is 40% of what remains, between 280 and 400 pt, and the thread or note stands beside it. Team, tasks and pages take the width, as do the notes' table and board, with an open note 560 pt wide beside them. In a low window the rail scrolls.
- **From 1120 pt, and at least 600 pt high — one sidebar, as in the web.** Between 264 and 304 pt wide on `surface-2`: first (on macOS 10 pt under the traffic lights, its left edge on theirs) the mark with its name, the button that folds the sidebar to the rail (kept on the device) and the +, the places by name with their counts at the end of the row, under a hairline the conversations, whichever place is open, and at the foot how it stands with this computer's folders and agents and the person with the organisation. In the administration its pages unfold under its entry instead, indented, in their groups. Everything else has the space to the right.

What is open stays open across a change of width: unfolding, turning or dragging a window moves the conversation between page and pane with its draft and its place. A pane wider than 760 pt keeps its content to a column of that width. The capsule drops its name wherever the name does not fit beside the plus (a small phone with large type).

**Key Characteristics:**
- White page, softly filled cards, fills instead of borders.
- The platform's typeface, on a steep scale: 34 / 26 / 20 / 17 / 15 / 13.
- Large left-aligned titles; bar titles appear only once the large title has scrolled away.
- Capsule buttons; fields are fills with a 12 pt corner and no stroke.
- Frosted glass only for controls that float over moving content.
- The birds (drawn, slug-derived, with state) as the only colour.
- State is always also said in words beside the bird or colour.

## Colors

A white page, warm neutral fills, ink for action, one orange for "waiting on you", and red reserved for failure. Every colour exists in a light and a dark value (`dark-*` in the frontmatter); code reads them through `context.colors`, never as literals.

### Primary
- **Ink** (text-primary, and as accent-solid with on-accent on it): body text; the fill of primary buttons; the + in the capsule, text buttons, the cursor, links. There is no accent hue: text-accent is the ink and bg-accent the stronger fill.
- **Fill** and **Fill 2**: a resting control, field or chip, and its selected or pressed state. Translucent, so they hold on the page and on a card alike.

### Secondary
- **Waiting Orange** (text-wait / bg-wait, fill-wait with on-wait, signal): an agent is asking the person — the dot and the word of a question's mark and its Answer button, the mark of the reply banner above the composer, the kind badge of an open decision, the dot and the count of what waits. Nothing else is orange.

### Tertiary
- **Failure Red** (text-danger): error text, failed sends, the stop sign on a stopped bird, hanging up.
- **Done Green** (text-success): a checked checklist item in a summary, a delivered result's badge, a switch that is on.

### Neutral
- **Page** (surface-0): scaffold, app bar, the collapsed bar once scrolled.
- **Card** (surface-2): groups, cards, a question's card, the sections of an agent's sheet, dialogs, sheets, menus, the rail.
- **Pressed-in** (surface-1): a placeholder while a picture loads, a selected segment.
- **Secondary / Muted text**: subtitles and captions; muted also carries unselected capsule items and chevrons.
- **Hairline** and **Border strong**: dividers inside a list; drag handles, the focus line of a field, a quote's bar.
- **Glass** and **Shadow**: the capsule fill under its blur (80% card) and its lift.

### Named Rules
**The Birds Carry the Colour Rule.** In a list, the only hue is the agent's bird; rows are a soft fill on the page, their state is a word in label-small muted type.

**The Ink Acts Rule.** Committing buttons (save, connect, send) are filled ink; what starts something (+, new, summarise) is written in ink. No hue marks action.

**The Orange Asks Rule.** Orange appears only where an agent waits for the person. A warning, a count of something else or a decoration never takes it.

**The Mark Is Fixed Rule.** The mark's tile (`#0B0B0F`) and its white dots are painted as literals; they do not change with the appearance and are not UI tokens.

## Typography

**Font:** the platform's own — San Francisco on Apple systems, Roboto on Android, Segoe UI on Windows. No family is named in the theme and no font file is bundled, as the web's `system-ui`.

**Character:** One family, tightened a little as it grows, so hierarchy comes from size and weight steps the eye tells apart without reading.

### Hierarchy
- **Display** (700, 34px, 1.12): the large title of a space.
- **Headline** (700, 26px, 1.18): a detail screen's title and a note's heading field.
- **Title Large** (600, 20px, 1.25): dialog titles, section titles on a page of its own; inside a place a section title is a small muted label (Label, 15px), the empty-thread title.
- **Title** (600, 17px): a row's name, a card's lead line, the collapsed bar title, a summary heading.
- **Body** (400, 17px, 1.42): chat text, card body, note text, space subtitles (in muted).
- **Body Secondary** (400, 15px, 1.4, secondary colour): row subtitles, dialog content.
- **Caption** (400, 13px, muted): "is working on it" line and small meta.
- **Label** (600, 15px): buttons and capsule items. **Label Small** (500, 12px, muted): states in words, inbox type, the task line above a run of entries.

### Named Rules
**The Tabular Time Rule.** Times and durations in row subtitles use tabular figures.

## Layout

A single column with a 16 pt side gutter everywhere. A space is `SpaceScroll`: pinned 44 pt bar (mark left in a 60 pt leading slot, avatar and actions right), the large title 2 pt under it, the subtitle 6 pt below, then content, then 112 pt of clearance so the floating capsule never covers the last row. Section titles take 26 pt above and 10 pt below, so they belong to what follows. Rows in a group are at least 62 pt tall, 14/10 padding, a 36 pt leading slot and 14 pt gap; dividers are indented 64 pt so they start at the text. Decision cards stack with 10 pt between them.

Responsive: below 600 pt, one space at a time with the capsule; from 920 pt, rail (72) | list pane | detail, and from 1120 pt one sidebar | detail, separated by 0.6 pt vertical hairlines, and the list pane drops its bar row (`compact`) so its title lines up with the detail. A conversation reads in a column of at most 760 pt, a question's card in 560 pt. A thread screen that is itself at least 760 pt wide carries the agent's panel beside the conversation, in a column of 360–400 pt behind a hairline — until the person draws the handle on it: then any width that leaves the panel 320 pt and the conversation 360 pt, kept on the device, a double tap putting it back; narrower, the panel is a pushed page. Touch targets are at least 44 pt.

## Elevation & Depth

Flat by default: depth is tonal, a soft fill on the white page (and a lighter grey on near-black in dark), with no Material elevation or surface tint anywhere. The one lifted material is glass — a 22 sigma backdrop blur over an 80% card fill and a soft shadow — used for controls that float over content that moves beneath them: the space capsule, the + button and the dictation button.

### Shadow Vocabulary
- **Glass lift** (`0 10px 28px` in the shadow token, 14% black light / 40% black dark): only under glass.

### Named Rules
**The Glass Means Above Rule.** Blur appears only on floating controls; a card, row or sheet never blurs.

## Shapes

Soft, continuous corners that grow with the element's size: 11 on kind tiles, 12 on fields, menus and rail items, 14 on the composer, 18 on groups, 16 on a question's card, 20 on cards and note bodies, 24 on dialogs, 28 on bottom sheets. Every button is a capsule (stadium), and so are the floating controls: the space capsule, its items, the +. The birds are drawn in code; the mark is a 64-unit ink tile with radius 14.

## Components

### Buttons
- **Shape:** a capsule at 50 pt height for full-width actions, 38–40 pt inline, 56 pt hero.
- **Primary:** ink fill (accent-solid), on-accent label (Label type).
- **Second** (`OutlinedButton` in code): the `fill` tone without a stroke, ink label; used for retry, summarise, a second choice beside a primary.
- **Text:** ink label, 44 pt minimum.
- **Answer:** the waiting orange (fill-wait) under a question's card.
- Press feedback is Flutter's InkSparkle; no hover styling beyond it.

### Cards / Containers
- **Group:** surface-2 body, 18 pt radius, inset 16 pt from the edges, hairline dividers between rows.
- **Decision card:** surface-2, 18 pt radius, no stroke. First line: the signal dot and, in text-wait, the kind — outside its conversation "Ada is waiting for you". Under it the title in Title, what would be done with plain values as rows, then the buttons and the way to the conversation. In the live view the bird stands beside its card from 440 pt, and two cards stand in a row from 860 pt.

### Inputs / Fields
- **Style:** the `fill` tone, 12 pt radius, no stroke, 16/14 padding, muted hint.
- **Focus:** a 2 pt line in border-strong.
- **Conversations beside their list** never stand empty (#890): the place opens on the conversation last open, otherwise on the one on top of the list. On one column it opens the list, and what opened by itself does not become a page there.
- **The + menu:** starting a conversation and creating an agent as two tiles with birds, then short rows under "capture" and "look back" — icon and name, no explanations. From 600 pt a 340 pt menu at the button (radius 20), below that a sheet.
- **Creating an agent:** pages in the manner of the first start — role, name and bird, first task — in a column of 720 pt with the one primary button at the foot and an error above it.
- **Composer:** a filled rounded rectangle (14 pt), the + for attachments on the left, the bare field, and a 44 pt send button with a 10 pt corner on the right — tinted in the plumage of the agent the conversation is with (on-plumage glyph), ink in a group or with a person.
- **Note editor:** title and body sit bare on the page (no fill, no stroke), Headline and Body type, as on a page.

### Navigation
- **Capsule:** glass pill with 5 pt padding; five items of equal width, 52 pt tall, the icon (21) over its name (10.5, fixed), the selected item on fill-2 with ink foreground, others muted; 260 ms ease-out-cubic between states. The agents that wait are counted in orange on Conversations, unread answers there in ink when nobody waits, and what only the team's page decides (applications, workflow steps, review points) in orange on Team. With one place only a 58 pt glass circle with a 30 pt ink + remains.
- **Bar:** transparent until the large title scrolls away, then surface-0 with a hairline and the title fading in (180 ms).
- **Rail (wide):** surface-2, the mark on top, 44 pt items with 12 pt radius, the selected one on fill-2.
- **Icons:** each icon is a Material/Cupertino pair chosen by platform (`AppIcons`); no emoji or text glyph stands in for one.

### Conversation
- No bubbles (#869, as the web): every contribution stands on the left under its author — a 36 pt face or photo, the name in Title Small, the time in Label Small — the person's own among the others. A run by the same speaker within five minutes carries the head once; the lines after it follow in the same column.
- What is said is Body in ink on the page. A question and an error are the two that stand on a card (16 pt corner, 560 pt at most): the question's on surface-2, the error's on a wash of the failure red; both in ink.
- A question's mark is a pill in the waiting wash with the signal dot and the word in text-wait; the Answer button below it is the waiting orange. Nothing else of a question is orange.
- The first line of a task's run carries "task · state" in Label Small above it; a tap leads to the agent's tasks. Work that came from elsewhere (a webhook, the schedule) is a quiet line that unfolds — source, title, time.
- The steps of a piece of work follow the person's level (Settings, "View"): none on simple, one line "n steps" that unfolds on standard, unfolded with each command on technical. A level hides detail only — never an approval, an answer or the stop control.
- Newest at the bottom, list reversed.

### Agent Panel
- Opens from the conversation's head (the bird and the name, or the panel button): beside the conversation where the thread screen is at least 760 pt wide, otherwise a pushed page with the system's way back. Open or closed is kept on the device.
- Tabs as capsules (profile, tasks, browser, files, terminal on the technical level, activity), the open one on fill-2; the row scrolls and brings the open one to its middle. A second choice inside a tab is the same capsule, smaller. A seat sees only the tabs it has access to. Profile: the bird at 104 pt, the name in Headline, the state in words, the current task as a capsule; a data group (role, responsible, model, budget meter in ink); then the sections — brief, ways of working, access, regularly, what the agent may do — each a surface-2 card with at most one action written in ink beside its title. Tasks: a field for a new one, then Running / Open / Recently done as cards; a waiting task's dot is the signal orange; a row unfolds into the task's text, its result and what can be done with it.
- **The light** (`lib/light.dart`): an agent's plumage falls into the top of what is the agent's, as on the web, and is gone after 300 pt. In a conversation 30 % at the top (12 % in dark), fading towards the list, and towards both sides where the sheet stands beside it; on the sheet 22 % (10 % in dark) over its whole width. The bar is clear, so the light runs behind it. No light in a group or between people. The settings carry the same light in a plumage picked by the person's address. In the list, the row of the conversation beside it is filled with 30 % of its agent's plumage.
- Files, Activity, and Memory and Tools & skills, which open from the profile: the same surface-2 cards. A page inside a tab replaces the tab's content and has its way back in the first line. What cannot be taken back is asked first, naming the thing. A long description shows a few lines and opens at a touch. Lists run on under the home indicator.
- A PDF's pages: white in both appearances, a hairline edge and 6 radius, 14 apart, the number (3 / 12) under each where there is more than one. Each holds its place in its own proportions before it is drawn. A tap opens the page on black, to be enlarged.
- A form with more than a name: the label above its field, one short line of help below. Text that is code (a skill's files, its tools) in Menlo 12.5. Fields most people leave empty stand behind *Advanced*, open where one of them is filled.

### First Start
- One question a page, the title in Headline; the answers are surface-2 cards, the chosen one on fill-2 with an ink outline. The main action is a capsule across the column at the foot, skipping stands below it as text, "later" at the top right, the way back at the top left beside the dots that say how far it is.

### The Bird (signature)
An agent's face is a bird, computed from its slug unless somebody chose another in the profile (`BirdLook`, stored with the agent and kept by slug in `birdLooks`) (FNV-1a hash, identical to the web, `lib/face.dart` ported from `web/src/components/Gesicht.tsx`): one of eight fixed plumages (main, shade, light), one of four builds (body, tuft, breast feathers, eye height), facing left or right — so the same agent is the same bird in the browser and in the app. Each state moves differently: working breathes, looks around, blinks and hops now and then; waiting waves a wing; thinking sways and looks up with three dots rising; sleeping shuts its eyes, breathes deeply and lets two z drift away; stopped is grey and still with the no-entry sign. In a call the beak opens with the spoken word and the body leans into the person's voice. Motion stops under reduced motion (the z stay). The plumage's main colour (`faceTone`) may tint what belongs to that agent — the rings of a call, the send button of its conversation — with `on-plumage` ink on it. Choosing one: the bird on the ground of its own plumage (24 % over the page, radius 24), the eight colours as dots in one row, builds and directions as small birds, the chosen one on fill-2. Sizes: 28 (working line), 34–36 (rows, header, conversation), 72 (empty thread), 104 (profile sheet).

### Mark and Start
The ink tile with seven white dots — a flock in formation — painted in code from the web's numbers. At launch it assembles over 1.5 s (tile springs in, the dots arrive in turn, the flock drifts and settles, "covey" rises in) and is skipped entirely under reduced motion. The launcher icons are rendered from the same painter (`tool/render_icons.dart`).

## Do's and Don'ts

### Do:
- **Do** read every colour through `context.colors` so light and dark stay paired.
- **Do** say a state in words beside any bird or colour (label-small, muted).
- **Do** keep the 16 pt gutter, 112 pt capsule clearance and 44 pt minimum targets.
- **Do** use the Material/Cupertino icon pair from `AppIcons`, never a raw icon or an emoji.
- **Do** separate with a fill; reach for a hairline only between the rows of one list.

### Don't:
- **Don't** centre space titles or use a Material bottom navigation bar or grey list tiles.
- **Don't** blur anything that is not floating over moving content.
- **Don't** draw a stroke around a card, a button or a field.
- **Don't** use orange for anything but an agent waiting for the person.
- **Don't** name or bundle a typeface.
